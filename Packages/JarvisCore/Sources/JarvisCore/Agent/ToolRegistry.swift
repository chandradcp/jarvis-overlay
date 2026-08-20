import Foundation

public protocol ToolHandler: Sendable {
    var spec: ToolSpec { get }
    func call(_ arguments: [String: JSONValue]) async throws -> ToolResult
}

public protocol DesktopAutomation: Sendable {
    func capture() async throws -> String
    func tree(app: String?) async throws -> String
    func click(elementID: String) async throws -> String
    func type(text: String) async throws -> String
}

public protocol UserAsker: Sendable {
    func ask(_ prompt: String) async -> String
}

public protocol Notifier: Sendable {
    func notify(title: String, body: String) async
}

public struct PrintNotifier: Notifier {
    public init() {}
    public func notify(title: String, body: String) async {
        fputs("[notify] \(title): \(body)\n", stderr)
    }
}

public struct CLIUserAsker: UserAsker {
    public var canned: String
    public init(canned: String = "") { self.canned = canned }
    public func ask(_ prompt: String) async -> String {
        if !canned.isEmpty { return canned }
        fputs("ask_user: \(prompt)\n", stderr)
        return ""
    }
}

public actor ToolRegistry {
    private var handlers: [String: any ToolHandler]
    public private(set) var policy: ApprovalPolicy
    private var sessionAllow: Set<String> = []

    public init(handlers: [any ToolHandler] = [], policy: ApprovalPolicy = .standard) {
        var map: [String: any ToolHandler] = [:]
        for handler in handlers {
            map[handler.spec.function.name] = handler
        }
        self.handlers = map
        self.policy = policy
    }

    public func register(_ handler: any ToolHandler) {
        handlers[handler.spec.function.name] = handler
    }

    public func setPolicy(_ policy: ApprovalPolicy) {
        self.policy = policy
        sessionAllow.removeAll()
    }

    /// "Always allow this session" must not outlive the agent session that granted it.
    public func clearSessionApprovals() {
        sessionAllow.removeAll()
    }

    public func specs() -> [ToolSpec] {
        handlers.values.map(\.spec).sorted { $0.function.name < $1.function.name }
    }

    public func names() -> [String] {
        handlers.keys.sorted()
    }

    public func execute(
        _ call: ToolCall,
        gate: any ApprovalGate
    ) async throws -> ToolResult {
        guard let handler = handlers[call.name] else {
            return ToolResult(output: "unknown tool: \(call.name)", isError: true)
        }
        let mode = policy.mode(for: call.name)
        switch mode {
        case .never:
            return ToolResult(output: "tool \(call.name) is disabled", isError: true)
        case .auto:
            break
        case .ask:
            if !sessionAllow.contains(call.name) {
                let decision = await gate.decide(
                    ApprovalRequest(id: call.id, tool: call.name, arguments: call.arguments)
                )
                switch decision {
                case .allow:
                    break
                case .alwaysAllowThisSession:
                    sessionAllow.insert(call.name)
                case .deny:
                    throw AgentLoopError.denied(call.name)
                }
            }
        }
        return try await handler.call(call.arguments)
    }
}

public enum ToolSchema {
    public static func object(properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        var object: [String: JSONValue] = [
            "type": .string("object"),
            "properties": .object(properties),
        ]
        if !required.isEmpty {
            object["required"] = .array(required.map(JSONValue.string))
        }
        return .object(object)
    }

    public static func string(_ description: String) -> JSONValue {
        .object(["type": .string("string"), "description": .string(description)])
    }

    public static func number(_ description: String) -> JSONValue {
        .object(["type": .string("number"), "description": .string(description)])
    }
}
