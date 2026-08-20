import Foundation

public enum AgentEvent: Sendable, Equatable {
    case session(id: String)
    case thinking(String)
    case text(String)
    case plan(TaskPlan)
    case toolStarted(ToolCall)
    case approvalNeeded(ApprovalRequest)
    case toolFinished(name: String, output: String, isError: Bool)
    case done(String)
    case error(String)
}

public protocol AgentEventSink: Sendable {
    func emit(_ event: AgentEvent) async
}

public struct NullEventSink: AgentEventSink {
    public init() {}
    public func emit(_ event: AgentEvent) async { _ = event }
}

public struct ToolResult: Sendable, Equatable {
    public var output: String
    public var isError: Bool

    public init(output: String, isError: Bool = false) {
        self.output = output
        self.isError = isError
    }
}

public enum AgentLoopError: Error, Sendable, Equatable, LocalizedError {
    case cancelled
    case stepLimit
    case timeout
    case denied(String)
    case model(String)

    public var errorDescription: String? {
        switch self {
        case .cancelled: return "Cancelled"
        case .stepLimit: return "Agent step limit reached"
        case .timeout: return "Agent timed out"
        case .denied(let tool): return "Tool \(tool) was denied"
        case .model(let message): return message
        }
    }
}

public struct AgentLoopConfig: Sendable {
    public var model: String
    public var think: Bool
    public var maxSteps: Int
    public var timeout: TimeInterval
    public var systemPrompt: String

    public init(
        model: String = "glm-5.2:cloud",
        think: Bool = true,
        maxSteps: Int = 24,
        timeout: TimeInterval = 600,
        systemPrompt: String = AgentPrompts.orchestrator
    ) {
        self.model = model
        self.think = think
        self.maxSteps = maxSteps
        self.timeout = timeout
        self.systemPrompt = systemPrompt
    }
}

public enum AgentPrompts {
    public static let orchestrator = """
    You are J.A.R.V.I.S, a floating orchestrator on macOS. The user talks in free-form Indonesian or English. You do not do the heavy coding yourself when a harness is a better fit — you compose a precise prompt, send it to the right harness, read the result, and repair until the job is done.

    Harnesses:
    - `claude` — Claude Code CLI. Prefer explicit file paths, tool constraints, and a short brief.
    - `codex` — Codex CLI. Prefer a task statement, acceptance criteria, and sandbox notes.
    - `claude-desktop`, `codex-desktop`, `cursor` — GUI apps driven through Accessibility. Use only when the user names that app or CLI is unavailable.

    Rules:
    1. For a long or multi-step request, first write a markdown checklist plan, then work the list.
    2. Call tools instead of claiming you did something.
    3. After a harness returns a question or an error, compose a follow-up yourself — do not wait for the user.
    4. Never run destructive shell or GUI actions without the user having a chance to deny them (the app already prompts).
    5. Keep replies concise. The user is often mid-flow in another app.
    6. Default working directory is the frontmost project's folder when known; otherwise the user's home.
    7. To inspect what an app is doing, call `ui_tree` with that app's name (e.g. app="Claude"). Do not stop after thinking — call the tool. Use `screen_capture` only if the tree is empty or Accessibility is denied.
    """
}
