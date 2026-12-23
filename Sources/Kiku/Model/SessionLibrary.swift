import AppKit
import Foundation
import Observation

/// All sessions, kept as one JSON file each in ~/Library/Application Support/Kiku/Sessions.
@Observable
@MainActor
final class SessionLibrary {
    private(set) var sessions: [Session] = []   // most recent activity first
    var selectedID: UUID? {
        didSet { if oldValue != selectedID, let oldValue { dropIfEmpty(oldValue) } }
    }
    /// The session the current recording writes into.
    private(set) var recordingSessionID: UUID?
    private(set) var recordingID: UUID?
    var live = LiveLine()
    var searchText = ""

    /// The session whose lines are still being updated (by late translations after Stop).
    private var activeSessionID: UUID?
    private var dirty: Set<UUID> = []
    private var saveTask: Task<Void, Never>?

    // MARK: Loading

    func load() {
        AppPaths.ensure(AppPaths.sessions)
        let files = (try? FileManager.default.contentsOfDirectory(at: AppPaths.sessions, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var loaded: [Session] = []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file) else { continue }
            do {
                var session = try decoder.decode(Session.self, from: data)
                // A recording that was running when the app quit or crashed.
                for i in session.recordings.indices where session.recordings[i].endedAt == nil {
                    let lastLine = session.lines(of: session.recordings[i].id).last?.wallTime
                    session.recordings[i].endedAt = lastLine ?? session.recordings[i].startedAt
                }
                loaded.append(session)
            } catch {
                NSLog("Kiku: couldn't read session \(file.lastPathComponent): \(error)")
            }
        }
        sessions = loaded.sorted { $0.lastActivity > $1.lastActivity }
    }

    // MARK: Lookup

    func session(_ id: UUID?) -> Session? {
        guard let id else { return nil }
        return sessions.first { $0.id == id }
    }
    var selected: Session? { session(selectedID) }
    var recordingSession: Session? { session(recordingSessionID) }

    private func index(of id: UUID) -> Int? { sessions.firstIndex { $0.id == id } }

