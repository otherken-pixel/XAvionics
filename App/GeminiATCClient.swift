import Foundation
import Security

// MARK: - Keychain Storage for Gemini API Key

enum GeminiKeychain {
    private static let service = "com.xavionics.gemini-atc"
    private static let account = "GEMINI_API_KEY"
    /// Earlier versions kept the key here in plain text when the Keychain refused it.
    private static let plaintextDefaultsKey = "com.xavionics.gemini.key.fallback"
    /// Used until the app quits, when the Keychain refuses the key (an unsigned development build).
    private static var storedSessionKey: String?
    private static let lock = NSLock()
    private static var sessionKey: String? {
        get { lock.withLock { storedSessionKey } }
        set { lock.withLock { storedSessionKey = newValue } }
    }

    static var isSessionOnly: Bool { sessionKey != nil }

    static func loadAPIKey() -> String? {
        // Query both iCloud-synced and local Keychain items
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
        if status == errSecSuccess, let data = item as? Data,
           let key = String(data: data, encoding: .utf8), !key.isEmpty {
            // An old plain text copy can be left when the key arrived through iCloud.
            UserDefaults.standard.removeObject(forKey: plaintextDefaultsKey)
            return key
        }
        if let sessionKey { return sessionKey }
        if let old = UserDefaults.standard.string(forKey: plaintextDefaultsKey), !old.isEmpty {
            saveAPIKey(old)   // Also removes the plain text copy.
            return old
        }
        return ProcessInfo.processInfo.environment["GEMINI_API_KEY"]
    }

    @discardableResult
    static func saveAPIKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        deleteAPIKey()
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return true }

        // 1. Prefer iCloud Keychain sync (end-to-end encrypted across Mac, iPad, and Duo on same Apple ID)
        let syncedQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanTrue as Any,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        if SecItemAdd(syncedQuery as CFDictionary, nil) == errSecSuccess {
            return true
        }

        // 2. Fallback to device-local Keychain
        let localQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        if SecItemAdd(localQuery as CFDictionary, nil) == errSecSuccess {
            return true
        }

        // 3. Never written to disk in plain text: kept in memory only (errSecMissingEntitlement -34018).
        sessionKey = trimmed
        return false
    }

    @discardableResult
    static func deleteAPIKey() -> Bool {
        UserDefaults.standard.removeObject(forKey: plaintextDefaultsKey)
        sessionKey = nil
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

// MARK: - Pipeline Configuration

enum GeminiATCPipelineMode: String, CaseIterable, Identifiable, Codable {
    case structured = "Precision IFR (Transcribe + Helium + TTS)"
    case liveRealtime = "Gemini Live 1 (Experimental)"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .structured: return "Precision IFR"
        case .liveRealtime: return "Live 1 (Experimental)"
        }
    }
}

enum GeminiTTSQuality: String, CaseIterable, Identifiable, Codable {
    case fast = "Fast (3.8 Flash-Lite TTS)"
    case expressive = "Expressive (3.8 Flash TTS)"

    var id: String { rawValue }

    var modelName: String {
        switch self {
        case .fast: return "gemini-3.8-flash-lite-tts"
        case .expressive: return "gemini-3.8-flash-tts"
        }
    }
}

// MARK: - Structured Data Contracts (Swift <-> Gemini)

struct IFRWorldSnapshot: Codable {
    struct PositionState: Codable {
        let lat: Double
        let lon: Double
        let altFt: Int
        let iasKt: Int
        let gsKt: Int
        let hdgMag: Int
        let vsFpm: Int
        let onGround: Bool
    }

    struct RadioState: Codable {
        let com1Khz: Int
        let com2Khz: Int
        let micSelect: Int // 6 = COM1, 7 = COM2
        let activeTxKhz: Int
        let tunedStationName: String
        let squawk: Int
        let xpdrMode: Int
        let identActive: Bool
    }

    struct FiledIFRPlan: Codable {
        let departure: String
        let destination: String
        let alternate: String?
        let routeString: String
        let cruiseAltFt: Int
        let loadedApproach: String?
        let activeFix: String?
        let distToActiveNm: Double?
        let distToDestNm: Double?
    }

    struct WeatherContext: Codable {
        let depMetar: String?
        let dstMetar: String?
        let depAtisLetter: String
        let dstAtisLetter: String
        let activeDepRunway: String?
        let activeDstRunway: String?
        let windDirMag: Int
        let windSpeedKt: Int
        let altimeterInHg: Double

        /// "wind 220 at 8", "wind calm"
        var windText: String {
            if windSpeedKt == 0 { return "wind calm" }
            return "wind \(windDirMag == 0 ? "variable" : String(format: "%03d", windDirMag)) at \(windSpeedKt)"
        }
    }

