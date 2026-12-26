import Foundation

/// Bring-your-own-key text providers for hybrid AI ATC.
enum AIProviderID: String, Codable, CaseIterable, Identifiable, Sendable {
    case gemini
    case grok
    case openai
    case claude

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .gemini: return "Gemini"
        case .grok: return "Grok"
        case .openai: return "OpenAI"
        case .claude: return "Claude"
        }
    }

    var keySlot: ProviderKeySlot {
        switch self {
        case .gemini: return .gemini
        case .grok: return .grok
        case .openai: return .openai
        case .claude: return .claude
        }
    }

    var keyPlaceholder: String {
        switch self {
        case .gemini: return "Paste your Gemini API key"
        case .grok: return "Paste your Grok API key"
        case .openai: return "Paste your OpenAI API key"
        case .claude: return "Paste your Claude API key"
        }
    }
}

/// Provider-neutral controller reply. Existing Gemini call sites keep compiling through the typealias.
struct ATCControllerResponse: Codable, Equatable {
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

typealias GeminiATCResponse = ATCControllerResponse

enum ATCProviderError: LocalizedError {
    case missingAPIKey(AIProviderID)
    case httpError(AIProviderID, Int, String)
    case emptyResponse(AIProviderID)
    case decodeFailure(AIProviderID, String)
    case consentRequired(AIProviderID)
    case missingElevenLabsKey
    case elevenLabsHTTPError(Int, String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey(let provider):
            return "\(provider.displayName) API key not configured. Add it in AI ATC Settings."
        case .httpError(let provider, let code, let msg):
            return "\(provider.displayName) API HTTP \(code): \(msg)"
        case .emptyResponse(let provider):
            return "\(provider.displayName) returned an empty response."
        case .decodeFailure(let provider, let msg):
            return "Failed to parse \(provider.displayName) ATC response: \(msg)"
        case .consentRequired(let provider):
            return "Third-party AI consent is required before sending flight data to \(provider.displayName)."
        case .missingElevenLabsKey:
            return "ElevenLabs API key not configured. Add it in AI ATC Settings."
        case .elevenLabsHTTPError(let code, let msg):
            return "ElevenLabs API HTTP \(code): \(msg)"
        }
    }
}

enum ATCJSONSchema {
    /// Claude structured outputs require `additionalProperties: false` on every object.
    static func claudeCompatible(_ schema: [String: Any]) -> [String: Any] {
        var out = schema
        if (out["type"] as? String) == "object" {
            out["additionalProperties"] = false
            if var props = out["properties"] as? [String: Any] {
                for (key, value) in props {
                    if let nested = value as? [String: Any] {
                        props[key] = claudeCompatible(nested)
                    }
                }
                out["properties"] = props
            }
        }
        if let items = out["items"] as? [String: Any] {
            out["items"] = claudeCompatible(items)
        }
        return out
    }
}

/// Shared hybrid-text contract used by Gemini, Grok, OpenAI, and Claude.
protocol ATCTextProvider: Sendable {
    var providerID: AIProviderID { get }
    func controllerTurn(
        snapshot: IFRWorldSnapshot,
        pilotText: String?,
        history: [String],
        rejectionReason: String?,
        apiKey: String
    ) async throws -> ATCControllerResponse
    func validateKey(_ apiKey: String) async throws
}

/// Shared prompt, schema, and JSON decoding for every hybrid provider.
enum ATCSharedPrompt {
    static func userPrompt(
        snapshot: IFRWorldSnapshot,
        pilotText: String?,
        history: [String],
        rejectionReason: String?
    ) throws -> String {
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

        let historyClause: String
        if history.isEmpty {
            historyClause = ""
        } else {
            historyClause = """

            RECENT_RADIO_HISTORY:
            \(history.suffix(12).joined(separator: "\n"))
            """
        }

        if let pilotText, !pilotText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return """
            WORLD_SNAPSHOT_JSON:
            \(snapJSON)
            \(historyClause)

            PILOT_TRANSMISSION (on \(String(format: "%.3f", Double(snapshot.radios.activeTxKhz) / 1000.0)) MHz, tuned to \(snapshot.radios.tunedStationName)):
            "\(pilotText)"\(retryClause)

            Select one legal action from WORLD_SNAPSHOT_JSON.allowedActions and phrase it crisply under FAA JO 7110.65BB. Do NOT compute headings, altitudes, or frequencies yourself—use ONLY the exact values from allowedActions and WORLD_SNAPSHOT_JSON.
            """
        }

