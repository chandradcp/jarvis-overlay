import Foundation

public enum ApprovalMode: String, Codable, Sendable, CaseIterable {
    case auto
    case ask
    case never
}

public struct ApprovalPolicy: Sendable, Codable, Equatable {
    public var defaults: [String: ApprovalMode]

    public static let standard = ApprovalPolicy(defaults: [
        "harness_list": .auto,
        "harness_read": .auto,
        "harness_send": .ask,
        "harness_cancel": .ask,
        "fs_read": .auto,
        "fs_list": .auto,
        "fs_write": .ask,
        "shell_run": .ask,
        "screen_capture": .auto,
        "ui_tree": .auto,
        "ui_click": .ask,
        "ui_type": .ask,
        "notify": .auto,
        "ask_user": .auto,
        "remember": .auto,
        "recall": .auto,
        "wait": .auto,
    ])

    public init(defaults: [String: ApprovalMode]) {
        self.defaults = defaults
    }

    public func mode(for tool: String) -> ApprovalMode {
        defaults[tool] ?? .ask
    }
}

public struct ApprovalRequest: Sendable, Identifiable, Equatable {
    public var id: String
    public var tool: String
    public var arguments: [String: JSONValue]
    public var reason: String

    public init(id: String = UUID().uuidString, tool: String, arguments: [String: JSONValue], reason: String = "") {
        self.id = id
        self.tool = tool
        self.arguments = arguments
        self.reason = reason
    }
}

public enum ApprovalDecision: Sendable, Equatable {
    case allow
    case deny
    case alwaysAllowThisSession
}

public protocol ApprovalGate: Sendable {
    func decide(_ request: ApprovalRequest) async -> ApprovalDecision
}

public struct AutoApprovalGate: ApprovalGate {
    public init() {}
    public func decide(_ request: ApprovalRequest) async -> ApprovalDecision {
        _ = request
        return .allow
    }
}

public struct DenyApprovalGate: ApprovalGate {
    public init() {}
    public func decide(_ request: ApprovalRequest) async -> ApprovalDecision {
        _ = request
        return .deny
    }
}

/// CLI gate: auto-allow when `yes` is set, otherwise deny tools that require a TTY.
public struct CLIApprovalGate: ApprovalGate {
    public var yes: Bool
    public init(yes: Bool) { self.yes = yes }
    public func decide(_ request: ApprovalRequest) async -> ApprovalDecision {
        _ = request
        return yes ? .allow : .deny
    }
}
