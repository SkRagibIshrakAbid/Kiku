import AVFoundation
import AppKit

/// Hidden test hook: `--snapshots <dir>` makes the app read `<dir>/command.txt` on SIGUSR1, act on it, and write
/// `<dir>/window.png` (a picture of its own main window, which needs no screen-recording permission).
/// Commands: snapshot · select <n> · search <text> · summary on|off · questions on|off · gain auto|<dB> · new · appearance light|dark · rename <title>
@MainActor
enum UITestHook {
    private static var source: DispatchSourceSignal?
    private static var dumpURL = URL(fileURLWithPath: "/dev/null")

    /// Writes the window's table views (the sidebar list) and their rows, for checking what's on screen.
    private static func dump(to url: URL) {
        let engine0 = Engine.shared
        var out = "sessions: \(Engine.shared.library.sessions.count), filtered: \(Engine.shared.library.filtered.count)\n"
        func walk(_ v: NSView, _ depth: Int) {
            if let table = v as? NSTableView {
                out += "\(type(of: table)) rows=\(table.numberOfRows) frame=\(table.frame) visible=\(table.visibleRect)\n"
                for row in 0..<min(table.numberOfRows, 10) {
                    let view = table.view(atColumn: 0, row: row, makeIfNecessary: false)
                    out += "  row \(row): \(view.map { "\(type(of: $0)) \($0.frame)" } ?? "nil")\n"
                }
            }
            v.subviews.forEach { walk($0, depth + 1) }
        }
        let inst = engine0.installer
        out += "model phase=\(inst.phase) step=\(inst.step?.rawValue ?? "-") bytes=\(inst.downloadedBytes)/\(inst.totalBytes ?? -1) sheet=\(inst.showSheet) llm=\(engine0.llmState) installed=\(LLMServer.isInstalled(model: engine0.model))\n"
        out += "audio running=\(engine0.isRunning) level=\(engine0.level) source=\(engine0.source) micAuth=\(AVCaptureDevice.authorizationStatus(for: .audio).rawValue) error=\(engine0.errorMessage ?? "-")\n"
        out += "gain automatic=\(engine0.micGainAutomatic) manual=\(engine0.micGainDB) now=\(engine0.currentMicGainDB.map { "\($0)" } ?? "-")\n"
        let overlay = OverlayController.shared
        for screen in NSScreen.screens {
            out += "screen \(OverlayController.displayID(screen)) \(screen.localizedName) visible=\(screen.visibleFrame)\n"
        }
        out += "overlay shown=\(overlay.isShown) choice=\(overlay.displayChoice) on=\(overlay.panelDisplay.map(String.init) ?? "-") "
            + "frame=\(overlay.panelFrame.map { "\($0)" } ?? "-") options=\(overlay.displayOptions.map(\.name))\n"
        out += "target=\(overlay.targetScreen.map(OverlayController.displayID).map(String.init) ?? "-") main=\(NSScreen.main.map(OverlayController.displayID) ?? 0)\n"
        for window in NSApp.windows {
            out += "win id=\(window.identifier?.rawValue ?? "nil") visible=\(window.isVisible) screen=\(window.screen.map(OverlayController.displayID) ?? 0) \(type(of: window))\n"
        }
        for window in NSApp.windows where window.isVisible {
            out += "window \(window.title) \(window.frame)\n"
            if let root = window.contentView?.superview { walk(root, 0) }
        }
        try? out.write(to: url, atomically: true, encoding: .utf8)
    }

    static func installIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshots"), i + 1 < args.count else { return }
        let dir = URL(fileURLWithPath: args[i + 1])
        dumpURL = dir.appending(path: "dump.txt")
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                let command = (try? String(contentsOf: dir.appending(path: "command.txt"), encoding: .utf8)) ?? "snapshot"
                run(command.trimmingCharacters(in: .whitespacesAndNewlines))
                // Let SwiftUI redraw before taking the picture.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    MainActor.assumeIsolated { snapshot(to: dir.appending(path: "window.png")) }
                }
            }
        }
        source.resume()
        self.source = source
    }

    private static func run(_ command: String) {
        let engine = Engine.shared
        let library = engine.library
        let parts = command.split(separator: " ", maxSplits: 1).map(String.init)
        let argument = parts.count > 1 ? parts[1] : ""
        switch parts.first ?? "" {
        case "select":
            let index = Int(argument) ?? 0
            if library.sessions.indices.contains(index) { library.selectedID = library.sessions[index].id }
        case "search": library.searchText = argument
        case "summary": engine.showSummary = argument != "off"
        case "questions": engine.showQuestions = argument != "off"
        case "gain":
            engine.micGainAutomatic = argument == "auto"
            if let db = Double(argument) { engine.micGainDB = db }
        case "new": library.newSession()
        case "appearance": NSApp.appearance = NSAppearance(named: argument == "dark" ? .darkAqua : .aqua)
        case "rename": if let id = library.selectedID { library.rename(id, to: argument) }
        case "dump": dump(to: dumpURL)
        case "record": if (argument == "stop") == engine.isRunning { engine.toggle() }
        case "delete": if let id = library.selectedID { library.delete(id) }
        case "model":
            switch argument {
            case "download": engine.downloadModel()
            case "cancel": engine.installer.cancel()
            case "remove": engine.removeModel()
            case "sheet": engine.installer.showSheet = true
            case "close": engine.installer.showSheet = false
            default: break
            }
        case "uninstall":
            Task { await Uninstaller.run(deleteSessions: argument == "delete") }
        case "overlay":
            let overlay = OverlayController.shared
            let words = argument.split(separator: " ").map(String.init)
            switch words.first ?? "" {
            case "on": overlay.show()
            case "off": overlay.hide()
            case "display":
                let which = words.count > 1 ? words[1] : "auto"
                if which == "auto" { overlay.displayChoice = 0 }
                else if let n = Int(which), overlay.displays.indices.contains(n) { overlay.displayChoice = overlay.displays[n].id }
                else if let raw = UInt32(which.dropFirst()), which.hasPrefix("#") { overlay.displayChoice = raw }  // any id
            case "settings": UserDefaults.standard.set("display", forKey: "settingsTab")
            default: break
            }
        default: break
        }
    }

    private static func snapshot(to url: URL) {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue.contains("main") == true })
                ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }),
              let view = (window.attachedSheet ?? window).contentView?.superview,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        // Translucent (behind-window) areas only draw through the window server; draw them flat for the picture.
        var changed: [(NSVisualEffectView, NSVisualEffectView.BlendingMode)] = []
        func flatten(_ v: NSView) {
            if let effect = v as? NSVisualEffectView, effect.blendingMode == .behindWindow {
                changed.append((effect, effect.blendingMode))
                effect.blendingMode = .withinWindow
            }
            v.subviews.forEach(flatten)
        }
        flatten(view)
        view.displayIfNeeded()
        view.cacheDisplay(in: view.bounds, to: rep)
        for (effect, mode) in changed { effect.blendingMode = mode }
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
