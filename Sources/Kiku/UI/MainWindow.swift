import AppKit
import SwiftUI
import Translation

/// The main window: sessions on the left, the conversation in the middle, the summary and open questions on the right.
struct MainWindow: View {
    @Environment(Engine.self) private var engine
    let ui: WindowState

    var body: some View {
        @Bindable var engine = engine
        @Bindable var library = engine.library
        @Bindable var ui = ui
        NavigationSplitView {
            SessionSidebar(ui: ui)
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
        } detail: {
            SessionDetail(ui: ui)
                .inspector(isPresented: Binding(
                    get: { engine.showSummary || engine.showQuestions },
                    set: { shown in if !shown { engine.showSummary = false; engine.showQuestions = false } })) {
                    SidePanels()
                        .inspectorColumnWidth(min: 260, ideal: 330, max: 520)
                }
        }
        .searchable(text: $library.searchText, placement: .sidebar, prompt: "Search sessions")
        .toolbar { MainToolbar() }
        .alert("Rename Session", isPresented: Binding(get: { ui.renamingID != nil }, set: { if !$0 { ui.renamingID = nil } })) {
            TextField("Title", text: $ui.renameDraft)
            Button("Rename") {
                if let id = ui.renamingID { library.rename(id, to: ui.renameDraft) }
                ui.renamingID = nil
            }
            Button("Cancel", role: .cancel) { ui.renamingID = nil }
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { ui.deletingID != nil }, set: { if !$0 { ui.deletingID = nil } })) {
            Button("Move to Trash", role: .destructive) {
                if let id = ui.deletingID { library.delete(id) }
                ui.deletingID = nil
            }
            Button("Cancel", role: .cancel) { ui.deletingID = nil }
        } message: {
            Text("Its conversation and summary are moved to the Trash.")
        }
        .sheet(isPresented: Binding(get: { engine.installer.showSheet }, set: { engine.installer.showSheet = $0 })) {
            ModelSetupView()
        }
        .translationTask(engine.translationDownload) { session in
            try? await session.prepareTranslation()
            await engine.translationDownloadFinished()
        }
        .onAppear {
            engine.refreshDevices()
            // Don't start with the cursor in the search field.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                NSApp.windows.first { $0.identifier?.rawValue.contains("main") == true }?.makeFirstResponder(nil)
            }
        }
    }

    private var deleteTitle: String {
        "Delete “\(engine.library.session(ui.deletingID)?.title ?? "session")”?"
    }
}

/// The summary above the open questions; either can be hidden.
struct SidePanels: View {
    @Environment(Engine.self) private var engine

    var body: some View {
        if engine.showSummary && engine.showQuestions {
            GeometryReader { geometry in
                VStack(spacing: 0) {
                    SummaryInspector().frame(height: geometry.size.height * 0.56)
                    Divider()
                    QuestionsPanel().frame(maxHeight: .infinity)
                }
            }
        } else if engine.showQuestions {
            QuestionsPanel()
        } else {
            SummaryInspector()
        }
    }
}

// MARK: - Toolbar

struct MainToolbar: ToolbarContent {
    @Environment(Engine.self) private var engine

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            RecordingStatus()
            LanguageBar()
            SourceMenu()
                .labelStyle(.titleAndIcon)
            if engine.source.isMic { MicLevelButton() }
            RecordButton()
            CaptionsButton()
            Button {
                engine.showSummary.toggle()
            } label: {
                Label("Summary", systemImage: "sidebar.right")
            }
            .help("Show or hide the summary (⌥⌘S)")
            Button {
                engine.showQuestions.toggle()
            } label: {
                Label("Questions", systemImage: "questionmark.bubble")
            }
            .help("Show or hide the questions (⌥⌘U)")
        }
    }
}

struct RecordButton: View {
    @Environment(Engine.self) private var engine

