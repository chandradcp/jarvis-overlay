import Foundation
import Testing
@testable import JarvisCore

struct MockChatClient: ChatStreaming {
    var deltas: [[ChatDelta]]
    private let box = Box()

    init(script: [[ChatDelta]]) {
        self.deltas = script
    }

    func stream(messages: [ChatMessage], tools: [ToolSpec], model: String, think: Bool) -> AsyncThrowingStream<ChatDelta, any Error> {
        AsyncThrowingStream { continuation in
            let index = box.next()
            let batch = index < deltas.count ? deltas[index] : [ChatDelta(content: "done", done: true)]
            for delta in batch {
                continuation.yield(delta)
            }
            continuation.finish()
        }
    }

    private final class Box: @unchecked Sendable {
        var index = 0
        func next() -> Int {
            defer { index += 1 }
            return index
        }
    }
}

struct EchoTool: ToolHandler {
    var spec: ToolSpec {
        ToolSpec(name: "echo", description: "echo", parameters: ToolSchema.object(properties: [
            "text": ToolSchema.string("text"),
        ], required: ["text"]))
    }

    func call(_ arguments: [String: JSONValue]) async throws -> ToolResult {
        ToolResult(output: arguments["text"]?.stringValue ?? "")
    }
}

struct AgentLoopTests {
    @Test func toolCallThenFinalAnswer() async throws {
        let client = MockChatClient(script: [
            [
                ChatDelta(toolCalls: [ToolCall(name: "echo", arguments: ["text": .string("pong")])], done: true),
            ],
            [
                ChatDelta(content: "all set", done: true),
            ],
        ])
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let registry = ToolRegistry(handlers: [EchoTool()], policy: ApprovalPolicy(defaults: ["echo": .auto]))
        let loop = AgentLoop(
            client: client,
            registry: registry,
            store: SessionStore(directory: temp),
            config: AgentLoopConfig(maxSteps: 5, timeout: 10)
        )
        let sink = CollectingSink()
        let session = try await loop.run(userText: "ping", gate: AutoApprovalGate(), sink: sink)
        #expect(session.status == .done)
        let events = await sink.events
        #expect(events.contains { if case .toolStarted(let call) = $0 { return call.name == "echo" }; return false })
        #expect(events.contains { if case .done(let text) = $0 { return text.contains("all set") }; return false })
    }

    @Test func persistAllowsResumeAfterCrashMarker() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let store = SessionStore(directory: temp)
        var session = AgentSession(status: .running, userText: "long job", messages: [.user("long job")])
        try await store.save(session)
        let loaded = await store.incomplete()
        #expect(loaded?.id == session.id)
        session.status = .done
        try await store.save(session)
        #expect(await store.incomplete() == nil)
    }
}

struct ContextBudgetTests {
    @Test func keepsTailAndSummarizesHead() {
        var messages: [ChatMessage] = [.system("sys")]
        for index in 0..<30 {
            messages.append(.user("u\(index) " + String(repeating: "x", count: 40)))
            messages.append(.assistant("a\(index)"))
        }
        let compacted = ContextBudget(config: ContextBudgetConfig(keepLastMessages: 6, maxChars: 4_000)).compact(messages)
        #expect(compacted.contains { $0.content.contains("Rolling summary") })
        #expect(compacted.last?.content.contains("a29") == true)
        #expect(compacted.count < messages.count)
    }
}

struct TaskPlanTests {
    @Test func parsesChecklistAndDetectsLongRequests() {
        let plan = TaskPlan.parse("""
        - [ ] Compose prompt
        - [x] Send to Codex
        notes here
        """)
        #expect(plan?.items.count == 2)
        #expect(plan?.items[1].done == true)
        #expect(TaskPlan.shouldPlan(String(repeating: "lakukan ini. ", count: 30)))
        #expect(!TaskPlan.shouldPlan("short"))
    }
}

struct PromptComposerTests {
    @Test func profilesAndRepair() {
        let composer = PromptComposer()
        let claude = composer.compose(harness: "claude", userRequest: "fix OverlayPanel.swift", workingDirectory: "/tmp/app")
        #expect(claude.contains("explicit file paths") || claude.contains("OverlayPanel.swift"))
        #expect(claude.contains("/tmp/app"))
        let codex = composer.compose(harness: "codex", userRequest: "add hello.swift", workingDirectory: nil)
        #expect(codex.contains("Acceptance criteria"))
        let repair = composer.repair(harness: "codex", previousPrompt: "add hello.swift", harnessOutput: "Which directory should I use?")
        #expect(repair.contains("follow-up"))
        #expect(composer.needsRepair("Error: permission denied"))
    }
}

struct ApprovalPolicyTests {
    @Test func defaults() {
        let policy = ApprovalPolicy.standard
        #expect(policy.mode(for: "fs_read") == .auto)
        #expect(policy.mode(for: "shell_run") == .ask)
        #expect(policy.mode(for: "ui_click") == .ask)
        #expect(policy.mode(for: "unknown_tool") == .ask)
    }
}