        return """
        WORLD_SNAPSHOT_JSON:
        \(snapJSON)
        \(historyClause)

        PROACTIVE_TRIGGER: \(snapshot.triggerReason)\(retryClause)

        Select the matching action from WORLD_SNAPSHOT_JSON.allowedActions and issue the FAA 7110.65BB controller callout using ONLY exact values from allowedActions and WORLD_SNAPSHOT_JSON.
        """
    }

    static func decodeControllerJSON(_ raw: String, provider: AIProviderID) throws -> ATCControllerResponse {
        let cleaned = stripCodeFences(raw)
        guard let jsonData = cleaned.data(using: .utf8) else {
            throw ATCProviderError.decodeFailure(provider, "Invalid UTF-8")
        }
        do {
            return try JSONDecoder().decode(ATCControllerResponse.self, from: jsonData)
        } catch {
            throw ATCProviderError.decodeFailure(provider, "\(error.localizedDescription) — raw: \(cleaned.prefix(240))")
        }
    }

    static func stripCodeFences(_ raw: String) -> String {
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
}

/// Routes a hybrid controller turn to the selected BYOK provider.
actor ATCProviderRouter {
    private let gemini: GeminiATCClient
    private let grok: OpenAICompatibleATCClient
    private let openai: OpenAICompatibleATCClient
    private let claude: ClaudeATCClient

    init(session: URLSession = ATCURLSession.make()) {
        self.gemini = GeminiATCClient(session: session)
        self.grok = OpenAICompatibleATCClient.grok(session: session)
        self.openai = OpenAICompatibleATCClient.openAI(session: session)
        self.claude = ClaudeATCClient(session: session)
    }

    func provider(for id: AIProviderID) -> any ATCTextProvider {
        switch id {
        case .gemini: return gemini
        case .grok: return grok
        case .openai: return openai
        case .claude: return claude
        }
    }

    func controllerTurn(
        provider id: AIProviderID,
        snapshot: IFRWorldSnapshot,
        pilotText: String?,
        history: [String],
        rejectionReason: String?,
        apiKey: String,
        coachMode: RadioCoachMode,
        previousInteractionId: String? = nil
    ) async throws -> (ATCControllerResponse, String?) {
        switch id {
        case .gemini:
            return try await gemini.requestControllerTurn(
                snapshot: snapshot,
                pilotTransmission: pilotText,
                previousInteractionId: previousInteractionId,
                coachMode: coachMode,
                rejectionReason: rejectionReason,
                apiKey: apiKey,
                history: history
            )
        case .grok:
            let reply = try await grok.controllerTurn(
                snapshot: snapshot, pilotText: pilotText, history: history,
                rejectionReason: rejectionReason, apiKey: apiKey, coachMode: coachMode
            )
            return (reply, nil)
        case .openai:
            let reply = try await openai.controllerTurn(
                snapshot: snapshot, pilotText: pilotText, history: history,
                rejectionReason: rejectionReason, apiKey: apiKey, coachMode: coachMode
            )
            return (reply, nil)
        case .claude:
            let reply = try await claude.controllerTurn(
                snapshot: snapshot, pilotText: pilotText, history: history,
                rejectionReason: rejectionReason, apiKey: apiKey, coachMode: coachMode
            )
            return (reply, nil)
        }
    }

    func validateKey(_ apiKey: String, provider id: AIProviderID) async throws {
        try await provider(for: id).validateKey(apiKey)
    }
}

enum ATCURLSession {
    static func make(protocolClasses: [AnyClass]? = nil) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 25
        cfg.timeoutIntervalForResource = 45
        if let protocolClasses {
            cfg.protocolClasses = protocolClasses
        }
        return URLSession(configuration: cfg)
    }
}

/// Guideline 5.1.2(i): explicit per-provider consent before any transcript, audio, or snapshot leaves the device.
enum AIThirdPartyConsent {
    private static func defaultsKey(for provider: AIProviderID) -> String {
        "aiConsent.\(provider.rawValue)"
    }

    private static let elevenLabsKey = "aiConsent.elevenlabs"

    static func hasConsented(_ provider: AIProviderID, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: defaultsKey(for: provider))
    }

    static func grant(_ provider: AIProviderID, defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: defaultsKey(for: provider))
    }

    static func revoke(_ provider: AIProviderID, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey(for: provider))
    }

    static func hasElevenLabsConsent(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: elevenLabsKey)
    }

    static func grantElevenLabs(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: elevenLabsKey)
    }

    static func revokeElevenLabs(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: elevenLabsKey)
    }

    static func resetAllForTests(defaults: UserDefaults = .standard) {
        for provider in AIProviderID.allCases {
            revoke(provider, defaults: defaults)
        }
        revokeElevenLabs(defaults: defaults)
    }

    static func disclosure(for provider: AIProviderID) -> String {
        """
        AI ATC is optional. If you continue, XAVIONICS will send \(provider.displayName) your pilot speech or transcript, the current flight snapshot, and your aircraft callsign so that provider can generate the controller reply. Avionics panels and the offline ATC trainer work fully without any API key.
        """
    }

    static let elevenLabsDisclosure = """
        ElevenLabs TTS is optional. If you continue, XAVIONICS will send ElevenLabs the controller text to synthesize. Avionics panels and the offline ATC trainer work fully without any API key.
        """
}
