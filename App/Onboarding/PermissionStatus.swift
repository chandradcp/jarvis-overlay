import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import Speech

enum PermissionKind: String, CaseIterable, Identifiable, Sendable {
    case accessibility
    case screenRecording
    case microphone
    case speechRecognition
    case inputMonitoring

    var id: String { rawValue }

    var title: String {
        switch self {
        case .accessibility: return "Accessibility"
        case .screenRecording: return "Screen Recording"
        case .microphone: return "Microphone"
        case .speechRecognition: return "Speech Recognition"
        case .inputMonitoring: return "Input Monitoring"
        }
    }

    var detail: String {
        switch self {
        case .accessibility: return "Drive Claude Desktop, Codex, and Cursor without clicking by coordinates."
        case .screenRecording: return "OCR fallback when an Electron app hides its accessibility tree."
        case .microphone: return "Wake word, dictation, and conversation mode."
        case .speechRecognition: return "On-device transcription for “Jarvis” and dictation."
        case .inputMonitoring: return "Global ⌥Space if the Carbon hotkey is blocked."
        }
    }

    var settingsURL: URL {
        switch self {
        case .accessibility:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        case .screenRecording:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
        case .microphone:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
        case .speechRecognition:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition")!
        case .inputMonitoring:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!
        }
    }
}

enum PermissionMonitor {
    static func isGranted(_ kind: PermissionKind) -> Bool {
        switch kind {
        case .accessibility:
            return AXIsProcessTrusted()
        case .screenRecording:
            if CGPreflightScreenCaptureAccess() { return true }
            return false
        case .microphone:
            return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .speechRecognition:
            return SFSpeechRecognizer.authorizationStatus() == .authorized
        case .inputMonitoring:
            return CGPreflightListenEventAccess()
        }
    }

    static func request(_ kind: PermissionKind) async {
        switch kind {
        case .accessibility:
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
        case .microphone:
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .speechRecognition:
            await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { _ in
                    continuation.resume()
                }
            }
        case .inputMonitoring:
            _ = CGRequestListenEventAccess()
        }
    }

    static func openSettings(_ kind: PermissionKind) {
        NSWorkspace.shared.open(kind.settingsURL)
    }
}
