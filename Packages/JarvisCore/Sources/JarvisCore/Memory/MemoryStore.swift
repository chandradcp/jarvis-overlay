import Foundation

public actor MemoryStore {
    private var values: [String: String]
    private let fileURL: URL

    public init(fileURL: URL = JarvisPaths.memoryFile) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            self.values = decoded
        } else {
            self.values = [:]
        }
    }

    public func set(_ key: String, value: String) {
        values[key] = value
        persist()
    }

    public func get(_ key: String) -> String? {
        values[key]
    }

    public func list() -> [String] {
        values.keys.sorted().map { key in
            "\(key)=\(values[key] ?? "")"
        }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(values) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
