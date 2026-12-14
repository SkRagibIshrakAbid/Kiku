import Foundation
import Observation

/// Downloads the local model from inside the app by running the bundled `install-model.sh` (the same script
/// `scripts/setup.sh` uses): a private Python with mlx-lm, then the model weights. Shows progress by watching
/// the model's folder grow. Cancelling and starting again keeps the model files that finished (a cut-off one restarts).
@Observable
@MainActor
final class ModelInstaller {
    enum Phase: Equatable {
        case idle, running, failed(String), done
    }
    enum Step: String, CaseIterable {
        case python, packages, model
        var title: String {
            switch self {
            case .python: return "Python environment"
            case .packages: return "mlx-lm"
            case .model: return "Model weights"
            }
        }
    }

    private(set) var phase: Phase = .idle
    private(set) var step: Step?
    private(set) var model = AppPaths.defaultModel
    /// Size of the model download in bytes, once the script reports it.
    private(set) var totalBytes: Int64?
    private(set) var downloadedBytes: Int64 = 0
    private(set) var bytesPerSecond: Double = 0
    /// Whether the setup sheet is open.
    var showSheet = false

    /// About how big the default model is, before the script reports the exact size.
    static let defaultModelBytes: Int64 = 17_200_000_000
    /// Room needed on disk besides the model: Python, mlx-lm and some headroom.
    static let extraBytes: Int64 = 2_500_000_000

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var poller: Task<Void, Never>?
    @ObservationIgnored private var pending = ""
    @ObservationIgnored private var lastError: String?
    @ObservationIgnored private var sawDone = false
    @ObservationIgnored var onFinished: (() -> Void)?

    var isRunning: Bool { phase == .running }

    /// 0…1 for the progress bar; nil while the size isn't known yet.
    var fraction: Double? {
        guard step == .model, let totalBytes, totalBytes > 0 else { return nil }
        return min(1, Double(downloadedBytes) / Double(totalBytes))
    }

    /// The bytes this model still needs on disk, for the space check.
    func bytesNeeded(for model: String) -> Int64 {
        let size = model == AppPaths.defaultModel ? Self.defaultModelBytes : (totalBytes ?? 0)
        return max(0, size - Self.modelBytes(model)) + Self.extraBytes
    }

    static var freeBytes: Int64 {
        let values = try? AppPaths.home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    static var physicalMemory: UInt64 { ProcessInfo.processInfo.physicalMemory }

    // MARK: Run

    func start(model: String) {
        guard !isRunning else { return }
        guard let script = AppPaths.installScript else {
            phase = .failed("The installer is missing from the app. Download Kiku again."); return
        }
        self.model = model
        phase = .running
        step = nil
        totalBytes = model == AppPaths.defaultModel ? Self.defaultModelBytes : nil
        downloadedBytes = Self.modelBytes(model)
        bytesPerSecond = 0
        lastError = nil
        sawDone = false
        pending = ""

        AppPaths.ensure(AppPaths.logs)
        let logURL = AppPaths.logs.appending(path: "model-install.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let log = try? FileHandle(forWritingTo: logURL)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [script.path, "--model", model]
        var env = ProcessInfo.processInfo.environment
        env["KIKU_SUPPORT_DIR"] = AppPaths.support.path
        env["HF_HUB_DISABLE_PROGRESS_BARS"] = "1"
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = log
        out.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            try? log?.write(contentsOf: data)
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in self.receive(text) }
        }
        p.terminationHandler = { proc in
            out.fileHandleForReading.readabilityHandler = nil
            let status = proc.terminationStatus
            Task { @MainActor in self.finished(proc, status: status) }
        }
        do {
            try p.run()
        } catch {
            phase = .failed(error.localizedDescription); return
        }
        process = p
        startPolling()
    }

    /// Stops the download; starting again keeps the files that finished.
    func cancel() {
        guard let process, process.isRunning else { return }
        process.terminate()   // the script stops its own child processes on SIGTERM
    }

