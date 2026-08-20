import AppKit
import JarvisCore
import Observation
import SwiftUI

@Observable
@MainActor
final class OverlayState {
    enum Mode {
        case hidden
        case pill
        case expanded
    }

    var mode: Mode = .pill
    var draft = ""
    var ghost = ""
    var chips: [String] = []
    var turns: [ChatTurn] = []
    var isRunning = false
    var pendingApproval: PendingApproval?
    var plan: TaskPlan?
    var statusLine = "Ready"
    var isListening = false
    var isSpeaking = false
    var speechMuted = AppSettings.shared.speechMuted
    var showSettings = false
    var showDiagnostics = false
    var thinkingExpanded = true
    var pendingAsk: String?

    weak var controller: OverlayController?

    func toggle() {
        switch mode {
        case .hidden, .pill: expand()
        case .expanded: collapseToPill()
        }
    }

    func expand() {
        withAnimation(.spring(duration: 0.32, bounce: 0.14)) {
            mode = .expanded
        }
        controller?.applyMode()
        controller?.noteActivity()
    }

    func collapseToPill() {
        closeUtilities()
        abortWaits()
        withAnimation(.spring(duration: 0.32, bounce: 0.14)) {
            mode = .pill
        }
        controller?.applyMode()
        DispatchQueue.main.async { [weak self] in
            self?.controller?.tracker.restore()
        }
    }

    func hide() {
        closeUtilities()
        abortWaits()
        withAnimation(.easeIn(duration: 0.16)) {
            mode = .hidden
        }
        controller?.applyMode()
    }

    func submit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isRunning else { return }
        Autocorrect.shared.record(text)
        PromptIndex.shared.record(text)
        draft = ""
        ghost = ""
        Task { await controller?.send(text) }
    }

    func stop() {
        abortWaits()
        controller?.cancel()
    }

    func toggleMute() {
        speechMuted.toggle()
        AppSettings.shared.speechMuted = speechMuted
        if speechMuted {
            controller?.muteSpeech()
        }
    }

    func openSettings() {
        showSettings = true
        controller?.presentSettings()
    }

    func openDiagnostics() {
        showDiagnostics = true
        controller?.presentDiagnostics()
    }

    func closeUtilities() {
        showSettings = false
        showDiagnostics = false
        UtilityWindowPresenter.shared.closeAll()
    }
}

struct ChatTurn: Identifiable {
    enum Role { case user, assistant }
    let id: UUID
    var role: Role
    var text: String
    var thinking: String
    var thinkingOpen: Bool
    var cards: [ToolCard]
    var plan: TaskPlan?

    init(
        id: UUID = UUID(),
        role: Role,
        text: String = "",
        thinking: String = "",
        thinkingOpen: Bool = false,
        cards: [ToolCard] = [],
        plan: TaskPlan? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.thinking = thinking
        self.thinkingOpen = thinkingOpen
        self.cards = cards
        self.plan = plan
    }
}

struct ToolCard: Identifiable {
    var id: String
    var name: String
    var arguments: String
    var output: String
    var isError: Bool
    var needsApproval: Bool
}

struct PendingApproval {
    var request: ApprovalRequest
    var resume: (ApprovalDecision) -> Void
}

final class UIApprovalGate: ApprovalGate, @unchecked Sendable {
    weak var state: OverlayState?

    func decide(_ request: ApprovalRequest) async -> ApprovalDecision {
        let state = await MainActor.run { self.state }
        guard let state else { return .deny }
        return await state.waitForApproval(request)
    }
}

extension OverlayState {
    func waitForApproval(_ request: ApprovalRequest) async -> ApprovalDecision {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pendingApproval?.resume(.deny)
                pendingApproval = PendingApproval(request: request, resume: { decision in
                    continuation.resume(returning: decision)
                })
                statusLine = "Approve \(request.tool)?"
                expand()
                if Task.isCancelled {
                    resolveApproval(.deny)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resolveApproval(.deny)
            }
        }
    }

    func resolveApproval(_ decision: ApprovalDecision) {
        let pending = pendingApproval
        pendingApproval = nil
        pending?.resume(decision)
    }

    func answerAsk(_ text: String) {
        pendingAsk = nil
        controller?.finishAsk(text)
    }

    func abortWaits() {
        resolveApproval(.deny)
        if pendingAsk != nil {
            pendingAsk = nil
            controller?.finishAsk("")
        }
    }
}