    var body: some View {
        let recordingHere = engine.isRunning && engine.library.recordingSessionID == engine.library.selectedID
        Button {
            if engine.isRunning { engine.toggle() }
            else { Task { await engine.start(in: engine.library.selectedID) } }
        } label: {
            if engine.isStarting {
                ProgressView().controlSize(.small).frame(width: 64)
            } else {
                Label(engine.isRunning ? "Stop" : (continuing ? "Continue" : "Record"),
                      systemImage: engine.isRunning ? "stop.fill" : "record.circle")
                    .labelStyle(.titleAndIcon)
                    .frame(minWidth: 64)
            }
        }
        .buttonStyle(.borderedProminent)
        .tint(engine.isRunning ? .red : .accentColor)
        .disabled(engine.isStarting)
        .help(engine.isRunning ? "Stop recording (⌘R)"
              : continuing ? "Record more into this session (⌘R)" : "Start recording (⌘R)")
        .opacity(engine.isRunning && !recordingHere ? 0.85 : 1)
    }

    private var continuing: Bool { !(engine.library.selected?.lines.isEmpty ?? true) }
}

/// Level meter and elapsed time while recording; a pill to jump back when viewing another session.
struct RecordingStatus: View {
    @Environment(Engine.self) private var engine

    var body: some View {
        if engine.isRunning, let started = engine.recordingStartedAt {
            let library = engine.library
            let elsewhere = library.recordingSessionID != library.selectedID
            Button {
                library.selectedID = library.recordingSessionID
            } label: {
                HStack(spacing: 8) {
                    Circle().fill(.red).frame(width: 8, height: 8)
                    TimelineView(.periodic(from: started, by: 1)) { context in
                        Text(formatDuration(context.date.timeIntervalSince(started))).monospacedDigit()
                    }
                    if elsewhere {
                        Text(library.recordingSession?.title ?? "").lineLimit(1).frame(maxWidth: 180)
                    }
                    LevelMeterView(level: engine.level).frame(width: 60, height: 5)
                }
                .font(.callout)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(.red.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
            .help(elsewhere ? "Recording in another session: click to go there" : "Recording")
        } else if engine.isStarting {
            Text(engine.status.isEmpty ? "Starting…" : engine.status)
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Detail

struct SessionDetail: View {
    @Environment(Engine.self) private var engine
    let ui: WindowState

    var body: some View {
        VStack(spacing: 0) {
            if let error = engine.errorMessage {
                Banner(text: error, color: .red) { engine.errorMessage = nil }.padding([.horizontal, .top], 12)
            } else if engine.translationStatus == .download {
                Banner(text: "The \(engine.languagePair.displayLabel) pack for Apple Translation isn't on this Mac yet. Until it is, only the local model translates.",
                       color: .orange, onClose: nil, actionTitle: "Download…") { engine.requestTranslationDownload() }
                    .padding([.horizontal, .top], 12)
            } else if engine.translationStatus == .modelOnly && (!engine.llmEnabled || engine.llmState == .notInstalled) {
                let installed = engine.llmState != .notInstalled
                Banner(text: "Apple Translation doesn't offer \(engine.languagePair.displayLabel), so translations need the local model, which is "
                             + (installed ? "off." : "not downloaded yet."),
                       color: .orange, onClose: nil, actionTitle: installed ? "Turn On" : "Download…") {
                    if installed { engine.llmEnabled = true } else { engine.installer.showSheet = true }
                }
                    .padding([.horizontal, .top], 12)
            }
            if let session = engine.library.selected {
                ConversationView(session: session, ui: ui)
            } else {
                // Nothing selected (e.g. no sessions yet): offer to start, like an empty session. Record makes one.
                EmptySessionView(isRecording: false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                StatusBar()
            }
        }
        .navigationTitle(engine.library.selected?.title ?? "Kiku")
        .navigationSubtitle(subtitle)
    }

    private var subtitle: String {
        guard let s = engine.library.selected, !s.recordings.isEmpty else { return "" }
        let count = s.recordings.count
        return "\(s.createdAt.formatted(.dateTime.day().month(.abbreviated))) · \(count) recording\(count == 1 ? "" : "s") · \(shortDuration(s.totalDuration))"
    }
}
