import AppKit
import Carbon
import JarvisCore

@MainActor
final class HotkeyManager {
    private var hotKeyRef: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var onHotkey: (() -> Void)?

    func start() {
        stop()
        var hotKeyRef: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x4A525653), id: 1)
        let status = RegisterEventHotKey(
            0x31,
            UInt32(optionKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        self.hotKeyRef = hotKeyRef
        if status != noErr {
            DiagnosticBridge.log("hotkey", "RegisterEventHotKey failed \(status)")
        }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        var handlerRef: EventHandlerRef?
        let handlerStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            hotkeyEventHandler,
            1,
            &spec,
            userInfo,
            &handlerRef
        )
        if handlerStatus != noErr {
            DiagnosticBridge.log("hotkey", "InstallEventHandler failed \(handlerStatus)")
        }
        self.handler = handlerRef
    }

    func handleHotKey() {
        onHotkey?()
    }

    func stop() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handler { RemoveEventHandler(handler) }
        hotKeyRef = nil
        handler = nil
    }
}

private func hotkeyEventHandler(
    _: EventHandlerCallRef?,
    event: EventRef?,
    userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let userData, let event else { return noErr }
    var hotKeyID = EventHotKeyID()
    GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    if hotKeyID.signature == OSType(0x4A525653) {
        let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
        DispatchQueue.main.async {
            manager.handleHotKey()
        }
    }
    return noErr
}

enum DiagnosticBridge {
    static func log(_ category: String, _ message: String) {
        DiagnosticLog.line(category, message)
        Task { @MainActor in
            RingLog.shared.append("[\(category)] \(message)")
        }
    }
}
