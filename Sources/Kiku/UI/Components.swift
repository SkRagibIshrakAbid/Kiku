import SwiftUI

/// Window-only UI state (the @State macro isn't available without Xcode, so it lives here).
@Observable
@MainActor
final class WindowState {
    var renamingID: UUID?
    var renameDraft = ""
    var deletingID: UUID?

    func beginRename(_ session: Session) {
        renameDraft = session.title
        renamingID = session.id
    }
}

struct SourceMenu: View {
    @Environment(Engine.self) private var engine

    var body: some View {
        Menu {
            Section("Computer audio") {
                Button("All system audio") { engine.source = .system(appBundleID: nil) }
                ForEach(engine.apps) { app in
                    Button(app.name) { engine.source = .system(appBundleID: app.id) }
                }
            }
            Section("Microphone") {
                Button("Default microphone") { engine.source = .mic(deviceUID: nil) }
                ForEach(engine.micDevices) { device in
                    Button(device.name) { engine.source = .mic(deviceUID: device.id) }
                }
            }
            Divider()
            Button("Refresh list") { engine.refreshDevices() }
        } label: {
            Label(engine.sourceName, systemImage: engine.source.isMic ? "mic" : "speaker.wave.2")
        }
        .help("What to listen to")
        .disabled(engine.isRunning || engine.isStarting)
    }
}

struct LevelMeterView: View {
    let level: Float

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(level > 0.8 ? Color.orange : Color.green)
                    .frame(width: geo.size.width * CGFloat(min(1, level)))
                    .animation(.linear(duration: 0.1), value: level)
            }
        }
    }
}

struct Banner: View {
    let text: String
    let color: Color
    let onClose: (() -> Void)?
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(color)
            Text(text).font(.callout).textSelection(.enabled)
            Spacer()
            if let actionTitle, let action {
                Button(actionTitle, action: action).controlSize(.small)
            }
            if let onClose {
                Button(action: onClose) { Image(systemName: "xmark") }.buttonStyle(.plain)
            }
        }
        .padding(10)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// "03:12"
func formatDuration(_ seconds: TimeInterval) -> String {
    let s = Int(seconds.rounded())
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                     : String(format: "%d:%02d", s / 60, s % 60)
}

/// "12 min", "45 s"
func shortDuration(_ seconds: TimeInterval) -> String {
    seconds < 60 ? "\(Int(seconds)) s" : "\(Int((seconds / 60).rounded())) min"
}

struct StatusBar: View {
    @Environment(Engine.self) private var engine

    var body: some View {
        HStack(spacing: 14) {
            if engine.installer.isRunning {
                Button { engine.installer.showSheet = true } label: {
                    HStack(spacing: 6) {
                        ProgressView(value: engine.installer.fraction ?? 0).frame(width: 80)
                        Text("Downloading the local model" + (engine.installer.fraction.map { " · \(Int($0 * 100))%" } ?? "…"))
                    }
                }
                .buttonStyle(.plain)
                .help("Show the download")
            } else if engine.llmState == .notInstalled {
                Button { engine.installer.showSheet = true } label: {
                    HStack(spacing: 5) {
                        Circle().fill(.gray).frame(width: 7, height: 7)
                        Text("Local model not downloaded · ") + Text("Download…").foregroundStyle(Color.accentColor)
                    }
                }
                .buttonStyle(.plain)
                .help("Optional: refines translations and writes summaries")
            } else {
                HStack(spacing: 5) {
                    Circle().fill(llmColor).frame(width: 7, height: 7)
                    Text(llmLabel)
                }
                .help(llmHelp)
            }
            Spacer()
            let l = engine.library.latencySummary
            Text("Delay after speech · text \(fmt(l.text)) · quick translation \(fmt(l.quick)) · refined \(fmt(l.llm))")
                .monospacedDigit()
                .help("Average over the last 20 sentences, measured from the end of each one")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .background(.bar)
    }

    private func fmt(_ value: Double?) -> String { value.map { String(format: "%.1fs", $0) } ?? "–" }

    private var llmLabel: String {
        switch engine.llmState {
        case .off: return "Local model off"
        case .notInstalled: return "Local model not installed"
        case .starting: return "Local model loading…"
        case .ready: return "Local model ready"
        case .failed: return "Local model failed"
        }
    }

    private var llmHelp: String {
        switch engine.llmState {
        case .notInstalled: return "Download it in Settings → Translation"
        case .failed(let message): return message
        default: return "Refines translations and writes summaries"
        }
    }

    private var llmColor: Color {
        switch engine.llmState {
        case .ready: return .green
        case .starting: return .yellow
        case .failed, .notInstalled: return .red
        case .off: return .gray
        }
    }
}
