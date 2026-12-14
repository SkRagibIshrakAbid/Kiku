import SwiftUI

struct SessionSidebar: View {
    @Environment(Engine.self) private var engine
    let ui: WindowState

    var body: some View {
        @Bindable var library = engine.library
        let groups = Self.group(library.filtered)
        List(selection: $library.selectedID) {
            ForEach(groups, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.sessions) { session in
                        SessionRow(session: session, isRecording: library.recordingSessionID == session.id,
                                   isSummarizing: engine.summarizingID == session.id)
                            .tag(session.id)
                            .contextMenu { menu(for: session) }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if library.sessions.isEmpty || (library.sessions.count == 1 && library.sessions[0].lines.isEmpty) {
                ContentUnavailableView("No Sessions Yet", systemImage: "bubble.left.and.text.bubble.right",
                                       description: Text("Press Record to start one."))
            } else if groups.isEmpty {
                ContentUnavailableView.search(text: library.searchText)
            }
        }
        .onDeleteCommand {
            if let id = library.selectedID, id != library.recordingSessionID { ui.deletingID = id }
        }
        .toolbar {
            ToolbarItem {
                Button {
                    library.newSession()
                } label: {
                    Label("New Session", systemImage: "square.and.pencil")
                }
                .help("New session (⌘N)")
            }
        }
    }

    @ViewBuilder
    private func menu(for session: Session) -> some View {
        let library = engine.library
        Button("Rename…") { ui.beginRename(session) }
        Button("Record in This Session") {
            library.selectedID = session.id
            Task { await engine.start(in: session.id) }
        }
        .disabled(engine.isRunning || engine.isStarting)
        Button("Regenerate Summary") { engine.regenerateSummary(session.id) }
            .disabled(session.sentences.isEmpty)
        Divider()
        Button("Export as Markdown…") { library.exportMarkdown(session.id) }
        Button("Show in Finder") { library.showInFinder(session.id) }
        Divider()
        Button("Delete…", role: .destructive) { ui.deletingID = session.id }
            .disabled(library.recordingSessionID == session.id)
    }

    struct Group {
        let title: String
        let sessions: [Session]
    }

    static func group(_ sessions: [Session]) -> [Group] {
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: Date())
        let startOfYesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday)!
        let weekAgo = calendar.date(byAdding: .day, value: -7, to: startOfToday)!
        var buckets: [(String, [Session])] = [("Today", []), ("Yesterday", []), ("Previous 7 Days", []), ("Earlier", [])]
        for session in sessions {
            let date = session.lastActivity
            let index = date >= startOfToday ? 0 : date >= startOfYesterday ? 1 : date >= weekAgo ? 2 : 3
            buckets[index].1.append(session)
        }
        return buckets.filter { !$0.1.isEmpty }.map { Group(title: $0.0, sessions: $0.1) }
    }
}

struct SessionRow: View {
    let session: Session
    let isRecording: Bool
    let isSummarizing: Bool

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.title)
                    .lineLimit(1)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if isRecording {
                Image(systemName: "record.circle.fill")
                    .foregroundStyle(.red)
                    .symbolEffect(.pulse)
                    .help("Recording")
            } else if isSummarizing {
                ProgressView().controlSize(.mini).help("Writing the summary")
            }
        }
        .padding(.vertical, 2)
    }

    private var detail: String {
        if session.recordings.isEmpty { return "New session" }
        let time = session.lastActivity.formatted(date: Calendar.current.isDateInToday(session.lastActivity) ? .omitted : .abbreviated,
                                                   time: .shortened)
        let languages = session.pair == .default ? "" : " · \(session.pair.shortLabel)"
        return "\(time) · \(shortDuration(session.totalDuration))\(languages)"
    }
}