    struct ApproachVectorHint: Codable, Equatable {
        let approachName: String
        let runway: String
        let fafIdent: String
        let distToFafNm: Double
        let bearingToFafMag: Int
        let finalApproachCourseMag: Int
        let interceptHeadingMag: Int
        let minSafeAltFt: Int
        let isLocalizer: Bool
        let suggestedPTAC: String
        let canIssueApproachClearance: Bool
        let needsResequence: Bool
        let crossTrackNm: Double
        let alongTrackToFafNm: Double
        let approachGateFromFafNm: Double
        let interceptAngleDeg: Int
        let runwayMismatchWarning: String?
    }

    struct AvailableApproach: Codable, Equatable {
        let name: String
        let runway: String
        let transitions: [String]
        let fafIdent: String?
        let finalCourseMag: Int?
        let minSafeAltFt: Int?
        let localizerFreqMHz: String?
    }

    struct FacilityFreq: Codable {
        let airport: String
        let role: String
        let name: String
        let frequencyKhz: Int
    }

    struct ARTCCInfo: Codable {
        let id: String
        let name: String
        let frequencyKhz: Int
    }

    let callsign: String
    let spokenCallsign: String
    let shortCallsign: String
    let aircraftTelephony: String
    let aircraftType: String
    let flightPhase: String
    let position: PositionState
    let radios: RadioState
    let filedPlan: FiledIFRPlan
    let weather: WeatherContext
    let activeClearance: ActiveIFRClearance
    let tacticalGeometry: ApproachVectorHint?
    let availableApproaches: [AvailableApproach]
    let nearbyFacilities: [FacilityFreq]
    let depRunways: [String]
    let dstRunways: [String]
    let depTaxiways: [String]
    let dstTaxiways: [String]
    let currentARTCC: ARTCCInfo
    let estimatedMVA: SafeAltitudeEstimate?
    let nearbyTraffic: [TrafficAdvisoryTarget]
    let allowedActions: [AllowedATCAction]
    let activeFailures: [String]
    let triggerReason: String
}

/// Flight rules governing the active session (Spec 2.1 & 3.1).
enum FlightRules: String, Codable, Equatable, CaseIterable, Identifiable {
    case ifr = "IFR"
    case vfr = "VFR"
    case vfrFlightFollowing = "VFR Flight Following"

    var id: String { rawValue }
}

/// Altitude restriction attached to an assigned altitude (Spec 2.1).
enum AltitudeRestriction: String, Codable, Equatable {
    case maintain
    case atOrAbove
    case atOrBelow
    case maintainUntilEstablished
    case climbVia
    case descendVia
}

/// Active lateral clearance state (Spec 2.1).
enum LateralNavigationMode: String, Codable, Equatable {
    case ownNavigation
    case heading
    case directFix
    case approachCourse
    case runwayHeading
}

/// Airspace entry permission state for Class B / C / D (Spec 2.1 & 3.2).
enum AirspacePermission: String, Codable, Equatable {
    case none
    case remainOutside
    case twoWayEstablished
    case clearedClassBravo
}

enum HandoffState: String, Codable, Equatable {
    case none
    case issued
    case complete
}

/// Single authoritative clearance state shared by online, offline, IFR, VFR, and Live 1 modes (Spec 2.1).
typealias ClearanceState = ActiveIFRClearance

struct ActiveIFRClearance: Codable, Equatable {
    var flightRules: FlightRules = .ifr
    var clearanceLimit: String? = nil
    var route: String? = nil
    var assignedAltFt: Int? = nil
    var altitudeRestriction: AltitudeRestriction? = nil
    var expectAltFt: Int? = nil
    var lateralMode: LateralNavigationMode = .ownNavigation
    var assignedHdgMag: Int? = nil
    var assignedSpeedKt: Int? = nil
    var assignedSquawk: Int? = nil
    var clearedDirectFix: String? = nil
    var clearedApproach: String? = nil
    var clearedRunway: String? = nil
    var holdInstruction: String? = nil
    var activeFacilityName: String = ""
    var activeFacilityRole: String = "clearance"
    var activeFacilityFreqKhz: Int = 0
    var expectNextFreqKhz: Int? = nil
    var expectNextFacilityName: String? = nil
    var pendingHandoff: FacilityHandoff? = nil
    var handoffState: HandoffState = .none
    var radarContact: Bool = false
    var airspacePermission: AirspacePermission = .none
    var isReleasedForTakeoff: Bool = false
    var isLineUpAndWait: Bool = false
    var isClearedToLand: Bool = false
    var landingClearanceKind: String? = nil
    var voidTimeUTC: String? = nil
}

