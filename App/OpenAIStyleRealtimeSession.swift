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
    private var sendTail: Task<Void, Never> = Task {}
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
    private var awaitingUserTranscript = false
    private var activeUserItemId: String?
    private var ignoredUserItemIds = Set<String>()
    private var lastConversationItemId: String?
    private var pendingUserTurns: [PendingUserTurn] = []
    private var unboundUserTranscripts: [UnboundUserTranscript] = []

    private struct PendingUserTurn {
        var turn: Int
        var expectedItemId: String?
        var expectedPreviousItemId: String?
        var assignedItemId: String?
        var abandoned: Bool
        var isPTT: Bool
    }

    private struct UnboundUserTranscript {
        var itemId: String
        var text: String
        var isFinal: Bool
    }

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
        let initialItemId = OpenAIStyleRealtimeMapper.makeClientItemId()
        try await send(OpenAIStyleRealtimeMapper.silentContextEvent(snapshotJSON, updated: false, itemId: initialItemId))
        lastConversationItemId = initialItemId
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
        sendTail.cancel()
        sendTail = Task {}
        socket.close()
        pttActive = false
        resetTurnState()
        ignoredResponseIds.removeAll()
        ignoredUserItemIds.removeAll()
        cancelledTurns.removeAll()
        pendingResponseCreateTurns.removeAll()
        pendingUserTurns.removeAll()
        unboundUserTranscripts.removeAll()
        lastConversationItemId = nil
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
        enqueueSend([OpenAIStyleRealtimeMapper.audioClearEvent()])
    }

    func appendPCM16k(_ pcmData: Data) {
        guard isConnected, pttActive, !pcmData.isEmpty else { return }
        let framed = inputSampleRate == 16_000
            ? pcmData
            : ATCPCM16Resampler.resample(pcmData, fromRate: 16_000, toRate: inputSampleRate)
        enqueueSend([OpenAIStyleRealtimeMapper.audioAppendEvent(pcm: framed)])
    }

    func endPTT() {
        guard isConnected else { return }
        pttActive = false
        awaitingUserTranscript = true
        let turn = turnGeneration
        pendingUserTurns.append(
            PendingUserTurn(
                turn: turn,
                expectedItemId: nil,
                expectedPreviousItemId: lastConversationItemId,
                assignedItemId: nil,
                abandoned: false,
                isPTT: true
            )
        )
        noteResponseCreateSent(for: turn)
        enqueueSend(OpenAIStyleRealtimeMapper.pttCommitEvents(turn: turn))
    }

    func sendSilentContext(_ snapshotJSON: String) {
        guard isConnected else { return }
        let itemId = OpenAIStyleRealtimeMapper.makeClientItemId()
        lastConversationItemId = itemId
        enqueueSend([OpenAIStyleRealtimeMapper.silentContextEvent(snapshotJSON, updated: true, itemId: itemId)])
    }

    func sendTextTurn(_ text: String, immediate: Bool) {
        guard isConnected else { return }
        cancelInFlightResponse()
        beginNewTurn()
        awaitingUserTranscript = true
        let turn = turnGeneration
        let itemId = OpenAIStyleRealtimeMapper.makeClientItemId()
        lastConversationItemId = itemId
        pendingUserTurns.append(
            PendingUserTurn(
                turn: turn,
                expectedItemId: itemId,
                expectedPreviousItemId: nil,
                assignedItemId: itemId,
                abandoned: false,
                isPTT: false
            )
        )
        activeUserItemId = itemId
        if immediate {
            noteResponseCreateSent(for: turn)
        }
        var events = [OpenAIStyleRealtimeMapper.textTurnEvent(text, itemId: itemId)]
        if immediate {
            events.append(OpenAIStyleRealtimeMapper.responseCreateEvent(turn: turn))
        }
        enqueueSend(events)
    }

    /// Test hook: feed a server event without a live WebSocket.
    func ingestServerEventForTests(_ raw: String) {
        handleRawEvent(raw)
    }

    private func send(_ event: [String: Any]) async throws {
        let text = try OpenAIStyleRealtimeMapper.encode(event)
        try await socket.send(text: text)
    }

    private struct SendTurnGuard {
        var turn: Int
        var responseId: String?
        var noteResponseCreate: Bool
    }

    private func enqueueSend(
        _ events: [[String: Any]],
        requiringActiveTurn turnGuard: SendTurnGuard? = nil
    ) {
        let previous = sendTail
        sendTail = Task { @MainActor [weak self] in
            _ = await previous.result
            guard let self, self.isConnected, !Task.isCancelled else { return }
            if let turnGuard, !self.isCurrentTurnActive(turnGuard.turn, responseId: turnGuard.responseId) {
                return
            }
            var notedResponseCreate = false
            if let turnGuard, turnGuard.noteResponseCreate {
                self.noteResponseCreateSent(for: turnGuard.turn)
                notedResponseCreate = true
            }
            for event in events {
                if let turnGuard, !self.isCurrentTurnActive(turnGuard.turn, responseId: turnGuard.responseId) {
                    if notedResponseCreate {
                        self.pendingResponseCreateTurns.removeAll { $0 == turnGuard.turn }
                    }
                    return
                }
                try? await self.send(event)
            }
        }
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
            observeUserItem(itemId, previousItemId: decoded.previousItemId, isCommit: true)
        case .userItemCreated(let itemId):
            observeUserItem(itemId, previousItemId: decoded.previousItemId, isCommit: false)
        case .userTranscript(let text, let isFinal):
            handleUserTranscript(text, isFinal: isFinal, itemId: decoded.itemId)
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
        if case .userAudioItem = decoded.event { return false }
        if case .userItemCreated = decoded.event { return false }
        if case .userTranscript = decoded.event { return false }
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

    private func observeUserItem(_ itemId: String, previousItemId: String?, isCommit: Bool) {
        guard !itemId.isEmpty else { return }
        let previousLastKnown = lastConversationItemId
        lastConversationItemId = itemId
        if ignoredUserItemIds.contains(itemId) { return }

        if let index = pendingUserTurns.firstIndex(where: { $0.expectedItemId == itemId || $0.assignedItemId == itemId }) {
            assignPendingUserTurn(at: index, itemId: itemId)
            return
        }

        if isCommit, let index = matchingPendingPTTIndex(previousItemId: previousItemId, previousLastKnown: previousLastKnown) {
            assignPendingUserTurn(at: index, itemId: itemId)
            return
        }

        if !isCommit {
            // Text/context items are bound only by the client-generated ID recorded for that turn.
            return
        }

        if let activeUserItemId, activeUserItemId == itemId { return }
        ignoredUserItemIds.insert(itemId)
    }

    private func matchingPendingPTTIndex(previousItemId: String?, previousLastKnown: String?) -> Int? {
        let unassigned = pendingUserTurns.indices.filter {
            pendingUserTurns[$0].isPTT && pendingUserTurns[$0].assignedItemId == nil
        }
        if let previousItemId {
            if let match = unassigned.first(where: { pendingUserTurns[$0].expectedPreviousItemId == previousItemId }) {
                return match
            }
            // A later commit can point at the item created by an earlier outstanding commit.
            if previousItemId == previousLastKnown {
                return unassigned.first
            }
            return nil
        }
        // previous_item_id missing: FIFO among outstanding PTT commits.
        return unassigned.first
    }

    private func assignPendingUserTurn(at index: Int, itemId: String) {
        pendingUserTurns[index].assignedItemId = itemId
        let pending = pendingUserTurns[index]
        if pending.abandoned || pending.turn != turnGeneration {
            ignoredUserItemIds.insert(itemId)
            dropUnboundTranscripts(for: itemId)
            return
        }
        activeUserItemId = itemId
        replayUnboundTranscripts(for: itemId)
    }

    private func handleUserTranscript(_ text: String, isFinal: Bool, itemId: String?) {
        if let itemId, !itemId.isEmpty {
            if ignoredUserItemIds.contains(itemId) { return }
            if activeUserItemId == itemId {
                emitUserTranscript(text, isFinal: isFinal)
                return
            }
            if pendingUserTurns.contains(where: { $0.assignedItemId == itemId && ($0.abandoned || $0.turn != turnGeneration) }) {
                ignoredUserItemIds.insert(itemId)
                return
            }
            if pendingUserTurns.contains(where: { $0.expectedItemId == itemId && $0.turn == turnGeneration && !$0.abandoned }) {
                activeUserItemId = itemId
                emitUserTranscript(text, isFinal: isFinal)
                return
            }
            unboundUserTranscripts.append(UnboundUserTranscript(itemId: itemId, text: text, isFinal: isFinal))
            return
        }
        guard awaitingUserTranscript, activeUserItemId != nil || pendingUserTurns.contains(where: {
            $0.turn == turnGeneration && !$0.abandoned
        }) else { return }
        emitUserTranscript(text, isFinal: isFinal)
    }

    private func emitUserTranscript(_ text: String, isFinal: Bool) {
        if isFinal {
            currentUserTranscript = text
            onUserTranscript?(text)
        } else if flavor == .grok {
            currentUserTranscript = text
        } else {
            currentUserTranscript += text
        }
    }

    private func replayUnboundTranscripts(for itemId: String) {
        let matched = unboundUserTranscripts.filter { $0.itemId == itemId }
        unboundUserTranscripts.removeAll { $0.itemId == itemId }
        for transcript in matched {
            emitUserTranscript(transcript.text, isFinal: transcript.isFinal)
        }
    }

    private func dropUnboundTranscripts(for itemId: String) {
        unboundUserTranscripts.removeAll { $0.itemId == itemId }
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
        guard let pendingTurn = pendingResponseCreateTurns.first, cancelledTurns.contains(pendingTurn) else {
            return false
        }
        let laterLiveCreatePending = pendingResponseCreateTurns.dropFirst().contains { !cancelledTurns.contains($0) }
        if laterLiveCreatePending {
            // A cancelled create may never emit response.created. Do not consume the next turn.
            pendingResponseCreateTurns.removeFirst()
            return false
        }
        pendingResponseCreateTurns.removeFirst()
        ignoreCancelledResponse(responseId, turn: pendingTurn)
        return true
    }

    private func ignoreCancelledResponse(_ responseId: String?, turn: Int?) {
        if let responseId, !responseId.isEmpty {
            ignoredResponseIds.insert(responseId)
        }
        if let turn {
            cancelledTurns.insert(turn)
            pendingResponseCreateTurns.removeAll { $0 == turn }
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
        Task { @MainActor [weak self] in
            guard let self, self.isCurrentTurnActive(turn, responseId: responseId) else { return }
            let turnGuard = SendTurnGuard(turn: turn, responseId: responseId, noteResponseCreate: false)
            self.enqueueSend(
                [
                    OpenAIStyleRealtimeMapper.functionCallOutputEvent(
                        callId: callId,
                        outputJSON: "{\"status\":\"applied\"}"
                    )
                ],
                requiringActiveTurn: turnGuard
            )
            guard self.isCurrentTurnActive(turn, responseId: responseId) else { return }
            if shouldRequestFollowUp {
                self.enqueueSend(
                    [OpenAIStyleRealtimeMapper.responseCreateEvent(turn: turn)],
                    requiringActiveTurn: SendTurnGuard(turn: turn, responseId: responseId, noteResponseCreate: true)
                )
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
        }
        acceptingResponseEvents = false
        activeResponseId = nil
        enqueueSend([OpenAIStyleRealtimeMapper.responseCancelEvent()])
    }

    private func beginNewTurn() {
        if let activeUserItemId {
            ignoredUserItemIds.insert(activeUserItemId)
        }
        for index in pendingUserTurns.indices where pendingUserTurns[index].turn == turnGeneration {
            pendingUserTurns[index].abandoned = true
            if let assigned = pendingUserTurns[index].assignedItemId {
                ignoredUserItemIds.insert(assigned)
            }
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
