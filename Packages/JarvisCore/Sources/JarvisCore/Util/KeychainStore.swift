import Foundation
import Security

/// API keys for Ollama cloud / ElevenLabs.
///
/// Ad-hoc rebuilds change the app's cdhash, so the login Keychain treats Jarvis as a
/// new client and prompts again. A 0600 file in Application Support is the stable
/// store; Keychain is updated best-effort so Keychain Access still shows the items.
public enum KeychainStore: Sendable {
    public enum Account: String, Sendable, CaseIterable {
        case ollamaAPIKey = "ollama_api_key"
        case elevenLabsAPIKey = "elevenlabs_api_key"
    }

    public static let service = "com.jarvis.app"

    private final class Gate: @unchecked Sendable {
        let lock = NSLock()
        var memory: [Account: String] = [:]
        var fileLoaded = false
    }

    private static let gate = Gate()

    public static func set(_ value: String, account: Account) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            delete(account)
            return
        }
        gate.lock.lock()
        defer { gate.lock.unlock() }
        loadFile()
        if gate.memory[account] == trimmed {
            return
        }
        gate.memory[account] = trimmed
        persistFile()
        try upsertKeychain(trimmed, account: account)
    }

    public static func get(_ account: Account) -> String? {
        gate.lock.lock()
        defer { gate.lock.unlock() }
        loadFile()
        if let cached = gate.memory[account], !cached.isEmpty {
            return cached
        }
        if let fromKeychain = readKeychain(account), !fromKeychain.isEmpty {
            gate.memory[account] = fromKeychain
            persistFile()
            return fromKeychain
        }
        return nil
    }

    public static func delete(_ account: Account) {
        gate.lock.lock()
        defer { gate.lock.unlock() }
        loadFile()
        gate.memory.removeValue(forKey: account)
        persistFile()
        SecItemDelete(baseQuery(account) as CFDictionary)
    }

    /// Prefetch keys once so TTS / chat do not each hit Keychain.
    public static func warm() {
        for account in Account.allCases {
            _ = get(account)
        }
    }

    public enum KeychainError: Error, Sendable {
        case unexpectedStatus(OSStatus)
    }

    private static func baseQuery(_ account: Account) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.rawValue,
        ]
    }

    private static func fileURL() throws -> URL {
        let root = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ).appendingPathComponent("Jarvis", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.appendingPathComponent("secrets.plist")
    }

    private static func loadFile() {
        if gate.fileLoaded { return }
        gate.fileLoaded = true
        guard let url = try? fileURL(),
              let data = try? Data(contentsOf: url),
              let raw = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: String]
        else { return }
        for account in Account.allCases {
            if let value = raw[account.rawValue], !value.isEmpty {
                gate.memory[account] = value
            }
        }
    }

    private static func persistFile() {
        guard let url = try? fileURL() else { return }
        var raw: [String: String] = [:]
        for (account, value) in gate.memory where !value.isEmpty {
            raw[account.rawValue] = value
        }
        let tmp = url.appendingPathExtension("tmp")
        do {
            if raw.isEmpty {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: tmp)
                return
            }
            let data = try PropertyListSerialization.data(fromPropertyList: raw, format: .binary, options: 0)
            try data.write(to: tmp, options: [.atomic])
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: tmp.path
            )
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: url)
            }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
        }
    }

    private static func readKeychain(_ account: Account) -> String? {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func upsertKeychain(_ value: String, account: Account) throws {
        let data = Data(value.utf8)
        SecItemDelete(baseQuery(account) as CFDictionary)
        var add = baseQuery(account)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecAttrLabel as String] = "Jarvis \(account.rawValue)"
        let status = SecItemAdd(add as CFDictionary, nil)
        // File already holds the secret; Keychain denial must not fail Settings save.
        if status != errSecSuccess && status != errSecDuplicateItem && status != errSecUserCanceled {
            throw KeychainError.unexpectedStatus(status)
        }
    }
}
