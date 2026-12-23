import Foundation

/// Keeps the summary and the listener's questions up to date while a conversation is still going on.
///
/// Each check reads only what's new, plus a fixed amount of context, so it costs the same in the first minute as in
/// the third hour and never holds up the captions, which use the same model. Re-reading everything would: about
/// 10 s for an hour of talk. Working from the new lines and the last summary alone would be cheaper still, but
/// facts get lost along the way, so the recent lines go along too, and Stop writes the full summary from everything.
///
/// Questions are found first and then judged one at a time: asked to do it all at once, the model
/// answers questions with whatever was said last. A question people ask is kept with its answer, which can come
/// right after it, minutes later, or have been said before it. After Stop, when no captions are waiting,
/// the whole conversation is searched for the ones still open.
struct LiveNotesWriter: Sendable {
    let model: String
    let pair: LanguagePair

    /// New conversation text per check; a longer backlog is worked off in several.
    static let batchCharacters = 4_000
    /// Earlier lines given along with the new ones: for the summary, and for the questions.
    static let summaryContext = 60
    static let questionContext = 12
    /// Open questions looked at in each check, and searched for after Stop; newest first.
    static let maxOpenQuestions = 8
    static let maxSearchedQuestions = 20

    struct Answer: Sendable, Equatable {
        let text: String
        let line: Int       // index into the lines it was found in
    }

    struct Found: Sendable {
        let text: String
        let line: Int       // index into the new lines: where it was asked, or what sparked it
        let wasAsked: Bool  // false when it only came to the listener's mind
        let answer: String?
    }

    // MARK: Summary

    private var summaryPrompt: String {
        let source = pair.sourceName, target = pair.targetName
        return """
        You keep the running summary of a \(source) conversation for a \(target) speaker who follows it through live captions. The conversation is still going on.
        You get the summary so far, the recent lines it already covers, and the NEW LINES since then. Lines can come from different people and nobody is labelled. Captions contain recognition mistakes: work out the meaning and don't repeat obvious errors.

        Write the updated summary of the WHOLE conversation, not of the new lines. Every decision, date, amount, name and task in the summary so far stays, unless the new lines change it; then write only the new version. Leave out small talk (food, weather, greetings).

        Write everything in \(target), headings too, in exactly this format:
        ## Overview
        <1-2 sentences: what the whole conversation is about and where it stands>

        ## Key points
        - <the main points, opinions and facts, one short bullet each, most important first, at most 8>

        Then, only if the speakers agreed on any:
        ## Decisions & to-dos
        - <what was agreed or who will do what, and when>

        Use only what was said; never add steps, reasons or tasks of your own. No other text.
        """
    }

    func updateSummary(previous: String?, earlier: [String], new: [String]) async throws -> String {
        var user = ""
        if let previous {
            user += "SUMMARY SO FAR:\n\(previous)\n\n"
            if !earlier.isEmpty { user += "RECENT LINES IT COVERS:\n\(Self.bullets(earlier))\n\n" }
        }
        user += "NEW LINES:\n\(Self.bullets(new))\n\n(Write in \(ownName).)"
        let raw = try await LLMClient.complete(model: model, system: summaryPrompt, user: user,
                                               maxTokens: 700, temperature: 0, timeout: 120)
        return Summarizer.parse(raw).text
    }

    // MARK: Questions

    private var questionsPrompt: String {
        let source = pair.sourceName, target = pair.targetName
        return """
        Someone follows a \(source) conversation through live captions. List the questions people ask in the NEW LINES. Captions contain recognition mistakes and nobody is labelled: work out the meaning.

        For every new line in which a speaker asks something, write one line:
        ASKED <line number> "<the words of that line>": <the question in \(target), understandable on its own: name what "it" or "that" is> | QUESTION or SMALL TALK or STATEMENT
        SMALL TALK: food, weather, sports, weekend, greetings, or a request to repeat or confirm. STATEMENT: the line tells something and doesn't really ask.
        If nobody asks anything: NONE

        Example. New lines: 1. So who books the hotel?  2. Ken does.  3. Nice weather, isn't it?
        Reply:
        ASKED 1 "So who books the hotel?": Who books the hotel? | QUESTION
        ASKED 3 "Nice weather, isn't it?": Is the weather nice? | SMALL TALK

        Don't repeat a question that is already listed, in any wording. No other text.
        """
    }

