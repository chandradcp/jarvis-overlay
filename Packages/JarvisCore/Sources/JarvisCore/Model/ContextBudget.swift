import Foundation

public struct ContextBudgetConfig: Sendable {
    public var keepLastMessages: Int
    public var maxChars: Int

    public init(keepLastMessages: Int = 12, maxChars: Int = 48_000) {
        self.keepLastMessages = keepLastMessages
        self.maxChars = maxChars
    }
}

/// Keeps the last N turns intact and folds older ones into a rolling summary.
public struct ContextBudget: Sendable {
    public var config: ContextBudgetConfig

    public init(config: ContextBudgetConfig = ContextBudgetConfig()) {
        self.config = config
    }

    public func compact(_ messages: [ChatMessage]) -> [ChatMessage] {
        guard !messages.isEmpty else { return messages }
        let system = messages.filter { $0.role == "system" }
        let rest = messages.filter { $0.role != "system" }
        if rest.count <= config.keepLastMessages, totalChars(messages) <= config.maxChars {
            return messages
        }
        var keepCount = min(config.keepLastMessages, rest.count)
        // A tool result is only meaningful next to the assistant turn that requested it;
        // dropping that assistant message leaves an orphan the model (and Ollama) rejects.
        while keepCount < rest.count, rest[rest.count - keepCount].role == "tool" {
            keepCount += 1
        }
        let kept = Array(rest.suffix(keepCount))
        let older = Array(rest.prefix(rest.count - keepCount))
        var result = system
        if !older.isEmpty {
            result.append(.system("Rolling summary of earlier turns:\n\(summarize(older))"))
        }
        result.append(contentsOf: kept)
        if totalChars(result) > config.maxChars {
            return trimToCharBudget(result)
        }
        return result
    }

    public func summarize(_ messages: [ChatMessage]) -> String {
        let lines = messages.prefix(40).map { message -> String in
            let body = message.content.replacingOccurrences(of: "\n", with: " ")
            let clipped = body.count > 280 ? String(body.prefix(280)) + "…" : body
            if let calls = message.toolCalls, !calls.isEmpty {
                let names = calls.map(\.name).joined(separator: ", ")
                return "- \(message.role) [tools: \(names)]: \(clipped)"
            }
            return "- \(message.role): \(clipped)"
        }
        return lines.joined(separator: "\n")
    }

    private func totalChars(_ messages: [ChatMessage]) -> Int {
        messages.reduce(0) { $0 + $1.content.count + ($1.thinking?.count ?? 0) }
    }

    private func trimToCharBudget(_ messages: [ChatMessage]) -> [ChatMessage] {
        var result = messages
        var chars = totalChars(result)
        var index = result.firstIndex(where: { $0.role != "system" }) ?? result.startIndex
        while chars > config.maxChars, index < result.endIndex {
            if result[index].role != "system" {
                let original = result[index].content
                if original.count > 400 {
                    result[index].content = String(original.prefix(200)) + "\n…\n" + String(original.suffix(120))
                    chars = totalChars(result)
                }
            }
            index = result.index(after: index)
            if index == result.endIndex { break }
        }
        return result
    }
}
