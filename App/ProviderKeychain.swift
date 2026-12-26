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
    /// Session fallback keyed by Keychain account so profile-scoped keys stay isolated
    /// even when the simulator Keychain refuses writes.
    private static var sessionKeys: [String: String] = [:]
    /// Used only when the simulator Keychain refuses writes (unsigned / missing entitlement).
    private static var legacyGeminiFallback: String?

    static func isSessionOnly(_ slot: ProviderKeySlot) -> Bool {
        lock.withLock {
            if sessionKeys[slot.rawValue] != nil { return true }
            // Read the backing ID under the same lock. `activeProfileID` would re-enter `lock`.
            if let id = storedActiveProfileID, sessionKeys[accountName(for: slot, profileID: id)] != nil {
                return true
            }
            return false
        }
    }

    /// Active profile used to scope keys as `"<provider>.<profileID>"`.
    static var activeProfileID: UUID? {
        get {
            lock.withLock { storedActiveProfileID }
        }
        set {
            lock.withLock { storedActiveProfileID = newValue }
        }
    }

    private static var storedActiveProfileID: UUID?

    static func accountName(for slot: ProviderKeySlot, profileID: UUID) -> String {
        "\(slot.rawValue).\(profileID.uuidString)"
    }

    static func load(_ slot: ProviderKeySlot, profileID: UUID? = nil) -> String? {
        let resolved = profileID ?? activeProfileID
        if let resolved {
            let account = accountName(for: slot, profileID: resolved)
            if let key = copyKey(service: service, account: account) {
                return key
            }
            if let session = lock.withLock({ sessionKeys[account] }), !session.isEmpty {
                return session
            }
            // An explicit clear must not revive the shared legacy fallback for this profile.
            if isExplicitlyCleared(slot, profileID: resolved) {
                return nil
            }
        }
        return loadUnscoped(slot)
    }

    /// Legacy / default provider key with no profile suffix. Used as a fallback so existing keys keep working.
    static func loadUnscoped(_ slot: ProviderKeySlot) -> String? {
        if let key = copyKey(service: service, account: slot.rawValue) {
            return key
        }
        if slot == .gemini, let legacy = copyKey(service: legacyGeminiService, account: legacyGeminiAccount) {
            // Read the shared legacy item without consuming it so other profiles can still fall back.
            return legacy
        }
        if slot == .gemini, let fallback = lock.withLock({ legacyGeminiFallback }), !fallback.isEmpty {
            return fallback
        }
        if let session = lock.withLock({ sessionKeys[slot.rawValue] }), !session.isEmpty {
            return session
        }
        if slot == .gemini,
           let old = UserDefaults.standard.string(forKey: legacyPlaintextDefaultsKey),
           !old.isEmpty {
            return old
        }
        if slot == .gemini {
            return ProcessInfo.processInfo.environment["GEMINI_API_KEY"]
        }
        return nil
    }

    @discardableResult
    static func save(_ key: String, slot: ProviderKeySlot, profileID: UUID? = nil) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = profileID ?? activeProfileID
        if let resolved {
            deleteScoped(slot, profileID: resolved)
        } else {
            delete(slot)
        }
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return true }

        let account = resolved.map { accountName(for: slot, profileID: $0) } ?? slot.rawValue
        if let resolved {
            clearExplicitDeletion(slot, profileID: resolved)
        }
        if write(data, account: account) {
            // Profile-scoped saves must leave the shared legacy Gemini item for other profiles.
            if slot == .gemini && resolved == nil { clearLegacyGeminiCopies() }
            return true
        }

        lock.withLock { sessionKeys[account] = trimmed }
        if slot == .gemini {
            UserDefaults.standard.removeObject(forKey: legacyPlaintextDefaultsKey)
        }
        return false
    }

    @discardableResult
    static func delete(_ slot: ProviderKeySlot, profileID: UUID? = nil) -> Bool {
        let resolved = profileID ?? activeProfileID
        lock.withLock {
            if let resolved {
                sessionKeys[accountName(for: slot, profileID: resolved)] = nil
            } else {
                sessionKeys[slot.rawValue] = nil
            }
        }
        var ok = true
        if let resolved {
            ok = deleteScoped(slot, profileID: resolved) && ok
            markExplicitlyCleared(slot, profileID: resolved)
            // Keep the shared legacy fallback while any other profile still needs it.
            if !otherProfileUsesFallback(slot, excluding: resolved) {
                ok = clearLegacyFallback(slot) && ok
            }
            return ok
        }
        return clearLegacyFallback(slot) && ok
    }

    /// True when another known profile still has its own scoped key for this provider.
    private static func otherProfileUsesFallback(_ slot: ProviderKeySlot, excluding profileID: UUID) -> Bool {
        let others = lock.withLock { knownProfileIDs.subtracting([profileID]) }
        for id in others {
            let account = accountName(for: slot, profileID: id)
            if copyKey(service: service, account: account) != nil { return true }
            if lock.withLock({ sessionKeys[account] }) != nil { return true }
        }
        // Other profiles with no scoped key still rely on the unscoped legacy item.
        return !others.isEmpty
    }

    static func rememberProfileIDs(_ ids: [UUID]) {
        lock.withLock { knownProfileIDs.formUnion(ids) }
    }

    static func forgetProfileID(_ id: UUID) {
        lock.withLock {
            knownProfileIDs.remove(id)
            for slot in ProviderKeySlot.allCases {
                clearedProfileSlots.remove(clearedKey(slot, profileID: id))
                sessionKeys[accountName(for: slot, profileID: id)] = nil
            }
        }
        for slot in ProviderKeySlot.allCases {
            deleteItems(service: service, account: accountName(for: slot, profileID: id))
        }
    }

    private static var clearedProfileSlots: Set<String> = []
    private static let clearedDefaultsKey = "providerKeychain.clearedProfileSlots"

    private static func clearedKey(_ slot: ProviderKeySlot, profileID: UUID) -> String {
        "\(slot.rawValue).\(profileID.uuidString)"
    }

    private static func markExplicitlyCleared(_ slot: ProviderKeySlot, profileID: UUID) {
        let key = clearedKey(slot, profileID: profileID)
        lock.withLock { clearedProfileSlots.insert(key) }
        persistClearedSlots()
    }

    private static func clearExplicitDeletion(_ slot: ProviderKeySlot, profileID: UUID) {
        let key = clearedKey(slot, profileID: profileID)
        lock.withLock { clearedProfileSlots.remove(key) }
        persistClearedSlots()
    }

    private static func isExplicitlyCleared(_ slot: ProviderKeySlot, profileID: UUID) -> Bool {
        loadClearedSlots()
        return lock.withLock { clearedProfileSlots.contains(clearedKey(slot, profileID: profileID)) }
    }

    private static func persistClearedSlots() {
        let values = lock.withLock { Array(clearedProfileSlots) }
        UserDefaults.standard.set(values, forKey: clearedDefaultsKey)
    }

    private static func loadClearedSlots() {
        let stored = UserDefaults.standard.stringArray(forKey: clearedDefaultsKey) ?? []
        lock.withLock { clearedProfileSlots.formUnion(stored) }
    }

    private static func loadUnscopedIgnoringSessionMigration(_ slot: ProviderKeySlot) -> String? {
        if copyKey(service: service, account: slot.rawValue) != nil { return "present" }
        if slot == .gemini, copyKey(service: legacyGeminiService, account: legacyGeminiAccount) != nil {
            return "present"
        }
        if lock.withLock({ sessionKeys[slot.rawValue] }) != nil { return "present" }
        return nil
    }

    @discardableResult
    private static func clearLegacyFallback(_ slot: ProviderKeySlot) -> Bool {
        lock.withLock { sessionKeys[slot.rawValue] = nil }
        if slot == .gemini {
            UserDefaults.standard.removeObject(forKey: legacyPlaintextDefaultsKey)
            deleteItems(service: legacyGeminiService, account: legacyGeminiAccount)
            lock.withLock { legacyGeminiFallback = nil }
        }
        return deleteItems(service: service, account: slot.rawValue)
    }

    static func hasKey(_ slot: ProviderKeySlot, profileID: UUID? = nil) -> Bool {
        load(slot, profileID: profileID)?.isEmpty == false
    }

    /// Test helper: drop session copies and Keychain items created by this process.
    static func resetForTests() {
        let profileIDs = lock.withLock { knownProfileIDs }
        activeProfileID = nil
        for slot in ProviderKeySlot.allCases {
            _ = clearLegacyFallback(slot)
            for id in profileIDs {
                deleteItems(service: service, account: accountName(for: slot, profileID: id))
            }
        }
        activeProfileID = nil
        lock.withLock {
            knownProfileIDs = []
            sessionKeys = [:]
            clearedProfileSlots = []
        }
        UserDefaults.standard.removeObject(forKey: clearedDefaultsKey)
    }

    private static var knownProfileIDs: Set<UUID> = []

    @discardableResult
    private static func deleteScoped(_ slot: ProviderKeySlot, profileID: UUID) -> Bool {
        deleteItems(service: service, account: accountName(for: slot, profileID: profileID))
    }

    private static func write(_ data: Data, account: String) -> Bool {
        if let id = UUID(uuidString: String(account.split(separator: ".").last ?? "")) {
            lock.withLock { knownProfileIDs.insert(id) }
        }
        let synced: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanTrue as Any,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        if SecItemAdd(synced as CFDictionary, nil) == errSecSuccess {
            return true
        }
        let local: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        return SecItemAdd(local as CFDictionary, nil) == errSecSuccess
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
}
