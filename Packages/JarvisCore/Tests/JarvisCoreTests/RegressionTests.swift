import Foundation
import Testing
@testable import JarvisCore

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var index = 0
    func next() -> Int {
        lock.withLock {
            defer { index += 1 }
            return index
        }
    }
}

/// Emits a tool call on the first turn, then fails — mirrors a model that dies mid-run.
private struct FailingSecondTurnClient: ChatStreaming {
    private let counter = CallCounter()

    func stream(messages: [ChatMessage], tools: [ToolSpec], model: String, think: Bool) -> AsyncThrowingStream<ChatDelta, any Error> {
        AsyncThrowingStream { continuation in
            if counter.next() == 0 {
                continuation.yield(ChatDelta(toolCalls: [ToolCall(name: "echo", arguments: ["text": .string("pong")])], done: true))
                continuation.finish()
            } else {
                continuation.finish(throwing: OllamaError("model exploded"))
            }
        }
    }
}

private struct NeverEndingClient: ChatStreaming {
    func stream(messages: [ChatMessage], tools: [ToolSpec], model: String, think: Bool) -> AsyncThrowingStream<ChatDelta, any Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(ChatDelta(toolCalls: [ToolCall(name: "echo", arguments: ["text": .string("again")])], done: true))
            continuation.finish()
        }
    }
}

private struct CountingGate: ApprovalGate {
    var decision: ApprovalDecision
    func decide(_ request: ApprovalRequest) async -> ApprovalDecision { decision }
}

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

struct AgentLoopRegressionTests {
    @Test func failedRunKeepsTranscript() async throws {
        let temp = try temporaryDirectory()
        let store = SessionStore(directory: temp)
        let loop = AgentLoop(
            client: FailingSecondTurnClient(),
            registry: ToolRegistry(handlers: [EchoTool()], policy: ApprovalPolicy(defaults: ["echo": .auto])),
            store: store,
            config: AgentLoopConfig(maxSteps: 5, timeout: 10)
        )
        await #expect(throws: (any Error).self) {
            try await loop.run(userText: "ping", gate: AutoApprovalGate(), sink: NullEventSink())
        }
        let persisted = try #require(await store.recent(limit: 1).first)
        #expect(persisted.status == .failed)
        #expect(persisted.messages.contains { $0.role == "tool" && $0.content == "pong" })
        #expect(persisted.lastError?.contains("model exploded") == true)
    }

    @Test func stepLimitStops() async throws {
        let temp = try temporaryDirectory()
        let loop = AgentLoop(
            client: NeverEndingClient(),
            registry: ToolRegistry(handlers: [EchoTool()], policy: ApprovalPolicy(defaults: ["echo": .auto])),
            store: SessionStore(directory: temp),
            config: AgentLoopConfig(maxSteps: 3, timeout: 30)
        )
        await #expect(throws: AgentLoopError.stepLimit) {
            try await loop.run(userText: "loop forever", gate: AutoApprovalGate(), sink: NullEventSink())
        }
    }

    @Test func planIsNotDuplicatedAcrossSteps() async throws {
        let temp = try temporaryDirectory()
        let store = SessionStore(directory: temp)
        let loop = AgentLoop(
            client: NeverEndingClient(),
            registry: ToolRegistry(handlers: [EchoTool()], policy: ApprovalPolicy(defaults: ["echo": .auto])),
            store: store,
            config: AgentLoopConfig(maxSteps: 4, timeout: 30)
        )
        var seed = AgentSession(userText: "do it", messages: [.system("sys"), .user("do it")])
        seed.plan = TaskPlan(items: [TaskPlanItem(title: "step one")])
        await #expect(throws: AgentLoopError.stepLimit) {
            try await loop.run(userText: "do it", resume: seed, gate: AutoApprovalGate(), sink: NullEventSink())
        }
        let persisted = try #require(await store.recent(limit: 1).first)
        let planMessages = persisted.messages.filter { $0.role == "system" && $0.content.hasPrefix("Current plan:") }
        #expect(planMessages.count == 1)
    }

    @Test func throwingToolDoesNotAbortSiblingCalls() async throws {
        let temp = try temporaryDirectory()
        let store = SessionStore(directory: temp)
        let loop = AgentLoop(
            client: BoomThenAnswerClient(),
            registry: ToolRegistry(
                handlers: [BoomTool(), EchoTool()],
                policy: ApprovalPolicy(defaults: ["boom": .auto, "echo": .auto])
            ),
            store: store,
            config: AgentLoopConfig(maxSteps: 4, timeout: 10)
        )
        let session = try await loop.run(userText: "look at Claude", gate: AutoApprovalGate(), sink: NullEventSink())
        #expect(session.status == .done)
        #expect(session.messages.contains { $0.role == "tool" && $0.content.contains("screen recording") })
        #expect(session.messages.contains { $0.role == "tool" && $0.content == "survived" })
        #expect(session.messages.last?.content == "Claude is idle")
    }
}

