import AppKit
import QuartzCore
import SwiftUI

final class JarvisPanel: NSPanel {
    var allowKey = false
    override var canBecomeKey: Bool { allowKey }
    override var canBecomeMain: Bool { false }
}

/// A content view that owns the window size makes `NSHostingView` resize the panel from
/// inside AppKit's own layout pass, which throws (`_postWindowNeedsLayout`) and aborts.
/// The panel drives its frame itself, so SwiftUI lives in a plain container instead.
private final class OverlayContainerView: NSView {
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }
}

@MainActor
final class OverlayPanelController {
    let panel: JarvisPanel
    private var hosting: NSHostingView<OverlayRootView>?
    private weak var state: OverlayState?
    /// NSEvent monitors are `Any` and not Sendable; a helper owns them so `deinit` can
    /// remove them without touching MainActor-isolated storage.
    private let hotZone = HotZoneMonitors()

    init(state: OverlayState) {
        self.state = state
        let panel = JarvisPanel(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = false
        panel.alphaValue = 1
        self.panel = panel

        let bounds = NSRect(
            origin: .zero,
            size: NSSize(width: JarvisTheme.expandedWidth, height: JarvisTheme.expandedHeight)
        )
        let container = OverlayContainerView(frame: bounds)
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor
        container.layer?.masksToBounds = true
        container.autoresizingMask = [.width, .height]
        panel.contentView = container

        let hosting = NSHostingView(rootView: OverlayRootView(state: state))
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        container.addSubview(hosting)
        self.hosting = hosting
        installHotZone()
    }

    func applyMode() {
        guard let state, let screen = placementScreen() else { return }
        let target = frame(for: state.mode, in: screen.visibleFrame)
        switch state.mode {
        case .hidden:
            panel.allowKey = false
            fadeOutThenHide()
        case .pill:
            panel.allowKey = false
            present(target: target, makeKey: false)
        case .expanded:
            panel.allowKey = true
            present(target: target, makeKey: true)
        }
    }

    private func present(target: NSRect, makeKey: Bool) {
        let wasVisible = panel.isVisible && panel.alphaValue > 0.05
        if !wasVisible {
            panel.alphaValue = 0
            panel.setFrame(target, display: true)
            panel.orderFrontRegardless()
            if makeKey { panel.makeKeyAndOrderFront(nil) }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
            return
        }
        animateFrame(to: target)
        panel.orderFrontRegardless()
        if makeKey { panel.makeKeyAndOrderFront(nil) }
    }

    private func fadeOutThenHide() {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.state?.mode == .hidden else { return }
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1
            }
        })
    }

    private func animateFrame(to frame: NSRect) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.32
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.86, 0.24, 1)
            context.allowsImplicitAnimation = true
            panel.animator().setFrame(frame, display: true)
        }
    }

    private func frame(for mode: OverlayState.Mode, in visible: NSRect) -> NSRect {
        let size: NSSize
        switch mode {
        case .hidden, .pill:
            size = NSSize(width: JarvisTheme.pillWidth, height: JarvisTheme.pillHeight)
        case .expanded:
            size = NSSize(
                width: JarvisTheme.expandedWidth,
                height: min(JarvisTheme.expandedHeight, visible.height * 0.72)
            )
        }
        return NSRect(
            x: visible.midX - size.width / 2,
            y: visible.minY + JarvisTheme.bottomMargin,
            width: size.width,
            height: size.height
        )
    }

    private func placementScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) { return screen }
        if let screen = NSScreen.screens.first(where: { $0.frame.intersects(panel.frame) }) { return screen }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func installHotZone() {
        hotZone.global = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            let mouse = NSEvent.mouseLocation
            guard OverlayPanelController.bottomStripContains(mouse) else { return }
            Task { @MainActor in
                self?.revealIfHidden(at: mouse)
            }
        }
        hotZone.local = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            self?.revealIfHidden(at: NSEvent.mouseLocation)
            return event
        }
    }

    private static func bottomStripContains(_ mouse: NSPoint) -> Bool {
        NSScreen.screens.contains { screen in
            NSRect(x: screen.frame.minX, y: screen.frame.minY, width: screen.frame.width, height: 12)
                .contains(mouse)
        }
    }

    private func revealIfHidden(at mouse: NSPoint) {
        guard let state, state.mode == .hidden else { return }
        guard Self.bottomStripContains(mouse) else { return }
        state.mode = .pill
        applyMode()
    }
}

/// Owns global/local mouse monitors so they are removed even if the panel controller's
/// `deinit` is nonisolated under Swift 6.
private final class HotZoneMonitors: @unchecked Sendable {
    var global: Any?
    var local: Any?

    deinit {
        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }
    }
}
