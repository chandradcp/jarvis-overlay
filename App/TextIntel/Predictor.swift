import Foundation
import SQLite3
import JarvisCore

final class PromptIndex: @unchecked Sendable {
    static let shared = PromptIndex()
    private var db: OpaquePointer?
    private let lock = NSLock()
    private var rows: [(text: String, count: Int)] = []

    init() {
        let path = JarvisPaths.promptsDatabase.path
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(path, &db, flags, nil) != SQLITE_OK {
            sqlite3_close(db)
            db = nil
            return
        }
        sqlite3_exec(db, "DROP TABLE IF EXISTS prompts;", nil, nil, nil)
        sqlite3_exec(db, "CREATE TABLE IF NOT EXISTS prompt_freq (text TEXT PRIMARY KEY, count INTEGER NOT NULL);", nil, nil, nil)
        reloadCache()
    }

    func record(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 8, let db else { return }
        let sql = """
            INSERT INTO prompt_freq(text, count) VALUES (?, 1)
            ON CONFLICT(text) DO UPDATE SET count = count + 1;
            """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, trimmed, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
        lock.lock()
        if let index = rows.firstIndex(where: { $0.text == trimmed }) {
            rows[index].count += 1
        } else {
            rows.append((trimmed, 1))
        }
        rows.sort { $0.count > $1.count }
        if rows.count > 500 {
            rows.removeLast(rows.count - 500)
        }
        lock.unlock()
    }

    func suggest(_ prefix: String) -> [String] {
        let needle = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard needle.count >= 3 else { return [] }
        let lower = needle.lowercased()
        lock.lock()
        let snapshot = rows
        lock.unlock()
        var results: [String] = []
        for row in snapshot {
            if row.text.lowercased().hasPrefix(lower), row.text != needle {
                results.append(row.text)
                if results.count >= 4 { break }
            }
        }
        return results
    }

    private func reloadCache() {
        guard let db else { return }
        var loaded: [(text: String, count: Int)] = []
        let sql = "SELECT text, count FROM prompt_freq ORDER BY count DESC LIMIT 500;"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let cString = sqlite3_column_text(stmt, 0) else { continue }
                loaded.append((String(cString: cString), Int(sqlite3_column_int(stmt, 1))))
            }
        }
        sqlite3_finalize(stmt)
        lock.lock()
        rows = loaded
        lock.unlock()
    }
}
