import Foundation

public struct AgentSession: Codable, Sendable, Equatable {
    public var id: String
    public var createdAt: Date
    public var updatedAt: Date
    public var status: Status
    public var userText: String
    public var messages: [ChatMessage]
    public var plan: TaskPlan?
    public var step: Int
    public var lastError: String?

    public enum Status: String, Codable, Sendable {
        case running
        case waitingApproval
        case done
        case failed
        case cancelled
    }

    public init(
        id: String = UUID().uuidString,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        status: Status = .running,
        userText: String,
        messages: [ChatMessage] = [],
        plan: TaskPlan? = nil,
        step: Int = 0,
        lastError: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.status = status
        self.userText = userText
        self.messages = messages
        self.plan = plan
        self.step = step
        self.lastError = lastError
    }
}

public actor SessionStore {
    private let directory: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(directory: URL = JarvisPaths.sessionsDirectory) {
        self.directory = directory
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func save(_ session: AgentSession) throws {
        var copy = session
        copy.updatedAt = Date()
        let data = try encoder.encode(copy)
        try data.write(to: fileURL(for: copy.id), options: .atomic)
        try writeIndex(copy)
    }

    public func load(id: String) throws -> AgentSession {
        let data = try Data(contentsOf: fileURL(for: id))
        return try decoder.decode(AgentSession.self, from: data)
    }

    public func incomplete() -> AgentSession? {
        guard let ids = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return nil }
        let sessions: [AgentSession] = ids
            .filter { $0.pathExtension == "json" && $0.lastPathComponent != "index.json" }
            .compactMap { try? decoder.decode(AgentSession.self, from: Data(contentsOf: $0)) }
            .sorted { $0.updatedAt > $1.updatedAt }
        return sessions.first(where: { $0.status == .running || $0.status == .waitingApproval })
    }

    public func recent(limit: Int = 20) -> [AgentSession] {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return [] }
        return urls
            .filter { $0.pathExtension == "json" && $0.lastPathComponent != "index.json" }
            .compactMap { try? decoder.decode(AgentSession.self, from: Data(contentsOf: $0)) }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(limit)
            .map { $0 }
    }

    private func fileURL(for id: String) -> URL {
        directory.appendingPathComponent("\(id).json")
    }

    private func writeIndex(_ session: AgentSession) throws {
        struct Index: Codable {
            var lastId: String
            var updatedAt: Date
        }
        let data = try encoder.encode(Index(lastId: session.id, updatedAt: session.updatedAt))
        try data.write(to: directory.appendingPathComponent("index.json"), options: .atomic)
    }
}
