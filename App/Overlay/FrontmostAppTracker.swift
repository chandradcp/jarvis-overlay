import AppKit
import ApplicationServices
import CoreGraphics
import Darwin

final class FrontmostAppTracker: @unchecked Sendable {
    private(set) var bundleIdentifier: String?
    private(set) var name: String?
    private(set) var url: URL?
    private(set) var processIdentifier: pid_t = 0
    private var observer: NSObjectProtocol?
    private var lastProjectByBundle: [String: String] = [:]

    init() {
        capture(NSWorkspace.shared.frontmostApplication)
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor in
                self?.capture(app)
            }
        }
    }

    deinit {
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    func restore() {
        guard let bundleIdentifier else { return }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
        running.first?.activate(options: [.activateIgnoringOtherApps])
    }

    private func capture(_ app: NSRunningApplication?) {
        guard let app, app.bundleIdentifier != "com.jarvis.app" else { return }
        bundleIdentifier = app.bundleIdentifier
        name = app.localizedName
        url = app.bundleURL
        processIdentifier = app.processIdentifier
        if let bundle = bundleIdentifier, let path = inferredWorkingDirectory(), path != NSHomeDirectory() {
            lastProjectByBundle[bundle] = path
        }
    }

    /// Best-effort project folder for the last non-Jarvis app. Falls back to home.
    func inferredWorkingDirectory() -> String? {
        let home = NSHomeDirectory()
        let pid = processIdentifier
        let bundle = bundleIdentifier

        if pid != 0, let document = Self.axDocumentPath(pid: pid) {
            let folder = Self.directory(forDocument: document)
            if let root = Self.projectRoot(from: folder) { return remember(root, bundle: bundle) }
            if !Self.isBoring(folder) { return remember(folder, bundle: bundle) }
        }

        if pid != 0, let cwd = Self.processCWD(pid: pid), !Self.isBoring(cwd) {
            if let root = Self.projectRoot(from: cwd) { return remember(root, bundle: bundle) }
            if Self.isTerminal(bundle) { return remember(cwd, bundle: bundle) }
        }

        if let bundle, let editor = Self.editorSupportFolder(for: bundle),
           let workspace = Self.latestEditorWorkspace(appSupportName: editor)
        {
            if let root = Self.projectRoot(from: workspace) { return remember(root, bundle: bundle) }
            if !Self.isBoring(workspace) { return remember(workspace, bundle: bundle) }
        }

        if pid != 0, let named = Self.directoryMatchingWindowTitle(pid: pid) {
            if let root = Self.projectRoot(from: named) { return remember(root, bundle: bundle) }
            if !Self.isBoring(named) { return remember(named, bundle: bundle) }
        }

        if let bundle, let cached = lastProjectByBundle[bundle], FileManager.default.fileExists(atPath: cached) {
            return cached
        }
        return home
    }

    private func remember(_ path: String, bundle: String?) -> String {
        if let bundle { lastProjectByBundle[bundle] = path }
        return path
    }

    var workingDirectoryHint: String? { inferredWorkingDirectory() }

    private static let terminalBundles: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "net.kovidgoyal.kitty",
        "com.github.wez.wezterm",
        "dev.warp.Warp-Stable",
        "com.mitchellh.ghostty",
    ]

    private static let editorSupport: [String: String] = [
        "com.todesktop.230313mzl4w4u92": "Cursor",
        "com.microsoft.VSCode": "Code",
        "com.microsoft.VSCodeInsiders": "Code - Insiders",
        "dev.windsurf.ide": "Windsurf",
    ]

    private static func isTerminal(_ bundle: String?) -> Bool {
        guard let bundle else { return false }
        return terminalBundles.contains(bundle)
    }

    private static func editorSupportFolder(for bundle: String) -> String? {
        editorSupport[bundle]
    }

    private static func isBoring(_ path: String) -> Bool {
        let p = (path as NSString).standardizingPath
        if p == "/" || p.isEmpty { return true }
        let blocked = ["/System", "/usr", "/bin", "/sbin", "/private", "/Library", "/opt/homebrew", "/Applications", "/Volumes"]
        if blocked.contains(where: { p == $0 || p.hasPrefix($0 + "/") }) {
            if p.hasPrefix("/Volumes/"), p.split(separator: "/").count > 2 { return false }
            if p.hasPrefix("/opt/homebrew") || !p.hasPrefix("/Volumes/") { return true }
        }
        if p.contains(".app/") { return true }
        return false
    }

    private static func directory(forDocument path: String) -> String {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
            return path
        }
        return URL(fileURLWithPath: path).deletingLastPathComponent().path
    }

    private static func looksLikeProject(_ url: URL) -> Bool {
        let fm = FileManager.default
        let names = [
            ".git", ".hg", "Package.swift", "package.json", "Cargo.toml", "go.mod",
            "pyproject.toml", "Makefile", "Gemfile", "composer.json", "build.gradle",
        ]
        if names.contains(where: { fm.fileExists(atPath: url.appendingPathComponent($0).path) }) {
            return true
        }
        let items = (try? fm.contentsOfDirectory(atPath: url.path)) ?? []
        return items.contains { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") }
    }

    static func projectRoot(from path: String) -> String? {
        var url = URL(fileURLWithPath: path).standardizedFileURL
        for _ in 0..<14 {
            if looksLikeProject(url) { return url.path }
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        return nil
    }

    private static func processCWD(pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        let written = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size)
        guard written == size else { return nil }
        return withUnsafePointer(to: info.pvi_cdir.vip_path) { tuplePtr in
            tuplePtr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { chars in
                let path = String(cString: chars)
                return path.isEmpty ? nil : path
            }
        }
    }

    private static func axDocumentPath(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        var windowRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &windowRef) == .success,
              let windowRef
        else { return nil }
        let window = unsafeBitCast(windowRef, to: AXUIElement.self)
        var documentRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXDocumentAttribute as CFString, &documentRef) == .success,
              let raw = documentRef as? String, !raw.isEmpty
        else { return nil }
        if let url = URL(string: raw), url.isFileURL { return url.path }
        if raw.hasPrefix("/") { return raw }
        return nil
    }

    private static func latestEditorWorkspace(appSupportName: String) -> String? {
        let root = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/\(appSupportName)/User/workspaceStorage")
        guard let dirs = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        let newest = dirs.max { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da < db
        }
        guard let data = newest.map({ $0.appendingPathComponent("workspace.json") }).flatMap({ try? Data(contentsOf: $0) }),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        if let folder = object["folder"] as? String {
            return Self.path(fromEditorURI: folder)
        }
        if let workspace = object["workspace"] as? String, let url = URL(string: workspace) {
            return url.deletingLastPathComponent().path
        }
        return nil
    }

    private static func path(fromEditorURI uri: String) -> String {
        if let url = URL(string: uri), url.isFileURL { return url.path }
        return uri.replacingOccurrences(of: "file://", with: "").removingPercentEncoding ?? uri
    }

    private static func directoryMatchingWindowTitle(pid: pid_t) -> String? {
        let titles = windowTitles(pid: pid)
        let names = titles.flatMap { title -> [String] in
            let parts = title
                .components(separatedBy: CharacterSet(charactersIn: "—–-"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0.count >= 2 }
            return Array(parts.suffix(2))
        }
        for name in names {
            if name.hasSuffix(".swift") || name.contains(".") { continue }
            let home = URL(fileURLWithPath: NSHomeDirectory())
            let candidates = [
                home.appendingPathComponent(name),
                home.appendingPathComponent("Developer").appendingPathComponent(name),
                home.appendingPathComponent("Documents").appendingPathComponent(name),
                home.appendingPathComponent("Projects").appendingPathComponent(name),
            ]
            if let hit = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                return hit.path
            }
        }
        return nil
    }

    private static func windowTitles(pid: pid_t) -> [String] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { window in
            let owner = window[kCGWindowOwnerPID as String] as? pid_t
            guard owner == pid else { return nil }
            let title = window[kCGWindowName as String] as? String
            return title.flatMap { $0.isEmpty ? nil : $0 }
        }
    }
}
