import JarvisCore
import SwiftUI

struct OverlayRootView: View {
    @Bindable var state: OverlayState

    var body: some View {
        ZStack(alignment: .bottom) {
            if state.mode == .expanded {
                ExpandedView(state: state)
                    .transition(
                        .opacity.combined(with: .scale(scale: 0.96, anchor: .bottom))
                    )
            }
            if state.mode == .pill {
                PillView(state: state)
                    .transition(
                        .opacity.combined(with: .scale(scale: 0.9, anchor: .bottom))
                    )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(.spring(duration: 0.32, bounce: 0.14), value: state.mode)
    }
}

struct PillView: View {
    var state: OverlayState

    var body: some View {
        Button {
            state.expand()
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(state.isRunning ? JarvisTheme.cyan : JarvisTheme.gold)
                    .frame(width: 8, height: 8)
                Text(state.isRunning ? "Working…" : "Jarvis")
                    .font(.system(.callout, design: .rounded).weight(.semibold))
                    .foregroundStyle(.white)
                Text("⌥Space")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.white.opacity(0.55))
            }
            .padding(.horizontal, 14)
            .frame(width: JarvisTheme.pillWidth - 4, height: JarvisTheme.pillHeight - 4)
            .background(.black.opacity(0.82), in: Capsule())
            .overlay(Capsule().stroke(JarvisTheme.gold.opacity(0.45), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .padding(2)
    }
}

struct ExpandedView: View {
    @Bindable var state: OverlayState

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(JarvisTheme.gold.opacity(0.25))
            ChatColumnView(state: state)
            if let pending = state.pendingApproval {
                ApprovalBar(state: state, pending: pending)
            }
            if let ask = state.pendingAsk {
                AskBar(state: state, prompt: ask)
            }
            ComposerView(state: state)
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(JarvisTheme.gold.opacity(0.4), lineWidth: 1)
        )
        .padding(6)
    }

    private var header: some View {
        HStack(spacing: 4) {
            Circle().fill(JarvisTheme.cyan).frame(width: 8, height: 8)
            Text("J.A.R.V.I.S")
                .font(.headline)
                .foregroundStyle(JarvisTheme.gold)
            Text(state.statusLine)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            headerButton(
                systemName: state.speechMuted ? "speaker.slash.fill" : (state.isSpeaking ? "speaker.wave.2.fill" : "speaker.wave.2"),
                tint: state.speechMuted ? Color.secondary : (state.isSpeaking ? JarvisTheme.cyan : Color.secondary),
                help: state.speechMuted ? "Unmute voice" : "Mute voice"
            ) {
                state.toggleMute()
            }
            headerButton(systemName: "stethoscope", help: "Diagnostics") {
                state.openDiagnostics()
            }
            headerButton(systemName: "gearshape", help: "Settings") {
                state.openSettings()
            }
            headerButton(systemName: "minus", help: "Minimize") {
                state.collapseToPill()
            }
            headerButton(systemName: "xmark", help: "Hide") {
                state.stop()
                state.hide()
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func headerButton(
        systemName: String,
        tint: Color = Color.secondary,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 28, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

struct ChatColumnView: View {
    var state: OverlayState
    @State private var scrollTask: Task<Void, Never>?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let plan = state.plan, !plan.items.isEmpty {
                        PlanCard(plan: plan)
                    }
                    ForEach(state.turns) { turn in
                        TurnBubble(state: state, turn: turn)
                            .id(turn.id)
                    }
                }
                .padding(12)
            }
            .onChange(of: state.turns.last?.id) { _, id in
                if let id { proxy.scrollTo(id, anchor: .bottom) }
            }
            .onChange(of: state.turns.last?.text) { _, _ in
                scrollTask?.cancel()
                scrollTask = Task {
                    try? await Task.sleep(for: .milliseconds(80))
                    guard !Task.isCancelled, let id = state.turns.last?.id else { return }
                    proxy.scrollTo(id, anchor: .bottom)
                }
            }
        }
    }
}

struct PlanCard: View {
    var plan: TaskPlan
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Plan").font(.caption.weight(.semibold)).foregroundStyle(JarvisTheme.gold)
            ForEach(plan.items) { item in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: item.done ? "checkmark.square.fill" : "square")
                        .foregroundStyle(item.done ? JarvisTheme.cyan : .secondary)
                    Text(item.title).font(.caption)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct TurnBubble: View {
    var state: OverlayState
    var turn: ChatTurn

    var body: some View {
        VStack(alignment: turn.role == .user ? .trailing : .leading, spacing: 6) {
            if !turn.thinking.isEmpty {
                DisclosureGroup("Thinking", isExpanded: thinkingOpen) {
                    Text(turn.thinking)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            if !turn.text.isEmpty {
                Text(turn.text)
                    .font(.body)
                    .textSelection(.enabled)
                    .padding(10)
                    .background(
                        turn.role == .user ? JarvisTheme.gold.opacity(0.18) : Color.white.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 12)
                    )
            }
            ForEach(turn.cards) { card in
                ToolCallCard(card: card)
            }
        }
        .frame(maxWidth: .infinity, alignment: turn.role == .user ? .trailing : .leading)
    }

    private var thinkingOpen: Binding<Bool> {
        Binding(
            get: { turn.thinkingOpen },
            set: { open in
                if let index = state.turns.firstIndex(where: { $0.id == turn.id }) {
                    state.turns[index].thinkingOpen = open
                }
            }
        )
    }
}

struct ToolCallCard: View {
    var card: ToolCard
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: card.isError ? "xmark.octagon" : "wrench.and.screwdriver")
                Text(card.name).font(.caption.weight(.semibold))
                if card.needsApproval {
                    Text("needs approval").font(.caption2).foregroundStyle(JarvisTheme.gold)
                }
            }
            if !card.arguments.isEmpty {
                Text(card.arguments).font(.caption2.monospaced()).lineLimit(4)
            }
            if !card.output.isEmpty {
                Text(card.output).font(.caption).lineLimit(8)
            }
        }
        .padding(8)
        .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct ApprovalBar: View {
    var state: OverlayState
    var pending: PendingApproval

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Approve \(pending.request.tool)?")
                .font(.caption.weight(.semibold))
            Text(JSONValue.encode(pending.request.arguments))
                .font(.caption.monospaced())
                .lineLimit(6)
            HStack {
                Button("Deny") { state.resolveApproval(.deny) }
                Button("Allow once") { state.resolveApproval(.allow) }
                Button("Allow this session") { state.resolveApproval(.alwaysAllowThisSession) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(10)
        .background(JarvisTheme.gold.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 10)
    }
}

struct AskBar: View {
    var state: OverlayState
    var prompt: String
    @State private var answer = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(prompt)
                .font(.caption.weight(.semibold))
            TextField("Your reply", text: $answer)
                .textFieldStyle(.roundedBorder)
                .onSubmit { state.answerAsk(answer) }
            HStack {
                Button("Skip") { state.answerAsk("") }
                Spacer()
                Button("Send") { state.answerAsk(answer) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(10)
        .background(JarvisTheme.cyan.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 10)
    }
}
