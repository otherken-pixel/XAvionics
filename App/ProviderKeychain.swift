import Foundation
import Security

/// Per-provider iCloud Keychain slots for BYOK AI ATC and optional ElevenLabs TTS.
/// Keys never go to UserDefaults, CloudKit records, logs, or the app binary.
enum ProviderKeySlot: String, CaseIterable, Codable, Sendable {
    case gemini
    case grok
    case openai
    case claude
    case elevenlabs
}

enum ProviderKeychain {
    private static let service = "com.xavionics.provider-keys"
    /// Earlier Gemini-only builds stored the key under this service/account.
    private static let legacyGeminiService = "com.xavionics.gemini-atc"
    private static let legacyGeminiAccount = "GEMINI_API_KEY"
    /// Earlier versions kept the Gemini key here in plain text when the Keychain refused it.
    private static let legacyPlaintextDefaultsKey = "com.xavionics.gemini.key.fallback"

    private static let lock = NSLock()
    private static var sessionKeys: [ProviderKeySlot: String] = [:]
    /// Used only when the simulator Keychain refuses writes (unsigned / missing entitlement).
    private static var legacyGeminiFallback: String?

    static func isSessionOnly(_ slot: ProviderKeySlot) -> Bool {
        lock.withLock { sessionKeys[slot] != nil }
    }

    static func load(_ slot: ProviderKeySlot) -> String? {
        if let key = copyKey(service: service, account: slot.rawValue) {
            return key
        }
        if slot == .gemini, let legacy = copyKey(service: legacyGeminiService, account: legacyGeminiAccount) {
            save(legacy, slot: .gemini)
            return legacy
        }
        if slot == .gemini, let fallback = lock.withLock({ legacyGeminiFallback }), !fallback.isEmpty {
            save(fallback, slot: .gemini)
            return fallback
        }
        if let session = lock.withLock({ sessionKeys[slot] }), !session.isEmpty {
            return session
        }
        if slot == .gemini,
           let old = UserDefaults.standard.string(forKey: legacyPlaintextDefaultsKey),
           !old.isEmpty {
            save(old, slot: .gemini)
            return old
        }
        if slot == .gemini {
            return ProcessInfo.processInfo.environment["GEMINI_API_KEY"]
        }
        return nil
    }

    @discardableResult
    static func save(_ key: String, slot: ProviderKeySlot) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        delete(slot)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return true }

        let synced: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: slot.rawValue,
            kSecAttrSynchronizable as String: kCFBooleanTrue as Any,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        if SecItemAdd(synced as CFDictionary, nil) == errSecSuccess {
            if slot == .gemini { clearLegacyGeminiCopies() }
            return true
        }

        let local: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: slot.rawValue,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        if SecItemAdd(local as CFDictionary, nil) == errSecSuccess {
            if slot == .gemini { clearLegacyGeminiCopies() }
            return true
        }

        lock.withLock { sessionKeys[slot] = trimmed }
        if slot == .gemini {
            UserDefaults.standard.removeObject(forKey: legacyPlaintextDefaultsKey)
        }
        return false
    }

    @discardableResult
    static func delete(_ slot: ProviderKeySlot) -> Bool {
        lock.withLock { sessionKeys[slot] = nil }
        if slot == .gemini {
            UserDefaults.standard.removeObject(forKey: legacyPlaintextDefaultsKey)
            deleteItems(service: legacyGeminiService, account: legacyGeminiAccount)
            lock.withLock { legacyGeminiFallback = nil }
        }
        return deleteItems(service: service, account: slot.rawValue)
    }

    static func hasKey(_ slot: ProviderKeySlot) -> Bool {
        load(slot)?.isEmpty == false
    }

    /// Test helper: drop session copies and Keychain items created by this process.
    static func resetForTests() {
        for slot in ProviderKeySlot.allCases {
            delete(slot)
        }
    }

    private static func copyKey(service: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data,
              let key = String(data: data, encoding: .utf8), !key.isEmpty else {
            return nil
        }
        return key
    }

    @discardableResult
    private static func deleteItems(service: String, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private static func clearLegacyGeminiCopies() {
        UserDefaults.standard.removeObject(forKey: legacyPlaintextDefaultsKey)
        deleteItems(service: legacyGeminiService, account: legacyGeminiAccount)
    }

    /// Writes a Gemini key into the pre-Phase-2 Keychain location so migration can be tested.
    static func saveLegacyGeminiKeyForTests(_ key: String) {
        deleteItems(service: legacyGeminiService, account: legacyGeminiAccount)
        guard let data = key.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: legacyGeminiService,
            kSecAttrAccount as String: legacyGeminiAccount,
            kSecAttrSynchronizable as String: kCFBooleanTrue as Any,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        if SecItemAdd(query as CFDictionary, nil) != errSecSuccess {
            let local: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: legacyGeminiService,
                kSecAttrAccount as String: legacyGeminiAccount,
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            ]
            if SecItemAdd(local as CFDictionary, nil) != errSecSuccess {
                lock.withLock { legacyGeminiFallback = key }
            }
        }
    }
}

/// Compatibility wrapper so existing Gemini call sites keep working after the Keychain generalization.
enum GeminiKeychain {
    static var isSessionOnly: Bool { ProviderKeychain.isSessionOnly(.gemini) }

    static func loadAPIKey() -> String? {
        ProviderKeychain.load(.gemini)
    }

    @discardableResult
    static func saveAPIKey(_ key: String) -> Bool {
        ProviderKeychain.save(key, slot: .gemini)
    }

    @discardableResult
    static func deleteAPIKey() -> Bool {
        ProviderKeychain.delete(.gemini)
    }
}
