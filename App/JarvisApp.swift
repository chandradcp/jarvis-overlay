import AppKit
import SwiftUI
import UserNotifications
import JarvisCore

@main
struct JarvisApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        MenuBarExtra("Jarvis", systemImage: "circle.hexagonpath.fill") {
            Button("Show panel") { appDelegate.controller.state.expand() }
            Button(appDelegate.controller.state.speechMuted ? "Unmute speaker" : "Mute speaker") {
                appDelegate.controller.state.toggleMute()
            }
            Button("Stop") { appDelegate.controller.state.stop() }
            Divider()
            Button("Settings…") { appDelegate.controller.state.openSettings() }
            Button("Diagnostics…") { appDelegate.controller.state.openDiagnostics() }
            Divider()
            Button("Quit Jarvis") { NSApplication.shared.terminate(nil) }
        }
        Settings {
            SettingsView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller = OverlayController()
    private var onboarding: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        KeychainStore.warm()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        controller.start()
        if !AppSettings.shared.didOnboard {
            showOnboarding()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        controller.state.expand()
        return false
    }

    private func showOnboarding() {
        let view = PermissionOnboardingView { [weak self] in
            AppSettings.shared.didOnboard = true
            self?.onboarding?.close()
            self?.onboarding = nil
        }
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.title = "J.A.R.V.I.S"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        onboarding = window
    }
}