    /// Sessions matching the search box.
    var filtered: [Session] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return sessions }
        return sessions.filter { s in
            s.title.localizedCaseInsensitiveContains(query)
                || (s.summary?.text.localizedCaseInsensitiveContains(query) ?? false)
                || s.lines.contains { $0.original.localizedCaseInsensitiveContains(query) || ($0.translation?.localizedCaseInsensitiveContains(query) ?? false) }
        }
    }

    // MARK: Sessions

    /// Selects a fresh session, reusing the selected one if nothing was recorded in it yet.
    @discardableResult
    func newSession() -> UUID {
        if let selected, selected.recordings.isEmpty, selected.lines.isEmpty, selected.id != recordingSessionID { return selected.id }
        let session = Session()
        sessions.insert(session, at: 0)
        selectedID = session.id
        return session.id
    }

    func rename(_ id: UUID, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let i = index(of: id), !title.isEmpty else { return }
        sessions[i].title = title
        sessions[i].titleIsCustom = true
        touch(i)
    }

    /// Moves the session's file to the Trash.
    func delete(_ id: UUID) {
        guard id != recordingSessionID, let i = index(of: id) else { return }
        let file = fileURL(id)
        if FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.trashItem(at: file, resultingItemURL: nil)
        }
        dirty.remove(id)
        sessions.remove(at: i)
        if selectedID == id { selectedID = sessions.first?.id }
    }

    /// A session nobody recorded anything in isn't worth keeping.
    private func dropIfEmpty(_ id: UUID) {
        guard id != recordingSessionID, let i = index(of: id), sessions[i].lines.isEmpty else { return }
        let file = fileURL(id)
        if FileManager.default.fileExists(atPath: file.path) { try? FileManager.default.removeItem(at: file) }
        sessions.remove(at: i)
    }

    func setSummary(_ id: UUID, text: String, title: String?, recordingCount: Int) {
        guard let i = index(of: id) else { return }
        sessions[i].summary = SessionSummary(text: text, updatedAt: Date(), recordingCount: recordingCount)
        sessions[i].notes?.summary = nil   // this one covers it
        if let title, !title.isEmpty, !sessions[i].titleIsCustom { sessions[i].title = title }
        touch(i)
    }

    /// Changes a session's live notes (if it has any).
    func updateNotes(_ id: UUID, _ change: (inout LiveNotes) -> Void) {
        guard let i = index(of: id), var notes = sessions[i].notes else { return }
        change(&notes)
        guard notes != sessions[i].notes else { return }
        sessions[i].notes = notes
        touch(i)
    }

    // MARK: Recording

    /// Starts a recording in `sessionID`, and moves that session to the top of the list.
    func beginRecording(in sessionID: UUID, sourceName: String, pair: LanguagePair) -> UUID? {
        guard let i = index(of: sessionID) else { return nil }
        let recording = Recording(id: UUID(), startedAt: Date(), sourceName: sourceName, pair: pair)
        var session = sessions.remove(at: i)
        session.recordings.append(recording)
        // Older sessions: start with what's said from now on, not with the whole history.
        if session.notes == nil { session.notes = LiveNotes(coveredLines: session.lines.count) }
        sessions.insert(session, at: 0)
        recordingSessionID = sessionID
        recordingID = recording.id
        activeSessionID = sessionID
        live = LiveLine()
        touch(0)
        return recording.id
    }

    func endRecording() {
        guard let id = recordingSessionID, let i = index(of: id) else { return }
        if let r = sessions[i].recordings.lastIndex(where: { $0.id == recordingID }) {
            sessions[i].recordings[r].endedAt = Date()
        }
        recordingSessionID = nil
        recordingID = nil
        live = LiveLine()
        touch(i)
        saveNow()
    }

    // MARK: Lines (of the session being recorded, or just recorded)

    func append(_ utterance: Utterance) {
        guard let id = recordingSessionID, let i = index(of: id) else { return }
        sessions[i].lines.append(utterance)
        touch(i)
    }

    private func lineLocation(_ lineID: UUID) -> (Int, Int)? {
        if let id = activeSessionID, let i = index(of: id), let j = sessions[i].lines.lastIndex(where: { $0.id == lineID }) {
            return (i, j)
        }
        for i in sessions.indices {
            if let j = sessions[i].lines.lastIndex(where: { $0.id == lineID }) { return (i, j) }
        }
        return nil
    }

    func utterance(_ lineID: UUID) -> Utterance? {
        lineLocation(lineID).map { sessions[$0.0].lines[$0.1] }
    }

    func update(_ lineID: UUID, _ change: (inout Utterance) -> Void) {
        guard let (i, j) = lineLocation(lineID) else { return }
        var copy = sessions[i].lines[j]
        change(&copy)
        guard copy != sessions[i].lines[j] else { return }
        sessions[i].lines[j] = copy
        touch(i)
    }

    /// The sentences before a line, oldest first, for LLM context (reactions left out).
    func context(before lineID: UUID, limit: Int) -> [ContextLine] {
        guard let (i, j) = lineLocation(lineID) else { return [] }
        return sessions[i].lines[..<j].filter { $0.kind == .sentence }.suffix(limit).map {
            ContextLine(original: $0.original, translation: $0.translation ?? "")
        }
    }

    /// Average delays over the last 20 sentences of the session being recorded (or the selected one).
    var latencySummary: (text: Double?, quick: Double?, llm: Double?) {
        let recent = (recordingSession ?? selected)?.sentences.suffix(20) ?? []
        func avg(_ values: [Double]) -> Double? { values.isEmpty ? nil : values.reduce(0, +) / Double(values.count) }
        return (avg(recent.compactMap(\.textLatency)), avg(recent.compactMap(\.quickLatency)),
                avg(recent.compactMap(\.llmLatency)))
    }

    // MARK: Saving

    func fileURL(_ id: UUID) -> URL { AppPaths.sessions.appending(path: "\(id.uuidString).json") }

    private func touch(_ i: Int) {
        sessions[i].updatedAt = Date()
        dirty.insert(sessions[i].id)
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            saveNow()
        }
    }

    func saveNow() {
        guard !dirty.isEmpty else { return }
        AppPaths.ensure(AppPaths.sessions)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        for id in dirty {
            guard let session = session(id), !session.lines.isEmpty else { continue }
            do {
                try encoder.encode(session).write(to: fileURL(id), options: .atomic)
            } catch {
                NSLog("Kiku: couldn't save session \(id): \(error)")
            }
        }
        dirty.removeAll()
    }

    // MARK: Export

    func exportMarkdown(_ id: UUID) {
        guard let session = session(id) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "md")!]
        panel.nameFieldStringValue = session.title.replacingOccurrences(of: "/", with: "-") + ".md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? session.markdown().write(to: url, atomically: true, encoding: .utf8)
    }

    func showInFinder(_ id: UUID) {
        saveNow()
        let file = fileURL(id)
        if FileManager.default.fileExists(atPath: file.path) {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        } else {
            AppPaths.ensure(AppPaths.sessions)
            NSWorkspace.shared.open(AppPaths.sessions)
        }
    }
}
