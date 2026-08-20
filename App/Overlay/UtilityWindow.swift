import AppKit
import SwiftUI

/// Regular closable windows. Sheets on the floating `NSPanel` stay stuck at status-bar level
/// and never receive a close click.
@MainActor
final class UtilityWindowPresenter: NSObject, NSWindowDelegate {
    static let shared = UtilityWindowPresenter()

    private var windows: [String: NSWindow] = [:]

    var hasVisibleWindow: Bool {
        windows.values.contains { $0.isVisible }
    }

    func show<Content: View>(id: String, title: String, size: NSSize, content: Content) {
        if let existing = windows[id] {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let hosting = NSHostingController(rootView: content)
        let window = NSWindow(contentViewController: hosting)
        window.title = title
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.setContentSize(size)
        window.center()
        window.delegate = self
        window.identifier = NSUserInterfaceItemIdentifier(id)
        windows[id] = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close(id: String) {
        windows[id]?.orderOut(nil)
        windows[id]?.close()
        windows[id] = nil
    }

    func closeAll() {
        for id in windows.keys {
            close(id: id)
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let id = window.identifier?.rawValue
        else { return }
        windows[id] = nil
    }
}
