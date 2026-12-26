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
    private var turnGeneration = 0
    private var cancelledTurns = Set<Int>()
    private var pendingResponseCreateTurns: [Int] = []
    private var cancelledCreatesAwaitingCreated = 0
    private var awaitingUserTranscript = false
    private var activeUserItemId: String?
    private var ignoredUserItemIds = Set<String>()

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
        ignoredUserItemIds.removeAll()
        cancelledTurns.removeAll()
        pendingResponseCreateTurns.removeAll()
        cancelledCreatesAwaitingCreated = 0
        activeResponseId = nil
        activeUserItemId = nil
        awaitingUserTranscript = false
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
        awaitingUserTranscript = true
        let turn = turnGeneration
        noteResponseCreateSent(for: turn)
        Task {
            for event in OpenAIStyleRealtimeMapper.pttCommitEvents(turn: turn) {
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
        awaitingUserTranscript = true
        let turn = turnGeneration
        if immediate {
            noteResponseCreateSent(for: turn)
        }
        Task {
            try? await send(OpenAIStyleRealtimeMapper.textTurnEvent(text))
            if immediate {
                try? await send(OpenAIStyleRealtimeMapper.responseCreateEvent(turn: turn))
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
            if consumeCancelledResponseCreated(decoded) {
                return
            }
            if let turn = decoded.responseTurn, let index = pendingResponseCreateTurns.firstIndex(of: turn) {
                pendingResponseCreateTurns.remove(at: index)
            } else if !pendingResponseCreateTurns.isEmpty {
                pendingResponseCreateTurns.removeFirst()
            }
            if !responseId.isEmpty {
                activeResponseId = responseId
            }
            acceptingResponseEvents = true
        case .userAudioItem(let itemId):
            bindUserItemIfCurrentTurn(itemId)
        case .userTranscript(let text, let isFinal):
            if let itemId = decoded.itemId {
                bindUserItemIfCurrentTurn(itemId)
            }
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
        if case .userAudioItem = decoded.event {
            let ignore = shouldIgnoreUserItem(decoded.itemId)
            if ignore, let itemId = decoded.itemId, !itemId.isEmpty {
                ignoredUserItemIds.insert(itemId)
            }
            return ignore
        }
        if case .userTranscript = decoded.event {
            let ignore = shouldIgnoreUserTranscript(decoded)
            if ignore, let itemId = decoded.itemId, !itemId.isEmpty {
                ignoredUserItemIds.insert(itemId)
            }
            return ignore
        }
        if case .responseCreated = decoded.event { return false }
        if let responseId = decoded.responseId, ignoredResponseIds.contains(responseId) {
            return true
        }
        if !acceptingResponseEvents {
            return true
        }
        if let activeResponseId, let responseId = decoded.responseId, responseId != activeResponseId {
            return true
        }
        return false
    }

    private func shouldIgnoreUserItem(_ itemId: String?) -> Bool {
        guard let itemId, !itemId.isEmpty else { return true }
        if ignoredUserItemIds.contains(itemId) { return true }
        if let activeUserItemId, activeUserItemId != itemId { return true }
        if !awaitingUserTranscript && activeUserItemId == nil { return true }
        return false
    }

    private func shouldIgnoreUserTranscript(_ decoded: OpenAIStyleRealtimeMapper.DecodedServerEvent) -> Bool {
        if let itemId = decoded.itemId, !itemId.isEmpty {
            return shouldIgnoreUserItem(itemId)
        }
        return !awaitingUserTranscript
    }

    private func bindUserItemIfCurrentTurn(_ itemId: String) {
        guard !itemId.isEmpty else { return }
        if ignoredUserItemIds.contains(itemId) { return }
        if !awaitingUserTranscript {
            ignoredUserItemIds.insert(itemId)
            return
        }
        if activeUserItemId == nil {
            activeUserItemId = itemId
        } else if activeUserItemId != itemId {
            ignoredUserItemIds.insert(itemId)
        }
    }

    private func consumeCancelledResponseCreated(_ decoded: OpenAIStyleRealtimeMapper.DecodedServerEvent) -> Bool {
        let responseId = decoded.responseId
        if let turn = decoded.responseTurn {
            if cancelledTurns.contains(turn) {
                ignoreCancelledResponse(responseId, turn: turn)
                return true
            }
            return false
        }
        if let pendingTurn = pendingResponseCreateTurns.first, cancelledTurns.contains(pendingTurn) {
            pendingResponseCreateTurns.removeFirst()
            ignoreCancelledResponse(responseId, turn: pendingTurn)
            return true
        }
        if cancelledCreatesAwaitingCreated > 0 {
            ignoreCancelledResponse(responseId, turn: nil)
            return true
        }
        return false
    }

    private func ignoreCancelledResponse(_ responseId: String?, turn: Int?) {
        if let responseId, !responseId.isEmpty {
            ignoredResponseIds.insert(responseId)
        }
        if let turn {
            cancelledTurns.insert(turn)
            pendingResponseCreateTurns.removeAll { $0 == turn }
        }
        if cancelledCreatesAwaitingCreated > 0 {
            cancelledCreatesAwaitingCreated -= 1
        }
        if activeResponseId == responseId {
            activeResponseId = nil
        }
    }

    private func handleFunctionCall(callId: String, name: String, argumentsJSON: String) {
        guard !handledFunctionCallIds.contains(callId) else { return }
        handledFunctionCallIds.insert(callId)
        if name == OpenAIStyleRealtimeMapper.commitClearanceToolName,
           let delta = OpenAIStyleRealtimeMapper.decodeClearanceDelta(argumentsJSON: argumentsJSON) {
            onClearanceUpdate?(delta)
        }
        let shouldRequestFollowUp = !turnHasSpokenOutput
        let turn = turnGeneration
        let responseId = activeResponseId
        Task {
            guard isCurrentTurnActive(turn, responseId: responseId) else { return }
            try? await send(OpenAIStyleRealtimeMapper.functionCallOutputEvent(
                callId: callId,
                outputJSON: "{\"status\":\"applied\"}"
            ))
            guard isCurrentTurnActive(turn, responseId: responseId) else { return }
            if shouldRequestFollowUp {
                noteResponseCreateSent(for: turn)
                try? await send(OpenAIStyleRealtimeMapper.responseCreateEvent(turn: turn))
            }
        }
    }

    private func isCurrentTurnActive(_ turn: Int, responseId: String?) -> Bool {
        guard isConnected, turn == turnGeneration, !cancelledTurns.contains(turn) else { return false }
        if let responseId, ignoredResponseIds.contains(responseId) { return false }
        if let activeResponseId, let responseId, activeResponseId != responseId { return false }
        return acceptingResponseEvents || activeResponseId == responseId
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
        cancelledTurns.insert(turnGeneration)
        if let activeResponseId {
            ignoredResponseIds.insert(activeResponseId)
        } else if pendingResponseCreateTurns.contains(turnGeneration) || awaitingUserTranscript {
            cancelledCreatesAwaitingCreated += 1
        }
        acceptingResponseEvents = false
        activeResponseId = nil
        Task { try? await send(OpenAIStyleRealtimeMapper.responseCancelEvent()) }
    }

    private func beginNewTurn() {
        if let activeUserItemId {
            ignoredUserItemIds.insert(activeUserItemId)
        }
        turnGeneration += 1
        resetTurnState()
        currentUserTranscript = ""
        currentModelTranscript = ""
        activeUserItemId = nil
        awaitingUserTranscript = false
    }

    private func resetTurnState() {
        currentModelTranscript = ""
        currentUserTranscript = ""
        pendingFinalTranscript = nil
        turnFinalized = false
        turnHasSpokenOutput = false
        handledFunctionCallIds.removeAll()
    }

    private func noteResponseCreateSent(for turn: Int) {
        pendingResponseCreateTurns.append(turn)
    }

    private func connectionLost(_ error: Error) {
        disconnect()
        statusText = "\(id.displayName) Realtime Disconnected"
        onError?(error)
        onConnectionLost?()
    }
}
