import Foundation
import Testing
@testable import JarvisCore

struct FixtureLoader {
    static func text(_ name: String) throws -> String {
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        let url = Bundle.module.url(forResource: stem, withExtension: ext, subdirectory: "Fixtures")
            ?? Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")
            ?? Bundle.module.url(forResource: name, withExtension: nil)
        guard let url else { throw OllamaError("missing fixture \(name)") }
        return try String(contentsOf: url, encoding: .utf8)
    }
}

struct NDJSONStreamTests {
    @Test func splitsLinesAndIgnoresBlanks() {
        let lines = NDJSONStream.lines(from: " {\"a\":1}\n\n{\"b\":2}\r\n")
        #expect(lines.count == 2)
        #expect(lines[0].contains("a"))
    }
}

struct ClaudeStreamParserTests {
    @Test func parsesOfficialStyleFixture() throws {
        let text = try FixtureLoader.text("claude-stream.jsonl")
        let events = NDJSONStream.lines(from: text).flatMap(ClaudeStreamParser.parse)
        #expect(events.contains { if case .session(let id) = $0 { return id == "sess_abc123" }; return false })
        #expect(events.contains { if case .toolUse(let name, _) = $0 { return name == "Bash" }; return false })
        #expect(events.contains { if case .toolResult(_, let output) = $0 { return output.contains("hello") }; return false })
        #expect(events.contains { if case .text(let text) = $0 { return text.contains("hello.swift") }; return false })
        #expect(events.contains { if case .result(let text) = $0 { return text.contains("hello.swift") }; return false })
    }

    @Test func ignoresUnknownFields() {
        let events = ClaudeStreamParser.parse(#"{"type":"mystery","foo":1,"session_id":"x"}"#)
        #expect(events.isEmpty || events.contains { if case .raw = $0 { return true }; return false } || events.contains { if case .session = $0 { return true }; return false })
    }
}

struct CodexJSONLParserTests {
    @Test func parsesExecFixture() throws {
        let text = try FixtureLoader.text("codex-exec.jsonl")
        let events = NDJSONStream.lines(from: text).flatMap(CodexJSONLParser.parse)
        #expect(events.contains { if case .session(let id) = $0 { return id == "thr_abc" }; return false })
        #expect(events.contains { if case .toolUse(let name, _) = $0 { return name == "command" }; return false })
        #expect(events.contains { if case .text(let text) = $0 { return text.contains("hello.swift") }; return false })
        #expect(events.contains { if case .error(let message) = $0 { return message.contains("ignored") }; return false })
    }
}

struct OllamaParserTests {
    @Test func parsesToolCallAndDone() throws {
        let text = try FixtureLoader.text("ollama-chat.jsonl")
        let lines = NDJSONStream.lines(from: text)
        var assembling: [Int: ToolCall] = [:]
        let first = OllamaClient.parseLine(lines[0], assembling: &assembling)
        #expect(first.toolCalls.first?.name == "harness_list")
        #expect(first.thinking.contains("need"))
        let second = OllamaClient.parseLine(lines[1], assembling: &assembling)
        #expect(second.done)
        #expect(second.content == "ok")
    }
}
