import Foundation

/// xAI Grok Voice 3.0 realtime ATC session.
/// PTT streams microphone audio only while the key is held; world-state updates are silent text items.
@MainActor
final class GrokRealtimeATCSession: OpenAIStyleRealtimeSession {
    nonisolated static let defaultModel = "grok-voice-3.0"
    nonisolated static let endpoint = URL(string: "wss://api.grok.com/v1/realtime")!

    init(model: String = GrokRealtimeATCSession.defaultModel, socket: RealtimeSocket? = nil) {
        super.init(
            id: .grok,
            flavor: .grok,
            model: model,
            voice: "eve",
            inputSampleRate: 16_000,
            outputSampleRate: 24_000,
            socket: socket
        )
    }
}
