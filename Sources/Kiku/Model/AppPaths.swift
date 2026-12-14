import Foundation

/// Every location the app reads or writes. Keep in sync with scripts/common.sh.
enum AppPaths {
    static let bundleID = "com.local.kiku"
    static let defaultModel = "mlx-community/Qwen3-30B-A3B-Instruct-2507-4bit"
    static let llmPort = 8765

    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    /// `KIKU_SUPPORT_DIR` overrides it, for tests.
    static var support: URL {
        if let dir = ProcessInfo.processInfo.environment["KIKU_SUPPORT_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        return home.appending(path: "Library/Application Support/Kiku", directoryHint: .isDirectory)
    }
    static var venvPython: URL { support.appending(path: "venv/bin/python") }
    static var huggingFaceHome: URL { support.appending(path: "hf", directoryHint: .isDirectory) }
    /// Where Hugging Face keeps one model, e.g. hf/hub/models--mlx-community--Qwen3-…
    static func modelFolder(_ model: String) -> URL {
        huggingFaceHome.appending(path: "hub/models--" + model.replacingOccurrences(of: "/", with: "--"), directoryHint: .isDirectory)
    }
    /// The installer script inside the app (shared with scripts/setup.sh).
    static var installScript: URL? { Bundle.main.url(forResource: "install-model", withExtension: "sh") }
    static var logs: URL {
        if ProcessInfo.processInfo.environment["KIKU_SUPPORT_DIR"] != nil { return support.appending(path: "Logs") }
        return home.appending(path: "Library/Logs/Kiku", directoryHint: .isDirectory)
    }
    /// One JSON file per session (conversation + summary). The uninstaller asks before deleting it.
    static var sessions: URL { support.appending(path: "Sessions", directoryHint: .isDirectory) }

    static func ensure(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
}
