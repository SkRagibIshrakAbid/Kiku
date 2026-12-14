import AppKit
import SwiftUI

/// A floating, always-on-top caption strip that stays visible over other apps and full-screen windows.
@MainActor
final class OverlayController {
    static let shared = OverlayController()
    private var panel: NSPanel?

    var isVisible: Bool { panel?.isVisible ?? false }

    func toggle() { isVisible ? hide() : show() }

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
            if !panel.setFrameUsingName("KikuOverlay"), let screen = NSScreen.main {
                let frame = screen.visibleFrame
                panel.setFrameOrigin(NSPoint(x: frame.midX - 450, y: frame.minY + 60))
            }
            panel.setFrameAutosaveName("KikuOverlay")
            self.panel = panel
        }
        applySettings()
        panel?.orderFrontRegardless()
    }

    func hide() { panel?.orderOut(nil) }

    func applySettings() {
        panel?.ignoresMouseEvents = UserDefaults.standard.bool(forKey: "overlayClickThrough")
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
