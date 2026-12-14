import Foundation

/// Every location the app reads or writes. Keep in sync with scripts/common.sh.
enum AppPaths {
    static let bundleID = "com.local.kiku"
    static let defaultModel = "mlx-community/Qwen3-30B-A3B-Instruct-2507-4bit"
    static let llmPort = 8765

    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    static var support: URL { home.appending(path: "Library/Application Support/Kiku", directoryHint: .isDirectory) }
    static var venvPython: URL { support.appending(path: "venv/bin/python") }
    static var huggingFaceHome: URL { support.appending(path: "hf", directoryHint: .isDirectory) }
    static var logs: URL { home.appending(path: "Library/Logs/Kiku", directoryHint: .isDirectory) }
    /// One JSON file per session (conversation + summary). The uninstaller asks before deleting it.
    static var sessions: URL { support.appending(path: "Sessions", directoryHint: .isDirectory) }

    static func ensure(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
}
