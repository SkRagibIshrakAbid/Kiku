import Foundation

/// Writes a session's English summary (and a short title) with the local LLM.
struct Summarizer: Sendable {
    let model: String
    /// The language the summary is written in: the "to" language the user reads.
    let pair: LanguagePair

    struct Result: Sendable {
        let title: String?
        let text: String
    }

    /// How much conversation text goes into one request (about 12k tokens; the model handles far more,
    /// but this keeps each request to a few seconds). Longer sessions are summarized in rolling chunks.
    static let chunkCharacters = 24_000

    private var systemPrompt: String {
        let source = pair.sourceName, target = pair.targetName
        return """
    You summarize \(source) conversations for a \(target) speaker who followed them through live captions.
    The input is the conversation as \(source) lines, each with a rough machine translation. Lines can come \
    from different people and nobody is labelled. Captions contain recognition mistakes: work out the meaning \
    and don't repeat obvious errors.

    Write everything in \(target), in exactly this format. Keep the word TITLE: as it is, but write the \
    headings (Overview, Key points, Decisions & to-dos, Names & terms) in \(target) too:
    TITLE: <a short topic title in \(target), at most 6 words, no quotes>

    ## Overview
    <2–3 sentences: what the conversation is about and how it went>

    ## Key points
    - <the main points, opinions and facts, one per bullet, most important first, at most 8>

    Then, only if there are any:
    ## Decisions & to-dos
    - <agreements, plans, things someone will do>

    ## Names & terms
    - <names, places, products or Japanese terms that matter, with a short explanation>

    Be concrete and brief. Use **bold** for the few most important words. No other text.
    """
    }

    /// Summarizes `lines`. With `previous`, the result updates that summary with the new lines.
    func summarize(lines: [Utterance], previous: String?,
                   onText: @escaping @Sendable (String) -> Void) async throws -> Result {
        var result: Result?
        var carried = previous
        for chunk in Self.chunks(lines) {
            var user = ""
            if let carried {
                user += "Summary of the conversation so far:\n\(carried)\n\n"
                user += "The conversation continued. Update the summary so it covers everything, old and new.\n\n"
                user += "New part of the conversation:\n"
            } else {
                user += "Conversation:\n"
            }
            user += chunk
            let raw = try await LLMClient.complete(model: model, system: systemPrompt, user: user,
                                                   maxTokens: 900, temperature: 0.2, timeout: 180) { text in
                onText(Self.parse(text).text)
            }
            let parsed = Self.parse(raw)
            result = Result(title: parsed.title ?? result?.title, text: parsed.text)
            carried = parsed.text
        }
        guard let result else { throw CancellationError() }
        return result
    }

    /// The conversation as text, split into request-sized pieces at line boundaries.
    static func chunks(_ lines: [Utterance]) -> [String] {
        var chunks: [String] = []
        var current = ""
        for line in lines where line.kind == .sentence {
            let entry = "- \(line.original)\n  → \(line.translation ?? "")\n"
            if current.count + entry.count > chunkCharacters, !current.isEmpty {
                chunks.append(current)
                current = ""
            }
            current += entry
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    /// Splits the "TITLE:" line off the reply.
    static func parse(_ raw: String) -> (title: String?, text: String) {
        var text = raw
        if let end = text.range(of: "</think>") { text = String(text[end.upperBound...]) }
        var title: String?
        var lines = text.components(separatedBy: "\n")
        if let i = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).uppercased().hasPrefix("TITLE:") }) {
            let value = lines[i].trimmingCharacters(in: .whitespaces).dropFirst(6)
            title = value.trimmingCharacters(in: CharacterSet(charactersIn: " \"“”*#")).nilIfEmpty
            lines.remove(at: i)
        }
        return (title, lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
