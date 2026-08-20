import SwiftUI

struct ComposerView: View {
    @Bindable var state: OverlayState
    @State private var ghostTask: Task<Void, Never>?
    @State private var chipTask: Task<Void, Never>?
    @State private var monitor: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !state.chips.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(state.chips, id: \.self) { chip in
                            Button {
                                state.draft = chip
                                state.ghost = ""
                            } label: {
                                Text(chip)
                                    .font(.caption)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(maxWidth: 200, alignment: .leading)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(.white.opacity(0.08), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                ZStack(alignment: .topLeading) {
                    if state.draft.isEmpty {
                        Text("Ask Jarvis to run Claude, Codex, Cursor…")
                            .foregroundStyle(.secondary)
                    } else if !state.ghost.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            Text(state.draft).hidden()
                            Text(state.ghost).foregroundStyle(.white.opacity(0.34))
                            Spacer(minLength: 0)
                        }
                        .allowsHitTesting(false)
                    }
                    TextField("", text: $state.draft, axis: .vertical)
                        .textFieldStyle(.plain)
                        .background(.clear)
                        .lineLimit(1...6)
                        .onSubmit { state.submit() }
                        .onChange(of: state.draft) { _, newValue in
                            state.controller?.noteActivity()
                            if AppSettings.shared.autocorrectEnabled {
                                Autocorrect.shared.correctDraft(&state.draft)
                            }
                            scheduleGhost(newValue)
                            scheduleChips(newValue)
                        }
                }
                .font(.body)
                Button {
                    state.controller?.toggleDictation()
                } label: {
                    Image(systemName: state.isListening ? "mic.fill" : "mic")
                        .foregroundStyle(state.isListening ? JarvisTheme.cyan : .secondary)
                }
                .buttonStyle(.plain)
                if state.isRunning {
                    Button { state.stop() } label: { Image(systemName: "stop.fill") }
                        .buttonStyle(.plain)
                } else {
                    Button { state.submit() } label: { Image(systemName: "arrow.up.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(JarvisTheme.gold)
                }
            }
            .padding(10)
            .background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 12))
            if !state.ghost.isEmpty, !state.draft.isEmpty {
                Text("Tab accepts  \(preview(state.draft, state.ghost))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .padding(.horizontal, 4)
            }
        }
        .padding(10)
        .onAppear {
            if monitor == nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    guard state.mode == .expanded, NSApp.keyWindow is JarvisPanel else { return event }
                    if event.keyCode == 48, !state.ghost.isEmpty {
                        state.draft += state.ghost
                        state.ghost = ""
                        return nil
                    }
                    if event.keyCode == 124, !state.ghost.isEmpty {
                        if let word = state.ghost.split(separator: " ").first {
                            let consumed = String(word) + (state.ghost.contains(" ") ? " " : "")
                            state.draft += consumed
                            state.ghost.removeFirst(min(consumed.count, state.ghost.count))
                            return nil
                        }
                    }
                    return event
                }
            }
        }
        .onDisappear {
            ghostTask?.cancel()
            ghostTask = nil
            chipTask?.cancel()
            chipTask = nil
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }

    private func preview(_ draft: String, _ ghost: String) -> String {
        let combined = draft + ghost
        if combined.count <= 48 { return combined }
        return "…" + combined.suffix(47)
    }

    private func scheduleChips(_ draft: String) {
        chipTask?.cancel()
        let needle = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if needle.count < 3 {
            if !state.chips.isEmpty { state.chips = [] }
            return
        }
        chipTask = Task {
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            let snapshot = draft
            let chips = await Task.detached {
                PromptIndex.shared.suggest(snapshot)
            }.value
            if !Task.isCancelled, state.draft == snapshot {
                state.chips = chips
            }
        }
    }

    private func scheduleGhost(_ draft: String) {
        ghostTask?.cancel()
        let local = Autocorrect.shared.completeWord(draft)
        if !local.isEmpty {
            state.ghost = local
            return
        }
        let wantsSentence = draft.last?.isWhitespace == true && draft.trimmingCharacters(in: .whitespacesAndNewlines).count >= 12
        guard wantsSentence else {
            state.ghost = ""
            return
        }
        ghostTask = Task {
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            let suggestion = await Ghostwriter.shared.complete(draft)
            if !Task.isCancelled, state.draft == draft {
                state.ghost = suggestion
            }
        }
    }
}
