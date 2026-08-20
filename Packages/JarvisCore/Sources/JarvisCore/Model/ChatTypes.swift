import Foundation

public struct ChatMessage: Codable, Sendable, Equatable {
    public var role: String
    public var content: String
    public var thinking: String?
    public var toolCalls: [ToolCall]?
    public var toolName: String?

    public init(
        role: String,
        content: String,
        thinking: String? = nil,
        toolCalls: [ToolCall]? = nil,
        toolName: String? = nil
    ) {
        self.role = role
        self.content = content
        self.thinking = thinking
        self.toolCalls = toolCalls
        self.toolName = toolName
    }

    enum CodingKeys: String, CodingKey {
        case role, content, thinking
        case toolCalls = "tool_calls"
        case toolName = "tool_name"
    }

    public static func system(_ text: String) -> ChatMessage {
        ChatMessage(role: "system", content: text)
    }

    public static func user(_ text: String) -> ChatMessage {
        ChatMessage(role: "user", content: text)
    }

    public static func assistant(_ text: String, thinking: String? = nil, toolCalls: [ToolCall]? = nil) -> ChatMessage {
        ChatMessage(role: "assistant", content: text, thinking: thinking, toolCalls: toolCalls)
    }

    public static func tool(name: String, content: String) -> ChatMessage {
        ChatMessage(role: "tool", content: content, toolName: name)
    }
}

public struct ToolCall: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var arguments: [String: JSONValue]

    public init(id: String = UUID().uuidString, name: String, arguments: [String: JSONValue] = [:]) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }

    public var argumentsJSON: String {
        JSONValue.encode(arguments)
    }

    enum CodingKeys: String, CodingKey {
        case id, function, name, arguments
    }

    private enum FunctionKeys: String, CodingKey {
        case name, arguments
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        if let nested = try? container.nestedContainer(keyedBy: FunctionKeys.self, forKey: .function) {
            name = try nested.decode(String.self, forKey: .name)
            arguments = try Self.decodeArguments(nested)
        } else {
            name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
            if let value = try? container.decode(JSONValue.self, forKey: .arguments) {
                arguments = value.objectValue ?? [:]
            } else if let raw = try? container.decode(String.self, forKey: .arguments) {
                arguments = JSONValue.parse(objectJSON: raw)
            } else {
                arguments = [:]
            }
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        var nested = container.nestedContainer(keyedBy: FunctionKeys.self, forKey: .function)
        try nested.encode(name, forKey: .name)
        try nested.encode(JSONValue.object(arguments), forKey: .arguments)
    }

    private static func decodeArguments(_ nested: KeyedDecodingContainer<FunctionKeys>) throws -> [String: JSONValue] {
        if let value = try? nested.decode(JSONValue.self, forKey: .arguments) {
            switch value {
            case .object(let object): return object
            case .string(let json): return JSONValue.parse(objectJSON: json)
            default: return [:]
            }
        }
        if let raw = try? nested.decode(String.self, forKey: .arguments) {
            return JSONValue.parse(objectJSON: raw)
        }
        return [:]
    }
}

public struct ChatDelta: Sendable, Equatable {
    public var thinking: String
    public var content: String
    public var toolCalls: [ToolCall]
    public var done: Bool
    public var error: String?

    public init(thinking: String = "", content: String = "", toolCalls: [ToolCall] = [], done: Bool = false, error: String? = nil) {
        self.thinking = thinking
        self.content = content
        self.toolCalls = toolCalls
        self.done = done
        self.error = error
    }
}

public struct ToolSpec: Codable, Sendable, Equatable {
    public var type: String
    public var function: Function

    public init(name: String, description: String, parameters: JSONValue) {
        self.type = "function"
        self.function = Function(name: name, description: description, parameters: parameters)
    }

    public struct Function: Codable, Sendable, Equatable {
        public var name: String
        public var description: String
        public var parameters: JSONValue
    }
}

public protocol ChatStreaming: Sendable {
    func stream(
        messages: [ChatMessage],
        tools: [ToolSpec],
        model: String,
        think: Bool
    ) -> AsyncThrowingStream<ChatDelta, any Error>
}

public struct ChatClientConfig: Sendable {
    public var localBaseURL: URL
    public var cloudBaseURL: URL
    public var model: String
    public var think: Bool
    public var timeout: TimeInterval

    public init(
        localBaseURL: URL = URL(string: "http://127.0.0.1:11434")!,
        cloudBaseURL: URL = URL(string: "https://ollama.com")!,
        model: String = "glm-5.2:cloud",
        think: Bool = true,
        timeout: TimeInterval = 300
    ) {
        self.localBaseURL = localBaseURL
        self.cloudBaseURL = cloudBaseURL
        self.model = model
        self.think = think
        self.timeout = timeout
    }
}

public struct OllamaError: Error, Sendable, LocalizedError {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
