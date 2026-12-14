import Foundation

/// The two kinds of line in the conversation.
enum LineKind: String, Codable {
    /// A real sentence: shown in full and translated by the LLM.
    case sentence
    /// A short reaction someone drops in (うん, yeah, 嗯…): shown small, on its own line.
    case interjection
}

/// Turns the speech recognizer's phrases into clean conversation lines.
///
/// One recognizer phrase can hold several sentences, sometimes from different people, and a pause can
/// cut one sentence in two while someone else says "うん" or "yeah". This:
///  1. splits phrases at sentence ends,
///  2. pulls reactions out into their own interjection lines,
///  3. joins a sentence that was cut off with the piece that continues it, even across an interjection.
final class SentenceBuilder {
    enum Action: Equatable {
        case newLine(id: UUID, kind: LineKind, text: String, start: Double, end: Double)
        case extendLine(id: UUID, text: String, end: Double)
    }

    static let maxJoinGap = 1.5   // seconds between pieces of one sentence

    let rules: SentenceRules
    private var openID: UUID?
    private var openText = ""
    private var openEnd = 0.0

    /// `language`: the spoken language, as a locale or language id ("ja-JP", "en-US", "zh").
    init(language: String = "ja-JP") {
        rules = SentenceRules.for(language)
    }

    func reset() {
        openID = nil
        openText = ""
        openEnd = 0
    }

    /// Feeds one finalized phrase (times in seconds since the recording started).
    func ingest(text: String, start: Double, end: Double) -> [Action] {
        var actions: [Action] = []
        for (index, piece) in rules.pieces(of: text).enumerated() {
            switch piece.kind {
            case .interjection:
                actions.append(.newLine(id: UUID(), kind: .interjection, text: piece.text, start: start, end: end))

            case .sentence:
                // Pieces from the same phrase follow each other directly; across phrases, use the real gap.
                let gap = index == 0 ? start - openEnd : 0
                if let id = openID, gap <= Self.maxJoinGap, rules.isUnfinished(openText),
                   openText.count + piece.text.count <= rules.maxLength {
                    openText = rules.join(openText, piece.text)
                    openEnd = end
                    actions.append(.extendLine(id: id, text: openText, end: end))
                } else {
                    let id = UUID()
                    openID = id
                    openText = piece.text
                    openEnd = end
                    actions.append(.newLine(id: id, kind: .sentence, text: piece.text, start: start, end: end))
                }
            }
        }
        return actions
    }

    /// The built-in translation of a reaction, if it's one we know and the target is English.
    func knownTranslation(_ text: String, target: String) -> String? {
        LanguagePair.code(target) == "en" ? rules.reactions[rules.normalize(text)] : nil
    }
}

/// The text rules of one language.
struct SentenceRules {
    let code: String
    let usesSpaces: Bool
    let sentenceEnds: Set<Character>
    let commas: Set<Character>
    let maxLength: Int                 // characters; a longer line starts a new one
    let reactions: [String: String]    // normalized reaction → English
    let leadingReactions: [String]     // reactions that can start a clause without a comma
    /// Words or endings that mean the speaker hasn't finished, even before a period.
    let continuations: [String]

    var isJapanese: Bool { code == "ja" }

    static func `for`(_ language: String) -> SentenceRules {
        let code = LanguagePair.code(language)
        let noSpaces: Set<String> = ["ja", "zh", "yue", "th", "lo", "km", "my"]
        let common: Set<Character> = ["。", "？", "！", "?", "!", "."]
        switch code {
        case "ja":
            return SentenceRules(code: code, usesSpaces: false, sentenceEnds: ["。", "？", "！", "?", "!"], commas: ["、", ","],
                                 maxLength: 80, reactions: Reactions.japanese, leadingReactions: ["うんうん", "うん", "ええ"],
                                 continuations: Japanese.continuativeEndings)
        default:
            let ends = common.union(code == "hi" || code == "mr" || code == "ne" || code == "bn" ? ["।"] : [])
            let usesSpaces = !noSpaces.contains(code)
            return SentenceRules(code: code, usesSpaces: usesSpaces, sentenceEnds: ends, commas: ["、", "，", ","],
                                 maxLength: usesSpaces ? 220 : 80, reactions: Reactions.table[code] ?? [:],
                                 leadingReactions: Reactions.leading[code] ?? [],
                                 continuations: Reactions.continuations[code] ?? [])
        }
    }

