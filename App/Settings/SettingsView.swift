import ServiceManagement
import SwiftUI
import JarvisCore

struct SettingsView: View {
    var onClose: (() -> Void)?
    var onChange: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var brain = AppSettings.shared.brainModel
    @State private var ghost = AppSettings.shared.ghostModel
    @State private var think = AppSettings.shared.think
    @State private var launch = AppSettings.shared.launchAtLogin
    @State private var hotkeyOnly = AppSettings.shared.hotkeyOnlyMic
    @State private var wake = AppSettings.shared.wakeWordEnabled
    @State private var conversation = AppSettings.shared.conversationMode
    @State private var speechMuted = AppSettings.shared.speechMuted
    @State private var autocorrect = AppSettings.shared.autocorrectEnabled
    @State private var elevenKey = KeychainStore.get(.elevenLabsAPIKey) ?? ""
    @State private var ollamaKey = KeychainStore.get(.ollamaAPIKey) ?? ""
    @State private var voice = AppSettings.shared.elevenLabsVoiceID
    @State private var shellMode = AppSettings.shared.policy().mode(for: "shell_run").rawValue
    @State private var writeMode = AppSettings.shared.policy().mode(for: "fs_write").rawValue
    @State private var guiMode = AppSettings.shared.policy().mode(for: "ui_click").rawValue

    var body: some View {
        Form {
            Section("Model") {
                TextField("Brain", text: $brain)
                TextField("Ghost text", text: $ghost)
                Toggle("Think", isOn: $think)
            }
            Section("Voice") {
                Toggle("Mute speaker", isOn: $speechMuted)
                Toggle("Wake word", isOn: $wake)
                Toggle("Microphone only after hotkey", isOn: $hotkeyOnly)
                Toggle("Conversation mode", isOn: $conversation)
                TextField("ElevenLabs voice id", text: $voice)
                SecureField("ElevenLabs API key", text: $elevenKey)
                SecureField("Ollama cloud key", text: $ollamaKey)
            }
            Section("Approvals") {
                Picker("shell_run", selection: $shellMode) {
                    ForEach(ApprovalMode.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                }
                Picker("fs_write", selection: $writeMode) {
                    ForEach(ApprovalMode.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                }
                Picker("GUI actions", selection: $guiMode) {
                    ForEach(ApprovalMode.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                }
            }
            Section("Composer") {
                Toggle("Autocorrect", isOn: $autocorrect)
                Text("Indonesian-first bilingual spelling; off by default.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("System") {
                Toggle("Launch at login", isOn: $launch)
                Text("Hotkey: ⌥Space")
            }
            HStack {
                Spacer()
                Button("Done") {
                    save()
                    onChange?()
                    if let onClose {
                        onClose()
                    } else {
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460, height: 580)
        .onDisappear {
            save()
            onChange?()
        }
    }

    private func save() {
        AppSettings.shared.brainModel = brain
        AppSettings.shared.ghostModel = ghost
        AppSettings.shared.think = think
        AppSettings.shared.hotkeyOnlyMic = hotkeyOnly
        AppSettings.shared.wakeWordEnabled = wake
        AppSettings.shared.conversationMode = conversation
        AppSettings.shared.speechMuted = speechMuted
        AppSettings.shared.autocorrectEnabled = autocorrect
        AppSettings.shared.elevenLabsVoiceID = voice
        var overrides = AppSettings.shared.approvalOverrides
        overrides["shell_run"] = shellMode
        overrides["fs_write"] = writeMode
        overrides["ui_click"] = guiMode
        overrides["ui_type"] = guiMode
        overrides["harness_send"] = shellMode
        AppSettings.shared.approvalOverrides = overrides
        try? KeychainStore.set(elevenKey, account: .elevenLabsAPIKey)
        try? KeychainStore.set(ollamaKey, account: .ollamaAPIKey)
        AppSettings.shared.launchAtLogin = launch
        do {
            if launch {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            DiagnosticBridge.log("login", error.localizedDescription)
        }
    }
}