private struct BoomThenAnswerClient: ChatStreaming {
    private let counter = CallCounter()

    func stream(messages: [ChatMessage], tools: [ToolSpec], model: String, think: Bool) -> AsyncThrowingStream<ChatDelta, any Error> {
        AsyncThrowingStream { continuation in
            if counter.next() == 0 {
                continuation.yield(ChatDelta(
                    thinking: "I should screenshot then read the tree.",
                    toolCalls: [
                        ToolCall(name: "boom", arguments: [:]),
                        ToolCall(name: "echo", arguments: ["text": .string("survived")]),
                    ],
                    done: true
                ))
            } else {
                continuation.yield(ChatDelta(content: "Claude is idle", done: true))
            }
            continuation.finish()
        }
    }
}

private struct BoomTool: ToolHandler {
    var spec: ToolSpec {
        ToolSpec(name: "boom", description: "throws", parameters: ToolSchema.object(properties: [:]))
    }

    func call(_ arguments: [String: JSONValue]) async throws -> ToolResult {
        _ = arguments
        throw OllamaError("screen recording permission not granted")
    }
}

struct ToolRegistryApprovalTests {
    @Test func alwaysAllowDoesNotOutliveTheSession() async throws {
        let registry = ToolRegistry(handlers: [EchoTool()], policy: ApprovalPolicy(defaults: ["echo": .ask]))
        let call = ToolCall(name: "echo", arguments: ["text": .string("hi")])

        let granted = try await registry.execute(call, gate: CountingGate(decision: .alwaysAllowThisSession))
        #expect(granted.output == "hi")

        let cached = try await registry.execute(call, gate: DenyApprovalGate())
        #expect(cached.output == "hi")

        await registry.clearSessionApprovals()
        await #expect(throws: AgentLoopError.denied("echo")) {
            try await registry.execute(call, gate: DenyApprovalGate())
        }
    }

    @Test func deniedToolNeverRuns() async throws {
        let registry = ToolRegistry(handlers: [EchoTool()], policy: ApprovalPolicy(defaults: ["echo": .never]))
        let result = try await registry.execute(ToolCall(name: "echo", arguments: [:]), gate: AutoApprovalGate())
        #expect(result.isError)
    }
}

struct ContextBudgetRegressionTests {
    @Test func neverStartsTheWindowOnAnOrphanToolResult() {
        var messages: [ChatMessage] = [.system("sys"), .user("go")]
        for index in 0..<10 {
            messages.append(.assistant("", toolCalls: [ToolCall(name: "echo", arguments: [:])]))
            messages.append(.tool(name: "echo", content: "result \(index)"))
        }
        let compacted = ContextBudget(config: ContextBudgetConfig(keepLastMessages: 5, maxChars: 100_000)).compact(messages)
        let firstNonSystem = compacted.first { $0.role != "system" }
        #expect(firstNonSystem?.role != "tool")
        #expect(compacted.last?.content == "result 9")
    }
}

