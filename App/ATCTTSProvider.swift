import Foundation

/// Hybrid-mode controller voice. Realtime Gemini Live sessions already return native audio.
enum ATCVoiceEngine: String, CaseIterable, Identifiable, Codable, Sendable {
    case appleOnDevice
    case gemini
    case openai
    case grok
    case elevenLabs

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .appleOnDevice: return "Apple On-Device (Free)"
        case .gemini: return "Gemini TTS"
        case .openai: return "OpenAI TTS"
        case .grok: return "Grok TTS"
        case .elevenLabs: return "ElevenLabs (BYOK)"
        }
    }
}

enum ElevenLabsQuality: String, CaseIterable, Identifiable, Codable, Sendable {
    case flash
    case quality

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .flash: return "Flash / Turbo (low latency)"
        case .quality: return "Quality (Multilingual v2)"
        }
    }

    var modelID: String {
        switch self {
        case .flash: return "eleven_flash_v2_5"
        case .quality: return "eleven_multilingual_v2"
        }
    }
}

protocol ATCTTSProvider: Sendable {
    func synthesizeSpeech(
        text: String,
        facilityRole: String,
        pace: ControllerPace
    ) async throws -> Data
}

/// Selects the hybrid TTS engine and falls back to Apple on-device speech (`nil` audio) on any error.
actor ATCTTSRouter {
    private let session: URLSession
    private let gemini: GeminiATCClient

    init(session: URLSession = ATCURLSession.make(), gemini: GeminiATCClient? = nil) {
        self.session = session
        self.gemini = gemini ?? GeminiATCClient(session: session)
    }

    func synthesize(
        engine: ATCVoiceEngine,
        text: String,
        facilityRole: String,
        pace: ControllerPace,
        geminiQuality: GeminiTTSQuality,
        elevenLabsQuality: ElevenLabsQuality
    ) async -> Data? {
        do {
            switch engine {
            case .appleOnDevice:
                return nil
            case .gemini:
                guard let key = ProviderKeychain.load(.gemini), !key.isEmpty else { return nil }
                guard AIThirdPartyConsent.hasConsented(.gemini) else { return nil }
                return try await gemini.synthesizeSpeech(
                    text: text,
                    facilityRole: facilityRole,
                    pace: pace,
                    quality: geminiQuality,
                    apiKey: key
                )
            case .openai:
                guard let key = ProviderKeychain.load(.openai), !key.isEmpty else { return nil }
                guard AIThirdPartyConsent.hasConsented(.openai) else { return nil }
                return try await OpenAITTSClient(session: session).synthesizeSpeech(
                    text: text, facilityRole: facilityRole, pace: pace, apiKey: key
                )
            case .grok:
                guard let key = ProviderKeychain.load(.grok), !key.isEmpty else { return nil }
                guard AIThirdPartyConsent.hasConsented(.grok) else { return nil }
                return try await GrokTTSClient(session: session).synthesizeSpeech(
                    text: text, facilityRole: facilityRole, pace: pace, apiKey: key
                )
            case .elevenLabs:
                guard let key = ProviderKeychain.load(.elevenlabs), !key.isEmpty else { return nil }
                guard AIThirdPartyConsent.hasElevenLabsConsent() else { return nil }
                return try await ElevenLabsTTSClient(session: session).synthesizeSpeech(
                    text: text,
                    facilityRole: facilityRole,
                    pace: pace,
                    apiKey: key,
                    quality: elevenLabsQuality
                )
            }
        } catch {
            return nil
        }
    }
}

enum ATCVoiceMapping {
    static func openAIVoice(for facilityRole: String) -> String {
        switch facilityRole.lowercased() {
        case "atis": return "onyx"
        case "clearance": return "alloy"
        case "ground": return "echo"
        case "tower": return "ash"
        case "departure": return "verse"
        case "center": return "sage"
        case "approach": return "coral"
        default: return "alloy"
        }
    }

    static func grokVoice(for facilityRole: String) -> String {
        switch facilityRole.lowercased() {
        case "atis": return "orion"
        case "clearance": return "eve"
        case "ground": return "helix"
        case "tower": return "zenith"
        case "departure": return "perseus"
        case "center": return "altair"
        case "approach": return "iris"
        default: return "eve"
        }
    }

    /// Premade ElevenLabs voice IDs, one per facility role.
    static func elevenLabsVoiceID(for facilityRole: String) -> String {
        switch facilityRole.lowercased() {
        case "atis": return "VR6AewLTigWG4xSOukaG"      // Arnold
        case "clearance": return "21m00Tcm4TlvDq8ikWAM"  // Rachel
        case "ground": return "pNInz6obpgDQGcFmaJgB"     // Adam
        case "tower": return "ErXwobaYiN019PkySvjV"      // Antoni
        case "departure": return "TxGEqnHWrfWFTfGW9XjX"  // Josh
        case "center": return "EXAVITQu4vr4xnSDxMaL"     // Bella
        case "approach": return "MF3mGyEYCl7XYWbV9V6O"   // Elli
        default: return "21m00Tcm4TlvDq8ikWAM"
        }
    }
}

