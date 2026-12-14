import AppKit
import SwiftUI

/// One display the floating captions can be shown on.
struct CaptionDisplay: Identifiable, Hashable {
    let id: UInt32          // CGDirectDisplayID; 0 = Automatic
    let name: String
}

/// A floating, always-on-top caption strip that stays visible over other apps and full-screen windows.
/// It can be pinned to one display (`overlayDisplay`), or follow Kiku's window (Automatic).
@MainActor
@Observable
final class OverlayController: NSObject, NSWindowDelegate {
    static let shared = OverlayController()

    private(set) var isShown = false
    private(set) var displays: [CaptionDisplay] = []
    /// The chosen display, or 0 for Automatic (the display Kiku's window is on).
    var displayChoice: UInt32 {
        didSet {
            UserDefaults.standard.set(Int(displayChoice), forKey: Self.choiceKey)
            if let name = displays.first(where: { $0.id == displayChoice })?.name {
                UserDefaults.standard.set(name, forKey: Self.nameKey)
            }
            if !adoptingDrag { place() }
        }
    }
    /// Choices for pickers: Automatic, every connected display, and the chosen one if it's unplugged right now.
    var displayOptions: [CaptionDisplay] {
        var options = [CaptionDisplay(id: 0, name: "Automatic")] + displays
        if displayChoice != 0, !displays.contains(where: { $0.id == displayChoice }) {
            let name = UserDefaults.standard.string(forKey: Self.nameKey) ?? "Display"
            options.append(CaptionDisplay(id: displayChoice, name: "\(name) (not connected)"))
        }
        return options
    }

    private static let choiceKey = "overlayDisplay"
    private static let nameKey = "overlayDisplayName"
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var moving = false        // true while we move the panel ourselves
    @ObservationIgnored private var adoptingDrag = false  // true while a drag sets the choice

    var isVisible: Bool { isShown }

    private override init() {
        displayChoice = UInt32(clamping: UserDefaults.standard.integer(forKey: Self.choiceKey))
        super.init()
        refreshDisplays()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                OverlayController.shared.refreshDisplays()
                if OverlayController.shared.isShown { OverlayController.shared.place() }
            }
        }
    }

    func toggle() { isShown ? hide() : show() }

    func show() {
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 900, height: 200),
                                styleMask: [.nonactivatingPanel, .borderless, .resizable],
                                backing: .buffered, defer: false)
            panel.level = .floating
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.isMovableByWindowBackground = true
            panel.contentView = NSHostingView(rootView: OverlayView().environment(Engine.shared))
            moving = true
            if !panel.setFrameUsingName("KikuOverlay") { panel.setFrameOrigin(NSPoint(x: -100_000, y: -100_000)) }
            panel.setFrameAutosaveName("KikuOverlay")
            moving = false
            panel.delegate = self
            self.panel = panel
        }
        applySettings()
        place()
        panel?.orderFrontRegardless()
        isShown = true
    }

    func hide() {
        panel?.orderOut(nil)
        isShown = false
    }

    func applySettings() {
        panel?.ignoresMouseEvents = UserDefaults.standard.bool(forKey: "overlayClickThrough")
    }

    // MARK: Displays

    static func displayID(_ screen: NSScreen) -> UInt32 {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    func refreshDisplays() {
        var seen: [String: Int] = [:]
        displays = NSScreen.screens.map { screen in
            let name = screen.localizedName
            seen[name, default: 0] += 1
            let count = seen[name]!
            return CaptionDisplay(id: Self.displayID(screen), name: count > 1 ? "\(name) \(count)" : name)
        }
    }

    /// The display the captions should be on now. A chosen display that's unplugged falls back to Automatic
    /// (the choice is kept, so they return when it's plugged in again).
    var targetScreen: NSScreen? {
        if displayChoice != 0, let screen = NSScreen.screens.first(where: { Self.displayID($0) == displayChoice }) {
            return screen
        }
        let mainWindow = NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("main") == true }
        return mainWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// Moves the panel onto the target display, keeping its place relative to the screen (horizontal position as a
    /// fraction of the width, height above the bottom). Does nothing if it's already fully there.
    func place() {
        guard let panel, let target = targetScreen else { return }
        let area = target.visibleFrame
        var frame = panel.frame
        if panel.screen == target, area.contains(frame) { return }

        frame.size.width = min(frame.width, area.width)
        frame.size.height = min(frame.height, area.height)
        if let old = NSScreen.screens.first(where: { $0.visibleFrame.intersects(frame) }), old != target {
            let o = old.visibleFrame
            let fraction = (frame.midX - o.minX) / o.width
            frame.origin.x = area.minX + fraction * area.width - frame.width / 2
            frame.origin.y = area.minY + (frame.minY - o.minY)
        } else if target.visibleFrame.intersects(frame) == false {
            frame.origin.x = area.midX - frame.width / 2      // first time, or its display is gone: bottom centre
            frame.origin.y = area.minY + 60
        }
        frame.origin.x = min(max(frame.minX, area.minX), area.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, area.minY), area.maxY - frame.height)
        moving = true
        panel.setFrame(frame, display: true)
        moving = false
    }

    /// Dragging the captions onto another display makes that display the choice, so the pickers agree.
    func windowDidMove(_ notification: Notification) {
        guard !moving, let screen = panel?.screen else { return }
        let id = Self.displayID(screen)
        guard id != 0, id != Self.displayID(targetScreen ?? screen) else { return }
        adoptingDrag = true
        displayChoice = id
        adoptingDrag = false
    }

    /// For the test hook.
    var panelFrame: NSRect? { panel?.frame }
    var panelDisplay: UInt32? { panel?.screen.map(Self.displayID) }
}