    private var listenerPrompt: String {
        let source = pair.sourceName, target = pair.targetName
        return """
        You are a curious listener following a \(source) conversation or talk through live captions. Captions contain recognition mistakes and nobody is labelled: work out the meaning.
        Go through the NEW LINES one by one, as if you heard them live. Which questions pop into your head?

        Good ones are what a normal person in the audience would think: why is that, how does that work, how do they know, isn't that a problem, what happens if it fails, what does that word mean, who will do it, when, how much.
        A question counts even if a later line goes on to answer it. Leave out what was already answered before that line, what a speaker asks out loud, small talk (food plans, weather, greetings), trivia, and anything close to a question already listed.

        Write each like a thought: one plain question, at most 12 words, everyday words, no "and", no "specifically". Name the thing it's about, so it makes sense on its own.
        Give the best 1 or 2, about different things, in \(target):
        WONDER <number of the line that made you think of it>: <question>
        First decide whether the lines say anything about the actual subject. If they are only small talk, or say nothing new: NONE

        Example. New lines: 1. We moved all our servers to Iceland last year.  2. It cut the power bill in half.  3. The old building will be sold.
        Reply:
        WONDER 1: Why did they pick Iceland for the servers?
        WONDER 3: How much will they get for the old building?
        Example. New lines: 1. Shall we get pizza at the corner?  2. Sure.  3. It's so windy today.
        Reply:
        NONE
        No other text.
        """
    }

    private var answerPrompt: String {
        let source = pair.sourceName, target = pair.targetName
        return """
        Someone follows a \(source) conversation through live captions and has a question about it. Decide whether the LINES answer it. Captions contain recognition mistakes and nobody is labelled: work out the meaning.

        Reply with exactly these four lines:
        NEEDS: <exactly what the question asks for, for example "the date of the release" or "the reason for the delay">
        CLOSEST: <number of the line that comes closest, or NONE> - <what that line says, in \(target)>
        MATCH: <YES only if that line states exactly what is needed; otherwise NO>
        ANSWER: <if YES, the answer in \(target), one or two short sentences with only what was said, including details that the lines right after it add; if NO, a dash>

        NO when the line is only about the same topic, gives a different thing (another date, another amount), only says again what the question already takes for granted ("why do they rent?" - "they rent"), or puts the answer off ("I'll check", "it depends", "not decided yet").

        Examples with these lines: 1. The trip is getting expensive.  2. I'll pay the hotel on Friday.  3. Ken will book the train.
        Question: When does the trip start?
        NEEDS: the start date of the trip
        CLOSEST: 2 - the hotel gets paid on Friday
        MATCH: NO
        ANSWER: -
        Question: Who books the train?
        NEEDS: the person who books the train
        CLOSEST: 3 - Ken will book the train
        MATCH: YES
        ANSWER: Ken will book it.
        """
    }

    /// The answer `lines` give to `question`, or nil if it stays open. With `known`, the answer so far,
    /// only an answer that replaces it.
    func answer(to question: String, known: String? = nil, in lines: [String], earlier: [String] = []) async throws -> Answer? {
        let user = Self.context(earlier) + "LINES:\n\(Self.numbered(lines))\n\nQuestion: \(question)\n"
            + (known.map { "Answered earlier: \($0)\nMATCH is YES only if one of the LINES moves, corrects or cancels that; "
                + "then ANSWER is the new answer. If the lines only repeat it or don't touch it: NO.\n" } ?? "")
            + "(Write what the line says and the answer in \(ownName).)"
        let raw = try await LLMClient.complete(model: model, system: answerPrompt, user: user,
                                               maxTokens: 160, temperature: 0)
        guard let answer = Self.parseAnswer(raw, lineCount: lines.count) else { return nil }
        if let known, Self.sameAnswer(answer.text, known) { return nil }
        return Answer(text: try await inTargetLanguage(answer.text), line: answer.line)
    }

