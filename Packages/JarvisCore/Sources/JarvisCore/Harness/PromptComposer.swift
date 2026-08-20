import Foundation

public struct PromptProfile: Sendable, Equatable {
    public var id: String
    public var preamble: String
    public var styleNotes: String

    public init(id: String, preamble: String, styleNotes: String) {
        self.id = id
        self.preamble = preamble
        self.styleNotes = styleNotes
    }

    public static let claude = PromptProfile(
        id: "claude",
        preamble: "You are Claude Code. Follow the brief exactly. Prefer editing existing files over rewriting trees.",
        styleNotes: "Use explicit file paths. State which tools you may use. Keep the brief short. Do not ask the user to paste files that are already in the working directory."
    )

    public static let codex = PromptProfile(
        id: "codex",
        preamble: "You are Codex executing a bounded engineering task.",
        styleNotes: "State the task, acceptance criteria, and sandbox notes. Prefer a single coherent change. Do not expand scope."
    )

    public static let gui = PromptProfile(
        id: "gui",
        preamble: "You are chatting inside a desktop coding app. Produce a single message the user could have typed.",
        styleNotes: "No slash-command dumps. One clear instruction. Mention file paths in backticks."
    )
}

public struct PromptComposer: Sendable {
    public var profiles: [String: PromptProfile]

    public init(profiles: [String: PromptProfile] = [
        "claude": .claude,
        "codex": .codex,
        "claude-desktop": .gui,
        "codex-desktop": .gui,
        "cursor": .gui,
    ]) {
        self.profiles = profiles
    }

    public func compose(
        harness: String,
        userRequest: String,
        workingDirectory: String?,
        extraContext: String? = nil
    ) -> String {
        let profile = profiles[harness] ?? .gui
        var parts: [String] = [profile.preamble, "", profile.styleNotes, "", "Task:", userRequest.trimmingCharacters(in: .whitespacesAndNewlines)]
        if let workingDirectory, !workingDirectory.isEmpty {
            parts.append(contentsOf: ["", "Working directory: \(workingDirectory)"])
        }
        if let extraContext, !extraContext.isEmpty {
            parts.append(contentsOf: ["", "Context:", extraContext])
        }
        if harness == "codex" {
            parts.append(contentsOf: [
                "",
                "Acceptance criteria:",
                "- The requested change exists in the working tree.",
                "- No unrelated files are modified.",
                "- If blocked, report the blocker instead of looping.",
            ])
        }
        return parts.joined(separator: "\n")
    }

    /// When a harness asks a question or returns an error, GLM should send this follow-up without waiting for the user.
    public func repair(harness: String, previousPrompt: String, harnessOutput: String) -> String {
        let looksLikeQuestion = harnessOutput.contains("?") || harnessOutput.lowercased().contains("clarify") || harnessOutput.lowercased().contains("which file")
        let looksLikeError = harnessOutput.lowercased().contains("error") || harnessOutput.lowercased().contains("failed") || harnessOutput.lowercased().contains("denied")
        var parts: [String] = [
            "This is an automatic follow-up from the Jarvis orchestrator. Do not ask the human; continue the original task.",
            "",
            "Original prompt:",
            previousPrompt,
            "",
            "Your last output:",
            clip(harnessOutput, limit: 4_000),
            "",
        ]
        if looksLikeError {
            parts.append("The last step failed. Diagnose from the output, fix it, and finish the original task.")
        } else if looksLikeQuestion {
            parts.append("You asked a question. Infer the most reasonable default from the original prompt and proceed. If a path is missing, search the working directory.")
        } else {
            parts.append("Continue until the original task meets its acceptance criteria. Do not restart from scratch.")
        }
        _ = harness
        return parts.joined(separator: "\n")
    }

    public func needsRepair(_ output: String) -> Bool {
        let lower = output.lowercased()
        if output.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") { return true }
        let markers = ["error", "failed", "i need", "could you", "please specify", "which file", "clarify", "permission denied"]
        return markers.contains { lower.contains($0) }
    }

    private func clip(_ text: String, limit: Int) -> String {
        if text.count <= limit { return text }
        return String(text.prefix(limit)) + "\n…"
    }
}
