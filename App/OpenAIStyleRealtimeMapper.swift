import Foundation

/// Shared OpenAI-style realtime event encoder/decoder used by Grok Voice and OpenAI Realtime.
enum OpenAIStyleRealtimeMapper {
    enum Flavor: String, Sendable {
        case grok
        case openai
    }

    struct Config: Equatable, Sendable {
        var flavor: Flavor
        var model: String
        var voice: String
        var inputSampleRate: Int
        var outputSampleRate: Int
        var instructions: String
    }

    enum ServerEvent: Equatable {
        case sessionReady
        case responseCreated(String)
        case userTranscript(String, isFinal: Bool)
        case userAudioItem(String)
        case userItemCreated(String)
        case modelTranscript(String, isFinal: Bool)
        case audioPCM(Data)
        case functionCall(callId: String, name: String, argumentsJSON: String)
        case responseDone
        case error(String)
        case ignored
    }

    struct DecodedServerEvent: Equatable {
        let event: ServerEvent
        let responseId: String?
        let itemId: String?
        let previousItemId: String?
        let responseTurn: Int?
    }

    static let turnMetadataKey = "xavionics_turn"

    static let commitClearanceToolName = "commit_clearance"

    static var commitClearanceTool: [String: Any] {
        [
            "type": "function",
            "name": commitClearanceToolName,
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
                    "holdInstruction": ["type": "string"],
                ],
            ],
        ]
    }

    static func websocketURL(flavor: Flavor, model: String) -> URL {
        switch flavor {
        case .grok:
            return URL(string: "wss://api.grok.com/v1/realtime?model=\(model)")!
        case .openai:
            return URL(string: "wss://api.openai.com/v1/realtime?model=\(model)")!
        }
    }

    static func authorizationHeaders(apiKey: String) -> [String: String] {
        ["Authorization": "Bearer \(apiKey)"]
    }

    static func sessionUpdateEvent(config: Config) -> [String: Any] {
        var session: [String: Any] = [
            "instructions": config.instructions,
            "tools": [commitClearanceTool],
            "tool_choice": "auto",
            "audio": [
                "input": [
                    "format": ["type": "audio/pcm", "rate": config.inputSampleRate],
                    "turn_detection": NSNull(),
                    "transcription": transcriptionConfig(for: config.flavor),
                ],
                "output": [
                    "format": ["type": "audio/pcm", "rate": config.outputSampleRate],
                    "voice": config.voice,
                ],
            ],
        ]
        switch config.flavor {
        case .openai:
            session["type"] = "realtime"
            session["model"] = config.model
            session["output_modalities"] = ["audio"]
        case .grok:
            session["voice"] = config.voice
            session["turn_detection"] = NSNull()
        }
        return [
            "type": "session.update",
            "session": session,
        ]
    }

    static func makeClientItemId() -> String {
        "item_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(24))"
    }

    static func silentContextEvent(_ snapshotJSON: String, updated: Bool, itemId: String? = nil) -> [String: Any] {
        let prefix = updated ? "UPDATED_WORLD_SNAPSHOT" : "INITIAL_WORLD_SNAPSHOT"
        var item: [String: Any] = [
            "type": "message",
            "role": "user",
            "content": [
                [
                    "type": "input_text",
                    "text": "\(prefix):\n\(snapshotJSON)",
                ]
            ],
        ]
        if let itemId, !itemId.isEmpty {
            item["id"] = itemId
        }
        return [
            "type": "conversation.item.create",
            "item": item,
        ]
    }

    static func textTurnEvent(_ text: String, itemId: String? = nil) -> [String: Any] {
        var item: [String: Any] = [
            "type": "message",
            "role": "user",
            "content": [
                ["type": "input_text", "text": text]
            ],
        ]
        if let itemId, !itemId.isEmpty {
            item["id"] = itemId
        }
        return [
            "type": "conversation.item.create",
            "item": item,
        ]
    }

    static func audioAppendEvent(pcm: Data) -> [String: Any] {
        [
            "type": "input_audio_buffer.append",
            "audio": pcm.base64EncodedString(),
        ]
    }

    static func audioClearEvent() -> [String: Any] {
        ["type": "input_audio_buffer.clear"]
    }

    static func pttCommitEvents(turn: Int) -> [[String: Any]] {
        [
            ["type": "input_audio_buffer.commit"],
            responseCreateEvent(turn: turn, includeAudioModality: true),
        ]
    }

    static func functionCallOutputEvent(callId: String, outputJSON: String) -> [String: Any] {
        [
            "type": "conversation.item.create",
            "item": [
                "type": "function_call_output",
                "call_id": callId,
                "output": outputJSON,
            ],
        ]
    }

    static func responseCreateEvent(turn: Int, includeAudioModality: Bool = false) -> [String: Any] {
        var response: [String: Any] = [
            "metadata": [turnMetadataKey: String(turn)],
        ]
        if includeAudioModality {
            response["output_modalities"] = ["audio"]
        }
        return [
            "type": "response.create",
            "response": response,
        ]
    }

    static func responseCancelEvent() -> [String: Any] {
        ["type": "response.cancel"]
    }

    static func encode(_ event: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: event)
        guard let text = String(data: data, encoding: .utf8) else {
            throw ATCRealtimeError.serverError(.openai, "Failed to encode realtime event")
        }
        return text
    }

    static func decodeServerEvent(_ raw: String) -> ServerEvent {
        decodeServerEvents(raw).first?.event ?? .ignored
    }

    static func decodeServerEvent(_ obj: [String: Any]) -> ServerEvent {
        decodeServerEvents(obj).first?.event ?? .ignored
    }

    static func decodeServerEvents(_ raw: String) -> [DecodedServerEvent] {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [DecodedServerEvent(event: .ignored, responseId: nil, itemId: nil, previousItemId: nil, responseTurn: nil)]
        }
        return decodeServerEvents(obj)
    }

    static func decodeServerEvents(_ obj: [String: Any]) -> [DecodedServerEvent] {
        let responseId = responseId(from: obj)
        let itemId = itemId(from: obj)
        let previousItemId = previousItemId(from: obj)
        let responseTurn = responseTurn(from: obj)
        let type = obj["type"] as? String ?? ""
        let events: [ServerEvent]
        switch type {
        case "session.created", "session.updated":
            events = [.sessionReady]
        case "response.created":
            events = [.responseCreated(responseId ?? "")]
        case "input_audio_buffer.committed":
            events = itemId.map { [.userAudioItem($0)] } ?? [.ignored]
        case "conversation.item.created", "conversation.item.added":
            if let itemId, isUserConversationItem(obj) {
                events = [.userItemCreated(itemId)]
            } else {
                events = [.ignored]
            }
        case "conversation.item.input_audio_transcription.completed",
             "conversation.item.input_audio_transcription.done":
            let text = (obj["transcript"] as? String) ?? ""
            events = text.isEmpty ? [.ignored] : [.userTranscript(text, isFinal: true)]
        case "conversation.item.input_audio_transcription.updated":
            let text = (obj["transcript"] as? String) ?? ""
            events = text.isEmpty ? [.ignored] : [.userTranscript(text, isFinal: false)]
        case "conversation.item.input_audio_transcription.delta":
            let text = (obj["delta"] as? String) ?? ""
            events = text.isEmpty ? [.ignored] : [.userTranscript(text, isFinal: false)]
        case "response.output_audio_transcript.delta", "response.audio_transcript.delta":
            let text = (obj["delta"] as? String) ?? ""
            events = text.isEmpty ? [.ignored] : [.modelTranscript(text, isFinal: false)]
        case "response.output_audio_transcript.done", "response.audio_transcript.done":
            let text = (obj["transcript"] as? String) ?? (obj["delta"] as? String) ?? ""
            events = [.modelTranscript(text, isFinal: true)]
        case "response.output_audio.delta", "response.audio.delta":
            let b64 = (obj["delta"] as? String) ?? (obj["audio"] as? String) ?? ""
            if let pcm = Data(base64Encoded: b64), !pcm.isEmpty {
                events = [.audioPCM(pcm)]
            } else {
                events = [.ignored]
            }
        case "response.function_call_arguments.done":
            let callId = obj["call_id"] as? String ?? ""
            let name = obj["name"] as? String ?? ""
            let arguments = stringifyArguments(obj["arguments"])
            events = (!callId.isEmpty && !name.isEmpty)
                ? [.functionCall(callId: callId, name: name, argumentsJSON: arguments)]
                : [.ignored]
        case "response.done":
            var collected: [ServerEvent] = []
            if let call = functionCall(fromResponseDone: obj) {
                collected.append(call)
            }
            collected.append(.responseDone)
            events = collected
        case "error":
            let message: String
            if let err = obj["error"] as? [String: Any] {
                message = (err["message"] as? String) ?? String(describing: err)
            } else {
                message = (obj["message"] as? String) ?? "Unknown realtime error"
            }
            events = [.error(message)]
        default:
            events = [.ignored]
        }
        return events.map {
            DecodedServerEvent(
                event: $0,
                responseId: responseId,
                itemId: itemId,
                previousItemId: previousItemId,
                responseTurn: responseTurn
            )
        }
    }

    static func responseId(from obj: [String: Any]) -> String? {
        if let id = obj["response_id"] as? String, !id.isEmpty { return id }
        if let response = obj["response"] as? [String: Any],
           let id = response["id"] as? String, !id.isEmpty {
            return id
        }
        return nil
    }

    static func itemId(from obj: [String: Any]) -> String? {
        if let id = obj["item_id"] as? String, !id.isEmpty { return id }
        if let item = obj["item"] as? [String: Any],
           let id = item["id"] as? String, !id.isEmpty {
            return id
        }
        return nil
    }

    static func previousItemId(from obj: [String: Any]) -> String? {
        if let id = obj["previous_item_id"] as? String, !id.isEmpty { return id }
        return nil
    }

    static func responseTurn(from obj: [String: Any]) -> Int? {
        let metadata: [String: Any]?
        if let response = obj["response"] as? [String: Any] {
            metadata = response["metadata"] as? [String: Any]
        } else {
            metadata = obj["metadata"] as? [String: Any]
        }
        guard let raw = metadata?[turnMetadataKey] else { return nil }
        if let value = raw as? Int { return value }
        if let value = raw as? String { return Int(value) }
        return nil
    }

    static func decodeClearanceDelta(argumentsJSON: String) -> ActiveClearanceDelta? {
        guard let data = argumentsJSON.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ActiveClearanceDelta.self, from: data)
    }

    private static func transcriptionConfig(for flavor: Flavor) -> [String: Any] {
        switch flavor {
        case .grok:
            return ["model": "grok-transcribe"]
        case .openai:
            return ["model": "gpt-4o-mini-transcribe"]
        }
    }

    private static func stringifyArguments(_ value: Any?) -> String {
        if let text = value as? String { return text }
        if let dict = value as? [String: Any],
           let data = try? JSONSerialization.data(withJSONObject: dict),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return "{}"
    }

    private static func isUserConversationItem(_ obj: [String: Any]) -> Bool {
        guard let item = obj["item"] as? [String: Any] else { return false }
        let role = (item["role"] as? String)?.lowercased()
        guard role == nil || role == "user" else { return false }
        let content = item["content"] as? [[String: Any]] ?? []
        if content.contains(where: {
            let type = $0["type"] as? String
            return type == "input_audio" || type == "input_text"
        }) {
            return true
        }
        // Committed PTT audio items sometimes arrive before content is populated.
        return content.isEmpty && (item["type"] as? String) == "message"
    }

    private static func functionCall(fromResponseDone obj: [String: Any]) -> ServerEvent? {
        guard let response = obj["response"] as? [String: Any],
              let output = response["output"] as? [[String: Any]] else { return nil }
        for item in output where (item["type"] as? String) == "function_call" {
            let callId = item["call_id"] as? String ?? ""
            let name = item["name"] as? String ?? ""
            let arguments = stringifyArguments(item["arguments"])
            if !callId.isEmpty, !name.isEmpty {
                return .functionCall(callId: callId, name: name, argumentsJSON: arguments)
            }
        }
        return nil
    }
}
