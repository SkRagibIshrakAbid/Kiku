import Foundation

/// A question that comes to a listener's mind, or that someone asks in the conversation.
/// Stays open until the conversation answers it.
struct ListenerQuestion: Identifiable, Equatable, Codable {
    var id = UUID()
    let text: String
    let askedAt: Date
    var answer: String?
    var answeredAt: Date?
    /// The line it was asked in; nil when it came to the listener's mind.
    var askedInLine: UUID?
    /// Removed by the user; kept so it isn't raised again.
    var dismissed = false

    var isOpen: Bool { answer == nil && !dismissed }
}

/// What the minute-by-minute check knows about a session.
struct LiveNotes: Equatable, Codable {
    /// How many of the session's lines are already in the notes. Lines are only ever added at the end.
    var coveredLines: Int
    /// The running summary while recording. The full one, written after Stop, replaces it.
    var summary: String?
    var updatedAt: Date?
    var questions: [ListenerQuestion] = []

    var open: [ListenerQuestion] { questions.filter(\.isOpen) }
    var answered: [ListenerQuestion] { questions.filter { $0.answer != nil && !$0.dismissed } }

    /// Answers that new lines may still change.
    var recentlyAnswered: [ListenerQuestion] {
        Array(answered.sorted { ($0.answeredAt ?? $0.askedAt) > ($1.answeredAt ?? $1.askedAt) }.prefix(4))
    }

    func markdown() -> String {
        var out = ""
        for q in open { out += "- [ ] \(q.text)\n" }
        for q in answered { out += "- [x] \(q.text)  \n  \(q.answer ?? "")\n" }
        return out
    }
}
