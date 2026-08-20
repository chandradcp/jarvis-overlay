import Foundation

@MainActor
final class ConversationMode {
    var enabled: Bool { AppSettings.shared.conversationMode }
    private var silenceTask: Task<Void, Never>?
    var onTurnEnd: (() -> Void)?
    var onResumeListening: (() -> Void)?

    func handleTTSFinished() {
        guard enabled else { return }
        onResumeListening?()
    }

    func heardSpeech() {
        guard enabled else { return }
        silenceTask?.cancel()
        silenceTask = Task {
            try? await Task.sleep(for: .milliseconds(1_200))
            guard !Task.isCancelled else { return }
            onTurnEnd?()
        }
    }

    func cancel() {
        silenceTask?.cancel()
    }
}
