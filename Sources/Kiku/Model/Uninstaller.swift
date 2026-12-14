import AppKit
import Foundation

/// Removes Kiku from inside the app, for people who installed it from the DMG and have no scripts.
/// Does what scripts/uninstall.sh does: everything Kiku created, and the user's sessions only if asked.
@MainActor
enum Uninstaller {
    struct Item: Identifiable {
        let url: URL
        let bytes: Int64
        var id: URL { url }
    }

    /// With KIKU_SUPPORT_DIR set (tests), only that folder is touched: never the real settings, caches or app.
    static var isTestRun: Bool { ProcessInfo.processInfo.environment["KIKU_SUPPORT_DIR"] != nil }

    /// What will be deleted (sessions excluded), with sizes.
    static func items() -> [Item] {
        let fm = FileManager.default
        var urls = ((try? fm.contentsOfDirectory(at: AppPaths.support, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent != "Sessions" && $0.lastPathComponent != ".DS_Store" }
        if !isTestRun {
            let id = AppPaths.bundleID
            let library = AppPaths.home.appending(path: "Library")
            urls += [
                AppPaths.logs,
                library.appending(path: "Caches/\(id)"),
                library.appending(path: "HTTPStorages/\(id)"),
                library.appending(path: "HTTPStorages/\(id).binarycookies"),
                library.appending(path: "Saved Application State/\(id).savedState"),
                library.appending(path: "WebKit/\(id)"),
            ]
            if let cache = darwinDir(_CS_DARWIN_USER_CACHE_DIR) { urls.append(cache.appending(path: id)) }   // Metal shader cache
            if let temp = darwinDir(_CS_DARWIN_USER_TEMP_DIR) { urls.append(temp.appending(path: id)) }
        }
        return urls.filter { fm.fileExists(atPath: $0.path) }
            .map { Item(url: $0, bytes: ModelInstaller.folderSize($0) + fileSize($0)) }
    }

    static var sessionCount: Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: AppPaths.sessions.path)) ?? []).filter { $0.hasSuffix(".json") }.count
    }

    /// The running app, if it can be moved to the Trash (not when it runs from the disk image).
    static var appToTrash: URL? {
        let url = Bundle.main.bundleURL
        guard url.pathExtension == "app", !url.path.hasPrefix("/Volumes/"),
              FileManager.default.isWritableFile(atPath: url.deletingLastPathComponent().path) else { return nil }
        return url
    }

    /// Deletes everything, moves the app to the Trash, and quits. Settings and permissions are cleared by a small
    /// script that runs right after the app has quit (so the app can't write its settings back on the way out).
    static func run(deleteSessions: Bool) async {
        let engine = Engine.shared
        if engine.isRunning { engine.toggle() }
        engine.shutdown()
        if !isTestRun { _ = await Transcriber.releaseAssets() }

        let fm = FileManager.default
        for item in items() { try? fm.removeItem(at: item.url) }
        if deleteSessions { try? fm.removeItem(at: AppPaths.sessions) }
        try? fm.removeItem(at: AppPaths.support.appending(path: ".DS_Store"))
        // Remove the support folder itself only once it's empty (it still holds the sessions when they're kept).
        if (try? fm.contentsOfDirectory(atPath: AppPaths.support.path))?.isEmpty == true {
            try? fm.removeItem(at: AppPaths.support)
        }

        if !isTestRun {
            let id = AppPaths.bundleID
            let script = """
            sleep 2
            defaults delete \(id) >/dev/null 2>&1
            rm -f "$HOME/Library/Preferences/\(id).plist"
            tccutil reset All \(id) >/dev/null 2>&1
            """
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", script]
            try? p.run()
            if let app = appToTrash { try? await NSWorkspace.shared.recycle([app]) }
        }
        engine.installer.showSheet = false
        for window in NSApp.windows { if let sheet = window.attachedSheet { window.endSheet(sheet) } }
        NSApp.terminate(nil)
        try? await Task.sleep(for: .seconds(3))
        exit(0)   // if something still held the app open
    }

    private static func darwinDir(_ name: Int32) -> URL? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(name, &buffer, buffer.count) > 0 else { return nil }
        return URL(fileURLWithPath: String(cString: buffer), isDirectory: true)
    }

    private static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }
}
