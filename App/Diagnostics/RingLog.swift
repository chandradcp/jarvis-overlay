import Foundation

@MainActor
final class RingLog {
    static let shared = RingLog()
    private(set) var lines: [String] = []
    private let limit = 400

    func append(_ line: String) {
        lines.append(line)
        if lines.count > limit {
            lines.removeFirst(lines.count - limit)
        }
    }
}
