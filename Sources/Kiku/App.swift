import AppKit
import SwiftUI

@main
enum Main {
    static func main() {
        let args = CommandLine.arguments
        func value(_ flag: String) -> String? {
            args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        }
        let pair = LanguagePair(source: value("--from") ?? LanguagePair.default.source,
                                target: value("--to") ?? LanguagePair.default.target)
        if args.contains("--prepare") {
            runCLI(prepare)
        } else if let i = args.firstIndex(of: "--transcribe-file"), i + 1 < args.count {
            runCLI { await FileTest.run(path: args[i + 1], pair: pair, translate: !args.contains("--no-translate")) }
        } else if args.contains("--list-languages") {
            runCLI { await listLanguages() }
        } else if args.contains("--test-sentences") {
            exit(SentenceBuilder.selfTest())
        } else if args.contains("--test-notes") {
            guard let transcript = value("--test-notes"), !transcript.hasPrefix("-") else { exit(LiveNotesWriter.selfTest()) }
            runCLI { await LiveNotesWriter.run(path: transcript, pair: pair) }
        } else if args.contains("--test-gain") {
            exit(MicGain.selfTest())
        } else if args.contains("--release-assets") {
            runCLI {
                let released = await Transcriber.releaseAssets()
                print(released.isEmpty ? "No speech model reservations to release."
                                       : "Released the speech model reservations: \(released.joined(separator: ", "))")
                return 0
            }
        } else {
            KikuApp.main()
        }
    }

    /// Used by scripts/setup.sh: downloads the models the app needs, without opening a window.
    static func prepare() async -> Int32 {
        var failed = false
        let pair = LanguagePair.default
        print("• Japanese speech model (Apple, on-device)…")
        do {
            try await Transcriber.installAssets(pair.sourceLocale)
            print("  installed")
        } catch {
            print("  failed: \(error.localizedDescription)"); failed = true
        }
        print("• Japanese → English translation pack (Apple)…")
        if await QuickTranslator.isInstalled(pair) {
            print("  installed")
        } else {
            print("  not installed yet: the app will ask to download it on first launch")
        }
        return failed ? 1 : 0
    }

    /// `--list-languages [source]`: what this Mac can recognize, and what `source` (default ja-JP) translates into.
    @MainActor
    static func listLanguages() async -> Int32 {
        let catalog = LanguageCatalog()
        await catalog.loadSources()
        let args = CommandLine.arguments
        let source = args.firstIndex(of: "--list-languages").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? "ja-JP"
        print("Spoken languages (\(catalog.sources.count)):")
        for o in catalog.sources { print("  \(o.id.padding(toLength: 8, withPad: " ", startingAt: 0)) \(o.name)\(o.status == .download ? "  [downloads on first use]" : "")") }
        await catalog.loadTargets(for: source)
        print("\nTranslate \(source) into (\(catalog.targets.count)):")
        for o in catalog.targets {
            let note = o.status == .installed ? "" : o.status == .download ? "  [Apple pack downloads on first use]" : "  [local model only]"
            print("  \(o.id.padding(toLength: 8, withPad: " ", startingAt: 0)) \(o.name)\(note)")
        }
        return 0
    }

    static func runCLI(_ work: @escaping () async -> Int32) -> Never {
        Task {
            let code = await work()
            exit(code)
        }
        dispatchMain()
    }
}

struct KikuApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let engine = Engine.shared
    private let ui = WindowState()

    var body: some Scene {
        Window("Kiku", id: "main") {
            MainWindow(ui: ui)
                .environment(engine)
                .frame(minWidth: 760, minHeight: 480)
        }
        .defaultSize(width: 1280, height: 800)
        .commands { AppCommands(engine: engine, ui: ui) }

        MenuBarExtra("Kiku", systemImage: engine.isRunning ? "captions.bubble.fill" : "captions.bubble") {
            MenuBarView().environment(engine)
        }

        Settings {
            SettingsView().environment(engine)
        }
    }
}

struct AppCommands: Commands {
    let engine: Engine
    let ui: WindowState

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Session") { engine.library.newSession() }
                .keyboardShortcut("n")
                .disabled(engine.isStarting)
        }
        CommandGroup(after: .saveItem) {
            Button("Export as Markdown…") {
                if let id = engine.library.selectedID { engine.library.exportMarkdown(id) }
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(engine.library.selected?.lines.isEmpty ?? true)
            Button("Rename Session…") {
                if let session = engine.library.selected { ui.beginRename(session) }
            }
            .disabled(engine.library.selected == nil)
        }
        CommandMenu("Recording") {
            Button(engine.isRunning ? "Stop Recording" : "Start Recording") { engine.toggle() }
                .keyboardShortcut("r")
                .disabled(engine.isStarting)
            Button("Record in a New Session") { engine.startInNewSession() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(engine.isRunning || engine.isStarting)
            Divider()
            Button(OverlayController.shared.isShown ? "Hide Floating Captions" : "Show Floating Captions") {
                OverlayController.shared.toggle()
            }
            .keyboardShortcut("o", modifiers: [.command, .option])
            Menu("Show Captions On") { CaptionDisplayPicker().pickerStyle(.inline).labelsHidden() }
        }
        CommandGroup(after: .sidebar) {
            Button(engine.showSummary ? "Hide Summary" : "Show Summary") { engine.showSummary.toggle() }
                .keyboardShortcut("s", modifiers: [.command, .option])
            Button(engine.showQuestions ? "Hide Questions" : "Show Questions") { engine.showQuestions.toggle() }
                .keyboardShortcut("u", modifiers: [.command, .option])
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            Engine.shared.launch()
            Self.startDemoIfAsked()
            UITestHook.installIfAsked()
        }
    }

    /// `--demo-session <audio file> [--continue]`: records the file into a new session (or the most recent one)
    /// once the local model is ready, without audio permissions. For testing the session flow.
    @MainActor
    private static func startDemoIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--demo-session"), i + 1 < args.count else { return }
        let engine = Engine.shared
        engine.demoFile = URL(fileURLWithPath: args[i + 1])
        let continuing = args.contains("--continue")
        Task {
            for _ in 0..<600 where engine.llmEnabled && engine.llmState != .ready {
                try? await Task.sleep(for: .milliseconds(500))
            }
            let target = continuing ? engine.library.sessions.first { !$0.lines.isEmpty }?.id : engine.library.newSession()
            await engine.start(in: target)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { Engine.shared.shutdown() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// An open sheet (model download, uninstall) would otherwise stop the app from quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            Engine.shared.installer.showSheet = false
            for window in NSApp.windows { if let sheet = window.attachedSheet { window.endSheet(sheet) } }
        }
        return .terminateNow
    }
}