struct ActiveClearanceDelta: Codable, Equatable {
    var flightRules: FlightRules? = nil
    var clearanceLimit: String? = nil
    var route: String? = nil
    var assignedAltFt: Int? = nil
    var altitudeRestriction: AltitudeRestriction? = nil
    var expectAltFt: Int? = nil
    var lateralMode: LateralNavigationMode? = nil
    var assignedHdgMag: Int? = nil
    var assignedSpeedKt: Int? = nil
    var assignedSquawk: Int? = nil
    var clearedDirectFix: String? = nil
    var clearedApproach: String? = nil
    var clearedRunway: String? = nil
    var holdInstruction: String? = nil
    var radarContact: Bool? = nil
    var airspacePermission: AirspacePermission? = nil
    var isReleasedForTakeoff: Bool? = nil
    var isLineUpAndWait: Bool? = nil
    var isClearedToLand: Bool? = nil
    var landingClearanceKind: String? = nil
    var voidTimeUTC: String? = nil
    // Explicit clearing flags so new instructions can clear old ones (Spec 2.1)
    var resumeOwnNavigation: Bool? = nil
    var clearHeading: Bool? = nil
    var clearSpeed: Bool? = nil
    var clearApproach: Bool? = nil
    var clearHold: Bool? = nil
    var clearAltitudeRestriction: Bool? = nil
}

struct FacilityHandoff: Codable, Equatable {
    let stationName: String
    let frequencyKhz: Int
    let facilityRole: String
}

struct ReadbackAudit: Codable, Equatable {
    let expectedItems: [String]
    let matchedItems: [String]
    let missedItems: [String]
    let requiresCorrection: Bool
    let coachingNote: String?
}

struct GeminiATCResponse: Codable, Equatable {
    let shouldRespond: Bool
    let stationName: String
    let facilityRole: String
    let spokenText: String
    let clearanceSegments: [String]
    let numbersSummary: String?
    let maskInTranscript: Bool
    let updatedClearance: ActiveClearanceDelta?
    let handoff: FacilityHandoff?
    let readbackAudit: ReadbackAudit?
    let pilotSuggestion: String?
}

// MARK: - Gemini REST Client (Native URLSession, Interactions API v1 / v1beta)

