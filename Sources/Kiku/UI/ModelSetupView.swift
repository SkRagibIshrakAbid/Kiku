import AppKit
import SwiftUI

/// The sheet that downloads the local model: shown on first launch, and from Settings, the status bar and banners.
struct ModelSetupView: View {
    @Environment(Engine.self) private var engine

    var body: some View {
        let installer = engine.installer
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Better translations with the local model").font(.title2.weight(.semibold))
                    Text("Optional · runs entirely on this Mac").foregroundStyle(.secondary)
                }
            }

            Text("Kiku already translates with Apple Translation. The local model refines each line using the conversation "
                 + "so far, so names, tone and left-out subjects come out right, and it writes each session's summary.")
                .fixedSize(horizontal: false, vertical: true)

            facts(installer)

            switch installer.phase {
            case .running, .done:
                progress(installer)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            case .idle:
                EmptyView()
            }

            HStack {
                if installer.phase == .running {
                    Button("Cancel Download") { installer.cancel() }
                    Spacer()
                    Button("Continue in Background") { installer.showSheet = false }
                        .keyboardShortcut(.defaultAction)
                } else if installer.phase == .done {
                    Spacer()
                    Button("Done") { installer.showSheet = false }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Not Now") {
                        UserDefaults.standard.set(true, forKey: "modelSetupDismissed")
                        installer.showSheet = false
                    }
                    .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(installer.phase == .idle ? "Download" : "Try Again") { engine.downloadModel() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!hasRoom(installer))
                }
            }
        }
        .padding(24)
        .frame(width: 540)
    }

    private func facts(_ installer: ModelInstaller) -> some View {
        let model = installer.isRunning ? installer.model : engine.model
        let size = installer.totalBytes ?? (model == AppPaths.defaultModel ? ModelInstaller.defaultModelBytes : nil)
        let memoryGB = Int(ModelInstaller.physicalMemory / 1_073_741_824)
        let lowMemory = model == AppPaths.defaultModel && memoryGB < 24
        return Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
            GridRow {
                Text("Model").foregroundStyle(.secondary)
                Text(model).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
            }
            GridRow {
                Text("Download").foregroundStyle(.secondary)
                Text(size.map { "\(ModelInstaller.format($0)) once, plus about 0.5 GB for Python and mlx-lm" }
                     ?? "Size shown when the download starts")
            }
            GridRow {
                Text("Disk space").foregroundStyle(.secondary)
                HStack(spacing: 5) {
                    Text("\(ModelInstaller.format(ModelInstaller.freeBytes)) free")
                    if !hasRoom(installer) {
                        Label("not enough: needs \(ModelInstaller.format(installer.bytesNeeded(for: model)))",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
            GridRow {
                Text("Memory").foregroundStyle(.secondary)
                HStack(spacing: 5) {
                    Text("\(memoryGB) GB on this Mac")
                    if lowMemory {
                        Label("32 GB recommended; pick a smaller model in Settings", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
        .font(.callout)
    }

    private func progress(_ installer: ModelInstaller) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                ForEach(ModelInstaller.Step.allCases, id: \.self) { step in
                    let state = stepState(step, installer)
                    Label(step.title, systemImage: state == 2 ? "checkmark.circle.fill" : state == 1 ? "arrow.down.circle" : "circle")
                        .foregroundStyle(state == 2 ? Color.green : state == 1 ? Color.primary : Color.secondary)
                }
            }
            .font(.callout)
            if installer.phase == .done {
                Label("Ready. Translations are now refined by the local model.", systemImage: "checkmark.seal.fill")
                    .foregroundStyle(.green)
            } else if let fraction = installer.fraction {
                ProgressView(value: fraction)
                Text(detail(installer)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            } else {
                ProgressView().progressViewStyle(.linear)
                Text(installer.step == .model ? "Checking the model…" : "Setting up…")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// 0 = waiting, 1 = running, 2 = finished.
    private func stepState(_ step: ModelInstaller.Step, _ installer: ModelInstaller) -> Int {
        if installer.phase == .done { return 2 }
        guard let current = installer.step,
              let a = ModelInstaller.Step.allCases.firstIndex(of: step),
              let b = ModelInstaller.Step.allCases.firstIndex(of: current) else { return 0 }
        return a < b ? 2 : a == b ? 1 : 0
    }

    private func detail(_ installer: ModelInstaller) -> String {
        guard let total = installer.totalBytes else { return "" }
        var text = "\(ModelInstaller.format(installer.downloadedBytes)) of \(ModelInstaller.format(total))"
        if installer.bytesPerSecond > 100_000 {
            text += " · \(ModelInstaller.format(Int64(installer.bytesPerSecond)))/s"
            let left = Double(total - installer.downloadedBytes) / installer.bytesPerSecond
            if left > 0 { text += " · about \(Duration.seconds(left).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide, maximumUnitCount: 2))) left" }
        }
        return text
    }

    private func hasRoom(_ installer: ModelInstaller) -> Bool {
        ModelInstaller.freeBytes >= installer.bytesNeeded(for: installer.isRunning ? installer.model : engine.model)
    }
}