actor ElevenLabsTTSClient: ATCTTSProvider {
    private let session: URLSession

    init(session: URLSession = ATCURLSession.make()) {
        self.session = session
    }

    func synthesizeSpeech(text: String, facilityRole: String, pace: ControllerPace) async throws -> Data {
        guard let key = ProviderKeychain.load(.elevenlabs), !key.isEmpty else {
            throw ATCProviderError.missingAPIKey(.gemini)
        }
        return try await synthesizeSpeech(
            text: text,
            facilityRole: facilityRole,
            pace: pace,
            apiKey: key,
            quality: .flash
        )
    }

    func synthesizeSpeech(
        text: String,
        facilityRole: String,
        pace: ControllerPace,
        apiKey: String,
        quality: ElevenLabsQuality
    ) async throws -> Data {
        let request = try Self.makeRequest(
            text: text,
            facilityRole: facilityRole,
            pace: pace,
            apiKey: apiKey,
            quality: quality
        )
        let (data, resp) = try await session.data(for: request)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code), !data.isEmpty else {
            let msg = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw ATCProviderError.httpError(.gemini, code, String(msg.prefix(240)))
        }
        return data
    }

    static func makeRequest(
        text: String,
        facilityRole: String,
        pace: ControllerPace,
        apiKey: String,
        quality: ElevenLabsQuality
    ) throws -> URLRequest {
        let voiceID = ATCVoiceMapping.elevenLabsVoiceID(for: facilityRole)
        var comps = URLComponents(string: "https://api.elevenlabs.io/v1/text-to-speech/\(voiceID)")!
        comps.queryItems = [URLQueryItem(name: "output_format", value: "pcm_24000")]
        var req = URLRequest(url: comps.url!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        let spoken = ATCSpeechFormatter.formatForSpeech(text)
        let speed: Double
        switch pace {
        case .slow: speed = 0.88
        case .normal: speed = 1.0
        case .brisk: speed = 1.12
        }
        let body: [String: Any] = [
            "text": spoken,
            "model_id": quality.modelID,
            "voice_settings": [
                "stability": 0.45,
                "similarity_boost": 0.75,
                "speed": speed,
            ],
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return req
    }

    static func validateKey(_ apiKey: String, session: URLSession) async throws {
        var req = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/user")!)
        req.httpMethod = "GET"
        req.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let msg = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw ATCProviderError.httpError(.gemini, code, String(msg.prefix(240)))
        }
    }
}

actor OpenAITTSClient {
    private let session: URLSession
    init(session: URLSession) { self.session = session }

    func synthesizeSpeech(text: String, facilityRole: String, pace: ControllerPace, apiKey: String) async throws -> Data {
        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/speech")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let speed: Double
        switch pace {
        case .slow: speed = 0.9
        case .normal: speed = 1.0
        case .brisk: speed = 1.12
        }
        let body: [String: Any] = [
            "model": "gpt-4o-mini-tts",
            "input": ATCSpeechFormatter.formatForSpeech(text),
            "voice": ATCVoiceMapping.openAIVoice(for: facilityRole),
            "response_format": "wav",
            "speed": speed,
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code), !data.isEmpty else {
            let msg = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw ATCProviderError.httpError(.openai, code, String(msg.prefix(240)))
        }
        return data
    }
}

actor GrokTTSClient {
    private let session: URLSession
    init(session: URLSession) { self.session = session }

    func synthesizeSpeech(text: String, facilityRole: String, pace: ControllerPace, apiKey: String) async throws -> Data {
        var req = URLRequest(url: URL(string: "https://api.x.ai/v1/tts")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let speed: Double
        switch pace {
        case .slow: speed = 0.9
        case .normal: speed = 1.0
        case .brisk: speed = 1.12
        }
        let body: [String: Any] = [
            "text": ATCSpeechFormatter.formatForSpeech(text),
            "voice_id": ATCVoiceMapping.grokVoice(for: facilityRole),
            "language": "en",
            "output_format": [
                "codec": "pcm",
                "sample_rate": 24000,
            ],
            "speed": speed,
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(code), !data.isEmpty {
            return data
        }
        // Documented public host if the x.ai alias is unavailable.
        var fallback = req
        fallback.url = URL(string: "https://api.grok.com/v1/tts")!
        let (data2, resp2) = try await session.data(for: fallback)
        let code2 = (resp2 as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code2), !data2.isEmpty else {
            let msg = String(data: data2.isEmpty ? data : data2, encoding: .utf8) ?? "Unknown error"
            throw ATCProviderError.httpError(.grok, code2 == 0 ? code : code2, String(msg.prefix(240)))
        }
        return data2
    }
}
