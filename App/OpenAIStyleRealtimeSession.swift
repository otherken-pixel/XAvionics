import Foundation

enum RealtimeSocketMessage: Equatable {
    case text(String)
    case data(Data)
}

@MainActor
protocol RealtimeSocket: AnyObject {
    func open(request: URLRequest) async throws
    func send(text: String) async throws
    func receive() async throws -> RealtimeSocketMessage
    func close()
}

@MainActor
final class URLSessionRealtimeSocket: RealtimeSocket {
    private var task: URLSessionWebSocketTask?
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func open(request: URLRequest) async throws {
        close()
        let task = session.webSocketTask(with: request)
        self.task = task
        task.resume()
    }

    func send(text: String) async throws {
        guard let task else { throw URLError(.notConnectedToInternet) }
        try await task.send(.string(text))
    }

    func receive() async throws -> RealtimeSocketMessage {
        guard let task else { throw URLError(.notConnectedToInternet) }
        switch try await task.receive() {
        case .string(let text):
            return .text(text)
        case .data(let data):
            return .data(data)
        @unknown default:
            return .data(Data())
        }
    }

    func close() {
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
    }
}

/// Shared OpenAI-style realtime WebSocket session used by Grok and OpenAI adapters.
@MainActor
class OpenAIStyleRealtimeSession: ObservableObject, ATCRealtimeProvider {
    let id: AIProviderID
    let flavor: OpenAIStyleRealtimeMapper.Flavor
    var model: String
    let voice: String
    let inputSampleRate: Int
    let outputSampleRate: Int

    @Published private(set) var isConnected = false
    @Published private(set) var statusText = "Idle"

    var onUserTranscript: ((String) -> Void)?
    var onModelTranscript: ((String, Bool) -> Void)?
    var onAudioPCM: ((Data) -> Void)?
    var onClearanceUpdate: ((ActiveClearanceDelta) -> Void)?
    var onError: ((Error) -> Void)?
    var onConnectionLost: (() -> Void)?

    private var socket: RealtimeSocket
    private var receiveTask: Task<Void, Never>?
    private var generation = 0
    private var pttActive = false
    private var currentModelTranscript = ""
    private var currentUserTranscript = ""
    private var handledFunctionCallIds = Set<String>()
    private var activeResponseId: String?
    private var ignoredResponseIds = Set<String>()
    private var turnFinalized = false
    private var turnHasSpokenOutput = false
    private var pendingFinalTranscript: String?
    private var acceptingResponseEvents = true

    init(
        id: AIProviderID,
        flavor: OpenAIStyleRealtimeMapper.Flavor,
        model: String,
        voice: String,
        inputSampleRate: Int,
        outputSampleRate: Int = 24_000,
        socket: RealtimeSocket? = nil
    ) {
        self.id = id
        self.flavor = flavor
        self.model = model
        self.voice = voice
        self.inputSampleRate = inputSampleRate
        self.outputSampleRate = outputSampleRate
        self.socket = socket ?? URLSessionRealtimeSocket()
    }

    func replaceSocketForTests(_ socket: RealtimeSocket) {
        self.socket = socket
    }

    func connect(apiKey: String, systemInstruction: String, snapshotJSON: String) async throws {
        disconnect()
        guard !apiKey.isEmpty else { throw ATCRealtimeError.missingAPIKey(id) }
        statusText = "Connecting \(id.displayName) realtime..."
        let attempt = generation

        var request = URLRequest(url: OpenAIStyleRealtimeMapper.websocketURL(flavor: flavor, model: model))
        for (header, value) in OpenAIStyleRealtimeMapper.authorizationHeaders(apiKey: apiKey) {
            request.setValue(value, forHTTPHeaderField: header)
        }
        try await socket.open(request: request)
        guard attempt == generation else { throw CancellationError() }

        let config = OpenAIStyleRealtimeMapper.Config(
            flavor: flavor,
            model: model,
            voice: voice,
            inputSampleRate: inputSampleRate,
            outputSampleRate: outputSampleRate,
            instructions: systemInstruction
        )
        try await send(OpenAIStyleRealtimeMapper.sessionUpdateEvent(config: config))
        try await send(OpenAIStyleRealtimeMapper.silentContextEvent(snapshotJSON, updated: false))
        guard attempt == generation else { throw CancellationError() }

        isConnected = true
        statusText = "\(id.displayName) Realtime Connected"
        receiveTask = Task { [weak self] in
            await self?.receiveLoop(attempt: attempt)
        }
    }

    func disconnect() {
        generation += 1
        receiveTask?.cancel()
        receiveTask = nil
        socket.close()
        pttActive = false
        resetTurnState()
        ignoredResponseIds.removeAll()
        activeResponseId = nil
        isConnected = false
        statusText = "Idle"
    }

    func beginPTT() {
        guard isConnected else { return }
        cancelInFlightResponse()
        beginNewTurn()
        pttActive = true
        Task { try? await send(OpenAIStyleRealtimeMapper.audioClearEvent()) }
    }

    func appendPCM16k(_ pcmData: Data) {
        guard isConnected, pttActive, !pcmData.isEmpty else { return }
        let framed = inputSampleRate == 16_000
            ? pcmData
            : ATCPCM16Resampler.resample(pcmData, fromRate: 16_000, toRate: inputSampleRate)
        Task { try? await send(OpenAIStyleRealtimeMapper.audioAppendEvent(pcm: framed)) }
    }

    func endPTT() {
        guard isConnected else { return }
        pttActive = false
        Task {
            for event in OpenAIStyleRealtimeMapper.pttCommitEvents() {
                try? await send(event)
            }
        }
    }

