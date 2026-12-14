import Foundation

/// Runs `mlx_lm.server` from the private venv as a child process on 127.0.0.1.
@MainActor
final class LLMServer {
    enum State: Equatable {
        case off, notInstalled, starting, ready
        case failed(String)
    }

    private(set) var state: State = .off
    private var process: Process?
    private(set) var model: String = AppPaths.defaultModel

    nonisolated static var baseURL: URL { URL(string: "http://127.0.0.1:\(AppPaths.llmPort)")! }

    static var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: AppPaths.venvPython.path) }

    /// Python and mlx-lm are there and the model finished downloading (it has a config and no partial files).
    static func isInstalled(model: String) -> Bool {
        guard isInstalled else { return false }
        let folder = AppPaths.modelFolder(model)
        let fm = FileManager.default
        guard let snapshots = try? fm.contentsOfDirectory(atPath: folder.appending(path: "snapshots").path),
              snapshots.contains(where: { fm.fileExists(atPath: folder.appending(path: "snapshots/\($0)/config.json").path) })
        else { return false }
        let blobs = (try? fm.contentsOfDirectory(atPath: folder.appending(path: "blobs").path)) ?? []
        return !blobs.contains { $0.hasSuffix(".incomplete") }
    }

    /// Kills a server left behind by an earlier crash of this app.
    static func killOrphans() {
        let pkill = Process()
        pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        pkill.arguments = ["-f", "\(AppPaths.support.path)/venv/bin/python -m mlx_lm.server"]
        try? pkill.run()
        pkill.waitUntilExit()
    }

    func start(model: String, onChange: @escaping (State) -> Void) {
        stop()
        self.model = model
        guard Self.isInstalled(model: model) else {
            state = .notInstalled; onChange(state); return
        }
        Self.killOrphans()

        AppPaths.ensure(AppPaths.logs)
        let logURL = AppPaths.logs.appending(path: "llm-server.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let log = try? FileHandle(forWritingTo: logURL)

        let p = Process()
        p.executableURL = AppPaths.venvPython
        p.arguments = ["-m", "mlx_lm.server", "--model", model,
                       "--host", "127.0.0.1", "--port", String(AppPaths.llmPort)]
        var env = ProcessInfo.processInfo.environment
        env["HF_HOME"] = AppPaths.huggingFaceHome.path
        env["HF_HUB_OFFLINE"] = "1"          // never download at run time; setup.sh does that
        env["HF_HUB_DISABLE_TELEMETRY"] = "1"
        p.environment = env
        p.standardOutput = log
        p.standardError = log
        p.terminationHandler = { [weak self] proc in
            Task { @MainActor in
                guard let self, self.process === proc else { return }
                self.process = nil
                self.state = .failed("LLM server exited (code \(proc.terminationStatus)). See ~/Library/Logs/Kiku/llm-server.log")
                onChange(self.state)
            }
        }
        do {
            try p.run()
        } catch {
            state = .failed(error.localizedDescription); onChange(state); return
        }
        process = p
        state = .starting
        onChange(state)

        Task {
            let ready = await waitUntilReady(timeout: 300)
            guard self.process === p else { return }
            if ready {
                await self.warmUp()
                self.state = .ready
            } else {
                self.state = .failed("LLM server didn't start. See ~/Library/Logs/Kiku/llm-server.log")
            }
            onChange(self.state)
        }
    }

    func stop() {
        if let process, process.isRunning {
            process.terminationHandler = nil
            process.terminate()
        }
        process = nil
        state = .off
    }

    private func waitUntilReady(timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        let url = Self.baseURL.appending(path: "v1/models")
        while Date() < deadline {
            if process?.isRunning != true { return false }
            if let (_, response) = try? await URLSession.shared.data(from: url),
               (response as? HTTPURLResponse)?.statusCode == 200 {
                return true
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return false
    }

    /// The first request loads the weights onto the GPU; do it before the user is waiting.
    private func warmUp() async {
        _ = try? await LLMTranslator(model: model, pair: .default).translate(
            original: "こんにちは", context: [], glossary: "", onPartial: { _ in })
    }
}