    /// The questions people ask in `new`, with the answer if these lines or the ones before give it, and then
    /// what comes to a listener's mind and hasn't been answered yet. Leaves out what's in `listed`.
    func newQuestions(listed: [String], earlier: [String], new: [String], summary: String?) async throws -> [Found] {
        let user = "QUESTIONS ALREADY LISTED:\n\(Self.bullets(listed.suffix(30)))\n\n" + Self.context(earlier.suffix(Self.questionContext))
            + "NEW LINES:\n\(Self.numbered(new))\n\n(Write the questions in \(ownName).)"
        let raw = try await LLMClient.complete(model: model, system: questionsPrompt, user: user,
                                               maxTokens: 500, temperature: 0)
        var known = listed
        var found: [Found] = []

        /// The question in the target language and its answer so far, unless it's listed already.
        func look(at draft: String) async throws -> (text: String, answer: Answer?)? {
            let question = try await inTargetLanguage(draft)
            guard !known.contains(where: { Self.similarity($0, question) > 0.6 }) else { return nil }
            known.append(question)
            return (question, try await answer(to: question, in: earlier + new))
        }

        for draft in Self.parseQuestions(raw, lines: new) {
            // A statement mistaken for a question is no question; a real one can't answer itself.
            guard Self.isPhrasedAsQuestion(new[draft.line]), let (text, answer) = try await look(at: draft.text) else { continue }
            let answersItself = answer?.line == earlier.count + draft.line
            found.append(Found(text: text, line: draft.line, wasAsked: true, answer: answersItself ? nil : answer?.text))
        }

        // After the asked ones, so the listener doesn't think of the same.
        let listening = (summary.map { "SUMMARY SO FAR:\n\($0)\n\n" } ?? "")
            + "QUESTIONS ALREADY LISTED:\n\(Self.bullets(known.suffix(30)))\n\n" + Self.context(earlier.suffix(Self.questionContext))
            + "NEW LINES:\n\(Self.numbered(new))\n\n(Write the questions in \(ownName).)"
        let thoughts = try await LLMClient.complete(model: model, system: listenerPrompt, user: listening,
                                                    maxTokens: 160, temperature: 0)
        for draft in Self.parseThoughts(thoughts, lineCount: new.count) {
            guard try await isWorthNoting(draft.text, listed: known), let (text, answer) = try await look(at: draft.text) else { continue }
            // Worth noting if it's open, or if the talk went on to answer it; not if it had been answered before.
            if let answer, answer.line <= earlier.count + draft.line { continue }
            found.append(Found(text: text, line: draft.line, wasAsked: false, answer: answer?.text))
        }
        return found
    }

    private static let comparePrompt = """
    You sort questions noted during a conversation. Reply with exactly four lines:
    KIND: <SMALL TALK if the question is about food, a restaurant, the weather, greetings or why something was mentioned; otherwise SUBJECT>
    ASKS FOR: <what the question asks for>
    CLOSEST: <number of the closest listed question, or NONE> - <what that one asks for>
    SAME: <YES only if one answer would settle both; otherwise NO>

    Questions on the same topic are often not the same: who, when, why and how much are different things.

    Example. Listed: 1. Who books the hotel?  2. Why is the trip delayed?
    Question: What is the reason for the delay of the trip?
    KIND: SUBJECT
    ASKS FOR: the reason for the delay
    CLOSEST: 2 - the reason for the delay
    SAME: YES
    Question: How much is the hotel?
    KIND: SUBJECT
    ASKS FOR: the price of the hotel
    CLOSEST: 1 - the person who books the hotel
    SAME: NO
    """

