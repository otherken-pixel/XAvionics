import Foundation

enum OpenAIRealtimeModel: String, CaseIterable, Identifiable, Codable, Sendable {
    case standard = "gpt-realtime-2.1"
    case mini = "gpt-realtime-2.1-mini"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .standard: return "GPT Realtime 2.1"
        case .mini: return "GPT Realtime 2.1 Mini"
        }
    }
}

/// OpenAI Realtime ATC session in push-to-talk mode with `commit_clearance` tool calling.
@MainActor
final class OpenAIRealtimeATCSession: OpenAIStyleRealtimeSession {
    nonisolated static let endpoint = URL(string: "wss://api.openai.com/v1/realtime")!

    private(set) var selectedModel: OpenAIRealtimeModel

    init(model: OpenAIRealtimeModel = .standard, socket: RealtimeSocket? = nil) {
        self.selectedModel = model
        super.init(
            id: .openai,
            flavor: .openai,
            model: model.rawValue,
            voice: "alloy",
            inputSampleRate: 24_000,
            outputSampleRate: 24_000,
            socket: socket
        )
    }

    func selectModel(_ model: OpenAIRealtimeModel) {
        selectedModel = model
        self.model = model.rawValue
    }
}
