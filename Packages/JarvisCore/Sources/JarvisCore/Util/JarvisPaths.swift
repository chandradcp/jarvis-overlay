import Foundation

public enum JarvisPaths: Sendable {
    public static var applicationSupport: URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = root.appendingPathComponent("Jarvis", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static var sessionsDirectory: URL {
        let dir = applicationSupport.appendingPathComponent("sessions", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static var memoryFile: URL {
        applicationSupport.appendingPathComponent("memory.json")
    }

    public static var promptsDatabase: URL {
        applicationSupport.appendingPathComponent("prompts.sqlite")
    }

    public static var logFile: URL {
        applicationSupport.appendingPathComponent("jarvis.log")
    }
}