actor GeminiATCClient {
    enum ClientError: LocalizedError {
        case missingAPIKey
        case httpError(Int, String)
        case emptyResponse
        case decodeFailure(String)

        var errorDescription: String? {
            switch self {
            case .missingAPIKey:
                return "Gemini API key not configured. Add it in AI IFR Settings."
            case .httpError(let code, let msg):
                return "Gemini API HTTP \(code): \(msg)"
            case .emptyResponse:
                return "Gemini returned an empty response."
            case .decodeFailure(let msg):
                return "Failed to parse Gemini ATC response: \(msg)"
            }
        }
    }

    private let session: URLSession
    private static let baseV1 = URL(string: "https://generativelanguage.googleapis.com/v1/interactions")!
    private static let baseV1Beta = URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions")!

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 25
        cfg.timeoutIntervalForResource = 45
        self.session = URLSession(configuration: cfg)
    }

    /// Maps each ATC facility role to a distinct, realistic prebuilt Gemini voice so
    /// Clearance, Ground, Tower, Departure, Center, Approach, and ATIS sound like different controllers.
    nonisolated static func voiceName(for facilityRole: String) -> String {
        switch facilityRole.lowercased() {
        case "atis":       return "Orus"
        case "clearance":  return "Kore"
        case "ground":     return "Puck"
        case "tower":      return "Fenrir"
        case "departure":  return "Charon"
        case "center":     return "Aoede"
        case "approach":   return "Leda"
        default:           return "Fola"
        }
    }

    // MARK: - 0. Live API Key & Voice Diagnostic Check

    func testConnectionAndVoice(callsign: String, quality: GeminiTTSQuality) async throws -> (replyText: String, audioData: Data?, latencyMs: Int) {
        guard let apiKey = GeminiKeychain.loadAPIKey(), !apiKey.isEmpty else {
            throw ClientError.missingAPIKey
        }
        let started = Date()
        let body: [String: Any] = [
            "model": "gemini-helium",
            "store": false,
            "input": "Reply as FAA Ground Control to a radio check from \(callsign) in one short sentence under 10 words.",
            "generation_config": [
                "temperature": 0.2,
                "thinking_level": "minimal",
                "max_output_tokens": 40,
            ]
        ]
        let root = try await postJSON(url: Self.baseV1, apiKey: apiKey, body: body)
        let text = Self.extractOutputText(from: root)?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? "\(callsign), loud and clear."
        let audio = try? await synthesizeSpeech(text: text, facilityRole: "ground", pace: .normal, quality: quality)
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        return (text, audio, ms)
    }

    // MARK: - 1. Aviation STT (`gemini-transcribe-1` on v1beta with custom_vocabulary)

    func transcribeAudio(wavData: Data, customVocabulary: [String]) async throws -> String {
        guard let apiKey = GeminiKeychain.loadAPIKey(), !apiKey.isEmpty else {
            throw ClientError.missingAPIKey
        }
        // Keep custom_vocabulary compact and high-signal (API allows up to 1,000; best results <= 100)
        let dedupedVocab = Array(NSOrderedSet(array: customVocabulary.filter { !$0.isEmpty }).compactMap { $0 as? String }.prefix(100))

        let body: [String: Any] = [
            "model": "gemini-transcribe-1",
            "store": false,
            "input": [
                [
                    "type": "audio",
                    "data": wavData.base64EncodedString(),
                    "mime_type": "audio/wav",
                ]
            ],
            "generation_config": [
                "transcription_config": [
                    "custom_vocabulary": dedupedVocab
                ]
            ]
        ]

        let root = try await postJSON(url: Self.baseV1Beta, apiKey: apiKey, body: body)
        guard let text = Self.extractOutputText(from: root)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            throw ClientError.emptyResponse
        }
        return text
    }

    // MARK: - 2. IFR Controller Brain (`gemini-helium` on v1 Interactions with Strict JSON Schema)

    func requestControllerTurn(
        snapshot: IFRWorldSnapshot,
        pilotTransmission: String?,
        previousInteractionId: String?,
        coachMode: RadioCoachMode,
        rejectionReason: String? = nil
    ) async throws -> (response: GeminiATCResponse, interactionId: String?) {
        guard let apiKey = GeminiKeychain.loadAPIKey(), !apiKey.isEmpty else {
            throw ClientError.missingAPIKey
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let snapData = try encoder.encode(snapshot)
        let snapJSON = String(data: snapData, encoding: .utf8) ?? "{}"

        let retryClause: String
        if let reason = rejectionReason, !reason.isEmpty {
            retryClause = """

            PREVIOUS_REPLY_REJECTED_REASON:
            \(reason)
            Fix ALL issues above. Pick strictly from WORLD_SNAPSHOT_JSON.allowedActions using the exact values provided.
            """
        } else {
            retryClause = ""
        }

        let userPrompt: String
        if let pilotText = pilotTransmission, !pilotText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            userPrompt = """
            WORLD_SNAPSHOT_JSON:
            \(snapJSON)

            PILOT_TRANSMISSION (on \(String(format: "%.3f", Double(snapshot.radios.activeTxKhz) / 1000.0)) MHz, tuned to \(snapshot.radios.tunedStationName)):
            "\(pilotText)"\(retryClause)

            Select one legal action from WORLD_SNAPSHOT_JSON.allowedActions and phrase it crisply under FAA JO 7110.65BB. Do NOT compute headings, altitudes, or frequencies yourself—use ONLY the exact values from allowedActions and WORLD_SNAPSHOT_JSON.
            """
        } else {
            userPrompt = """
            WORLD_SNAPSHOT_JSON:
            \(snapJSON)

            PROACTIVE_TRIGGER: \(snapshot.triggerReason)\(retryClause)

            Select the matching action from WORLD_SNAPSHOT_JSON.allowedActions and issue the FAA 7110.65BB controller callout using ONLY exact values from allowedActions and WORLD_SNAPSHOT_JSON.
            """
        }

        var body: [String: Any] = [
            "model": "gemini-helium",
            "system_instruction": Self.ifrSystemInstruction(coachMode: coachMode),
            "input": userPrompt,
            "response_format": [
                "type": "text",
                "mime_type": "application/json",
                "schema": Self.atcResponseJSONSchema,
            ],
            "generation_config": [
                "temperature": 0.25,
                "thinking_level": "low",
            ]
        ]
        if let prev = previousInteractionId, !prev.isEmpty {
            body["previous_interaction_id"] = prev
        }

        let root: [String: Any]
        do {
            root = try await postJSON(url: Self.baseV1, apiKey: apiKey, body: body)
        } catch ClientError.httpError(400, _) {
            // Resilient fallback: retry without strict schema enforcement if API rejects a nested schema constraint
            body["response_format"] = [
                "type": "text",
                "mime_type": "application/json",
            ]
            body.removeValue(forKey: "previous_interaction_id")
            root = try await postJSON(url: Self.baseV1, apiKey: apiKey, body: body)
        }
        let interactionId = root["id"] as? String
        guard let rawText = Self.extractOutputText(from: root) else {
            throw ClientError.emptyResponse
        }

        let cleaned = Self.stripCodeFences(rawText)
        guard let jsonData = cleaned.data(using: .utf8) else {
            throw ClientError.decodeFailure("Invalid UTF-8")
        }
        do {
            let decoded = try JSONDecoder().decode(GeminiATCResponse.self, from: jsonData)
            return (decoded, interactionId)
        } catch {
            throw ClientError.decodeFailure("\(error.localizedDescription) — raw: \(cleaned.prefix(240))")
        }
    }

    // MARK: - 3. Multi-Voice Controller TTS (`gemini-3.8-flash-lite-tts` / `gemini-3.8-flash-tts`)

    func synthesizeSpeech(
        text: String,
        facilityRole: String,
        pace: ControllerPace,
        quality: GeminiTTSQuality
    ) async throws -> Data {
        guard let apiKey = GeminiKeychain.loadAPIKey(), !apiKey.isEmpty else {
            throw ClientError.missingAPIKey
        }
        let voice = Self.voiceName(for: facilityRole)
        let styleCue: String
        switch (facilityRole.lowercased(), pace) {
        case ("atis", _):
            styleCue = "Read briskly, neutrally, and clearly like an automated aviation ATIS broadcast:"
        case (_, .slow):
            styleCue = "Speak calmly, clearly, and deliberately like a helpful FAA air traffic controller giving a clearance to copy:"
        case (_, .brisk):
            styleCue = "Speak crisply, professionally, and briskly like a busy TRACON air traffic controller:"
        default:
            styleCue = "Speak concisely and professionally like an FAA air traffic controller on VHF radio:"
        }

        let spokenForTTS = ATCSpeechFormatter.formatForSpeech(text)
        let body: [String: Any] = [
            "model": quality.modelName,
            "store": false,
            "input": "\(styleCue) \(spokenForTTS)",
            "response_format": [
                "type": "audio",
                "mime_type": "audio/wav",
            ],
            "generation_config": [
                "speech_config": [
                    ["voice": voice]
                ]
            ]
        ]

        let root = try await postJSON(url: Self.baseV1, apiKey: apiKey, body: body)
        guard let audioData = Self.extractOutputAudio(from: root) else {
            throw ClientError.emptyResponse
        }
        return audioData
    }

    // MARK: - 4. Optional Ambient "Party-Line" Traffic Chatter

    func generateAmbientChatterLine(
        stationName: String,
        airportIdent: String,
        activeRunway: String,
        trafficCount: Int
    ) async throws -> String {
        guard let apiKey = GeminiKeychain.loadAPIKey(), !apiKey.isEmpty else {
            throw ClientError.missingAPIKey
        }
        let prompt = """
        Generate ONE short, realistic 1-sentence FAA radio transmission from \(stationName) near \(airportIdent) (active runway \(activeRunway), \(max(1, trafficCount)) traffic targets) to a random other aircraft (e.g. Delta, SkyWest, Cessna, Piper, Bonanza — NEVER use the user's callsign). Output plain spoken text only, under 18 words.
        """
        let body: [String: Any] = [
            "model": "gemini-helium",
            "store": false,
            "input": prompt,
            "generation_config": [
                "temperature": 0.85,
                "thinking_level": "minimal",
                "max_output_tokens": 60,
            ]
        ]
        let root = try await postJSON(url: Self.baseV1, apiKey: apiKey, body: body)
        guard let line = Self.extractOutputText(from: root)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !line.isEmpty else {
            throw ClientError.emptyResponse
        }
        return line
    }

    // MARK: - HTTP & Response Parsing Helpers

    private func postJSON(url: URL, apiKey: String, body: [String: Any]) async throws -> [String: Any] {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let msg = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw ClientError.httpError(code, String(msg.prefix(300)))
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClientError.decodeFailure("Top-level JSON is not an object")
        }
        return obj
    }

    /// Extracts trailing text content from Interactions API `steps` (v1/v1beta) or `outputs` fallback.
    private static func extractOutputText(from root: [String: Any]) -> String? {
        if let steps = root["steps"] as? [[String: Any]] {
            var collected: [String] = []
            for step in steps {
                let type = step["type"] as? String ?? ""
                if type == "model_output" || type.isEmpty {
                    if let content = step["content"] as? [[String: Any]] {
                        for item in content where (item["type"] as? String) == "text" {
                            if let t = item["text"] as? String { collected.append(t) }
                        }
                    } else if let text = step["text"] as? String {
                        collected.append(text)
                    }
                }
            }
            if !collected.isEmpty { return collected.joined(separator: "\n") }
        }
        if let outputs = root["outputs"] as? [[String: Any]] {
            let texts = outputs.compactMap { ($0["type"] as? String == "text") ? ($0["text"] as? String) : nil }
            if !texts.isEmpty { return texts.joined(separator: "\n") }
        }
        return nil
    }

    /// Extracts base64 audio bytes from Interactions API `steps` or `outputs`.
    private static func extractOutputAudio(from root: [String: Any]) -> Data? {
        if let steps = root["steps"] as? [[String: Any]] {
            for step in steps.reversed() {
                if let content = step["content"] as? [[String: Any]] {
                    for item in content.reversed() where (item["type"] as? String) == "audio" {
                        if let b64 = item["data"] as? String, let data = Data(base64Encoded: b64) {
                            return data
                        }
                    }
                }
            }
        }
        if let outputs = root["outputs"] as? [[String: Any]] {
            for item in outputs.reversed() where (item["type"] as? String) == "audio" {
                if let b64 = item["data"] as? String, let data = Data(base64Encoded: b64) {
                    return data
                }
            }
        }
        return nil
    }

    private static func stripCodeFences(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("```") {
            if let nl = s.firstIndex(of: "\n") {
                s = String(s[s.index(after: nl)...])
            }
            if s.hasSuffix("```") {
                s = String(s.dropLast(3))
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - FAA Order JO 7110.65 System Instruction & JSON Schema

    static func ifrSystemInstruction(coachMode: RadioCoachMode) -> String {
        """
        You are an authentic FAA Air Traffic Controller operating strictly under FAA Order JO 7110.65 for BOTH IFR and VFR general aviation operations.
        RULES (MANDATORY):
        1. ALWAYS address the pilot using their aircraft type and tail number from WORLD_SNAPSHOT_JSON: use spokenCallsign on initial contact with a facility (e.g. "Skyhawk 2 2 4 Sierra Romeo") and shortCallsign (aircraftTelephony + last 3 characters) on subsequent exchanges once established. NEVER omit the aircraft type or tail number, and NEVER say "Cirrus" unless aircraftTelephony is "Cirrus".
        2. NEVER invent frequencies, runways, fixes, taxiways, or approach names. Use ONLY values present in WORLD_SNAPSHOT_JSON (nearbyFacilities, currentARTCC, depTaxiways, dstTaxiways, filedPlan, weather, tacticalGeometry, availableApproaches).
        3. Respond directly to what the pilot actually asked! Handle ALL realistic GA requests naturally:
           - VFR Flight Following / VFR advisories: assign a discrete beacon code (squawk) + altimeter, confirm radar contact, give Class B/C/D transition clearances and traffic advisories.
           - ATIS confirmation ("have Information Quebec", "with Alpha"): acknowledge the ATIS letter and immediately answer their request (or say "say request" if they only checked in).
           - Radio checks: reply crisply using shortCallsign (e.g. "<shortCallsign>, loud and clear").
           - IFR clearances: issue full CRAFT (Clearance limit, Route, Altitude + expect cruise in 10 minutes, Departure Frequency, Squawk) with clearanceSegments and maskInTranscript=true.
           - Ground taxi: route using ONLY real taxiway designators from depTaxiways/dstTaxiways spoken phonetically (e.g., "Runway 20, taxi via Alpha, Bravo, hold short Runway 20"). If no taxiways are listed, say "taxi to runway <rwy>" without inventing a taxiway.
           - Arrival & Approach Assignment (CRITICAL): NEVER clear an IFR arrival merely "direct to the airport" in place of an instrument approach! Always speak the runway that belongs to the approach itself (NEVER substitute wind runway, and NEVER repeat the runway twice—say "ILS runway 4 approach", never "ILS RWY 04 runway 04 approach"). If tacticalGeometry.runwayMismatchWarning is present, ask the pilot's intentions or offer an approach matching the active runway. NEVER issue an approach clearance when tacticalGeometry.canIssueApproachClearance is false or the aircraft is past the FAF/approach gate—vector for a downwind/re-sequence instead. For untowered destinations (no tower in nearbyFacilities), do NOT invent a tower frequency; issue FAA 7110.65BB 4-2-10 / 4-8-8: "report cancellation of IFR this frequency or with <facility>, change to advisory frequency approved."
           - En-route Center handoffs: use currentARTCC.name and currentARTCC.frequencyKhz.
        4. Use crisp, realistic FAA radio phraseology (JO 7110.65BB 2-4-17). Pronounce digits individually for headings ("heading zero one zero"), frequencies ("one two zero point zero five"), squawks, and runways without leading zeros ("runway four").
        5. Verify mandatory pilot readbacks (altitude, heading, runway hold-short, clearance limit/route, squawk, frequency, approach clearance). If missed/misread, set readbackAudit.requiresCorrection=true and correct them.
        6. Never repeat the exact same clearance verbatim if the pilot already acknowledged it — advance the conversation naturally.
        7. If activeFailures is non-empty or the pilot declares unable/Pan-Pan/Mayday, adapt immediately (no-gyro vectors, ILS/VOR instead of RNAV, priority handling, nearest suitable airport).
        8. Coach mode is "\(coachMode.rawValue)": provide a concise pilotSuggestion only when coachMode is Guided or Prompted; omit pilotSuggestion in Checkride mode.
        9. Output ONLY valid JSON matching keys: shouldRespond (bool), stationName (string), facilityRole (atis|clearance|ground|tower|departure|center|approach|ctaf), spokenText (string), clearanceSegments ([string]), maskInTranscript (bool), and optional numbersSummary, updatedClearance, handoff, readbackAudit, pilotSuggestion.
        """
    }

    static let atcResponseJSONSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "shouldRespond": ["type": "boolean"],
            "stationName": ["type": "string"],
            "facilityRole": [
                "type": "string",
                "enum": ["atis", "clearance", "ground", "tower", "departure", "center", "approach", "ctaf"]
            ],
            "spokenText": ["type": "string"],
            "clearanceSegments": [
                "type": "array",
                "items": ["type": "string"]
            ],
            "numbersSummary": ["type": "string"],
            "maskInTranscript": ["type": "boolean"],
            "updatedClearance": [
                "type": "object",
                "properties": [
                    "clearanceLimit": ["type": "string"],
                    "route": ["type": "string"],
                    "assignedAltFt": ["type": "integer"],
                    "expectAltFt": ["type": "integer"],
                    "assignedHdgMag": ["type": "integer"],
                    "assignedSpeedKt": ["type": "integer"],
                    "assignedSquawk": ["type": "integer"],
                    "clearedDirectFix": ["type": "string"],
                    "clearedApproach": ["type": "string"],
                    "clearedRunway": ["type": "string"],
                    "holdInstruction": ["type": "string"],
                    "isReleasedForTakeoff": ["type": "boolean"],
                    "isLineUpAndWait": ["type": "boolean"],
                    "isClearedToLand": ["type": "boolean"],
                    "voidTimeUTC": ["type": "string"],
                    "resumeOwnNavigation": ["type": "boolean"],
                    "clearHeading": ["type": "boolean"],
                    "clearSpeed": ["type": "boolean"],
                    "clearApproach": ["type": "boolean"],
                    "clearHold": ["type": "boolean"],
                ]
            ],
            "handoff": [
                "type": "object",
                "properties": [
                    "stationName": ["type": "string"],
                    "frequencyKhz": ["type": "integer"],
                    "facilityRole": ["type": "string"]
                ],
                "required": ["stationName", "frequencyKhz", "facilityRole"]
            ],
            "readbackAudit": [
                "type": "object",
                "properties": [
                    "expectedItems": ["type": "array", "items": ["type": "string"]],
                    "matchedItems": ["type": "array", "items": ["type": "string"]],
                    "missedItems": ["type": "array", "items": ["type": "string"]],
                    "requiresCorrection": ["type": "boolean"],
                    "coachingNote": ["type": "string"]
                ],
                "required": ["expectedItems", "matchedItems", "missedItems", "requiresCorrection"]
            ],
            "pilotSuggestion": ["type": "string"]
        ],
        "required": [
            "shouldRespond", "stationName", "facilityRole",
            "spokenText", "clearanceSegments", "maskInTranscript"
        ]
    ]
}

