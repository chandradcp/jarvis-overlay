import AppKit
import ApplicationServices
import CoreGraphics
import JarvisCore

struct DesktopAppTarget: Sendable {
    var id: String
    var bundleIdentifier: String
    var displayName: String
}

enum DesktopApps {
    static let all: [DesktopAppTarget] = [
        DesktopAppTarget(id: "claude-desktop", bundleIdentifier: "com.anthropic.claudefordesktop", displayName: "Claude Desktop"),
        DesktopAppTarget(id: "codex-desktop", bundleIdentifier: "com.openai.codex", displayName: "Codex"),
        DesktopAppTarget(id: "cursor", bundleIdentifier: "com.todesktop.230313mzl4w4u92", displayName: "Cursor"),
    ]
}

enum AXErrorSwift: Error, LocalizedError {
    case noApp(String)
    case noField
    case denied
    var errorDescription: String? {
        switch self {
        case .noApp(let id): return "app not running: \(id)"
        case .noField: return "no AXTextArea found"
        case .denied: return "AX set value denied"
        }
    }
}

struct AXAppDriver: HarnessDriver {
    var target: DesktopAppTarget
    var id: String { target.id }
    var capabilities: HarnessCaps { .gui }

    func send(_ prompt: String, session: HarnessSession?) async throws -> any HarnessRun {
        _ = session
        let (stream, continuation) = AsyncStream.makeStream(of: HarnessEvent.self)
        let work = Task {
            do {
                let pid = try AXAppDriver.pid(for: target.bundleIdentifier)
                let app = AXAppDriver.appElement(pid: pid)
                guard let field = AXAppDriver.findTextArea(app) else {
                    throw AXErrorSwift.noField
                }
                try Task.checkCancellation()
                let before = AXAppDriver.stringValue(field) ?? ""
                try AXAppDriver.setValue(field, prompt)
                AXAppDriver.pressReturn(pid: pid)
                continuation.yield(.text("sent to \(target.displayName)\n"))
                let reply = await AXAppDriver.waitForReply(app: app, previous: before)
                continuation.yield(.result(reply))
            } catch is CancellationError {
            } catch {
                continuation.yield(.error(error.localizedDescription))
            }
            continuation.finish()
        }
        return StreamHarnessRun(events: stream, onCancel: {
            work.cancel()
            continuation.finish()
        })
    }

    static func pid(for bundleID: String) throws -> pid_t {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        guard let app = apps.first, app.processIdentifier != 0 else {
            throw AXErrorSwift.noApp(bundleID)
        }
        return app.processIdentifier
    }

    static func enableManualAccessibility(_ app: AXUIElement) {
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    /// Every AX read below is synchronous, so an unresponsive target would otherwise block the
    /// caller for the default six seconds per attribute. The timeout covers child elements too.
    static func appElement(pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(app, 2)
        enableManualAccessibility(app)
        return app
    }

    static let treeNodeLimit = 160
    static let visitBudget = 4_000

    static func findTextArea(_ root: AXUIElement) -> AXUIElement? {
        var budget = visitBudget
        return findTextArea(root, depth: 0, budget: &budget)
    }

    private static func findTextArea(_ root: AXUIElement, depth: Int, budget: inout Int) -> AXUIElement? {
        if depth > 18 || budget <= 0 { return nil }
        budget -= 1
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(root, kAXRoleAttribute as CFString, &role)
        let roleName = role as? String ?? ""
        if roleName == (kAXTextAreaRole as String) || roleName == "AXTextArea" {
            var enabled: CFTypeRef?
            AXUIElementCopyAttributeValue(root, kAXEnabledAttribute as CFString, &enabled)
            if (enabled as? Bool) != false { return root }
        }
        var children: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(root, kAXChildrenAttribute as CFString, &children)
        if status == .success, let array = children as? [AXUIElement] {
            for child in array.reversed() {
                if let found = findTextArea(child, depth: depth + 1, budget: &budget) { return found }
            }
        }
        return nil
    }

    static func setValue(_ element: AXUIElement, _ text: String) throws {
        let status = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, text as CFString)
        if status == .success { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        press(virtualKey: 9, flags: .maskCommand, pid: pid) // V
        if status != .success {
            DiagnosticBridge.log("ax", "set value status \(status.rawValue); used clipboard fallback")
        }
    }

    static func stringValue(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value)
        return value as? String
    }

    static func pressReturn(pid: pid_t) {
        press(virtualKey: 36, flags: [], pid: pid)
    }

