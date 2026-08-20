import Foundation

/// Streams `/api/chat` NDJSON from a local Ollama daemon, falling back to ollama.com with a Keychain bearer token.
public final class OllamaClient: ChatStreaming, Sendable {
    private let config: ChatClientConfig
    private let session: URLSession
    private let apiKeyProvider: @Sendable () -> String?

    public init(
        config: ChatClientConfig = ChatClientConfig(),
        session: URLSession? = nil,
        apiKeyProvider: @escaping @Sendable () -> String? = { KeychainStore.get(.ollamaAPIKey) }
    ) {
        self.config = config
        if let session {
            self.session = session
        } else {
            let sessionConfig = URLSessionConfiguration.ephemeral
            sessionConfig.timeoutIntervalForRequest = config.timeout
            sessionConfig.timeoutIntervalForResource = config.timeout
            self.session = URLSession(configuration: sessionConfig)
        }
        self.apiKeyProvider = apiKeyProvider
    }

    public func stream(
        messages: [ChatMessage],
        tools: [ToolSpec],
        model: String,
        think: Bool
    ) -> AsyncThrowingStream<ChatDelta, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.streamChat(
                        messages: messages,
                        tools: tools,
                        model: model,
                        think: think,
                        continuation: continuation
                    )
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func generate(
        prompt: String,
        model: String,
        numPredict: Int,
        stop: [String] = []
    ) async throws -> String {
        let body: [String: JSONValue] = [
            "model": .string(model),
            "prompt": .string(prompt),
            "stream": .bool(false),
            "options": .object([
                "num_predict": .number(Double(numPredict)),
                "temperature": .number(0.2),
                "stop": .array(stop.map(JSONValue.string)),
            ]),
        ]
        let data = try JSONEncoder().encode(JSONValue.object(body))
        var request = URLRequest(url: config.localBaseURL.appending(path: "api/generate"))
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 8
        let (responseData, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw OllamaError("generate failed: \(String(data: responseData, encoding: .utf8) ?? "")")
        }
        struct GenerateResponse: Decodable { var response: String? }
        return try JSONDecoder().decode(GenerateResponse.self, from: responseData).response ?? ""
    }

