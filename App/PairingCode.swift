import Foundation
import Network
import Security

/// The code that lets another device in: shown on one device and typed, or scanned, on the other.
/// It is the key that encrypts Panel Sync, so it is long enough (about 59 bits) not to be guessed.
enum PairingCode {
    /// No letters or digits that are easily mistaken for each other.
    static let alphabet = Array("ABCDEFGHJKMNPQRSTVWXYZ23456789")
    static let length = 12

    static func generate() -> String {
        // The system's random generator is cryptographically secure.
        String((0..<length).map { _ in alphabet.randomElement()! })
    }

    /// The code as typed, without the dashes, spaces and lower case.
    static func normalize(_ raw: String) -> String {
        String(raw.uppercased().filter(alphabet.contains))
    }

    static func isComplete(_ raw: String) -> Bool { normalize(raw).count == length }

    /// ABCD-EFGH-JKMN
    static func formatted(_ code: String) -> String {
        let code = Array(normalize(code))
        return stride(from: 0, to: code.count, by: 4)
            .map { String(code[$0..<min($0 + 4, code.count)]) }
            .joined(separator: "-")
    }

    private static let keychainService = "com.xavionics.pairing"
    private static let cacheLock = NSLock()
    private static var sessionCodes: [String: String] = [:]

    /// Loads the code saved under `key`, making one the first time.
    static func stored(under key: String, in defaults: UserDefaults = .standard) -> String {
        if let saved = defaults.string(forKey: key), isComplete(saved) { return normalize(saved) }
        let code = generate()
        defaults.set(code, forKey: key)
        return code
    }

    /// Loads a pairing code from Keychain, migrating and deleting any legacy UserDefaults copy.
    static func storedKeychain(key: String) -> String {
        if let saved = readKeychain(key: key), isComplete(saved) {
            UserDefaults.standard.removeObject(forKey: key)
            return normalize(saved)
        }
        if let cached = cacheLock.withLock({ sessionCodes[key] }), isComplete(cached) {
            return normalize(cached)
        }
        if let legacy = UserDefaults.standard.string(forKey: key), isComplete(legacy) {
            let normalized = normalize(legacy)
            saveKeychain(normalized, key: key)
            UserDefaults.standard.removeObject(forKey: key)
            return normalized
        }
        let code = generate()
        saveKeychain(code, key: key)
        UserDefaults.standard.removeObject(forKey: key)
        return code
    }

    /// Persists a pairing code to Keychain (with in-memory fallback when Keychain is unavailable).
    static func saveKeychain(_ code: String, key: String) {
        let normalized = normalize(code)
        guard isComplete(normalized), let data = normalized.data(using: .utf8) else { return }
        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(deleteQuery as CFDictionary)
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        if SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess {
            cacheLock.withLock { sessionCodes[key] = nil }
        } else {
            cacheLock.withLock { sessionCodes[key] = normalized }
        }
    }

    private static func readKeychain(key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else {
            return nil
        }
        return value
    }

    /// Whether an HTTP request carries the code via `Authorization: Bearer <token>` or `?k=CODE`.
    static func allows(target: String, authorizationHeader: String? = nil, code: String) -> Bool {
        guard isComplete(code) else { return false }
        let expected = normalize(code)
        if let auth = authorizationHeader {
            let trimmed = auth.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("bearer ") {
                let token = String(trimmed.dropFirst("bearer ".count)).trimmingCharacters(in: .whitespaces)
                if constantTimeEqual(normalize(token), expected) {
                    return true
                }
            }
        }
        guard let given = URLComponents(string: target)?.queryItems?.first(where: { $0.name == "k" })?.value else {
            return false
        }
        return constantTimeEqual(normalize(given), expected)
    }

    /// Constant-time comparison to avoid timing side channels on pairing tokens.
    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        guard aBytes.count == bBytes.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(aBytes, bBytes) {
            diff |= x ^ y
        }
        return diff == 0
    }

    /// TCP encrypted with a key both devices derive from the code. Without the code a device can neither
    /// connect nor pretend to be the Mac, so no certificates are needed.
    static func parameters(code: String) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let key = dispatchData("XAVIONICS panel sync:" + normalize(code))
        let identity = dispatchData("XAVIONICS")
        sec_protocol_options_add_pre_shared_key(options, key as __DispatchData, identity as __DispatchData)
        // Prefer forward-secret AEAD ECDHE-PSK suites on TLS 1.2:
        // 0xC037 TLS_ECDHE_PSK_WITH_AES_128_GCM_SHA256
        // 0xCCAC TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256
        // 0xC036 TLS_ECDHE_PSK_WITH_AES_256_CBC_SHA
        // 0xC035 TLS_ECDHE_PSK_WITH_AES_128_CBC_SHA
        for rawSuite: UInt16 in [0xC037, 0xCCAC, 0xC036, 0xC035] {
            if let suite = tls_ciphersuite_t(rawValue: rawSuite) {
                sec_protocol_options_append_tls_ciphersuite(options, suite)
            }
        }
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = true
        return parameters
    }

    private static func dispatchData(_ text: String) -> DispatchData {
        Data(text.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
    }
}
