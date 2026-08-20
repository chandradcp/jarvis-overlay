import Foundation
import JarvisCore

enum GhostText {
    /// Keep only a short append. Tiny models often rewrite the draft or babble.
    static func sanitize(draft: String, raw: String) -> String {
        var text = raw
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "*", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        let lower = text.lowercased()
        let banned = ["continue this", "user prompt", "as an ai", "next:", "input:", "continuation"]
        if banned.contains(where: { lower.contains($0) }) { return "" }

        let draftLower = draft.lowercased()
        if lower.hasPrefix(draftLower) {
            text = String(text.dropFirst(draftLower.count)).trimmingCharacters(in: .whitespaces)
        }
        guard !text.isEmpty else { return "" }

        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return "" }

        let repeats = Dictionary(grouping: words.map { $0.lowercased() }, by: { $0 }).mapValues(\.count)
        if repeats.values.contains(where: { $0 >= 3 }) { return "" }

        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        let cjk = text.unicodeScalars.filter { (0x4E00 as UInt32)...0x9FFF ~= $0.value }
        if !letters.isEmpty, cjk.count * 2 > letters.count { return "" }

        let draftWords = draft.split(whereSeparator: \.isWhitespace).map(String.init)
        if let first = words.first, let origin = draftWords.first {
            if origin.count >= 3,
               first.lowercased() != origin.lowercased(),
               levenshtein(first.lowercased(), origin.lowercased()) <= 1
            {
                return ""
            }
        }

        if !draft.hasSuffix(" "), let last = draftWords.last, let first = words.first {
            let lastLower = last.lowercased()
            let firstLower = first.lowercased()
            if firstLower.hasPrefix(lastLower), first.count > last.count {
                var rest = String(first.dropFirst(last.count))
                if words.count > 1 {
                    rest += " " + words.dropFirst().prefix(4).joined(separator: " ")
                }
                return clip(rest)
            }
            if levenshtein(firstLower, lastLower) <= 2, abs(first.count - last.count) <= 2, firstLower != lastLower {
                return ""
            }
        }

        var out = words.prefix(5).joined(separator: " ")
        if !draft.hasSuffix(" "), !out.hasPrefix(" ") {
            out = " " + out
        }
        return clip(out)
    }

    private static func clip(_ text: String) -> String {
        if text.count <= 42 { return text }
        return String(text.prefix(42))
    }

    static func levenshtein(_ a: String, _ b: String) -> Int {
        let aChars = Array(a), bChars = Array(b)
        var previous = Array(0...bChars.count)
        for (i, ac) in aChars.enumerated() {
            var current = [i + 1]
            for (j, bc) in bChars.enumerated() {
                current.append(min(previous[j + 1] + 1, current[j] + 1, previous[j] + (ac == bc ? 0 : 1)))
            }
            previous = current
        }
        return previous.last ?? 99
    }
}

actor Ghostwriter {
    static let shared = Ghostwriter()
    private let client = OllamaClient()
    private var inFlight: Task<String, Never>?

    func complete(_ draft: String) async -> String {
        inFlight?.cancel()
        let model = await MainActor.run { AppSettings.shared.ghostModel }
        let task = Task<String, Never> {
            do {
                try Task.checkCancellation()
                let prompt = """
                Append at most 5 words to finish this typed message. Same language as the input. Output only the words to add, never repeat the input.

                \(draft)
                """
                let raw = try await client.generate(
                    prompt: prompt,
                    model: model,
                    numPredict: 8,
                    stop: ["\n", "INPUT", "NEXT"]
                )
                try Task.checkCancellation()
                return GhostText.sanitize(draft: draft, raw: raw)
            } catch {
                return ""
            }
        }
        inFlight = task
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }
}