    /// False for small talk and for a listed question in other words, which letters alone don't show.
    private func isWorthNoting(_ question: String, listed: [String]) async throws -> Bool {
        let raw = try await LLMClient.complete(model: model, system: Self.comparePrompt,
                                               user: "Listed:\n\(Self.numbered(listed.suffix(30)))\n\nQuestion: \(question)",
                                               maxTokens: 90, temperature: 0)
        return !raw.contains(#/KIND\s*[:：]\s*SMALL/#) && !raw.contains(#/SAME\s*[:：]\s*YES/#)
    }

    /// Looks for the answer in everything that was said, newest part first.
    func search(for question: String, in lines: [String]) async throws -> String? {
        var parts: [[String]] = [[]]
        var characters = 0
        for line in lines.reversed() {
            if characters > 0, characters + line.count > Self.batchCharacters {
                parts.append([])
                characters = 0
            }
            parts[parts.count - 1].insert(line, at: 0)
            characters += line.count
        }
        for part in parts where !part.isEmpty {
            if let answer = try await answer(to: question, in: part) { return answer.text }
        }
        return nil
    }

    // MARK: Parsing

    /// `line`: the index of the line it was asked in.
    static func parseQuestions(_ raw: String, lines: [String]) -> [(text: String, line: Int)] {
        raw.components(separatedBy: "\n").compactMap { line in
            let line = line.trimmingCharacters(in: .whitespaces)
            if let m = line.wholeMatch(of: #/ASKED (\d+) ["“”「](.*?)["“”」]\s*[:：]\s*(.+?)\s*\|\s*QUESTION\W*/#) {
                // The quote has to be that line, so the question comes from something that was said.
                guard let number = Int(m.1), lines.indices.contains(number - 1),
                      similarity(String(m.2), lines[number - 1]) > 0.5 else { return nil }
                return (String(m.3), number - 1)
            }
            return nil
        }
    }

    /// `line`: the index of the line that sparked it. At most two: more would bury the ones that matter.
    static func parseThoughts(_ raw: String, lineCount: Int) -> [(text: String, line: Int)] {
        Array(raw.components(separatedBy: "\n").compactMap { line -> (text: String, line: Int)? in
            guard let m = line.trimmingCharacters(in: .whitespaces).wholeMatch(of: #/WONDER (\d+)\s*[:：]\s*(.+)/#),
                  let number = Int(m.1), (1...max(1, lineCount)).contains(number),
                  !m.2.uppercased().hasPrefix("NONE") else { return nil }
            return (String(m.2), number - 1)
        }.prefix(2))
    }

    static func parseAnswer(_ raw: String, lineCount: Int) -> Answer? {
        guard raw.contains(#/MATCH\s*[:：]\s*YES/#),
              let closest = raw.firstMatch(of: #/CLOSEST\s*[:：]\s*(\d+)/#), let number = Int(closest.1),
              (1...max(1, lineCount)).contains(number),
              let answer = raw.firstMatch(of: #/ANSWER\s*[:：]\s*([^\n]+)/#) else { return nil }
        let text = answer.1.trimmingCharacters(in: .whitespaces)
        // Sometimes the "answer" is the question again.
        return text.isEmpty || text == "-" || "?？".contains(text.last!) ? nil : Answer(text: text, line: number - 1)
    }

    /// 0…1: how many neighbouring letter pairs two texts share. Works without spaces, so for Japanese too.
    static func similarity(_ a: String, _ b: String) -> Double {
        func pairs(_ s: String) -> Set<String> {
            let letters = Array(s.lowercased().filter { $0.isLetter || $0.isNumber })
            guard letters.count > 1 else { return Set(letters.map(String.init)) }
            return Set((1..<letters.count).map { String(letters[($0 - 1)...$0]) })
        }
        let a = pairs(a), b = pairs(b)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        return 2 * Double(a.intersection(b).count) / Double(a.count + b.count)
    }

    /// Speech recognition writes question marks in most languages, but often leaves them out in Japanese and Korean.
    static func isPhrasedAsQuestion(_ line: String) -> Bool {
        if line.contains(where: { "?？؟".contains($0) }) { return true }
        let end = line.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
        return ["か", "かな", "かね", "の", "っけ", "でしょう", "까", "나요", "가요", "니", "죠"].contains { end.hasSuffix($0) }
    }

    /// True when an answer found again only words the old one differently. Any changed number is a new answer.
    static func sameAnswer(_ new: String, _ old: String) -> Bool {
        func numbers(_ s: String) -> [String] { s.split { !$0.isNumber }.map(String.init) }
        return numbers(new) == numbers(old) && similarity(new, old) > 0.75
    }

    // MARK: Helpers

    /// The model sometimes slips into Chinese when it should write Japanese; such a line is written again.
    private func inTargetLanguage(_ text: String) async throws -> String {
        guard pair.targetCode == "ja", !Self.looksJapanese(text) else { return text }
        let raw = try await LLMClient.complete(
            model: model, system: "あなたは翻訳者です。与えられた文を自然な日本語に書き直してください。日本語の文だけを出力してください。",
            user: text, maxTokens: 120, temperature: 0)
        let rewritten = LLMTranslator.clean(raw)
        return Self.looksJapanese(rewritten) ? rewritten : text
    }

    /// Has kana, and no characters that only Chinese uses (those aren't in the Japanese character set).
    static func looksJapanese(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x3041...0x30FA).contains($0.value) } && text.data(using: .shiftJIS) != nil
    }

    /// The target language in its own words; without it the model drifts into Chinese when writing Japanese.
    private var ownName: String {
        let own = Locale(identifier: pair.target).localizedString(forIdentifier: pair.target) ?? pair.targetName
        return pair.targetCode == "ja" ? "\(pair.targetName) (必ず日本語で。中国語は使わない)" : own == pair.targetName ? own : "\(pair.targetName) (\(own))"
    }

    private static func bullets(_ lines: some Sequence<String>) -> String {
        let text = lines.map { "- \($0)" }.joined(separator: "\n")
        return text.isEmpty ? "(none)" : text
    }

    private static func numbered(_ lines: some Sequence<String>) -> String {
        lines.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
    }

    private static func context(_ earlier: [String]) -> String {
        earlier.isEmpty ? "" : "EARLIER LINES (context only):\n\(bullets(earlier))\n\n"
    }
}

// MARK: - Checks (`--test-notes`, `--test-notes <transcript.txt>`)

extension LiveNotesWriter {
    /// Checks how the model's replies are read; doesn't need the model.
    static func selfTest() -> Int32 {
        var failures = 0
        func expect(_ ok: Bool, _ what: String) {
            print("\(ok ? "✓" : "✗") \(what)")
            if !ok { failures += 1 }
        }
        let lines = ["いつリリースできそうですか", "テストの結果次第ですね", "最近寒いですね"]
        let reply = """
        ASKED 1 "いつリリースできそうですか": When is the release? | QUESTION
        ASKED 2 "ロゴはなぜ変えるんですか": Why change the logo? | QUESTION
        ASKED 3 "最近寒いですね": Is it cold? | SMALL TALK
        ASKED 9 "いつリリースできそうですか": Which line is this? | QUESTION
        """
        let parsed = parseQuestions(reply, lines: lines)
        expect(parsed.map(\.text) == ["When is the release?"] && parsed.map(\.line) == [0],
               "questions: keeps real ones, drops small talk, wrong quotes and unknown lines")
        expect(parseQuestions("NONE", lines: lines).isEmpty && parseThoughts("NONE", lineCount: 3).isEmpty, "questions: NONE adds nothing")
        expect(parseThoughts("WONDER 1: Why so late?\nHm.\nWONDER 9: Which line?\nWONDER 2：なぜですか？\nWONDER 3: And who pays?", lineCount: 3).map(\.text) == ["Why so late?", "なぜですか？"],
               "listener: the first two questions, nothing else")
        expect(parseQuestions("Sorry, I can't help.", lines: lines).isEmpty, "questions: other text adds nothing")
        expect(parseAnswer("NEEDS: a date\nCLOSEST: 2 - on Friday\nMATCH: YES\nANSWER: On Friday.", lineCount: 3) == Answer(text: "On Friday.", line: 1), "answer: a match")
        expect(parseAnswer("NEEDS: a date\nCLOSEST: 2 - later\nMATCH: NO\nANSWER: -", lineCount: 3) == nil, "answer: no match stays open")
        expect(parseAnswer("NEEDS: a date\nCLOSEST: 7 - on Friday\nMATCH: YES\nANSWER: On Friday.", lineCount: 3) == nil, "answer: a line that doesn't exist stays open")
        expect(parseAnswer("NEEDS: a date\nCLOSEST: NONE\nMATCH: YES\nANSWER: On Friday.", lineCount: 3) == nil, "answer: no line stays open")
        expect(parseAnswer("NEEDS: a date\nCLOSEST: 1 - when?\nMATCH: YES\nANSWER: When is it？", lineCount: 3) == nil, "answer: the question repeated stays open")
        expect(similarity("How much is the budget over?", "How much is the budget overrun?") > 0.6, "similar questions count as one")
        expect(sameAnswer("It's on January 15.", "It is on January 15.") && !sameAnswer("It's on January 20.", "It's on January 15."),
               "an answer changes when its date does")
        expect(isPhrasedAsQuestion("ロゴはなぜ変えるんですか。") && isPhrasedAsQuestion("And parking?")
               && !isPhrasedAsQuestion("ロゴを変えたいという話がありました。") && !isPhrasedAsQuestion("The lease ends in June."),
               "questions are told from statements")
        expect(looksJapanese("空港のオフィスには何人入れますか？") && !looksJapanese("机场のオフィスにします。") && !looksJapanese("机场的办公室要选吗？"),
               "Chinese in a Japanese text is noticed")
        expect(similarity("When is the release?", "Who runs the tests?") < 0.4, "different questions don't")
        // Sessions saved before live notes existed, and a round trip with them.
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","title":"Old","titleIsCustom":false,"createdAt":0,"updatedAt":0,"recordings":[],"lines":[]}"#
        var session = try? JSONDecoder().decode(Session.self, from: Data(old.utf8))
        expect(session != nil && session?.notes == nil, "old sessions still load")
        session?.notes = LiveNotes(coveredLines: 2, questions: [ListenerQuestion(text: "Q?", askedAt: Date(timeIntervalSince1970: 0), answer: "A.")])
        let copy = session.flatMap { try? JSONDecoder().decode(Session.self, from: JSONEncoder().encode($0)) }
        expect(copy != nil && copy == session, "questions are saved and loaded")
        expect(session?.markdown().contains("- [x] Q?") == true, "questions are exported")
        print(failures == 0 ? "All live notes checks passed." : "\(failures) failed.")
        return failures == 0 ? 0 : 1
    }

    /// Runs a text transcript through the running local model, one check per block (blocks are separated by a blank line).
    static func run(path: String, pair: LanguagePair) async -> Int32 {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { print("Can't read \(path)"); return 1 }
        let writer = LiveNotesWriter(model: AppPaths.defaultModel, pair: pair)
        var said: [String] = [], questions: [(text: String, answer: String?)] = [], summary: String?
        do {
            for (n, block) in text.components(separatedBy: "\n\n").enumerated() {
                let new = block.components(separatedBy: "\n").filter { !$0.isEmpty }
                guard !new.isEmpty else { continue }
                let started = Date()
                let earlier = Array(said.suffix(questionContext))
                print("— check \(n + 1)")
                for i in questions.indices {
                    guard let answer = try await writer.answer(to: questions[i].text, known: questions[i].answer,
                                                                 in: new, earlier: earlier) else { continue }
                    print("  \(questions[i].answer == nil ? "✓" : "↻") \(questions[i].text) → \(answer.text)")
                    questions[i].answer = answer.text
                }
                for q in try await writer.newQuestions(listed: questions.map(\.text), earlier: Array(said.suffix(summaryContext)),
                                                       new: new, summary: summary) {
                    questions.append((q.text, q.answer))
                    print("  \(q.wasAsked ? "asked" : "wonder")  \(q.text)" + (q.answer.map { " → \($0)" } ?? ""))
                }
                summary = try await writer.updateSummary(previous: summary, earlier: Array(said.suffix(summaryContext)), new: new)
                said += new
                print(String(format: "  %.1f s", Date().timeIntervalSince(started)))
            }
            print("— after Stop")
            for i in questions.indices where questions[i].answer == nil {
                questions[i].answer = try await writer.search(for: questions[i].text, in: said)
                if let answer = questions[i].answer { print("  ✓ \(questions[i].text) → \(answer)") }
            }
        } catch {
            print("Failed: \(error.localizedDescription) (is Kiku running, with the local model ready?)")
            return 1
        }
        print("\n\(summary ?? "")\n\nOpen:")
        for q in questions where q.answer == nil { print("  ? \(q.text)") }
        return 0
    }
}
