import Foundation

/// Maps Claude Code `--output-format stream-json` lines onto `HarnessEvent`. Unknown fields are ignored.
public enum ClaudeStreamParser {
    /// With `--include-partial-messages` the assistant text also arrives as `stream_event` deltas,
    /// so the complete assistant message must be dropped or every reply is emitted twice.
    public static func parse(_ line: String, includePartials: Bool) -> [HarnessEvent] {
        let events = parse(line)
        guard includePartials, isCompleteAssistantMessage(line) else { return events }
        return events.filter { event in
            switch event {
            case .text, .thinking: return false
            default: return true
            }
        }
    }

    private static func isCompleteAssistantMessage(_ line: String) -> Bool {
        guard let data = line.data(using: .utf8),
              let object = try? JSONDecoder().decode(JSONValue.self, from: data)
        else { return false }
        return object.string("type") == "assistant"
    }

    public static func parse(_ line: String) -> [HarnessEvent] {
        guard let data = line.data(using: .utf8),
              let object = try? JSONDecoder().decode(JSONValue.self, from: data)
        else {
            return [.raw(line)]
        }
        let type = object.string("type") ?? ""
        switch type {
        case "system":
            if let session = object.string("session_id") {
                return [.session(id: session)]
            }
            return []
        case "assistant":
            return parseAssistant(object["message"] ?? object)
        case "user":
            return parseUser(object["message"] ?? object)
        case "result":
            let text = object.string("result") ?? ""
            if object.bool("is_error") == true {
                return [.error(text.isEmpty ? "claude result error" : text)]
            }
            return text.isEmpty ? [] : [.result(text)]
        case "stream_event":
            return parseStreamEvent(object["event"] ?? .null)
        case "error":
            return [.error(object.string("error") ?? object.string("message") ?? line)]
        default:
            if let session = object.string("session_id"), type == "init" || object.string("subtype") == "init" {
                return [.session(id: session)]
            }
            return []
        }
    }

    private static func parseAssistant(_ message: JSONValue) -> [HarnessEvent] {
        var events: [HarnessEvent] = []
        let content = message["content"]
        if let blocks = content?.arrayValue {
            for block in blocks {
                switch block.string("type") ?? "" {
                case "text":
                    if let text = block.string("text"), !text.isEmpty { events.append(.text(text)) }
                case "tool_use":
                    let name = block.string("name") ?? "tool"
                    let input = block["input"]?.prettyJSON ?? "{}"
                    events.append(.toolUse(name: name, input: input))
                case "thinking":
                    if let text = block.string("thinking") ?? block.string("text") {
                        events.append(.thinking(text))
                    }
                default:
                    break
                }
            }
        } else if let text = content?.stringValue, !text.isEmpty {
            events.append(.text(text))
        }
        return events
    }

    private static func parseUser(_ message: JSONValue) -> [HarnessEvent] {
        guard let blocks = message["content"]?.arrayValue else { return [] }
        return blocks.compactMap { block in
            guard (block.string("type") ?? "") == "tool_result" else { return nil }
            let name = block.string("tool_use_id") ?? "tool"
            let output = block.string("content") ?? block["content"]?.prettyJSON ?? ""
            return .toolResult(name: name, output: output)
        }
    }

    private static func parseStreamEvent(_ event: JSONValue) -> [HarnessEvent] {
        let type = event.string("type") ?? ""
        if type == "content_block_delta" {
            let delta = event["delta"]
            if let text = delta?.string("text"), !text.isEmpty {
                return [.text(text)]
            }
            if let thinking = delta?.string("thinking"), !thinking.isEmpty {
                return [.thinking(thinking)]
            }
        }
        return []
    }
}

public struct ClaudeCodeCLIDriver: HarnessDriver {
    public let id = "claude"
    public let capabilities = HarnessCaps.cli
    public var executable: String

    public init(executable: String? = nil) {
        self.executable = executable ?? ProcessStreamer.which("claude") ?? "/usr/local/bin/claude"
    }

    public func send(_ prompt: String, session: HarnessSession?) async throws -> any HarnessRun {
        var arguments = [
            "-p", prompt,
            "--output-format", "stream-json",
            "--include-partial-messages",
            "--verbose",
        ]
        if let cwd = session?.workingDirectory, !cwd.isEmpty {
            arguments.append(contentsOf: ["--add-dir", cwd])
        }
        if let resume = session?.id, !resume.isEmpty {
            arguments.append(contentsOf: ["--resume", resume])
        }
        return CLIHarnessRun(
            executable: executable,
            arguments: arguments,
            directory: session?.workingDirectory,
            parse: { ClaudeStreamParser.parse($0, includePartials: true) }
        )
    }
}

final class CLIHarnessRun: HarnessRun, @unchecked Sendable {
    let events: AsyncStream<HarnessEvent>
    private let task: Task<Void, Never>

    init(
        executable: String,
        arguments: [String],
        directory: String?,
        parse: @escaping @Sendable (String) -> [HarnessEvent],
        finish: (@Sendable () -> [HarnessEvent])? = nil
    ) {
        let (stream, continuation) = AsyncStream.makeStream(of: HarnessEvent.self)
        self.events = stream
        self.task = Task {
            do {
                for try await line in ProcessStreamer.lines(
                    executable: executable,
                    arguments: arguments,
                    directory: directory
                ) {
                    try Task.checkCancellation()
                    for event in parse(line) {
                        continuation.yield(event)
                    }
                }
            } catch is CancellationError {
                continuation.yield(.error("cancelled"))
            } catch {
                continuation.yield(.error(error.localizedDescription))
            }
            // Always runs so the driver can flush a final artifact and clean up temp files.
            for event in finish?() ?? [] {
                continuation.yield(event)
            }
            continuation.finish()
        }
    }

    func cancel() {
        task.cancel()
    }
}
