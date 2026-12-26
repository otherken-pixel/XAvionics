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

    /// Loads the code saved under `key`, making one the first time.
    static func stored(under key: String, in defaults: UserDefaults = .standard) -> String {
        if let saved = defaults.string(forKey: key), isComplete(saved) { return normalize(saved) }
        let code = generate()
        defaults.set(code, forKey: key)
        return code
    }

    /// Whether an HTTP request target such as "/fpl?k=CODE" carries the code.
    static func allows(target: String, code: String) -> Bool {
        guard isComplete(code),
              let given = URLComponents(string: target)?.queryItems?.first(where: { $0.name == "k" })?.value
        else { return false }
        return normalize(given) == normalize(code)
    }

    /// TCP encrypted with a key both devices derive from the code. Without the code a device can neither
    /// connect nor pretend to be the Mac, so no certificates are needed.
    static func parameters(code: String) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let key = dispatchData("XAVIONICS panel sync:" + normalize(code))
        let identity = dispatchData("XAVIONICS")
        sec_protocol_options_add_pre_shared_key(options, key as __DispatchData, identity as __DispatchData)
        // TLS_PSK_WITH_AES_128_GCM_SHA256, which is a TLS 1.2 cipher suite.
        if let suite = tls_ciphersuite_t(rawValue: 0x00A8) {
            sec_protocol_options_append_tls_ciphersuite(options, suite)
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
