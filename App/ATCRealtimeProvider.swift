import Foundation

/// Provider-neutral realtime voice transport used by Gemini Live, Grok Voice, and OpenAI Realtime.
@MainActor
protocol ATCRealtimeProvider: AnyObject {
    var id: AIProviderID { get }
    var isConnected: Bool { get }

    var onUserTranscript: ((String) -> Void)? { get set }
    var onModelTranscript: ((String, Bool) -> Void)? { get set }
    var onAudioPCM: ((Data) -> Void)? { get set }
    var onClearanceUpdate: ((ActiveClearanceDelta) -> Void)? { get set }
    var onError: ((Error) -> Void)? { get set }

    func connect(apiKey: String, systemInstruction: String, snapshotJSON: String) async throws
    func disconnect()
    func beginPTT()
    func appendPCM16k(_ pcmData: Data)
    func endPTT()
    func sendSilentContext(_ snapshotJSON: String)
    func sendTextTurn(_ text: String, immediate: Bool)
}

extension ATCRealtimeProvider {
    func sendTextTurn(_ text: String) {
        sendTextTurn(text, immediate: true)
    }
}

/// Which BYOK providers can open a realtime audio WebSocket.
enum ATCRealtimeCapability {
    static func supportsRealtimeVoice(_ provider: AIProviderID) -> Bool {
        switch provider {
        case .gemini, .grok, .openai: return true
        case .claude: return false
        }
    }

    static func settingsTransportLabel(for provider: AIProviderID) -> String {
        supportsRealtimeVoice(provider) ? "Realtime Voice" : "Hybrid PTT only"
    }

    static func hybridOnlyExplanation(for provider: AIProviderID) -> String? {
        guard !supportsRealtimeVoice(provider) else { return nil }
        return "\(provider.displayName) is Hybrid PTT only (no API audio)."
    }
}

enum ATCRealtimeError: LocalizedError {
    case missingAPIKey(AIProviderID)
    case consentRequired(AIProviderID)
    case unsupportedProvider(AIProviderID)
    case socketClosed(AIProviderID)
    case serverError(AIProviderID, String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey(let provider):
            return "\(provider.displayName) API key not configured. Add it in AI ATC Settings."
        case .consentRequired(let provider):
            return "Third-party AI consent is required before opening a realtime session with \(provider.displayName)."
        case .unsupportedProvider(let provider):
            return "\(provider.displayName) does not offer realtime voice."
        case .socketClosed(let provider):
            return "\(provider.displayName) realtime socket closed."
        case .serverError(let provider, let message):
            return "\(provider.displayName) realtime error: \(message)"
        }
    }
}

/// Guideline 5.1.2(i) gate used before any realtime WebSocket is opened.
enum ATCRealtimeConnectGate {
    static func canOpenSocket(
        provider: AIProviderID,
        hasKey: Bool,
        hasConsent: Bool
    ) -> Bool {
        ATCRealtimeCapability.supportsRealtimeVoice(provider) && hasKey && hasConsent
    }
}

/// Buffers realtime controller audio and clearance deltas until `ATCReplyValidator` accepts the transcript.
struct ATCRealtimeReplyBuffer {
    private(set) var pcmChunks: [Data] = []
    private(set) var pendingDelta: ActiveClearanceDelta?

    mutating func appendAudio(_ pcm: Data) {
        guard !pcm.isEmpty else { return }
        pcmChunks.append(pcm)
    }

    mutating func holdClearance(_ delta: ActiveClearanceDelta) {
        pendingDelta = delta
    }

    mutating func reset() {
        pcmChunks.removeAll(keepingCapacity: true)
        pendingDelta = nil
    }

    struct Decision {
        let accepted: Bool
        let candidate: GeminiATCResponse
        let audioToPlay: [Data]
        let reasons: [String]
    }

    mutating func evaluate(
        transcript: String,
        snapshot: IFRWorldSnapshot,
        stationName: String,
        facilityRole: String
    ) -> Decision {
        let candidate = GeminiATCResponse(
            shouldRespond: true,
            stationName: stationName,
            facilityRole: facilityRole,
            spokenText: transcript,
            clearanceSegments: [transcript],
            numbersSummary: nil,
            maskInTranscript: pendingDelta != nil,
            updatedClearance: pendingDelta,
            handoff: nil,
            readbackAudit: nil,
            pilotSuggestion: nil
        )
        let check = ATCReplyValidator.validate(response: candidate, snapshot: snapshot)
        let audio = pcmChunks
        reset()
        if check.isValid {
            return Decision(accepted: true, candidate: candidate, audioToPlay: audio, reasons: [])
        }
        return Decision(accepted: false, candidate: candidate, audioToPlay: [], reasons: check.reasons)
    }
}

/// Linear PCM16 mono resampler used when a realtime provider expects 24 kHz input.
enum ATCPCM16Resampler {
    static func resample(_ data: Data, fromRate: Int, toRate: Int) -> Data {
        guard fromRate > 0, toRate > 0, fromRate != toRate, data.count >= 2 else { return data }
        let sampleCount = data.count / 2
        guard sampleCount > 0 else { return data }
        let ratio = Double(toRate) / Double(fromRate)
        let outCount = max(1, Int((Double(sampleCount) * ratio).rounded()))
        var output = Data(count: outCount * 2)
        data.withUnsafeBytes { srcRaw in
            output.withUnsafeMutableBytes { dstRaw in
                let src = srcRaw.bindMemory(to: Int16.self)
                let dst = dstRaw.bindMemory(to: Int16.self)
                for i in 0..<outCount {
                    let srcPos = Double(i) / ratio
                    let left = min(sampleCount - 1, Int(srcPos))
                    let right = min(sampleCount - 1, left + 1)
                    let frac = srcPos - Double(left)
                    let mixed = Double(src[left]) * (1.0 - frac) + Double(src[right]) * frac
                    dst[i] = Int16(max(-32768, min(32767, mixed.rounded())))
                }
            }
        }
        return output
    }
}
