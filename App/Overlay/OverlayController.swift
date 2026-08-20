import AppKit
import Foundation
import JarvisCore
import UserNotifications

@MainActor
final class OverlayController: NSObject, Notifier, UserAsker, @unchecked Sendable {
    let state = OverlayState()
    let tracker = FrontmostAppTracker()
    private var panel: OverlayPanelController?
    private let hotkey = HotkeyManager()
    private let wake = WakeWordMonitor()
    private let dictation = DictationSession()
    private let tts = SpeechOutput()
    private let conversation = ConversationMode()
    private var loop: AgentLoop?
    private var registry: ToolRegistry?
    private var runTask: Task<Void, Never>?
    private var runID = UUID()
    private var idleTask: Task<Void, Never>?
    private let gate = UIApprovalGate()
    private var askContinuation: CheckedContinuation<String, Never>?
    private var pendingResume: AgentSession?

    func start() {
        state.controller = self
        gate.state = state
        panel = OverlayPanelController(state: state)
        panel?.applyMode()
        hotkey.onHotkey = { [weak self] in self?.handleHotkey() }
        hotkey.start()
        wake.onWake = { [weak self] in
            self?.state.expand()
            self?.beginDictation()
        }
        wake.start()
        tts.onFinished = { [weak self] in
            self?.state.isSpeaking = false
            self?.conversation.handleTTSFinished()
        }
        tts.onBargeIn = { [weak self] in self?.state.isSpeaking = false }
        conversation.onResumeListening = { [weak self] in self?.beginDictation() }
        conversation.onTurnEnd = { [weak self] in
            guard let self else { return }
            if AppSettings.shared.conversationMode {
                if self.state.isRunning {
                    self.stopDictation(restartWake: true)
                } else {
                    self.stopDictation(restartWake: false)
                    self.state.submit()
                }
            } else {
                self.stopDictation(restartWake: true)
            }
        }
        Task { await self.offerResume() }
        DiagnosticBridge.log("app", "overlay started")
        DiagnosticBridge.log(
            "tcc",
            "accessibility=\(PermissionMonitor.isGranted(.accessibility)) screen=\(PermissionMonitor.isGranted(.screenRecording)) mic=\(PermissionMonitor.isGranted(.microphone))"
        )
        if !PermissionMonitor.isGranted(.accessibility) {
            state.statusLine = "Grant Accessibility for computer use"
        }
        bootstrapTask = Task { await self.bootstrapWork() }
    }

    func applyMode() {
        panel?.applyMode()
    }

    func presentSettings() {
        UtilityWindowPresenter.shared.show(
            id: "settings",
            title: "Jarvis Settings",
            size: NSSize(width: 480, height: 620),
            content: SettingsView(
                onClose: { [weak self] in
                    self?.state.showSettings = false
                    UtilityWindowPresenter.shared.close(id: "settings")
                },
                onChange: { [weak self] in
                    self?.applySettings()
                }
            )
        )
    }

    func presentDiagnostics() {
        UtilityWindowPresenter.shared.show(
            id: "diagnostics",
            title: "Jarvis Diagnostics",
            size: NSSize(width: 540, height: 580),
            content: DiagnosticPanel(onClose: { [weak self] in
                self?.state.showDiagnostics = false
                UtilityWindowPresenter.shared.close(id: "diagnostics")
            })
        )
    }

