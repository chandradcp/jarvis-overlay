import Foundation

public actor AgentLoop {
    private let client: any ChatStreaming
    private let registry: ToolRegistry
    private let store: SessionStore
    private let budget: ContextBudget
    private var config: AgentLoopConfig
    public let composer = PromptComposer()

    public init(
        client: any ChatStreaming,
        registry: ToolRegistry,
        store: SessionStore = SessionStore(),
        budget: ContextBudget = ContextBudget(),
        config: AgentLoopConfig = AgentLoopConfig()
    ) {
        self.client = client
        self.registry = registry
        self.store = store
        self.budget = budget
        self.config = config
    }

    public func updateConfig(_ config: AgentLoopConfig) {
        self.config = config
    }

    @discardableResult
    public func run(
        userText: String,
        frontmostApp: String? = nil,
        workingDirectory: String? = nil,
        resume: AgentSession? = nil,
        gate: any ApprovalGate,
        sink: any AgentEventSink
    ) async throws -> AgentSession {
        let started = Date()
        var session = resume ?? AgentSession(userText: userText)
        if resume == nil {
            await registry.clearSessionApprovals()
        }
        if session.messages.isEmpty {
            var system = config.systemPrompt
            if let frontmostApp, !frontmostApp.isEmpty {
                system += "\nFrontmost app: \(frontmostApp)."
            }
            if let workingDirectory, !workingDirectory.isEmpty {
                system += "\nDefault working directory: \(workingDirectory)."
            }
            session.messages = [.system(system), .user(userText)]
            if TaskPlan.shouldPlan(userText) {
                session.messages.append(.user(
                    "First, write a short markdown checklist plan for this request (only the checklist). Then proceed to execute it with tools."
                ))
            }
        }
        session.status = .running
        try await store.save(session)
        await sink.emit(.session(id: session.id))

        do {
            try await stepLoop(session: &session, started: started, gate: gate, sink: sink)
        } catch is CancellationError {
            session.status = .cancelled
            try? await store.save(session)
            throw AgentLoopError.cancelled
        } catch let error as AgentLoopError {
            session.status = error.isFailure ? .failed : .cancelled
            session.lastError = error.localizedDescription
            try? await store.save(session)
            await sink.emit(.error(error.localizedDescription))
            throw error
        } catch {
            session.status = .failed
            session.lastError = error.localizedDescription
            try? await store.save(session)
            await sink.emit(.error(error.localizedDescription))
            throw error
        }

        if session.status == .running {
            session.status = .done
            try await store.save(session)
        }
        return session
    }

    private func stepLoop(
        session: inout AgentSession,
        started: Date,
        gate: any ApprovalGate,
        sink: any AgentEventSink
    ) async throws {
        let tools = await registry.specs()
        var finalText = ""
        while session.step < config.maxSteps {
            try Task.checkCancellation()
            if Date().timeIntervalSince(started) > config.timeout {
                throw AgentLoopError.timeout
            }
            session.step += 1
            if let plan = session.plan {
                injectPlan(&session, plan: plan)
            }
            let compacted = budget.compact(session.messages)
            var thinking = ""
            var content = ""
            var calls: [ToolCall] = []
            for try await delta in client.stream(
                messages: compacted,
                tools: tools,
                model: config.model,
                think: config.think
            ) {
                try Task.checkCancellation()
                if Date().timeIntervalSince(started) > config.timeout {
                    throw AgentLoopError.timeout
                }
                if !delta.thinking.isEmpty {
                    thinking += delta.thinking
                    await sink.emit(.thinking(delta.thinking))
                }
                if !delta.content.isEmpty {
                    content += delta.content
                    await sink.emit(.text(delta.content))
                }
                if !delta.toolCalls.isEmpty {
                    calls = delta.toolCalls
                }
                if let error = delta.error, !error.isEmpty {
                    throw AgentLoopError.model(error)
                }
            }

            if let parsed = TaskPlan.parse(content), session.plan == nil {
                session.plan = parsed
                await sink.emit(.plan(parsed))
            } else if let plan = TaskPlan.parse(content), plan.items.count >= (session.plan?.items.count ?? 0) {
                session.plan = plan
                await sink.emit(.plan(plan))
            }

            session.messages.append(.assistant(content, thinking: thinking.isEmpty ? nil : thinking, toolCalls: calls.isEmpty ? nil : calls))
            try await store.save(session)

            if calls.isEmpty {
                finalText = content
                session.status = .done
                try await store.save(session)
                await sink.emit(.done(finalText))
                return
            }

            for call in calls {
                try Task.checkCancellation()
                await sink.emit(.toolStarted(call))
                session.status = .waitingApproval
                try await store.save(session)
                let result: ToolResult
                do {
                    result = try await registry.execute(call, gate: gate)
                } catch AgentLoopError.denied(let name) {
                    result = ToolResult(output: "denied by user: \(name)", isError: true)
                } catch {
                    // A permission miss on one tool must not abort siblings (e.g. ui_tree after screen_capture).
                    result = ToolResult(output: error.localizedDescription, isError: true)
                }
                session.status = .running
                await sink.emit(.toolFinished(name: call.name, output: result.output, isError: result.isError))
                session.messages.append(.tool(name: call.name, content: clip(result.output)))
                try await store.save(session)
            }
        }
        throw AgentLoopError.stepLimit
    }

    private func injectPlan(_ session: inout AgentSession, plan: TaskPlan) {
        let marker = "Current plan:"
        session.messages.removeAll { $0.role == "system" && $0.content.hasPrefix(marker) }
        session.messages.append(.system("\(marker)\n\(plan.checklistText)"))
    }

    private func clip(_ text: String) -> String {
        if text.count <= 12_000 { return text }
        return String(text.prefix(6_000)) + "\n…\n" + String(text.suffix(4_000))
    }
}

private extension AgentLoopError {
    var isFailure: Bool {
        switch self {
        case .cancelled: return false
        default: return true
        }
    }
}

/// Collects agent events for CLI / tests.
public actor CollectingSink: AgentEventSink {
    public private(set) var events: [AgentEvent] = []
    public init() {}
    public func emit(_ event: AgentEvent) async {
        events.append(event)
    }

    public func transcript() -> String {
        events.compactMap { event in
            switch event {
            case .text(let text): return text
            case .done(let text): return text
            default: return nil
            }
        }.joined()
    }
}
