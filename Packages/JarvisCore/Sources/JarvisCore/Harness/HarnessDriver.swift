import Foundation

public struct HarnessCaps: Sendable, Codable, Equatable {
    public var streaming: Bool
    public var sessionResume: Bool
    public var readBack: Bool
    public var fileAccess: Bool
    public var gui: Bool

    public init(
        streaming: Bool = true,
        sessionResume: Bool = true,
        readBack: Bool = true,
        fileAccess: Bool = true,
        gui: Bool = false
    ) {
        self.streaming = streaming
        self.sessionResume = sessionResume
        self.readBack = readBack
        self.fileAccess = fileAccess
        self.gui = gui
    }

    public static let cli = HarnessCaps(streaming: true, sessionResume: true, readBack: true, fileAccess: true, gui: false)
    public static let gui = HarnessCaps(streaming: false, sessionResume: false, readBack: true, fileAccess: false, gui: true)
}

public struct HarnessSession: Sendable, Equatable {
    public var id: String?
    public var workingDirectory: String?

    public init(id: String? = nil, workingDirectory: String? = nil) {
        self.id = id
        self.workingDirectory = workingDirectory
    }
}

public enum HarnessEvent: Sendable, Equatable {
    case session(id: String)
    case thinking(String)
    case text(String)
    case toolUse(name: String, input: String)
    case toolResult(name: String, output: String)
    case result(String)
    case error(String)
    case raw(String)
}

public protocol HarnessRun: Sendable {
    var events: AsyncStream<HarnessEvent> { get }
    func cancel()
}

public protocol HarnessDriver: Sendable {
    var id: String { get }
    var capabilities: HarnessCaps { get }
    func send(_ prompt: String, session: HarnessSession?) async throws -> any HarnessRun
}

public final class StreamHarnessRun: HarnessRun, @unchecked Sendable {
    public let events: AsyncStream<HarnessEvent>
    private let onCancel: @Sendable () -> Void

    public init(events: AsyncStream<HarnessEvent>, onCancel: @escaping @Sendable () -> Void) {
        self.events = events
        self.onCancel = onCancel
    }

    public func cancel() {
        onCancel()
    }
}

public actor HarnessCatalog {
    private var drivers: [String: any HarnessDriver] = [:]
    private var runs: [String: any HarnessRun] = [:]
    private var sessions: [String: String] = [:]
    private var outputs: [String: String] = [:]

    public init(drivers: [any HarnessDriver] = []) {
        for driver in drivers {
            self.drivers[driver.id] = driver
        }
    }

    public func register(_ driver: any HarnessDriver) {
        drivers[driver.id] = driver
    }

    public func list() -> [any HarnessDriver] {
        drivers.values.sorted { $0.id < $1.id }
    }

    public func driver(id: String) -> (any HarnessDriver)? {
        drivers[id]
    }

    public func rememberRun(id: String, run: any HarnessRun) {
        runs[id] = run
    }

    public func rememberSession(harness: String, sessionID: String) {
        sessions[harness] = sessionID
    }

    public func lastSession(harness: String) -> String? {
        sessions[harness]
    }

    public func rememberOutput(harness: String, text: String) {
        outputs[harness] = text
    }

    public func lastOutput(harness: String) -> String? {
        outputs[harness]
    }

    public func cancel(harness: String) {
        runs[harness]?.cancel()
        runs[harness] = nil
    }
}