    static func press(virtualKey: CGKeyCode, flags: CGEventFlags, pid: pid_t) {
        let source = CGEventSource(stateID: .hidSystemState)
        if let down = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: true) {
            down.flags = flags
            down.postToPid(pid)
        }
        if let up = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: false) {
            up.flags = flags
            up.postToPid(pid)
        }
    }

    static func dumpTree(_ root: AXUIElement, depth: Int = 0, limit: Int = treeNodeLimit, count: inout Int) -> String {
        if count >= limit || depth > 12 { return "" }
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(root, kAXRoleAttribute as CFString, &role)
        let roleName = role as? String ?? ""
        if roleName == (kAXMenuBarRole as String) || roleName == "AXMenuBar" { return "" }
        var title: CFTypeRef?
        AXUIElementCopyAttributeValue(root, kAXTitleAttribute as CFString, &title)
        var identifier: CFTypeRef?
        AXUIElementCopyAttributeValue(root, kAXIdentifierAttribute as CFString, &identifier)
        count += 1
        let indent = String(repeating: "  ", count: depth)
        var line = "\(indent)#\(count) \(roleName.isEmpty ? "?" : roleName) \(title as? String ?? "") \(identifier as? String ?? "")\n"
        var children: CFTypeRef?
        if AXUIElementCopyAttributeValue(root, kAXChildrenAttribute as CFString, &children) == .success,
           let array = children as? [AXUIElement] {
            for child in array {
                line += dumpTree(child, depth: depth + 1, limit: limit, count: &count)
            }
        }
        return line
    }

    static func waitForReply(app: AXUIElement, previous: String, timeout: TimeInterval = 90) async -> String {
        let deadline = Date().addingTimeInterval(timeout)
        var last = snapshotText(app)
        var stable = 0
        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(800))
            if Task.isCancelled { return last }
            let now = snapshotText(app)
            if now.count > last.count + 20 || now != previous {
                if now == last {
                    stable += 1
                } else {
                    stable = 0
                    last = now
                }
                if stable >= 3 { return now }
            }
        }
        return last
    }

    static func snapshotText(_ root: AXUIElement) -> String {
        let start = focusedWindow(of: root) ?? root
        var texts: [String] = []
        var budget = visitBudget
        collectUseful(start, into: &texts, depth: 0, budget: &budget)
        var seen = Set<String>()
        let unique = texts.filter { seen.insert($0).inserted }
        return unique.prefix(80).joined(separator: "\n")
    }

    static func focusedWindow(of root: AXUIElement) -> AXUIElement? {
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXFocusedWindowAttribute as CFString, &focused) == .success,
              let focused
        else { return nil }
        return unsafeBitCast(focused, to: AXUIElement.self)
    }

    private static func collectUseful(_ element: AXUIElement, into texts: inout [String], depth: Int, budget: inout Int) {
        if depth > 18 || texts.count > 80 || budget <= 0 { return }
        budget -= 1
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        let roleName = role as? String ?? ""
        if roleName == (kAXMenuBarRole as String) || roleName == "AXMenuBar" { return }
        let bits = [
            stringValue(element),
            stringAttr(element, kAXTitleAttribute as CFString),
            stringAttr(element, kAXDescriptionAttribute as CFString),
        ].compactMap { $0 }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.count > 1 }
        if !bits.isEmpty {
            let label = bits.first ?? ""
            if !label.hasPrefix("this button also has an action") {
                texts.append(label)
            }
        }
        var children: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success,
           let array = children as? [AXUIElement] {
            for child in array { collectUseful(child, into: &texts, depth: depth + 1, budget: &budget) }
        }
    }

    private static func stringAttr(_ element: AXUIElement, _ name: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name, &value) == .success else { return nil }
        return value as? String
    }

    private static func collectText(_ element: AXUIElement, into texts: inout [String], depth: Int, budget: inout Int) {
        collectUseful(element, into: &texts, depth: depth, budget: &budget)
    }
}

struct AXDesktopAutomation: DesktopAutomation {
    func capture() async throws -> String {
        try await ScreenDriver().ocrMainDisplay()
    }

