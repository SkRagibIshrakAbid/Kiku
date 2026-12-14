import AppKit
import SwiftUI

struct SettingsView: View {
    @AppStorage("settingsTab") private var tab = "general"

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag("general")
            TranslationSettings()
                .tabItem { Label("Translation", systemImage: "character.bubble") }
                .tag("translation")
            DisplaySettings()
                .tabItem { Label("Display", systemImage: "textformat.size") }
                .tag("display")
        }
        .frame(width: 540, height: 460)
    }
}

private struct GeneralSettings: View {
    @Environment(Engine.self) private var engine

    var body: some View {
        Form {
            Section("Listening to") {
                LabeledContent("Source") { SourceMenu().fixedSize() }
                Text("Computer audio is what plays through your Mac (a call, a video). A microphone picks up the room.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Storage") {
                LabeledContent("Sessions") {
                    Button("Show in Finder") { AppPaths.ensure(AppPaths.sessions); NSWorkspace.shared.open(AppPaths.sessions) }
                }
                Text("Every session is kept on this Mac only, in ~/Library/Application Support/Kiku/Sessions. "
                     + "The uninstaller asks before deleting them.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Logs") {
                    Button("Show in Finder") { AppPaths.ensure(AppPaths.logs); NSWorkspace.shared.open(AppPaths.logs) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct TranslationSettings: View {
    @Environment(Engine.self) private var engine
    // Plain State storage: the @State macro needs Xcode's SwiftUI macro plugin.
    private let modelDraft = State(initialValue: "")

    var body: some View {
        @Bindable var engine = engine
        Form {
            Section("Languages") {
                LabeledContent("Translate") { LanguageBar() }
                Text("Spoken languages are the ones Apple's on-device speech recognition supports. "
                     + "↓ means a model downloads on first use; \"local model only\" means Apple Translation doesn't offer "
                     + "that pair, so only the local model translates it. Summaries are written in the language you translate into.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Local model") {
                Toggle("Refine translations and write summaries with the local model", isOn: $engine.llmEnabled)
                HStack {
                    TextField("Model", text: modelDraft.projectedValue)
                        .font(.system(.body, design: .monospaced))
                    Button("Apply") {
                        engine.model = modelDraft.wrappedValue.trimmingCharacters(in: .whitespaces)
                        engine.restartLLM()
                    }
                    .disabled(modelDraft.wrappedValue.trimmingCharacters(in: .whitespaces) == engine.model)
                }
                Text("The model must already be downloaded. To get another one, run: scripts/setup.sh --model <hugging-face-id>")
                    .font(.caption).foregroundStyle(.secondary)
                if case .failed(let message) = engine.llmState {
                    Text(message).font(.caption).foregroundStyle(.red)
                }
                Button("Restart the local model") { engine.restartLLM() }
            }
            Section("Glossary") {
                TextEditor(text: $engine.glossary)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 90)
                Text("One per line, for example 田中 = Tanaka or 稟議 = approval request. The model always uses these.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { modelDraft.wrappedValue = engine.model }
    }
}

private struct DisplaySettings: View {
    @AppStorage("fontScale") private var fontScale = 1.0
    @AppStorage("overlayOpacity") private var overlayOpacity = 0.75
    @AppStorage("overlayLines") private var overlayLines = 2
    @AppStorage("overlayClickThrough") private var clickThrough = false
    @AppStorage("showJapanese") private var showOriginal = true

    var body: some View {
        Form {
            Section("Conversation") {
                Toggle("Show the original text", isOn: $showOriginal)
                Slider(value: $fontScale, in: 0.8...2.0) { Text("Text size") }
            }
            Section {
                Toggle("Show floating captions", isOn: Binding(
                    get: { OverlayController.shared.isShown },
                    set: { $0 ? OverlayController.shared.show() : OverlayController.shared.hide() }))
                CaptionDisplayPicker(title: "Show on")
                Slider(value: $overlayOpacity, in: 0.2...1.0) { Text("Background") }
                Stepper("Shows \(overlayLines) line\(overlayLines == 1 ? "" : "s")", value: $overlayLines, in: 1...5)
                Toggle("Ignore clicks (can't be moved while on)", isOn: $clickThrough)
                    .onChange(of: clickThrough) { _, _ in OverlayController.shared.applySettings() }
            } header: {
                Text("Floating captions")
            } footer: {
                Text("A caption strip that stays on top of other apps and full-screen video. Drag it to move it; "
                     + "dragging it onto another display makes that its display.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct MenuBarView: View {
    @Environment(Engine.self) private var engine
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if engine.isRunning {
            Button("Stop Recording") { engine.toggle() }
            if let title = engine.library.recordingSession?.title { Text("Recording: \(title)") }
            Text(engine.languagePair.displayLabel)
        } else {
            Button("Record in a New Session (\(engine.languagePair.displayLabel))") { engine.startInNewSession(); showWindow() }
                .disabled(engine.isStarting)
            Button("Change Languages…") { showWindow() }
            if let latest = engine.library.sessions.first(where: { !$0.lines.isEmpty }) {
                Button("Continue “\(latest.title)”") {
                    engine.library.selectedID = latest.id
                    Task { await engine.start(in: latest.id) }
                    showWindow()
                }
                .disabled(engine.isStarting)
            }
        }
        Divider()
        let recent = engine.library.sessions.filter { !$0.lines.isEmpty }.prefix(3)
        if !recent.isEmpty {
            Section("Recent Sessions") {
                ForEach(Array(recent)) { session in
                    Button(session.title) {
                        engine.library.selectedID = session.id
                        showWindow()
                    }
                }
            }
            Divider()
        }
        Button("Show Window") { showWindow() }
        Toggle("Floating Captions", isOn: Binding(
            get: { OverlayController.shared.isShown },
            set: { $0 ? OverlayController.shared.show() : OverlayController.shared.hide() }))
        Menu("Show Captions On") { CaptionDisplayPicker().pickerStyle(.inline).labelsHidden() }
        Divider()
        SettingsLink { Text("Settings…") }
        Button("Quit Kiku") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func showWindow() {
        openWindow(id: "main")
        NSApp.activate()
    }
}