/// "Show On" picker, used in the toolbar menu, Settings, the menu bar and the app menu.
struct CaptionDisplayPicker: View {
    var title = "Show On"
    var body: some View {
        @Bindable var overlay = OverlayController.shared
        Picker(title, selection: $overlay.displayChoice) {
            ForEach(overlay.displayOptions) { Text($0.name).tag($0.id) }
        }
    }
}

/// The labelled toolbar control: click to show or hide the floating captions, ▾ for the display and settings.
struct CaptionsButton: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let overlay = OverlayController.shared
        Menu {
            Button(overlay.isShown ? "Hide Floating Captions" : "Show Floating Captions") { overlay.toggle() }
            Divider()
            CaptionDisplayPicker()
            Divider()
            Button("Caption Settings…") {
                UserDefaults.standard.set("display", forKey: "settingsTab")
                openSettings()
                NSApp.activate()
            }
        } label: {
            Label {
                Text(overlay.isShown ? "Captions On" : "Captions")
            } icon: {
                Image(systemName: overlay.isShown ? "captions.bubble.fill" : "captions.bubble")
                    .foregroundStyle(overlay.isShown ? Color.accentColor : Color.primary)
            }
        } primaryAction: {
            overlay.toggle()
        }
        .labelStyle(.titleAndIcon)
        .tint(overlay.isShown ? .accentColor : nil)
        .help(overlay.isShown
              ? "Floating captions are on: they stay on top of other apps and full-screen video. Click to hide (⌥⌘O)."
              : "Show the captions in a floating strip on top of other apps and full-screen video (⌥⌘O).")
    }
}

struct OverlayView: View {
    @Environment(Engine.self) private var engine
    @AppStorage("fontScale") private var fontScale = 1.0
    @AppStorage("overlayOpacity") private var opacity = 0.75
    @AppStorage("overlayLines") private var lines = 2
    @AppStorage("showJapanese") private var showOriginal = true

    var body: some View {
        let library = engine.library
        let sentences = (library.recordingSession ?? library.selected)?.sentences ?? []
        VStack(alignment: .leading, spacing: 8) {
            ForEach(sentences.suffix(lines)) { u in
                VStack(alignment: .leading, spacing: 2) {
                    if showOriginal {
                        Text(u.original).font(.system(size: 13 * fontScale)).foregroundStyle(.white.opacity(0.6))
                    }
                    Text(u.translation ?? "…")
                        .font(.system(size: 22 * fontScale, weight: .semibold))
                        .foregroundStyle(.white.opacity(u.isFinalTranslation || !engine.llmEnabled ? 1 : 0.75))
                }
            }
            if !library.live.original.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(library.live.original).font(.system(size: 13 * fontScale)).foregroundStyle(.white.opacity(0.45))
                    if !library.live.translation.isEmpty {
                        Text(library.live.translation).font(.system(size: 20 * fontScale)).italic()
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
            }
            if sentences.isEmpty && library.live.original.isEmpty {
                Text(engine.isRunning ? "Listening…" : "Kiku: not running")
                    .font(.system(size: 15 * fontScale)).foregroundStyle(.white.opacity(0.6))
            }
        }
        .lineLimit(3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14).fill(.black.opacity(opacity)))
        .animation(.easeOut(duration: 0.15), value: sentences.count)
    }
}