    func tree(app query: String?) async throws -> String {
        if !AXIsProcessTrusted() {
            await MainActor.run {
                let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
                PermissionMonitor.openSettings(.accessibility)
            }
            return """
            computer use blocked: Accessibility is off for Jarvis.
            System Settings → Privacy & Security → Accessibility → enable Jarvis, then ask again.
            Screen Recording is separate (for OCR) and is also currently unused until granted.
            """
        }
        guard let running = Self.resolve(query) else {
            return "app not running: \(query ?? "frontmost")"
        }
        let header = "\(running.localizedName ?? "?") pid=\(running.processIdentifier) bundle=\(running.bundleIdentifier ?? "?")"
        return try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                let pid = running.processIdentifier
                return await Task.detached {
                    let element = AXAppDriver.appElement(pid: pid)
                    var role: CFTypeRef?
                    let roleStatus = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
                    if roleStatus != .success {
                        return """
                        \(header)
                        Accessibility API returned status \(roleStatus.rawValue) (no AXApplication role).
                        Jarvis may need a fresh Accessibility grant after being re-signed. Toggle Jarvis off/on in Privacy → Accessibility.
                        """
                    }
                    var count = 0
                    let tree = AXAppDriver.dumpTree(element, count: &count)
                    let text = AXAppDriver.snapshotText(element)
                    return [
                        header,
                        "Visible UI:",
                        text.isEmpty ? "(none — Electron chat text may need Screen Recording OCR)" : text,
                        "AX tree:",
                        tree.isEmpty ? "(empty)" : tree,
                    ].joined(separator: "\n")
                }.value
            }
            group.addTask {
                try await Task.sleep(for: .seconds(8))
                throw OllamaError("ui_tree timed out after 8s for \(header)")
            }
            let first = try await group.next()!
            group.cancelAll()
            return first
        }
    }

    func click(elementID: String) async throws -> String {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            return "no app"
        }
        let root = AXAppDriver.appElement(pid: pid)
        guard let match = find(root, id: elementID) else {
            return "element not found"
        }
        let status = AXUIElementPerformAction(match, kAXPressAction as CFString)
        if status != .success {
            return "press failed on \(elementID) (\(status.rawValue))"
        }
        return "clicked \(elementID)"
    }

    func type(text: String) async throws -> String {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            return "no app"
        }
        let app = AXAppDriver.appElement(pid: pid)
        if let field = AXAppDriver.findTextArea(app) {
            try AXAppDriver.setValue(field, text)
            return "typed into text area"
        }
        return "no text area"
    }

    private static func resolve(_ query: String?) -> NSRunningApplication? {
        let skip = { (app: NSRunningApplication) -> Bool in
            app.bundleIdentifier == "com.jarvis.app" || app.processIdentifier == 0
        }
        if let query {
            let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if !needle.isEmpty {
                if let exact = NSRunningApplication.runningApplications(withBundleIdentifier: needle).first, !skip(exact) {
                    return exact
                }
                let lower = needle.lowercased()
                if let target = DesktopApps.all.first(where: {
                    $0.id.lowercased() == lower
                        || $0.bundleIdentifier.lowercased() == lower
                        || $0.displayName.lowercased().contains(lower)
                        || lower.contains($0.displayName.lowercased())
                }) {
                    if let match = NSRunningApplication.runningApplications(withBundleIdentifier: target.bundleIdentifier).first {
                        return match
                    }
                }
                let named = NSWorkspace.shared.runningApplications.first { app in
                    guard !skip(app) else { return false }
                    let name = app.localizedName?.lowercased() ?? ""
                    let bundle = app.bundleIdentifier?.lowercased() ?? ""
                    return name == lower || name.contains(lower) || bundle.contains(lower)
                }
                if let named { return named }
            }
        }
        return NSWorkspace.shared.runningApplications.first { $0.isActive && !skip($0) }
            ?? NSWorkspace.shared.frontmostApplication.flatMap { skip($0) ? nil : $0 }
    }

    private func find(_ root: AXUIElement, id: String) -> AXUIElement? {
        if id.hasPrefix("#"), let ordinal = Int(id.dropFirst()), ordinal > 0 {
            var visited = 0
            if let node = nodeAt(root, ordinal: ordinal, visited: &visited, depth: 0) { return node }
        }
        var budget = AXAppDriver.visitBudget
        return findIdentifier(root, id: id, depth: 0, budget: &budget)
    }

    /// `#n` ids come from `AXAppDriver.dumpTree`, which numbers nodes in pre-order across the
    /// whole tree, so resolving them has to walk in exactly the same order.
    private func nodeAt(_ element: AXUIElement, ordinal: Int, visited: inout Int, depth: Int) -> AXUIElement? {
        if visited >= AXAppDriver.treeNodeLimit || depth > 12 { return nil }
        visited += 1
        if visited == ordinal { return element }
        var children: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success,
           let array = children as? [AXUIElement] {
            for child in array {
                if let found = nodeAt(child, ordinal: ordinal, visited: &visited, depth: depth + 1) { return found }
            }
        }
        return nil
    }

    private func findIdentifier(_ element: AXUIElement, id: String, depth: Int, budget: inout Int) -> AXUIElement? {
        if depth > 16 || budget <= 0 { return nil }
        budget -= 1
        var identifier: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXIdentifierAttribute as CFString, &identifier)
        if let value = identifier as? String, value == id || "#\(value)" == id { return element }
        var children: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success,
           let array = children as? [AXUIElement] {
            for child in array {
                if let found = findIdentifier(child, id: id, depth: depth + 1, budget: &budget) { return found }
            }
        }
        return nil
    }
}