    func noteActivity() {
        idleTask?.cancel()
        idleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, !self.state.isRunning, !self.state.isSpeaking, !self.state.isListening, self.state.pendingApproval == nil, self.state.pendingAsk == nil else { return }
                // Collapsing closes the settings/diagnostics windows, so never do it behind one.
                guard !UtilityWindowPresenter.shared.hasVisibleWindow else { return }
                if self.state.mode == .expanded { self.state.collapseToPill() }
            }
        }
    }

    func handleHotkey() {
        state.toggle()
        if AppSettings.shared.hotkeyOnlyMic {
            if state.mode == .expanded {
                wake.arm()
            } else if !state.isListening {
                wake.stop()
            }
        }
        noteActivity()
    }

    func toggleDictation() {
        if state.isListening {
            stopDictation(restartWake: true)
        } else {
            beginDictation()
        }
    }

    func beginDictation() {
        conversation.cancel()
        wake.stop()
        state.isListening = true
        state.expand()
        if state.isSpeaking {
            tts.bargeIn()
            state.isSpeaking = false
        }
        dictation.onPartial = { [weak self] text in
            self?.state.draft = text
            self?.conversation.heardSpeech()
        }
        dictation.onFinal = { [weak self] text in
            guard let self else { return }
            self.state.draft = text
            self.state.isListening = false
            self.conversation.heardSpeech()
            if !AppSettings.shared.conversationMode {
                self.restartWakeIfNeeded()
            }
        }
        dictation.start()
    }

    func cancel() {
        runID = UUID()
        runTask?.cancel()
        tts.stop()
        conversation.cancel()
        stopDictation(restartWake: true)
        state.isSpeaking = false
        state.isRunning = false
        state.statusLine = "Stopped"
        state.abortWaits()
    }

    func finishAsk(_ text: String) {
        state.pendingAsk = nil
        let pending = askContinuation
        askContinuation = nil
        pending?.resume(returning: text)
    }

    func muteSpeech() {
        tts.stop()
        state.isSpeaking = false
    }

    func send(_ text: String) async {
        await ensureReady()
        guard let loop else {
            state.statusLine = "Brain is not ready"
            return
        }
        let id = UUID()
        runID = id
        runTask?.cancel()
        tts.stop()
        conversation.cancel()
        state.isSpeaking = false
        state.isRunning = true
        state.statusLine = "Thinking"
        state.plan = nil
        let (userText, resume) = consumeResume(for: text)
        let answerTurn = ChatTurn(role: .assistant)
        let answerID = answerTurn.id
        state.turns.append(ChatTurn(role: .user, text: userText))
        state.turns.append(answerTurn)
        let sink = UISink(state: state, turnID: answerID)
        DiagnosticBridge.log("agent", "run: \(userText.prefix(80))")
        runTask = Task { [weak self] in
            guard let self else { return }
            let watchdog = Task { [weak self] in
                try? await Task.sleep(for: .seconds(12))
                guard let self, self.runID == id, !Task.isCancelled else { return }
                let turn = self.state.turns.first(where: { $0.id == answerID })
                if self.state.statusLine == "Thinking", turn?.thinking.isEmpty == true, turn?.cards.isEmpty == true {
                    self.state.statusLine = "Waiting for Ollama…"
                    DiagnosticBridge.log("agent", "no tokens after 12s")
                }
            }
            defer {
                watchdog.cancel()
                if self.runID == id {
                    self.state.isRunning = false
                }
            }
            do {
                _ = try await loop.run(
                    userText: userText,
                    frontmostApp: self.tracker.name,
                    workingDirectory: self.tracker.inferredWorkingDirectory() ?? NSHomeDirectory(),
                    resume: resume,
                    gate: self.gate,
                    sink: sink
                )
            } catch is CancellationError {
                if self.runID == id { self.state.statusLine = "Stopped" }
                return
            } catch let error as AgentLoopError {
                if self.runID != id { return }
                if case .cancelled = error {
                    self.state.statusLine = "Stopped"
                    return
                }
                self.state.statusLine = error.localizedDescription
                return
            } catch {
                if self.runID == id { self.state.statusLine = error.localizedDescription }
                return
            }
            guard self.runID == id, !Task.isCancelled else { return }
            if self.state.statusLine == "Thinking" { self.state.statusLine = "Ready" }
            let answer = self.state.turns.first(where: { $0.id == answerID })?.text ?? ""
            if !answer.isEmpty, !self.state.speechMuted {
                self.state.isSpeaking = true
                await self.tts.speak(answer)
            }
        }
        noteActivity()
    }

    func notify(title: String, body: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }

    func ask(_ prompt: String) async -> String {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                askContinuation?.resume(returning: "")
                askContinuation = continuation
                state.pendingAsk = prompt
                state.expand()
                if Task.isCancelled {
                    finishAsk("")
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finishAsk("")
            }
        }
    }

    private var bootstrapTask: Task<Void, Never>?

    private func ensureReady() async {
        if bootstrapTask == nil {
            bootstrapTask = Task { await self.bootstrapWork() }
        }
        await bootstrapTask?.value
    }

    private func bootstrapWork() async {
        if loop != nil { return }
        let catalog = HarnessCatalog()
        await catalog.register(ClaudeCodeCLIDriver())
        await catalog.register(CodexCLIDriver())
        for target in DesktopApps.all where AppSettings.shared.enabledHarnesses.contains(target.id) {
            await catalog.register(AXAppDriver(target: target))
        }
        let memory = MemoryStore()
        let registry = ToolRegistry(
            handlers: BuiltinTools.make(
                catalog: catalog,
                memory: memory,
                desktop: AXDesktopAutomation(),
                asker: self,
                notifier: self,
                defaultDirectory: { [weak self] in
                    URL(fileURLWithPath: self?.tracker.inferredWorkingDirectory() ?? NSHomeDirectory())
                }
            ),
            policy: AppSettings.shared.policy()
        )
        self.registry = registry
        self.loop = AgentLoop(
            client: OllamaClient(config: ChatClientConfig(model: AppSettings.shared.brainModel, think: AppSettings.shared.think)),
            registry: registry,
            config: AgentLoopConfig(model: AppSettings.shared.brainModel, think: AppSettings.shared.think)
        )
    }

    private func offerResume() async {
        let store = SessionStore()
        if let session = await store.incomplete() {
            pendingResume = session
            state.statusLine = "Resume “\(session.userText.prefix(40))”?"
            state.chips = ["Resume last task"]
        }
    }

    private func consumeResume(for text: String) -> (String, AgentSession?) {
        let wantsResume = text.caseInsensitiveCompare("Resume last task") == .orderedSame
        if wantsResume, let session = pendingResume {
            pendingResume = nil
            state.chips.removeAll { $0 == "Resume last task" }
            return (session.userText, session)
        }
        if let stale = pendingResume {
            pendingResume = nil
            Task {
                var copy = stale
                copy.status = .cancelled
                try? await SessionStore().save(copy)
            }
        }
        return (text, nil)
    }

    private func stopDictation(restartWake: Bool) {
        dictation.stop()
        state.isListening = false
        if restartWake {
            restartWakeIfNeeded()
        }
    }

    private func restartWakeIfNeeded() {
        guard !state.isListening else { return }
        if AppSettings.shared.wakeWordEnabled, !AppSettings.shared.hotkeyOnlyMic {
            wake.start()
        }
    }

    func applySettings() {
        state.speechMuted = AppSettings.shared.speechMuted
        if state.speechMuted {
            muteSpeech()
        }
        let config = AgentLoopConfig(model: AppSettings.shared.brainModel, think: AppSettings.shared.think)
        Task {
            await loop?.updateConfig(config)
            await registry?.setPolicy(AppSettings.shared.policy())
        }
        if state.isListening { return }
        if AppSettings.shared.wakeWordEnabled, !AppSettings.shared.hotkeyOnlyMic {
            wake.start()
        } else {
            wake.stop()
        }
    }
}