    // MARK: Normalizing and matching

    /// Lowercase (hiragana for Japanese), without punctuation; single spaces between words.
    func normalize(_ text: String) -> String {
        let dropped = text.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .filter { !sentenceEnds.contains($0) && !commas.contains($0) && $0 != "…" && $0 != "¡" && $0 != "¿" }
        if isJapanese {
            let bare = dropped.filter { !$0.isWhitespace }
            return bare.applyingTransform(.hiraganaToKatakana, reverse: true) ?? bare
        }
        if !usesSpaces { return dropped.filter { !$0.isWhitespace } }
        return dropped.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    func isInterjection(_ text: String) -> Bool { reactions[normalize(text)] != nil }

    // MARK: Finished or not

    /// True if the line hasn't reached the end of a sentence yet.
    func isUnfinished(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let last = trimmed.last else { return false }
        if last == "？" || last == "?" || last == "！" || last == "!" { return false }
        if isJapanese { return Japanese.isUnfinished(trimmed) }
        if commas.contains(last) { return true }
        if sentenceEnds.contains(last) {
            // "I went to the." + "store" is one sentence: the recognizer put a period at the pause.
            return endsWithContinuation(String(trimmed.dropLast()))
        }
        return true   // no end mark: cut off
    }

    private func endsWithContinuation(_ body: String) -> Bool {
        if usesSpaces {
            guard let word = body.split(whereSeparator: \.isWhitespace).last.map({ normalize(String($0)) }) else { return false }
            return continuations.contains(word)
        }
        return continuations.contains { body.hasSuffix($0) }
    }

    func join(_ first: String, _ second: String) -> String {
        var head = first.trimmingCharacters(in: .whitespaces)
        if let last = head.last, sentenceEnds.contains(last), last != "?", last != "？", last != "!", last != "！" {
            head.removeLast()   // 「…変われば。」 + 「いろんな…」 is one sentence
        }
        var tail = second.trimmingCharacters(in: .whitespaces)
        // The recognizer capitalizes after the period it put at the pause: "the. Beach" → "the beach".
        if usesSpaces, head != first.trimmingCharacters(in: .whitespaces), let firstWord = tail.split(separator: " ").first,
           firstWord != "I", firstWord.count > 1, firstWord.dropFirst().allSatisfy({ !$0.isUppercase }) {
            tail = tail.prefix(1).lowercased() + tail.dropFirst()
        }
        return usesSpaces ? head + " " + tail : head + tail
    }

    // MARK: Splitting

    /// Splits one phrase into sentences and interjections, in speaking order. Reactions before a sentence
    /// come first; reactions found inside it come right after it, so the sentence itself stays whole.
    func pieces(of phrase: String) -> [(kind: LineKind, text: String)] {
        var result: [(kind: LineKind, text: String)] = []
        let trimSet = CharacterSet(charactersIn: String(commas) + " ")
        for sentence in splitSentences(phrase) {
            let endMark = sentence.last.flatMap { sentenceEnds.contains($0) ? $0 : nil }
            let body = endMark == nil ? sentence : String(sentence.dropLast())
            var before: [String] = [], inside: [String] = [], main: [String] = []
            for clause in splitClauses(body) {
                let bare = clause.trimmingCharacters(in: trimSet)
                if bare.isEmpty { continue }
                if isInterjection(bare) {
                    if main.isEmpty { before.append(bare) } else { inside.append(bare) }
                } else if main.isEmpty, let (reaction, rest) = leadingReaction(clause) {
                    before.append(reaction)
                    main.append(rest)
                } else {
                    main.append(clause)
                }
            }
            var text = main.joined().trimmingCharacters(in: .whitespaces)
            while let last = text.last, commas.contains(last) { text.removeLast() }
            text = text.trimmingCharacters(in: .whitespaces)
            if usesSpaces, let first = text.first, first.isLowercase, !main.isEmpty, !before.isEmpty {
                text = first.uppercased() + text.dropFirst()   // "yeah, i think so" → "I think so" reads better
            }
            if !text.isEmpty, let endMark { text.append(endMark) }
            before.forEach { result.append((.interjection, $0)) }
            if !text.isEmpty { result.append((.sentence, text)) }
            inside.forEach { result.append((.interjection, $0)) }
        }
        return result
    }

    /// 「うん美味しいけど」 → (うん, 美味しいけど); "yeah I think so" → (yeah, I think so).
    private func leadingReaction(_ clause: String) -> (String, String)? {
        let trimmed = clause.trimmingCharacters(in: .whitespaces)
        if isJapanese {
            for reaction in leadingReactions where trimmed.hasPrefix(reaction) {
                let rest = String(trimmed.dropFirst(reaction.count))
                // Not うんこ or うんん; and enough left to be a sentence.
                guard let next = rest.first, next != "ん", next != "こ", rest.count >= 2 else { return nil }
                return (reaction, rest)
            }
            return nil
        }
        guard usesSpaces else { return nil }
        let words = trimmed.split(separator: " ", maxSplits: 1).map(String.init)
        guard words.count == 2, leadingReactions.contains(normalize(words[0])),
              words[1].split(separator: " ").count >= 3 else { return nil }
        return (words[0], words[1])
    }

    /// Splits at sentence ends, keeping the mark with its sentence. A "." between digits (3.5) isn't an end.
    private func splitSentences(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        let chars = Array(text)
        for (i, ch) in chars.enumerated() {
            current.append(ch)
            guard sentenceEnds.contains(ch) else { continue }
            if ch == ".", i + 1 < chars.count, chars[i + 1].isNumber || chars[i + 1].isLetter { continue }
            let s = current.trimmingCharacters(in: .whitespaces)
            if !s.isEmpty { out.append(s) }
            current = ""
        }
        let rest = current.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { out.append(rest) }
        return out
    }

    /// Splits at commas, keeping the comma with the clause before it.
    private func splitClauses(_ sentence: String) -> [String] {
        var out: [String] = []
        var current = ""
        for ch in sentence {
            current.append(ch)
            if commas.contains(ch) {
                out.append(current)
                current = ""
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }
}

// MARK: - Japanese

private enum Japanese {
    /// Clause endings that mean the speaker hasn't finished, even when the recognizer put 。 after them.
    static let continuativeEndings = ["けれど", "けども", "けど", "ながら", "ので", "のに", "から", "たら", "ば", "て", "し", "が"]
    /// Endings no sentence can stop on, so the line is unfinished even if the recognizer put 。 after it.
    static let neverFinalEndings = [
        "を", "しか", "には", "とは", "では",
        // words that always come before a noun
        "いろんな", "いろいろな", "こんな", "あんな", "どんな", "大きな", "小さな", "みたいな", "ような", "この", "その", "あの", "どの",
    ]
    /// Endings that mean a piece with no punctuation was cut off mid-sentence: particles and linking forms.
    /// (Anything else, like 「食べれない」 or 「乗っちゃう」, is treated as a finished sentence.)
    static let cutOffEndings = continuativeEndings + neverFinalEndings + [
        "って", "とか", "より", "まで", "だけ", "でも",
        "の", "に", "へ", "で", "と", "は", "も", "や", "さ",
    ]

    static func isUnfinished(_ trimmed: String) -> Bool {
        guard let last = trimmed.last else { return false }
        if last == "。" {
            let body = String(trimmed.dropLast())
            return (continuativeEndings + neverFinalEndings).contains { body.hasSuffix($0) }
        }
        if last == "、" || last == "," { return true }
        return cutOffEndings.contains { trimmed.hasSuffix($0) }
    }
}

// MARK: - Reactions

/// Short reactions (backchannels) per language, normalized (lowercase, no punctuation), with their English.
enum Reactions {
    static let japanese: [String: String] = [
        "うん": "Yeah.", "うんうん": "Yeah, yeah.", "うんうんうん": "Yeah, yeah.", "ううん": "No.",
        "はい": "Yes.", "はいはい": "Yes, yes.", "ええ": "Yes.",
        "そう": "Right.", "そうそう": "Right, right.", "そうそうそう": "Right, right.",
        "そうだね": "That's right.", "そうだよね": "Yeah, right?", "そうですね": "That's right.",
        "そうなんだ": "Oh, I see.", "そうなんですね": "Oh, I see.", "そうなの": "Is that so?",
        "そっか": "I see.", "そうか": "I see.", "なるほど": "I see.", "なるほどね": "I see.",
        "へえ": "Huh.", "へー": "Huh.", "ほう": "Oh?", "え": "Huh?", "えっ": "What?", "えー": "What?",
        "あ": "Oh.", "ああ": "Ah.", "あれ": "Huh?", "あれっ": "Huh?", "あー": "Ah.", "おお": "Oh!", "おー": "Oh!",
        "まじ": "Really?", "まじで": "Seriously?", "ほんと": "Really?", "ほんとに": "Really?",
        "本当": "Really?", "本当に": "Really?", "たしかに": "True.", "確かに": "True.",
        "ね": "Right?", "ねえ": "Hey.", "だよね": "Right?", "だね": "Yeah.", "いいね": "Nice.",
        "わかる": "I know, right.", "わかるわかる": "I know, I know.", "分かる": "I know, right.",
        "うそ": "No way.", "嘘": "No way.", "やば": "Whoa.", "やばい": "Whoa.",
        "すごい": "Wow.", "すごいね": "Wow.", "ふーん": "Hmm.", "うーん": "Hmm.",
        "あはは": "(laughs)", "はは": "(laughs)", "ははは": "(laughs)",
    ]

    static let table: [String: [String: String]] = [
        "en": [
            "yeah": "Yeah.", "yeah yeah": "Yeah, yeah.", "yes": "Yes.", "yep": "Yep.", "yup": "Yup.",
            "uh-huh": "Uh-huh.", "uh huh": "Uh-huh.", "mm-hmm": "Mm-hmm.", "mhm": "Mm-hmm.", "mm": "Mm.", "hmm": "Hmm.",
            "right": "Right.", "right right": "Right, right.", "okay": "Okay.", "ok": "Okay.", "sure": "Sure.",
            "oh": "Oh.", "ah": "Ah.", "wow": "Wow.", "really": "Really?", "seriously": "Seriously?", "oh really": "Oh, really?",
            "i see": "I see.", "exactly": "Exactly.", "totally": "Totally.", "true": "True.", "no way": "No way.",
            "cool": "Cool.", "nice": "Nice.", "got it": "Got it.", "haha": "(laughs)", "ha ha": "(laughs)",
        ],
        "zh": [
            "嗯": "Mm.", "嗯嗯": "Mm-hmm.", "对": "Right.", "对对": "Right, right.", "对对对": "Right, right.",
            "對": "Right.", "對對": "Right, right.", "對對對": "Right, right.", "是": "Yes.", "是的": "Yes.",
            "是啊": "Yeah.", "对啊": "Right.", "對啊": "Right.", "好": "Okay.", "好的": "Okay.", "哦": "Oh.", "噢": "Oh.",
            "啊": "Ah.", "哇": "Wow.", "真的": "Really?", "真的吗": "Really?", "真的嗎": "Really?",
            "没错": "Exactly.", "沒錯": "Exactly.", "原来如此": "I see.", "原來如此": "I see.", "哈哈": "(laughs)", "哈哈哈": "(laughs)",
        ],
        "ko": [
            "네": "Yes.", "네네": "Yes, yes.", "예": "Yes.", "응": "Yeah.", "응응": "Yeah, yeah.", "어": "Yeah.",
            "아": "Ah.", "그래": "Okay.", "그래요": "Okay.", "맞아": "Right.", "맞아요": "Right.", "맞아 맞아": "Right, right.",
            "진짜": "Really?", "진짜요": "Really?", "정말": "Really?", "정말요": "Really?", "헐": "Whoa.", "와": "Wow.",
            "아하": "Aha.", "그렇구나": "I see.", "그렇군요": "I see.", "그렇죠": "Right.", "하하": "(laughs)", "ㅋㅋ": "(laughs)",
        ],
        "es": [
            "sí": "Yes.", "si": "Yes.", "vale": "Okay.", "claro": "Of course.", "ya": "Right.", "ajá": "Uh-huh.", "aja": "Uh-huh.",
            "bueno": "Well.", "exacto": "Exactly.", "vaya": "Wow.", "ah": "Ah.", "oh": "Oh.", "en serio": "Seriously?",
            "de verdad": "Really?", "venga": "Come on.", "mhm": "Mm-hmm.", "jaja": "(laughs)", "jajaja": "(laughs)",
        ],
        "fr": [
            "oui": "Yes.", "ouais": "Yeah.", "d'accord": "Okay.", "ah": "Ah.", "oh": "Oh.", "ah bon": "Really?",
            "c'est vrai": "That's true.", "exactement": "Exactly.", "voilà": "That's it.", "bien sûr": "Of course.",
            "carrément": "Totally.", "mmh": "Mm.", "hein": "Huh?", "sérieux": "Seriously?", "haha": "(laughs)",
        ],
        "de": [
            "ja": "Yes.", "jaja": "Yeah, yeah.", "genau": "Exactly.", "okay": "Okay.", "ach so": "I see.", "stimmt": "True.",
            "echt": "Really?", "wirklich": "Really?", "ah": "Ah.", "oh": "Oh.", "na ja": "Well.", "klar": "Sure.",
            "mhm": "Mm-hmm.", "super": "Great.", "haha": "(laughs)",
        ],
    ]

    /// Reactions that can start a clause without a comma: "yeah I think so".
    static let leading: [String: [String]] = [
        "en": ["yeah", "yep", "uh-huh", "mm-hmm", "oh", "okay"],
        "es": ["sí", "vale", "claro"],
        "fr": ["ouais", "oui"],
        "de": ["ja", "genau"],
    ]

    /// Words (or, without spaces, endings) that can't end a sentence: a period after them was put at a pause.
    static let continuations: [String: [String]] = [
        "en": ["and", "but", "or", "so", "because", "the", "a", "an", "to", "of", "with", "for", "in", "on", "at",
               "that", "if", "when", "which", "who", "my", "your", "our", "their", "his", "her", "is", "are", "was"],
        "es": ["y", "pero", "o", "porque", "que", "el", "la", "los", "las", "un", "una", "de", "en", "con", "para"],
        "fr": ["et", "mais", "ou", "parce", "que", "le", "la", "les", "un", "une", "de", "du", "des", "en", "avec", "pour"],
        "de": ["und", "aber", "oder", "weil", "dass", "der", "die", "das", "ein", "eine", "mit", "für", "von", "zu"],
        "zh": ["和", "但是", "因为", "所以", "的", "在", "是", "跟", "而且"],
        "ko": ["그리고", "그런데", "하지만", "그래서", "왜냐하면"],
    ]
}

// MARK: - Checks

extension SentenceBuilder {
    /// Built-in checks for the rules above: `Kiku --test-sentences`.
    static func selfTest() -> Int32 {
        func show(_ ps: [(kind: LineKind, text: String)]) -> String {
            ps.map { $0.kind == .interjection ? "(\($0.text))" : $0.text }.joined(separator: " | ")
        }
        let splitCases: [(String, String, String)] = [
            ("ja", "うん、いやとんかつは別にもっと下だな。", "(うん) | いやとんかつは別にもっと下だな。"),
            ("ja", "寿司好きね。寿司好きだね。寿司とステーキ来ました。", "寿司好きね。 | 寿司好きだね。 | 寿司とステーキ来ました。"),
            ("ja", "そう。", "(そう)"),
            ("ja", "寿司。", "寿司。"),
            ("ja", "あ、それはある。結構美味しいよね。うん美味しいけど。", "(あ) | それはある。 | 結構美味しいよね。 | (うん) | 美味しいけど。"),
            ("ja", "ステーキにも、うん、いろんな味があるじゃん。", "ステーキにも、いろんな味があるじゃん。 | (うん)"),
            ("ja", "マジで？", "(マジで)"),
            ("ja", "うんこが", "うんこが"),
            ("en", "Yeah, I think so. It costs 3.5 dollars.", "(Yeah) | I think so. | It costs 3.5 dollars."),
            ("en", "Yeah yeah I went there yesterday.", "(Yeah) | Yeah I went there yesterday."),
            ("en", "Okay. Mm-hmm. So what happened next?", "(Okay) | (Mm-hmm) | So what happened next?"),
            ("en", "I went there, right, and it was closed.", "I went there, and it was closed. | (right)"),
            ("en", "Right now I'm busy.", "Right now I'm busy."),
            ("zh", "嗯，我觉得可以。对对对。", "(嗯) | 我觉得可以。 | (对对对)"),
            ("ko", "네, 내일 만나요.", "(네) | 내일 만나요."),
        ]
        var failures = 0
        for (language, input, expected) in splitCases {
            let got = show(SentenceRules.for(language).pieces(of: input))
            let ok = got == expected
            if !ok { failures += 1 }
            print("\(ok ? "ok  " : "FAIL") [\(language)] split \(input)\n       → \(got)\(ok ? "" : "\n  expected \(expected)")")
        }
        // Joining across phrases: (phrases with start/end) → final sentence lines.
        let joinCases: [(String, [(String, Double, Double)], [String])] = [
            ("ja", [("ステーキにも結構いろんな", 0, 2), ("うん", 2.3, 2.6), ("味があるじゃん。", 2.9, 4)],
             ["ステーキにも結構いろんな味があるじゃん。"]),
            ("ja", [("ステーキにも結構いろんな。", 0, 2.6), ("うん。", 2.6, 3.6), ("味があるじゃん。", 3.6, 5.2)],
             ["ステーキにも結構いろんな味があるじゃん。"]),
            ("ja", [("お肉の種類もあるし", 0, 2), ("ソースによって味も変われば。", 2.2, 4), ("うん、いろんなステーキがあるでしょ。", 4.3, 6)],
             ["お肉の種類もあるしソースによって味も変わればいろんなステーキがあるでしょ。"]),
            ("ja", [("どっちかしか", 0, 1), ("食べれない乗っちゃう", 1.2, 2.5), ("1日一食です。", 2.8, 4)],
             ["どっちかしか食べれない乗っちゃう", "1日一食です。"]),
            ("ja", [("昨日の会議どうでしたか？", 0, 2), ("まあまあでした。", 2.5, 4)], ["昨日の会議どうでしたか？", "まあまあでした。"]),
            ("ja", [("やっぱりなんかニンニク醤油の", 0, 2), ("が強いね。", 5, 6)], ["やっぱりなんかニンニク醤油の", "が強いね。"]),
            ("en", [("I think we should go to the.", 0, 2), ("Yeah.", 2.2, 2.5), ("Beach this weekend.", 2.8, 4)],
             ["I think we should go to the beach this weekend."]),
            ("en", [("How was the meeting?", 0, 2), ("It was fine.", 2.5, 4)], ["How was the meeting?", "It was fine."]),
            ("zh", [("我觉得这个问题因为", 0, 2), ("嗯", 2.2, 2.4), ("我们没有时间。", 2.6, 4)], ["我觉得这个问题因为我们没有时间。"]),
        ]
        for (language, phrases, expected) in joinCases {
            let builder = SentenceBuilder(language: language)
            var lines: [UUID: String] = [:]
            var order: [UUID] = []
            for (text, start, end) in phrases {
                for action in builder.ingest(text: text, start: start, end: end) {
                    switch action {
                    case let .newLine(id, kind, text, _, _) where kind == .sentence:
                        lines[id] = text; order.append(id)
                    case let .extendLine(id, text, _):
                        lines[id] = text
                    default: break
                    }
                }
            }
            let got = order.compactMap { lines[$0] }
            let ok = got == expected
            if !ok { failures += 1 }
            print("\(ok ? "ok  " : "FAIL") [\(language)] join \(phrases.map(\.0).joined(separator: " / "))\n       → \(got.joined(separator: " | "))\(ok ? "" : "\n  expected \(expected.joined(separator: " | "))")")
        }
        print(failures == 0 ? "All sentence checks passed." : "\(failures) sentence check(s) failed.")
        return failures == 0 ? 0 : 1
    }
}
