import Foundation
import JarvisCore

@MainActor
final class AppSettings {
    static let shared = AppSettings()

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var brainModel: String {
        get { defaults.string(forKey: "brainModel") ?? "glm-5.2:cloud" }
        set { defaults.set(newValue, forKey: "brainModel") }
    }

    var ghostModel: String {
        get { defaults.string(forKey: "ghostModel") ?? "qwen2.5:0.5b" }
        set { defaults.set(newValue, forKey: "ghostModel") }
    }

    var think: Bool {
        get { defaults.object(forKey: "think") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "think") }
    }

    var launchAtLogin: Bool {
        get { defaults.bool(forKey: "launchAtLogin") }
        set { defaults.set(newValue, forKey: "launchAtLogin") }
    }

    var hotkeyOnlyMic: Bool {
        get { defaults.object(forKey: "hotkeyOnlyMic") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "hotkeyOnlyMic") }
    }

    var wakeWordEnabled: Bool {
        get { defaults.bool(forKey: "wakeWordEnabled") }
        set { defaults.set(newValue, forKey: "wakeWordEnabled") }
    }

    var conversationMode: Bool {
        get { defaults.object(forKey: "conversationMode") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "conversationMode") }
    }

    var speechMuted: Bool {
        get { defaults.bool(forKey: "speechMuted") }
        set { defaults.set(newValue, forKey: "speechMuted") }
    }

    var autocorrectEnabled: Bool {
        get { defaults.object(forKey: "autocorrectEnabled") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "autocorrectEnabled") }
    }

    var elevenLabsVoiceID: String {
        get { defaults.string(forKey: "elevenLabsVoiceID") ?? "21m00Tcm4TlvDq8ikWAM" }
        set { defaults.set(newValue, forKey: "elevenLabsVoiceID") }
    }

    var enabledHarnesses: Set<String> {
        get {
            let list = defaults.stringArray(forKey: "enabledHarnesses") ?? ["claude", "codex", "claude-desktop", "codex-desktop", "cursor"]
            return Set(list)
        }
        set { defaults.set(Array(newValue).sorted(), forKey: "enabledHarnesses") }
    }

    var didOnboard: Bool {
        get { defaults.bool(forKey: "didOnboard") }
        set { defaults.set(newValue, forKey: "didOnboard") }
    }

    var approvalOverrides: [String: String] {
        get { defaults.dictionary(forKey: "approvalOverrides") as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: "approvalOverrides") }
    }

    func policy() -> ApprovalPolicy {
        var defaults = ApprovalPolicy.standard.defaults
        var overrides = approvalOverrides
        // Looking at the screen used to inherit the GUI-action picker, which stalled
        // "what is Claude doing?" behind an approval after thinking.
        if overrides["screen_capture"] == overrides["ui_click"] {
            overrides.removeValue(forKey: "screen_capture")
        }
        for (key, raw) in overrides {
            if let mode = ApprovalMode(rawValue: raw) {
                defaults[key] = mode
            }
        }
        return ApprovalPolicy(defaults: defaults)
    }
}
