import Foundation

/// Splits a byte stream into JSON lines, ignoring blanks and tolerant of `\r\n`.
public enum NDJSONStream {
    public static func lines(from text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public static func decodeLines<T: Decodable>(_ text: String, as type: T.Type = T.self) -> [T] {
        let decoder = JSONDecoder()
        return lines(from: text).compactMap { line in
            guard let data = line.data(using: .utf8) else { return nil }
            return try? decoder.decode(T.self, from: data)
        }
    }

    /// Yields each complete line as UTF-8 chunks arrive. Leftover bytes without a newline stay buffered.
    public static func fold(chunks: AsyncStream<Data>) -> AsyncStream<String> {
        AsyncStream { continuation in
            let task = Task {
                var buffer = Data()
                for await chunk in chunks {
                    buffer.append(chunk)
                    while let range = buffer.firstRange(of: Data([0x0A])) {
                        let lineData = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
                        buffer.removeSubrange(buffer.startIndex...range.lowerBound)
                        if let line = String(data: lineData, encoding: .utf8)?
                            .trimmingCharacters(in: .whitespacesAndNewlines),
                           !line.isEmpty {
                            continuation.yield(line)
                        }
                    }
                }
                if !buffer.isEmpty,
                   let line = String(data: buffer, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !line.isEmpty {
                    continuation.yield(line)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