    public func ping(model: String? = nil) async -> Bool {
        var request = URLRequest(url: config.localBaseURL.appending(path: "api/tags"))
        request.timeoutInterval = 2
        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return false }
            return true
        } catch {
            return false
        }
    }

    private func streamChat(
        messages: [ChatMessage],
        tools: [ToolSpec],
        model: String,
        think: Bool,
        continuation: AsyncThrowingStream<ChatDelta, any Error>.Continuation
    ) async throws {
        var lastError: (any Error)?
        for attempt in makeEndpoints() {
            do {
                try Task.checkCancellation()
                try await streamOnce(
                    url: attempt.url,
                    headers: attempt.headers,
                    messages: messages,
                    tools: tools,
                    model: model,
                    think: think,
                    continuation: continuation
                )
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let text = error.localizedDescription
                if think, text.localizedCaseInsensitiveContains("does not support thinking") {
                    do {
                        try await streamOnce(
                            url: attempt.url,
                            headers: attempt.headers,
                            messages: messages,
                            tools: tools,
                            model: model,
                            think: false,
                            continuation: continuation
                        )
                        return
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        lastError = error
                    }
                } else {
                    lastError = error
                }
            }
        }
        throw lastError ?? OllamaError("Ollama is unreachable")
    }

    private struct Endpoint {
        var url: URL
        var headers: [String: String]
    }

    private func makeEndpoints() -> [Endpoint] {
        var endpoints: [Endpoint] = [
            Endpoint(url: config.localBaseURL.appending(path: "api/chat"), headers: [:]),
        ]
        if let key = apiKeyProvider(), !key.isEmpty {
            endpoints.append(
                Endpoint(
                    url: config.cloudBaseURL.appending(path: "api/chat"),
                    headers: ["Authorization": "Bearer \(key)"]
                )
            )
        }
        return endpoints
    }

    private func streamOnce(
        url: URL,
        headers: [String: String],
        messages: [ChatMessage],
        tools: [ToolSpec],
        model: String,
        think: Bool,
        continuation: AsyncThrowingStream<ChatDelta, any Error>.Continuation
    ) async throws {
        var payload: [String: JSONValue] = [
            "model": .string(model),
            "stream": .bool(true),
            "think": .bool(think),
            "messages": try encodeMessages(messages),
        ]
        if !tools.isEmpty {
            payload["tools"] = try encodeTools(tools)
        }
        let body = try JSONEncoder().encode(JSONValue.object(payload))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let (bytes, response) = try await session.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            var errorBody = ""
            for try await line in bytes.lines {
                errorBody += line
                if errorBody.count > 2_000 { break }
            }
            throw OllamaError("HTTP \(http.statusCode) from \(url.host ?? ""): \(errorBody)")
        }

        var assembledCalls: [Int: ToolCall] = [:]
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard !line.isEmpty else { continue }
            let delta = Self.parseLine(line, assembling: &assembledCalls)
            if let error = delta.error {
                if delta.done { throw OllamaError(error) }
                // A single unparsable line (daemon log noise, keepalive) must not kill the turn.
                continue
            }
            continuation.yield(delta)
            if delta.done { break }
        }
    }

    public static func parseDelta(_ line: String) -> ChatDelta {
        var assembling: [Int: ToolCall] = [:]
        return parseLine(line, assembling: &assembling)
    }

    public static func parseLine(_ line: String, assembling: inout [Int: ToolCall]) -> ChatDelta {
        guard let data = line.data(using: .utf8),
              let object = try? JSONDecoder().decode(JSONValue.self, from: data)
        else {
            return ChatDelta(error: "malformed NDJSON")
        }
        if let error = object.string("error") {
            return ChatDelta(done: true, error: error)
        }
        let message = object["message"]
        let thinking = message?.string("thinking") ?? ""
        let content = message?.string("content") ?? ""
        var calls: [ToolCall] = []
        if let rawCalls = message?["tool_calls"]?.arrayValue {
            for (offset, raw) in rawCalls.enumerated() {
                let function = raw["function"]
                let name = function?.string("name") ?? raw.string("name") ?? ""
                let args: [String: JSONValue]
                if let object = function?["arguments"]?.objectValue {
                    args = object
                } else if let json = function?["arguments"]?.stringValue {
                    args = JSONValue.parse(objectJSON: json)
                } else {
                    args = [:]
                }
                let slot = raw.int("index") ?? function?.int("index") ?? freeSlot(for: name, at: offset, in: assembling)
                var existing = assembling[slot] ?? ToolCall(name: name, arguments: args)
                if !name.isEmpty { existing.name = name }
                if !args.isEmpty { existing.arguments.merge(args) { _, new in new } }
                assembling[slot] = existing
            }
            // Calls can arrive one chunk at a time; the delta carries every call assembled so far
            // so the caller can keep replacing its list without dropping earlier ones.
            calls = assembling.keys.sorted().compactMap { assembling[$0] }
        }
        let done = object.flag("done")
        return ChatDelta(thinking: thinking, content: content, toolCalls: calls, done: done)
    }

    private static func freeSlot(for name: String, at offset: Int, in assembling: [Int: ToolCall]) -> Int {
        guard let existing = assembling[offset] else { return offset }
        if name.isEmpty || existing.name.isEmpty || existing.name == name { return offset }
        return (assembling.keys.max() ?? offset) + 1
    }

    private func encodeMessages(_ messages: [ChatMessage]) throws -> JSONValue {
        let data = try JSONEncoder().encode(messages)
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    private func encodeTools(_ tools: [ToolSpec]) throws -> JSONValue {
        let data = try JSONEncoder().encode(tools)
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }
}
