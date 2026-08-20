import Foundation

/// Maps `codex exec --json` JSONL lines onto `HarnessEvent`. Unknown types are ignored.
public enum CodexJSONLParser {
    public static func parse(_ line: String) -> [HarnessEvent] {
        guard let data = line.data(using: .utf8),
              let object = try? JSONDecoder().decode(JSONValue.self, from: data)
        else {
            return [.raw(line)]
        }
        let type = object.string("type") ?? object.string("event") ?? ""
        if let thread = object.string("thread_id") ?? object.string("session_id") ?? object.string("id"),
           type == "thread.started" || type == "session_created" || type == "thread.updated" {
            return [.session(id: thread)]
        }
        switch type {
        case "item.completed", "item.updated", "agent.message", "message":
            return parseItem(object["item"] ?? object)
        case "turn.completed", "turn.complete":
            if let text = object.string("last_agent_message") ?? object["result"]?.stringValue {
                return [.result(text)]
            }
            return []
        case "error", "turn.failed":
            return [.error(object.string("message") ?? object.string("error") ?? line)]
        case "item.started":
            if let item = object["item"] {
                if (item.string("type") ?? "") == "command_execution" {
                    return [.toolUse(name: "command", input: item.string("command") ?? "")]
                }
            }
            return []
        default:
            if let text = object.string("text"), type.contains("delta") {
                return [.text(text)]
            }
            return []
        }
    }

    private static func parseItem(_ item: JSONValue) -> [HarnessEvent] {
        let kind = item.string("type") ?? item.string("item_type") ?? ""
        switch kind {
        case "agent_message", "message", "agent-message":
            if let text = item.string("text") ?? item.string("content"), !text.isEmpty {
                return [.text(text)]
            }
        case "command_execution", "command":
            let command = item.string("command") ?? ""
            let output = item.string("aggregated_output") ?? item.string("output") ?? ""
            var events: [HarnessEvent] = []
            if !command.isEmpty { events.append(.toolUse(name: "command", input: command)) }
            if !output.isEmpty { events.append(.toolResult(name: "command", output: output)) }
            return events
        case "reasoning", "thinking":
            if let text = item.string("text"), !text.isEmpty { return [.thinking(text)] }
        default:
            break
        }
        return []
    }
}

public struct CodexCLIDriver: HarnessDriver {
    public let id = "codex"
    public let capabilities = HarnessCaps.cli
    public var executable: String

    public init(executable: String? = nil) {
        self.executable = executable ?? ProcessStreamer.which("codex") ?? "/usr/local/bin/codex"
    }

    public func send(_ prompt: String, session: HarnessSession?) async throws -> any HarnessRun {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("jarvis-codex-\(UUID().uuidString).txt")
        var arguments: [String] = []
        if let resume = session?.id, !resume.isEmpty {
            arguments.append(contentsOf: ["exec", "resume", resume, "--json", "--skip-git-repo-check", "--output-last-message", tmp.path, prompt])
        } else {
            arguments.append(contentsOf: ["exec", "--json", "--skip-git-repo-check", "--output-last-message", tmp.path, prompt])
        }
        if let cwd = session?.workingDirectory {
            arguments.insert(contentsOf: ["-C", cwd], at: 1)
        }
        return CLIHarnessRun(
            executable: executable,
            arguments: arguments,
            directory: session?.workingDirectory,
            parse: CodexJSONLParser.parse,
            finish: {
                defer { try? FileManager.default.removeItem(at: tmp) }
                guard let last = try? String(contentsOf: tmp, encoding: .utf8),
                      !last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { return [] }
                return [.result(last)]
            }
        )
    }
}
