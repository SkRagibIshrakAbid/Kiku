import Foundation

/// One line of the conversation: a sentence, or a short reaction someone dropped in.
struct Utterance: Identifiable, Equatable, Codable {
    let id: UUID
    let recordingID: UUID
    let kind: LineKind
    var original: String       // what was said; grows when a cut-off sentence is continued
    let start: Double          // seconds since its recording started
    var end: Double
    let wallTime: Date
    var quickTranslation: String?  // Apple Translation (or the built-in table for reactions), instant
    var llmTranslation: String?    // LLM with context, final
    var refining = false       // not saved

    // Delay from the end of speech, in seconds.
    var textLatency: Double?
    var quickLatency: Double?
    var llmLatency: Double?

    var translation: String? { llmTranslation ?? quickTranslation }
    var isFinalTranslation: Bool { llmTranslation != nil || kind == .interjection }

    // The JSON keys date from when the app only did Japanese → English; kept so old sessions load.
    private enum CodingKeys: String, CodingKey {
        case id, recordingID, kind, start, end, wallTime, textLatency, quickLatency, llmLatency
        case original = "japanese", quickTranslation = "quickEnglish", llmTranslation = "llmEnglish"
    }
}

/// The phrase being spoken right now (not final yet).
struct LiveLine: Equatable {
    var original = ""
    var translation = ""
}

/// One press of Record → Stop inside a session.
struct Recording: Identifiable, Equatable, Codable {
    let id: UUID
    let startedAt: Date
    var endedAt: Date?
    let sourceName: String
    var pair: LanguagePair = .default

    init(id: UUID, startedAt: Date, sourceName: String, pair: LanguagePair) {
        self.id = id
        self.startedAt = startedAt
        self.sourceName = sourceName
        self.pair = pair
    }

    // Recordings saved before language choice were Japanese → English.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt)
        sourceName = try c.decode(String.self, forKey: .sourceName)
        pair = try c.decodeIfPresent(LanguagePair.self, forKey: .pair) ?? .default
    }

    private enum CodingKeys: String, CodingKey { case id, startedAt, endedAt, sourceName, pair }

    var duration: TimeInterval { (endedAt ?? Date()).timeIntervalSince(startedAt) }
}

struct SessionSummary: Equatable, Codable {
    var text: String            // markdown: ## headings and - bullets
    var updatedAt: Date
    var recordingCount: Int     // how many recordings it covers
}

/// A conversation, like a chat in a chat app: any number of recordings, their lines, and a summary.
struct Session: Identifiable, Equatable, Codable {
    let id: UUID
    var title: String
    var titleIsCustom = false   // renamed by the user: summaries don't change it
    let createdAt: Date
    var updatedAt: Date
    var recordings: [Recording] = []
    var lines: [Utterance] = []
    var summary: SessionSummary?
    var notes: LiveNotes?       // nil in sessions last recorded before live notes existed

    init(id: UUID = UUID(), createdAt: Date = Date()) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = createdAt
        self.title = Self.defaultTitle(createdAt)
    }

    static func defaultTitle(_ date: Date) -> String {
        "Session · " + date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }

    var sentences: [Utterance] { lines.filter { $0.kind == .sentence } }
    var lastActivity: Date { recordings.last?.startedAt ?? createdAt }
    var totalDuration: TimeInterval { recordings.reduce(0) { $0 + $1.duration } }
    /// The languages of the latest recording (what a summary is written in, and what Continue starts with).
    var pair: LanguagePair { recordings.last?.pair ?? .default }
    var finishedRecordings: Int { recordings.filter { $0.endedAt != nil }.count }

    /// True when a finished recording isn't in the summary yet.
    var summaryOwed: Bool {
        guard lines.contains(where: { $0.kind == .sentence }) else { return false }
        return (summary?.recordingCount ?? 0) < finishedRecordings
    }

    func lines(of recordingID: UUID) -> [Utterance] { lines.filter { $0.recordingID == recordingID } }

    func markdown() -> String {
        let time = Date.FormatStyle().hour().minute().second()
        var out = "# \(title)\n\n_\(createdAt.formatted(date: .complete, time: .shortened))_\n\n"
        if let summary {
            out += "## Summary\n\n\(summary.text)\n\n---\n\n"
        }
        if let questions = notes?.markdown(), !questions.isEmpty {
            out += "## Questions\n\n\(questions)\n---\n\n"
        }
        for (index, recording) in recordings.enumerated() {
            out += "## Recording \(index + 1) · \(recording.startedAt.formatted(date: .omitted, time: .shortened)) · \(recording.sourceName) · \(recording.pair.displayLabel)\n\n"
            for u in lines(of: recording.id) {
                switch u.kind {
                case .sentence:
                    out += "`\(u.wallTime.formatted(time))` \(u.original)  \n> \(u.translation ?? "")\n\n"
                case .interjection:
                    out += "_↳ \(u.original) · \(u.translation ?? "")_\n\n"
                }
            }
        }
        return out
    }
}
