import Foundation

/// One earlier line of the conversation, given to the LLM as context.
struct ContextLine: Sendable {
    let original: String
    let translation: String
}

/// Context-aware translation through the local OpenAI-compatible mlx_lm.server, streamed.
struct LLMTranslator: Sendable {
    let model: String
    let pair: LanguagePair

    // The same text for every line of a recording, so the server's prompt cache can reuse it.
    private var systemPrompt: String {
        let source = pair.sourceName, target = pair.targetName
        var prompt = """
        You are a professional \(source)-to-\(target) interpreter producing live captions of a conversation.
        Translate only the line marked TRANSLATE into natural, concise spoken \(target).
        The earlier lines are the conversation so far; they can come from different people.
        Use them only to work out what is meant, who is talking to whom, and the tone.
        Keep names, numbers and proper nouns. Keep it about as short as the original.
        For fillers and backchannels give a short natural equivalent in \(target).
        If the line is incomplete, translate what is there without inventing the rest.
        The captions come from speech recognition and can contain mistakes: translate the most likely meaning.
        Output only the \(target) translation of that one line: no quotes, notes, transliteration or explanations.
        """
        if pair.sourceCode == "ja" || pair.sourceCode == "ko" || pair.sourceCode == "zh" {
            prompt += "\n\(source) often leaves out subjects and objects: fill them in from the context."
        }
        return prompt
    }

    func translate(original: String, context: [ContextLine], glossary: String,
                   onPartial: @escaping @Sendable (String) -> Void) async throws -> String {
        var system = systemPrompt
        let terms = glossary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !terms.isEmpty { system += "\n\nGlossary (\(pair.sourceName) = \(pair.targetName)), always use these:\n\(terms)" }

        var user = ""
        if !context.isEmpty {
            user += "Conversation so far:\n"
            for line in context {
                user += "- \(line.original)\n  → \(line.translation)\n"
            }
            user += "\n"
        }
        user += "TRANSLATE: \(original)"

        let text = try await LLMClient.complete(model: model, system: system, user: user, maxTokens: 256) {
            onPartial(Self.clean($0))
        }
        return Self.clean(text)
    }

    /// Removes any reasoning block and wrapping quotes the model might add.
    static func clean(_ raw: String) -> String {
        var s = raw
        if let end = s.range(of: "</think>") { s = String(s[end.upperBound...]) }
        else if s.hasPrefix("<think>") { return "" }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count >= 2, let first = s.first, let last = s.last, "\"“「".contains(first), "\"”」".contains(last) {
            s = String(s.dropFirst().dropLast())
        }
        return s
    }
}
