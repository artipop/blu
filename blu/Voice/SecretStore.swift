import Foundation
import Security

/// Where an API key lives. The app never reads keys from other tools' storage.
nonisolated protocol SecretStore: Sendable {
    func load() -> String?
    /// Whether a secret is stored, without reading it (no Keychain access prompt).
    func exists() -> Bool
    func save(_ secret: String) throws
    func delete()
}

/// Generic password in the login Keychain.
nonisolated struct KeychainSecretStore: SecretStore {
    var service = AppIdentity.keychainService("openai")
    var account = "api-key"
    var label = "\(AppIdentity.displayName) — OpenAI API key"

    static let gemini = KeychainSecretStore(service: AppIdentity.keychainService("gemini"),
                                            label: "\(AppIdentity.displayName) — Gemini API key")

    /// The same item under the identifier the app had until December 2026; moved over when first read.
    private var former: KeychainSecretStore? {
        guard let service = AppIdentity.formerName(of: service) else { return nil }
        return KeychainSecretStore(service: service, account: account, label: label)
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func load() -> String? {
        if let key = read() { return key }
        guard let former, let key = former.read() else { return nil }
        if (try? save(key)) != nil { SecItemDelete(former.query as CFDictionary) }
        return key
    }

    private func read() -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        let key = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    func exists() -> Bool { isStored || former?.isStored == true }

    private var isStored: Bool {
        var request = query
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        return SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess
    }

    func save(_ secret: String) throws {
        let data = Data(secret.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = label
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw KeychainError(status: added) }
        } else if status != errSecSuccess {
            throw KeychainError(status: status)
        }
    }

    func delete() {
        SecItemDelete(query as CFDictionary)
        if let former { SecItemDelete(former.query as CFDictionary) }
    }
}

nonisolated struct KeychainError: LocalizedError {
    var status: OSStatus
    var errorDescription: String? {
        let text = SecCopyErrorMessageString(status, nil) as String? ?? String(localized: "code \(status)")
        return String(localized: "Keychain: \(text)")
    }
}

/// Reads the secret once and keeps it in memory, so neither the voice nor command parsing asks the Keychain
/// again (an ad-hoc signed debug build asks after every rebuild, D25). Saving or deleting updates the copy.
nonisolated final class CachingSecretStore: SecretStore, @unchecked Sendable {
    private let base: any SecretStore
    private let lock = NSLock()
    private var cached: String??

    init(_ base: any SecretStore) { self.base = base }

    func load() -> String? {
        lock.withLock {
            if let cached { return cached }
            let value = base.load()
            if value != nil { cached = .some(value) } // a missing key is looked up again next time
            return value
        }
    }

    func exists() -> Bool { lock.withLock { cached != nil } || base.exists() }

    func save(_ secret: String) throws {
        try base.save(secret)
        lock.withLock { cached = nil }
    }

    func delete() {
        base.delete()
        lock.withLock { cached = nil }
    }
}

/// For tests and previews.
nonisolated final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var secret: String?
    init(_ secret: String? = nil) { self.secret = secret }
    func load() -> String? { lock.withLock { secret } }
    func exists() -> Bool { load() != nil }
    func save(_ secret: String) throws { lock.withLock { self.secret = secret } }
    func delete() { lock.withLock { secret = nil } }
}