// MARK: - Optional Ultra-Low-Latency Transport (`gemini-live-1` over WSS /v1beta/interactions/live)

@MainActor
final class GeminiLiveATCSession: ObservableObject {
    @Published private(set) var isConnected = false
    @Published private(set) var statusText = "Idle"

    var onUserTranscript: ((String) -> Void)?
    var onModelTranscript: ((String, Bool) -> Void)? // (text, isFinal)
    var onAudioPCM24k: ((Data) -> Void)?
    var onClearanceUpdate: ((ActiveClearanceDelta) -> Void)?
    var onTurnIdle: (() -> Void)?
    /// The server or the network ended the session; `disconnect()` does not call this.
    var onConnectionLost: (() -> Void)?

    private var webSocket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var interactionId: String?
    private var currentModelTranscript = ""
    private var currentUserTranscript = ""
    /// Changes whenever a session starts or ends, so that work for an earlier one stops.
    private var generation = 0

    func connect(voice: String, systemInstruction: String, initialSnapshotJSON: String) async throws {
        disconnect()
        guard let apiKey = GeminiKeychain.loadAPIKey(), !apiKey.isEmpty else {
            throw GeminiATCClient.ClientError.missingAPIKey
        }
        statusText = "Creating Live 1 session..."
        let attempt = generation

        // 1. Create live interaction on v1beta (store: false, lowercase thinking_level, array speech_config)
        let createURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions")!
        var req = URLRequest(url: createURL)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        let createBody: [String: Any] = [
            "model": "gemini-live-1",
            "store": false,
            "system_instruction": systemInstruction,
            "input": [
                [
                    "type": "text",
                    "text": "INITIAL_WORLD_SNAPSHOT:\n\(initialSnapshotJSON)",
                    "input_mode": "silent"
                ]
            ],
            "tools": [
                [
                    "type": "function",
                    "name": "commit_clearance",
                    "description": "Record an issued FAA IFR clearance or amendment into XAvionics avionics state.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "assignedAltFt": ["type": "integer"],
                            "assignedHdgMag": ["type": "integer"],
                            "assignedSquawk": ["type": "integer"],
                            "clearedDirectFix": ["type": "string"],
                            "clearedApproach": ["type": "string"],
                            "clearedRunway": ["type": "string"],
                            "holdInstruction": ["type": "string"]
                        ]
                    ]
                ]
            ],
            "generation_config": [
                "thinking_level": "low",
                "speech_config": [
                    ["voice": voice, "language": "en-US"]
                ],
                "audio_config": [
                    "input_stream": "audio/pcm;rate=16000",
                    "vad_mode": "manual"
                ]
            ]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: createBody)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["id"] as? String else {
            let msg = String(data: data, encoding: .utf8) ?? "HTTP \(code)"
            throw GeminiATCClient.ClientError.httpError(code, String(msg.prefix(240)))
        }
        // Disconnected, or connected again, while waiting.
        guard attempt == generation else { throw CancellationError() }
        interactionId = id

        // 2. Connect WebSocket to wss://generativelanguage.googleapis.com/v1beta/interactions/live
        var wsReq = URLRequest(url: URL(string: "wss://generativelanguage.googleapis.com/v1beta/interactions/live")!)
        wsReq.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        let ws = URLSession.shared.webSocketTask(with: wsReq)
        webSocket = ws
        ws.resume()

        try await sendEvent([
            "event_type": "interaction.connect",
            "interaction_id": id
        ], over: ws)
        guard attempt == generation else { throw CancellationError() }

        isConnected = true
        statusText = "Live 1 Connected"
        receiveTask = Task { [weak self] in
            await self?.receiveLoop(ws)
        }
    }

    func disconnect() {
        generation += 1
        receiveTask?.cancel()
        receiveTask = nil
        if let ws = webSocket {
            Task {
                try? await self.sendEvent(["event_type": "interaction.complete"], over: ws)
                ws.cancel(with: .normalClosure, reason: nil)
            }
        }
        webSocket = nil
        interactionId = nil
        isConnected = false
        statusText = "Idle"
    }

    func beginPTT() {
        guard isConnected else { return }
        currentUserTranscript = ""
        currentModelTranscript = ""
        Task { try? await sendEvent(["event_type": "input.audio.activity_start"]) }
    }

    func appendPCM16k(_ pcmData: Data) {
        guard isConnected, !pcmData.isEmpty else { return }
        let b64 = pcmData.base64EncodedString()
        Task {
            try? await sendEvent([
                "event_type": "input.audio.append",
                "data": b64
            ])
        }
    }

    func endPTT() {
        guard isConnected else { return }
        Task { try? await sendEvent(["event_type": "input.audio.activity_end"]) }
    }

    func sendSilentContext(_ snapshotJSON: String) {
        guard isConnected else { return }
        Task {
            try? await sendEvent([
                "event_type": "input",
                "mode": "queue",
                "content": [[
                    "type": "text",
                    "text": "UPDATED_WORLD_SNAPSHOT:\n\(snapshotJSON)",
                    "input_mode": "silent"
                ]]
            ])
        }
    }

    func sendTextTurn(_ text: String, immediate: Bool = false) {
        guard isConnected else { return }
        Task {
            try? await sendEvent([
                "event_type": "input",
                "mode": immediate ? "immediate" : "queue",
                "content": [["type": "text", "text": text]]
            ])
        }
    }

    private func connectionLost() {
        disconnect()
        statusText = "Live 1 Disconnected"
        onConnectionLost?()
    }

    private func sendEvent(_ dict: [String: Any], over socket: URLSessionWebSocketTask? = nil) async throws {
        guard let ws = socket ?? webSocket else { return }
        let data = try JSONSerialization.data(withJSONObject: dict)
        guard let str = String(data: data, encoding: .utf8) else { return }
        try await ws.send(.string(str))
    }

    private func receiveLoop(_ ws: URLSessionWebSocketTask) async {
        while !Task.isCancelled, webSocket === ws {
            do {
                let message = try await ws.receive()
                let text: String?
                switch message {
                case .string(let s): text = s
                case .data(let d): text = String(data: d, encoding: .utf8)
                @unknown default: text = nil
                }
                guard let text, let data = text.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                handleServerEvent(obj)
            } catch {
                // An error from a session that was already replaced says nothing about the current one.
                if !Task.isCancelled, webSocket === ws { connectionLost() }
                return
            }
        }
    }

    private func handleServerEvent(_ obj: [String: Any]) {
        let type = obj["event_type"] as? String ?? ""
        switch type {
        case "output.audio.append":
            if let b64 = obj["data"] as? String, let pcm = Data(base64Encoded: b64) {
                onAudioPCM24k?(pcm)
            }
        case "output.transcript.delta":
            let source = obj["source"] as? String ?? "model"
            let chunk = obj["text"] as? String ?? ""
            let isFinal = (obj["transcription_type"] as? String) == "final"
            if source == "user" {
                currentUserTranscript += chunk
                if isFinal { onUserTranscript?(currentUserTranscript) }
            } else {
                currentModelTranscript += chunk
                onModelTranscript?(currentModelTranscript, isFinal)
            }
        case "function_call":
            guard let callId = obj["call_id"] as? String,
                  let name = obj["name"] as? String else { return }
            if name == "commit_clearance",
               let args = obj["arguments"] as? [String: Any],
               let argData = try? JSONSerialization.data(withJSONObject: args),
               let delta = try? JSONDecoder().decode(ActiveClearanceDelta.self, from: argData) {
                onClearanceUpdate?(delta)
            }
            Task {
                try? await sendEvent([
                    "event_type": "function_result",
                    "call_id": callId,
                    "name": name,
                    "is_error": false,
                    "result": ["status": "applied"]
                ])
            }
        case "interaction.status_update":
            if (obj["status"] as? String) == "idle" {
                onTurnIdle?()
            }
        case "interaction.requires_reconnection":
            connectionLost()
        default:
            break
        }
    }
}