    private func receive(_ text: String) {
        pending += text
        while let newline = pending.firstIndex(of: "\n") {
            let line = String(pending[..<newline])
            pending.removeSubrange(...newline)
            if line.hasPrefix("STEP "), let s = Step(rawValue: String(line.dropFirst(5))) { step = s }
            else if line.hasPrefix("TOTAL "), let n = Int64(line.dropFirst(6)), n > 0 { totalBytes = n }
            else if line == "DONE" { sawDone = true }
            else if line.hasPrefix("ERROR ") { lastError = String(line.dropFirst(6)) }
        }
    }

    private func finished(_ proc: Process, status: Int32) {
        guard proc === process else { return }
        process = nil
        poller?.cancel()
        poller = nil
        bytesPerSecond = 0
        if status == 0 && sawDone {
            downloadedBytes = Self.modelBytes(model)
            phase = .done
            onFinished?()
        } else if proc.terminationReason == .uncaughtSignal || status == 143 {
            phase = .idle                      // cancelled
        } else {
            phase = .failed(lastError ?? "The installer stopped (code \(status)). See ~/Library/Logs/Kiku/model-install.log")
        }
    }

    private func startPolling() {
        poller?.cancel()
        let model = self.model
        poller = Task { [weak self] in
            var last = Self.modelBytes(model)
            var lastTime = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                let size = await Task.detached { Self.modelBytes(model) }.value
                guard let self, !Task.isCancelled else { return }
                let now = Date()
                let rate = Double(size - last) / max(0.1, now.timeIntervalSince(lastTime))
                self.downloadedBytes = size
                self.bytesPerSecond = self.bytesPerSecond == 0 ? rate : self.bytesPerSecond * 0.7 + rate * 0.3
                last = size
                lastTime = now
            }
        }
    }

    // MARK: Remove

    /// Deletes the model, Python and mlx-lm (everything the installer put in the support folder). Sessions stay.
    func removeAll() {
        cancel()
        let fm = FileManager.default
        for name in ["bin", "python", "venv", "uv-cache", "hf"] {
            try? fm.removeItem(at: AppPaths.support.appending(path: name))
        }
        phase = .idle
        step = nil
        downloadedBytes = 0
    }

    /// Bytes on disk used by the model, Python and mlx-lm.
    nonisolated static func installedBytes() -> Int64 {
        ["bin", "python", "venv", "uv-cache", "hf"].reduce(0) { $0 + folderSize(AppPaths.support.appending(path: $1)) }
    }

    // MARK: Helpers

    /// Bytes of one model on disk so far: its finished files (through the snapshot's links, since Hugging Face
    /// keeps large files in a shared store) plus the parts still downloading.
    nonisolated static func modelBytes(_ model: String) -> Int64 {
        let folder = AppPaths.modelFolder(model)
        let fm = FileManager.default
        var total: Int64 = 0
        var seen = Set<String>()
        if let links = fm.enumerator(at: folder.appending(path: "snapshots"), includingPropertiesForKeys: nil) {
            for case let link as URL in links {
                let target = link.resolvingSymlinksInPath()
                guard seen.insert(target.path).inserted,
                      let values = try? target.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true else { continue }
                total += Int64(values.fileSize ?? 0)
            }
        }
        for name in (try? fm.contentsOfDirectory(atPath: folder.appending(path: "blobs").path)) ?? [] where name.hasSuffix(".incomplete") {
            let size = (try? fm.attributesOfItem(atPath: folder.appending(path: "blobs/\(name)").path)[.size] as? Int64) ?? 0
            total += size
        }
        return total
    }

    /// Total size of the regular files in a folder (symbolic links aren't followed).
    nonisolated static func folderSize(_ url: URL) -> Int64 {
        guard let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])
        else { return 0 }
        var total: Int64 = 0
        for case let item as URL in items {
            guard let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }

    static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
