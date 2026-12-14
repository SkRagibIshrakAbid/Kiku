import Foundation

/// One streamed chat completion from the local OpenAI-compatible mlx_lm.server.
enum LLMClient {
    /// Returns the whole reply; `onText` gets the reply so far as it streams in.
    static func complete(model: String, system: String, user: String, maxTokens: Int,
                         temperature: Double = 0.1, timeout: TimeInterval = 60,
                         onText: @escaping @Sendable (String) -> Void = { _ in }) async throws -> String {
        let body: [String: Any] = [
            "model": model,
            "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
            "stream": true,
            "temperature": temperature,
            "max_tokens": maxTokens,
        ]
        var request = URLRequest(url: LLMServer.baseURL.appending(path: "v1/chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = timeout

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        var text = ""
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choice = (json["choices"] as? [[String: Any]])?.first,
                  let delta = choice["delta"] as? [String: Any],
                  let piece = delta["content"] as? String, !piece.isEmpty else { continue }
            text += piece
            onText(text)
        }
        return text
    }
}