struct OllamaAssemblyTests {
    @Test func keepsToolCallsThatArriveInSeparateChunks() {
        var assembling: [Int: ToolCall] = [:]
        let first = OllamaClient.parseLine(
            #"{"message":{"tool_calls":[{"function":{"name":"fs_read","arguments":{"path":"/tmp/a"}}}]}}"#,
            assembling: &assembling
        )
        #expect(first.toolCalls.count == 1)

        let second = OllamaClient.parseLine(
            #"{"message":{"tool_calls":[{"function":{"name":"fs_list","arguments":{"path":"/tmp"}}}]}}"#,
            assembling: &assembling
        )
        #expect(second.toolCalls.count == 2)
        #expect(second.toolCalls.map(\.name) == ["fs_read", "fs_list"])
    }

    @Test func mergesNameAndArgumentsForOneCall() {
        var assembling: [Int: ToolCall] = [:]
        _ = OllamaClient.parseLine(#"{"message":{"tool_calls":[{"function":{"name":"shell_run"}}]}}"#, assembling: &assembling)
        let delta = OllamaClient.parseLine(
            #"{"message":{"tool_calls":[{"function":{"name":"shell_run","arguments":{"command":"ls"}}}]}}"#,
            assembling: &assembling
        )
        #expect(delta.toolCalls.count == 1)
        #expect(delta.toolCalls.first?.arguments["command"]?.stringValue == "ls")
    }

    @Test func honoursExplicitIndexes() {
        var assembling: [Int: ToolCall] = [:]
        _ = OllamaClient.parseLine(#"{"message":{"tool_calls":[{"index":1,"function":{"name":"b"}}]}}"#, assembling: &assembling)
        let delta = OllamaClient.parseLine(#"{"message":{"tool_calls":[{"index":0,"function":{"name":"a"}}]}}"#, assembling: &assembling)
        #expect(delta.toolCalls.map(\.name) == ["a", "b"])
    }
}

struct ClaudePartialMessageTests {
    @Test func completeAssistantTextIsDroppedWhenPartialsAreOn() {
        let partial = #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"hello world"}}}"#
        let complete = #"{"type":"assistant","message":{"content":[{"type":"text","text":"hello world"},{"type":"tool_use","name":"Bash","input":{"command":"ls"}}]}}"#

        let events = [partial, complete].flatMap { ClaudeStreamParser.parse($0, includePartials: true) }
        let texts = events.compactMap { event -> String? in
            if case .text(let value) = event { return value }
            return nil
        }
        #expect(texts == ["hello world"])
        #expect(events.contains { if case .toolUse(let name, _) = $0 { return name == "Bash" }; return false })
    }

    @Test func completeAssistantTextIsKeptWhenPartialsAreOff() {
        let complete = #"{"type":"assistant","message":{"content":[{"type":"text","text":"hello world"}]}}"#
        #expect(ClaudeStreamParser.parse(complete, includePartials: false).count == 1)
    }
}

struct ProcessStreamerTests {
    @Test func largeOutputDoesNotDeadlock() async throws {
        let script = "yes aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa | head -n 20000; yes bbbbbbbbbbbbbbbbbbbbbbbbbbbbbb | head -n 20000 >&2"
        let result = try await ProcessStreamer.run(
            executable: "/bin/sh",
            arguments: ["-c", script],
            directory: nil,
            timeout: 60
        )
        #expect(result.exitCode == 0)
        #expect(result.stdout.count > 900_000)
        #expect(result.stderr.count > 500_000)
    }

    @Test func timeoutTerminatesTheChild() async throws {
        let started = Date()
        await #expect(throws: (any Error).self) {
            try await ProcessStreamer.run(
                executable: "/bin/sh",
                arguments: ["-c", "sleep 30"],
                directory: nil,
                timeout: 1
            )
        }
        #expect(Date().timeIntervalSince(started) < 15)
    }

    @Test func reportsExitCodeAndStderr() async throws {
        let result = try await ProcessStreamer.run(
            executable: "/bin/sh",
            arguments: ["-c", "echo out; echo err >&2; exit 3"],
            directory: nil,
            timeout: 20
        )
        #expect(result.exitCode == 3)
        #expect(result.stdout.contains("out"))
        #expect(result.stderr.contains("err"))
    }
}
