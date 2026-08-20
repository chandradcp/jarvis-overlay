import Foundation

public struct ProcessResult: Sendable {
    public var stdout: String
    public var stderr: String
    public var exitCode: Int32
}

public enum ProcessStreamer {
    public struct ProcessError: Error, Sendable, LocalizedError {
        public var message: String
        public var errorDescription: String? { message }
        public init(_ message: String) { self.message = message }
    }

    public static func run(
        executable: String,
        arguments: [String],
        directory: String?,
        timeout: TimeInterval
    ) async throws -> ProcessResult {
        try await withThrowingTaskGroup(of: ProcessResult.self) { group in
            group.addTask {
                try await launch(executable: executable, arguments: arguments, directory: directory)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw ProcessError("timed out after \(Int(timeout))s")
            }
            do {
                guard let result = try await group.next() else {
                    throw ProcessError("process vanished")
                }
                group.cancelAll()
                return result
            } catch {
                group.cancelAll()
                throw error
            }
        }
    }

    public static func lines(
        executable: String,
        arguments: [String],
        directory: String?
    ) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let box = ProcessBox()
            let task = Task {
                do {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: executable)
                    process.arguments = arguments
                    if let directory {
                        process.currentDirectoryURL = URL(fileURLWithPath: directory)
                    }
                    process.environment = ProcessInfo.processInfo.environment
                    let stdout = Pipe()
                    process.standardOutput = stdout
                    process.standardError = stdout
                    try process.run()
                    box.process = process
                    for try await line in stdout.fileHandleForReading.bytes.lines {
                        try Task.checkCancellation()
                        continuation.yield(line)
                    }
                    await waitForExit(process)
                    continuation.finish()
                } catch {
                    box.terminate()
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
                box.terminate()
            }
        }
    }

    public static func which(_ name: String) -> String? {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
        for root in path.split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(root)).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate.path
            }
        }
        let extra = [
            "\(NSHomeDirectory())/.local/bin/\(name)",
            "\(NSHomeDirectory())/.npm-global/bin/\(name)",
        ]
        return extra.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    }

    private static func launch(
        executable: String,
        arguments: [String],
        directory: String?
    ) async throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let directory {
            process.currentDirectoryURL = URL(fileURLWithPath: directory)
        }
        process.environment = ProcessInfo.processInfo.environment
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()

        // Both pipes must be drained while the child runs: a child that fills the
        // pipe buffer blocks on write and never exits if we only read after exit.
        async let outData = readToEnd(stdout.fileHandleForReading)
        async let errData = readToEnd(stderr.fileHandleForReading)

        let box = ProcessBox()
        box.process = process
        await withTaskCancellationHandler {
            await waitForExit(process)
        } onCancel: {
            box.terminate()
        }

        return ProcessResult(
            stdout: String(data: await outData, encoding: .utf8) ?? "",
            stderr: String(data: await errData, encoding: .utf8) ?? "",
            exitCode: process.terminationStatus
        )
    }

    /// Resumes once the child exits, tolerating a child that already exited before the handler was installed.
    private static func waitForExit(_ process: Process) async {
        let once = ResumeOnce()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            process.terminationHandler = { _ in
                once.take { continuation.resume() }
            }
            if !process.isRunning {
                once.take { continuation.resume() }
            }
        }
    }

    private static func readToEnd(_ handle: FileHandle) async -> Data {
        let box = HandleBox(handle)
        return await withCheckedContinuation { (continuation: CheckedContinuation<Data, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: box.readToEnd())
            }
        }
    }
}

final class ProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Process?

    var process: Process? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    /// `Process.terminate()` raises an ObjC exception when the process was never launched,
    /// so the box is only populated after a successful `run()`.
    func terminate() {
        guard let process = self.process, process.isRunning else { return }
        process.terminate()
    }
}

private final class HandleBox: @unchecked Sendable {
    private let handle: FileHandle
    init(_ handle: FileHandle) { self.handle = handle }
    func readToEnd() -> Data { handle.readDataToEndOfFile() }
}

private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func take(_ body: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        done = true
        body()
    }
}
