import Foundation

public enum DiagnosticLog {
    public static func line(_ category: String, _ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let row = "\(stamp) [\(category)] \(message)\n"
        guard let data = row.data(using: .utf8) else { return }
        let url = JarvisPaths.logFile
        if FileManager.default.fileExists(atPath: url.path) {
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            }
        } else {
            try? data.write(to: url)
        }
        fputs(row, stderr)
    }
}