    func sendSilentContext(_ snapshotJSON: String) {
        guard isConnected else { return }
        Task { try? await send(OpenAIStyleRealtimeMapper.silentContextEvent(snapshotJSON, updated: true)) }
    }

    func sendTextTurn(_ text: String, immediate: Bool) {
        guard isConnected else { return }
        cancelInFlightResponse()
        beginNewTurn()
        Task {
            try? await send(OpenAIStyleRealtimeMapper.textTurnEvent(text))
            if immediate {
                try? await send(OpenAIStyleRealtimeMapper.responseCreateEvent())
            }
        }
    }

    /// Test hook: feed a server event without a live WebSocket.
    func ingestServerEventForTests(_ raw: String) {
        handleRawEvent(raw)
    }

    private func send(_ event: [String: Any]) async throws {
        let text = try OpenAIStyleRealtimeMapper.encode(event)
        try await socket.send(text: text)
    }

    private func receiveLoop(attempt: Int) async {
        while !Task.isCancelled, attempt == generation {
            do {
                let message = try await socket.receive()
                let text: String?
                switch message {
                case .text(let value): text = value
                case .data(let data): text = String(data: data, encoding: .utf8)
                }
                guard let text else { continue }
                handleRawEvent(text)
            } catch {
                if !Task.isCancelled, attempt == generation {
                    connectionLost(error)
                }
                return
            }
        }
    }

    private func handleRawEvent(_ raw: String) {
        for decoded in OpenAIStyleRealtimeMapper.decodeServerEvents(raw) {
            handle(decoded)
        }
    }

    private func handle(_ decoded: OpenAIStyleRealtimeMapper.DecodedServerEvent) {
        if shouldIgnore(decoded) { return }
        switch decoded.event {
        case .sessionReady, .ignored:
            break
        case .responseCreated(let responseId):
            if !responseId.isEmpty {
                activeResponseId = responseId
            }
            acceptingResponseEvents = true
        case .userTranscript(let text, let isFinal):
            if isFinal {
                currentUserTranscript = text
                onUserTranscript?(text)
            } else if flavor == .grok {
                currentUserTranscript = text
            } else {
                currentUserTranscript += text
            }
        case .modelTranscript(let text, let isFinal):
            turnHasSpokenOutput = true
            if isFinal {
                if !text.isEmpty { currentModelTranscript = text }
                pendingFinalTranscript = currentModelTranscript
                onModelTranscript?(currentModelTranscript, false)
            } else {
                currentModelTranscript += text
                onModelTranscript?(currentModelTranscript, false)
            }
        case .audioPCM(let pcm):
            turnHasSpokenOutput = true
            onAudioPCM?(pcm)
        case .functionCall(let callId, let name, let argumentsJSON):
            handleFunctionCall(callId: callId, name: name, argumentsJSON: argumentsJSON)
        case .responseDone:
            finalizeTurnIfNeeded()
            activeResponseId = nil
        case .error(let message):
            let error = ATCRealtimeError.serverError(id, message)
            onError?(error)
        }
    }

    private func shouldIgnore(_ decoded: OpenAIStyleRealtimeMapper.DecodedServerEvent) -> Bool {
        if case .sessionReady = decoded.event { return false }
        if case .error = decoded.event { return false }
        if case .userTranscript = decoded.event { return false }
        if let responseId = decoded.responseId, ignoredResponseIds.contains(responseId) {
            return true
        }
        if !acceptingResponseEvents {
            if case .responseCreated = decoded.event { return false }
            return true
        }
        if let activeResponseId, let responseId = decoded.responseId, responseId != activeResponseId {
            return true
        }
        return false
    }

    private func handleFunctionCall(callId: String, name: String, argumentsJSON: String) {
        guard !handledFunctionCallIds.contains(callId) else { return }
        handledFunctionCallIds.insert(callId)
        if name == OpenAIStyleRealtimeMapper.commitClearanceToolName,
           let delta = OpenAIStyleRealtimeMapper.decodeClearanceDelta(argumentsJSON: argumentsJSON) {
            onClearanceUpdate?(delta)
        }
        let shouldRequestFollowUp = !turnHasSpokenOutput
        Task {
            try? await send(OpenAIStyleRealtimeMapper.functionCallOutputEvent(
                callId: callId,
                outputJSON: "{\"status\":\"applied\"}"
            ))
            if shouldRequestFollowUp {
                try? await send(OpenAIStyleRealtimeMapper.responseCreateEvent())
            }
        }
    }

    private func finalizeTurnIfNeeded() {
        guard !turnFinalized else { return }
        let text = (pendingFinalTranscript ?? currentModelTranscript)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        turnFinalized = true
        onModelTranscript?(text, true)
    }

    private func cancelInFlightResponse() {
        if let activeResponseId {
            ignoredResponseIds.insert(activeResponseId)
        }
        acceptingResponseEvents = false
        activeResponseId = nil
        Task { try? await send(OpenAIStyleRealtimeMapper.responseCancelEvent()) }
    }

    private func beginNewTurn() {
        resetTurnState()
        currentUserTranscript = ""
        currentModelTranscript = ""
    }

    private func resetTurnState() {
        currentModelTranscript = ""
        currentUserTranscript = ""
        pendingFinalTranscript = nil
        turnFinalized = false
        turnHasSpokenOutput = false
        handledFunctionCallIds.removeAll()
    }

    private func connectionLost(_ error: Error) {
        disconnect()
        statusText = "\(id.displayName) Realtime Disconnected"
        onError?(error)
        onConnectionLost?()
    }
}