final class UISink: AgentEventSink, @unchecked Sendable {
    private weak var state: OverlayState?
    private let turnID: UUID

    init(state: OverlayState, turnID: UUID) {
        self.state = state
        self.turnID = turnID
    }

    func emit(_ event: AgentEvent) async {
        let turnID = self.turnID
        await MainActor.run {
            // A cancelled run can still emit; addressing the turn by id keeps its late
            // events out of the turn a newer run is streaming into.
            guard let state, let turnIndex = state.turns.firstIndex(where: { $0.id == turnID }) else { return }
            var turn = state.turns[turnIndex]
            switch event {
            case .thinking(let text):
                turn.thinking += text
                turn.thinkingOpen = true
                if state.pendingApproval == nil {
                    state.statusLine = "Thinking"
                }
            case .text(let text):
                turn.text += text
                turn.thinkingOpen = false
            case .plan(let plan):
                state.plan = plan
                turn.plan = plan
            case .toolStarted(let call):
                turn.thinkingOpen = false
                turn.cards.append(ToolCard(
                    id: call.id,
                    name: call.name,
                    arguments: call.argumentsJSON,
                    output: "",
                    isError: false,
                    needsApproval: AppSettings.shared.policy().mode(for: call.name) == .ask
                ))
                state.statusLine = call.name
                DiagnosticBridge.log("tool", call.name)
            case .toolFinished(let name, let output, let isError):
                if let index = turn.cards.lastIndex(where: { $0.name == name }) {
                    turn.cards[index].output = output
                    turn.cards[index].isError = isError
                    turn.cards[index].needsApproval = false
                }
                if isError {
                    DiagnosticBridge.log("tool", "\(name) failed: \(output.prefix(160))")
                }
            case .done:
                turn.thinkingOpen = false
                state.statusLine = "Ready"
            case .error(let message):
                turn.thinkingOpen = false
                if turn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    turn.text = message
                } else {
                    turn.text += "\n" + message
                }
                state.statusLine = message
                DiagnosticBridge.log("agent", message)
            case .session, .approvalNeeded:
                break
            }
            state.turns[turnIndex] = turn
        }
    }
}
