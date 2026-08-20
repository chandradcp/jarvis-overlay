import Foundation

public struct TaskPlanItem: Sendable, Codable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var done: Bool

    public init(id: String = UUID().uuidString, title: String, done: Bool = false) {
        self.id = id
        self.title = title
        self.done = done
    }
}

public struct TaskPlan: Sendable, Codable, Equatable {
    public var items: [TaskPlanItem]
    public var notes: String

    public init(items: [TaskPlanItem] = [], notes: String = "") {
        self.items = items
        self.notes = notes
    }

    public var isComplete: Bool {
        !items.isEmpty && items.allSatisfy(\.done)
    }

    public var checklistText: String {
        guard !items.isEmpty else { return notes }
        let lines = items.map { item in
            "\(item.done ? "- [x]" : "- [ ]") \(item.title)"
        }
        if notes.isEmpty { return lines.joined(separator: "\n") }
        return lines.joined(separator: "\n") + "\n\n" + notes
    }

    public func checking(id: String) -> TaskPlan {
        var copy = self
        copy.items = items.map { item in
            var next = item
            if item.id == id || item.title == id { next.done = true }
            return next
        }
        return copy
    }

    public static func shouldPlan(_ text: String) -> Bool {
        if text.count >= 220 { return true }
        let separators = CharacterSet(charactersIn: ".\n;")
        let sentences = text.components(separatedBy: separators).filter { $0.trimmingCharacters(in: .whitespaces).count > 12 }
        return sentences.count >= 3
    }

    public static func parse(_ text: String) -> TaskPlan? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var items: [TaskPlanItem] = []
        var notes: [String] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("- [") || trimmed.hasPrefix("* [") {
                let done = trimmed.contains("[x]") || trimmed.contains("[X]")
                let title = trimmed
                    .replacingOccurrences(of: "- [x]", with: "")
                    .replacingOccurrences(of: "- [X]", with: "")
                    .replacingOccurrences(of: "- [ ]", with: "")
                    .replacingOccurrences(of: "* [x]", with: "")
                    .replacingOccurrences(of: "* [ ]", with: "")
                    .trimmingCharacters(in: .whitespaces)
                if !title.isEmpty {
                    items.append(TaskPlanItem(title: title, done: done))
                }
            } else if !trimmed.isEmpty {
                notes.append(trimmed)
            }
        }
        guard !items.isEmpty else { return nil }
        return TaskPlan(items: items, notes: notes.joined(separator: "\n"))
    }
}
