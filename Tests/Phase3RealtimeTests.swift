import XCTest
@testable import XAvionics

@MainActor
final class MockRealtimeSocket: RealtimeSocket {
    var openedRequest: URLRequest?
    var sent: [String] = []
    var incoming: [RealtimeSocketMessage] = []
    var closed = false
    var openError: Error?

    func open(request: URLRequest) async throws {
        if let openError { throw openError }
        openedRequest = request
        closed = false
    }

    func send(text: String) async throws {
        sent.append(text)
    }

    func receive() async throws -> RealtimeSocketMessage {
        while incoming.isEmpty {
            if closed { throw URLError(.cancelled) }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        return incoming.removeFirst()
    }

    func close() {
        closed = true
    }

    func sentObjects() -> [[String: Any]] {
        sent.compactMap { text in
            guard let data = text.data(using: .utf8) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
    }
}

@MainActor
final class HangThenFailRealtimeSocket: RealtimeSocket {
    var openedRequest: URLRequest?
    var sent: [String] = []
    var incoming: [RealtimeSocketMessage] = []
    var closed = false
    var hangNextOpen = true
    private var openContinuation: CheckedContinuation<Void, Error>?

    func open(request: URLRequest) async throws {
        closed = false
        if hangNextOpen {
            hangNextOpen = false
            try await withCheckedThrowingContinuation { continuation in
                openContinuation = continuation
            }
        }
        openedRequest = request
    }

    func send(text: String) async throws {
        sent.append(text)
    }

    func receive() async throws -> RealtimeSocketMessage {
        while incoming.isEmpty {
            if closed { throw URLError(.cancelled) }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        return incoming.removeFirst()
    }

    func close() {
        closed = true
        if let openContinuation {
            self.openContinuation = nil
            openContinuation.resume(throwing: URLError(.networkConnectionLost))
        }
    }
}

/// Holds outbound sends so a turn can be cancelled after a payload is queued.
@MainActor
final class PausableSendRealtimeSocket: RealtimeSocket {
    var openedRequest: URLRequest?
    var sent: [String] = []
    var incoming: [RealtimeSocketMessage] = []
    var closed = false
    var pauseSends = false
    private var sendWaiters: [CheckedContinuation<Void, Never>] = []

    func open(request: URLRequest) async throws {
        openedRequest = request
        closed = false
    }

    func send(text: String) async throws {
        while pauseSends {
            await withCheckedContinuation { continuation in
                sendWaiters.append(continuation)
            }
        }
        sent.append(text)
    }

    func resumeSends() {
        pauseSends = false
        let waiters = sendWaiters
        sendWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    func receive() async throws -> RealtimeSocketMessage {
        while incoming.isEmpty {
            if closed { throw URLError(.cancelled) }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        return incoming.removeFirst()
    }

    func close() {
        closed = true
        resumeSends()
    }

    func sentObjects() -> [[String: Any]] {
        sent.compactMap { text in
            guard let data = text.data(using: .utf8) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
    }
}

@MainActor
final class Phase3RealtimeTests: XCTestCase {
    private var links: [XPlaneLink] = []

    override func setUp() {
        super.setUp()
        ProviderKeychain.resetForTests()
        AIThirdPartyConsent.resetAllForTests()
    }

    override func tearDown() {
        for link in links { link.stop() }
        links.removeAll()
        ProviderKeychain.resetForTests()
        AIThirdPartyConsent.resetAllForTests()
        super.tearDown()
    }

    // MARK: - Shared OpenAI-style mapper

    func testGrokAndOpenAISessionConfigUsesPTTAndCommitClearance() throws {
        for flavor in [OpenAIStyleRealtimeMapper.Flavor.grok, .openai] {
            let config = OpenAIStyleRealtimeMapper.Config(
                flavor: flavor,
                model: flavor == .grok ? "grok-voice-3.0" : "gpt-realtime-2.1",
                voice: flavor == .grok ? "eve" : "alloy",
                inputSampleRate: flavor == .grok ? 16_000 : 24_000,
                outputSampleRate: 24_000,
                instructions: "You are an FAA controller."
            )
            let event = OpenAIStyleRealtimeMapper.sessionUpdateEvent(config: config)
            XCTAssertEqual(event["type"] as? String, "session.update")
            let session = try XCTUnwrap(event["session"] as? [String: Any])
            XCTAssertEqual(session["instructions"] as? String, "You are an FAA controller.")
            let tools = try XCTUnwrap(session["tools"] as? [[String: Any]])
            XCTAssertEqual(tools.first?["name"] as? String, "commit_clearance")
            let audio = try XCTUnwrap(session["audio"] as? [String: Any])
            let input = try XCTUnwrap(audio["input"] as? [String: Any])
            XCTAssertTrue(input["turn_detection"] is NSNull)
            let format = try XCTUnwrap(input["format"] as? [String: Any])
            XCTAssertEqual(format["type"] as? String, "audio/pcm")
            XCTAssertEqual(format["rate"] as? Int, flavor == .grok ? 16_000 : 24_000)
            if flavor == .openai {
                XCTAssertEqual(session["model"] as? String, "gpt-realtime-2.1")
                XCTAssertEqual(session["type"] as? String, "realtime")
            } else {
                XCTAssertTrue(session["turn_detection"] is NSNull)
            }
        }

        XCTAssertEqual(
            OpenAIStyleRealtimeMapper.websocketURL(flavor: .grok, model: "grok-voice-3.0").absoluteString,
            "wss://api.grok.com/v1/realtime?model=grok-voice-3.0"
        )
        XCTAssertEqual(
            OpenAIStyleRealtimeMapper.websocketURL(flavor: .openai, model: "gpt-realtime-2.1-mini").absoluteString,
            "wss://api.openai.com/v1/realtime?model=gpt-realtime-2.1-mini"
        )
    }

    func testPTTAudioCommitAndSilentContextEncoding() throws {
        let pcm = Data([0x01, 0x00, 0x02, 0x00])
        let append = OpenAIStyleRealtimeMapper.audioAppendEvent(pcm: pcm)
        XCTAssertEqual(append["type"] as? String, "input_audio_buffer.append")
        XCTAssertEqual(append["audio"] as? String, pcm.base64EncodedString())

        let commits = OpenAIStyleRealtimeMapper.pttCommitEvents(turn: 1)
        XCTAssertEqual(commits.count, 2)
        XCTAssertEqual(commits[0]["type"] as? String, "input_audio_buffer.commit")
        XCTAssertEqual(commits[1]["type"] as? String, "response.create")

        let silent = OpenAIStyleRealtimeMapper.silentContextEvent("{\"callsign\":\"N224SR\"}", updated: true)
        XCTAssertEqual(silent["type"] as? String, "conversation.item.create")
        let item = try XCTUnwrap(silent["item"] as? [String: Any])
        let content = try XCTUnwrap(item["content"] as? [[String: Any]])
        let text = try XCTUnwrap(content.first?["text"] as? String)
        XCTAssertTrue(text.contains("UPDATED_WORLD_SNAPSHOT"))
        XCTAssertTrue(text.contains("N224SR"))
        XCTAssertNil(silent["response"], "Silent context must not request a spoken reply")
    }

    func testCommitClearanceToolCallParsing() throws {
        let done: [String: Any] = [
            "type": "response.function_call_arguments.done",
            "call_id": "call_123",
            "name": "commit_clearance",
            "arguments": "{\"assignedAltFt\":6000,\"assignedSquawk\":4271,\"clearedRunway\":\"04\"}",
        ]
        let event = OpenAIStyleRealtimeMapper.decodeServerEvent(done)
        guard case .functionCall(let callId, let name, let argumentsJSON) = event else {
            return XCTFail("Expected function call, got \(event)")
        }
        XCTAssertEqual(callId, "call_123")
        XCTAssertEqual(name, "commit_clearance")
        let delta = try XCTUnwrap(OpenAIStyleRealtimeMapper.decodeClearanceDelta(argumentsJSON: argumentsJSON))
        XCTAssertEqual(delta.assignedAltFt, 6000)
        XCTAssertEqual(delta.assignedSquawk, 4271)
        XCTAssertEqual(delta.clearedRunway, "04")

        let audioEvent = OpenAIStyleRealtimeMapper.decodeServerEvent([
            "type": "response.output_audio.delta",
            "delta": Data([0x10, 0x00]).base64EncodedString(),
        ])
        guard case .audioPCM(let pcm) = audioEvent else {
            return XCTFail("Expected PCM audio")
        }
        XCTAssertEqual(pcm, Data([0x10, 0x00]))

        let grokTranscript = OpenAIStyleRealtimeMapper.decodeServerEvent([
            "type": "conversation.item.input_audio_transcription.updated",
            "transcript": "Greer Approach, Cirrus 224SR",
        ])
        guard case .userTranscript(let text, let isFinal) = grokTranscript else {
            return XCTFail("Expected Grok cumulative transcript")
        }
        XCTAssertEqual(text, "Greer Approach, Cirrus 224SR")
        XCTAssertFalse(isFinal)
    }

    func testMockedGrokSessionSendsPTTCommitWithoutLiveKey() async throws {
        let socket = MockRealtimeSocket()
        let session = GrokRealtimeATCSession(socket: socket)
        try await session.connect(
            apiKey: "test-grok-key",
            systemInstruction: "FAA controller",
            snapshotJSON: "{\"callsign\":\"N224SR\"}"
        )
        XCTAssertEqual(socket.openedRequest?.url?.host, "api.grok.com")
        XCTAssertEqual(socket.openedRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer test-grok-key")

        session.beginPTT()
        session.appendPCM16k(Data([0x00, 0x01, 0x02, 0x03]))
        session.endPTT()
        session.sendSilentContext("{\"alt\":6000}")
        try await waitForSentCount(socket, atLeast: 6)

        let types = socket.sentObjects().compactMap { $0["type"] as? String }
        XCTAssertTrue(types.contains("session.update"))
        XCTAssertTrue(types.contains("conversation.item.create"))
        XCTAssertTrue(types.contains("input_audio_buffer.append"))
        XCTAssertTrue(types.contains("input_audio_buffer.commit"))
        XCTAssertTrue(types.contains("response.create"))
        session.disconnect()
        XCTAssertTrue(socket.closed)
        XCTAssertFalse(session.isConnected)
    }

    func testMockedOpenAISessionUsesConfiguredMiniModel() async throws {
        let socket = MockRealtimeSocket()
        let session = OpenAIRealtimeATCSession(model: .mini, socket: socket)
        try await session.connect(
            apiKey: "test-openai-key",
            systemInstruction: "FAA controller",
            snapshotJSON: "{}"
        )
        XCTAssertEqual(
            socket.openedRequest?.url?.absoluteString,
            "wss://api.openai.com/v1/realtime?model=gpt-realtime-2.1-mini"
        )
        let update = try XCTUnwrap(socket.sentObjects().first)
        let body = try XCTUnwrap(update["session"] as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "gpt-realtime-2.1-mini")
        session.disconnect()
    }

    // MARK: - Capability gating

    func testRealtimeAvailableForGeminiGrokOpenAIAndHybridOnlyForClaude() {
        XCTAssertTrue(ATCRealtimeCapability.supportsRealtimeVoice(.gemini))
        XCTAssertTrue(ATCRealtimeCapability.supportsRealtimeVoice(.grok))
        XCTAssertTrue(ATCRealtimeCapability.supportsRealtimeVoice(.openai))
        XCTAssertFalse(ATCRealtimeCapability.supportsRealtimeVoice(.claude))
        XCTAssertEqual(ATCRealtimeCapability.settingsTransportLabel(for: .claude), "Hybrid PTT only")
        XCTAssertEqual(
            ATCRealtimeCapability.hybridOnlyExplanation(for: .claude),
            "Claude is Hybrid PTT only (no API audio)."
        )

        let atc = ATCEngine()
        atc.aiPipelineMode = .liveRealtime
        atc.aiProvider = .claude
        XCTAssertFalse(atc.usesRealtimeVoice)
        atc.aiProvider = .grok
        XCTAssertTrue(atc.usesRealtimeVoice)
        atc.aiProvider = .openai
        XCTAssertTrue(atc.usesRealtimeVoice)
        atc.aiProvider = .gemini
        XCTAssertTrue(atc.usesRealtimeVoice)
    }

    // MARK: - Validator buffering

    func testValidatorBuffersAudioUntilReplyPasses() throws {
        let snap = try makeSnapshot()
        var buffer = ATCRealtimeReplyBuffer()
        buffer.appendAudio(Data([0x11, 0x00]))
        buffer.appendAudio(Data([0x22, 0x00]))
        var delta = ActiveClearanceDelta()
        delta.assignedAltFt = 6000
        buffer.holdClearance(delta)

        let rejected = buffer.evaluate(
            transcript: "Climb and maintain 6000.",
            snapshot: snap,
            stationName: "Greer Approach",
            facilityRole: "approach"
        )
        XCTAssertFalse(rejected.accepted)
        XCTAssertTrue(rejected.audioToPlay.isEmpty, "Rejected realtime audio must not play")
        XCTAssertFalse(rejected.reasons.isEmpty)

        buffer.appendAudio(Data([0x33, 0x00]))
        let accepted = buffer.evaluate(
            transcript: "\(snap.shortCallsign), Greer Approach, radar contact.",
            snapshot: snap,
            stationName: "Greer Approach",
            facilityRole: "approach"
        )
        XCTAssertTrue(accepted.accepted, accepted.reasons.joined(separator: " "))
        XCTAssertEqual(accepted.audioToPlay, [Data([0x33, 0x00])])
    }

    func testRejectedRealtimeTurnDropsBufferedAudio() throws {
        let snap = try makeSnapshot()
        var buffer = ATCRealtimeReplyBuffer()
        buffer.appendAudio(Data([0x44, 0x00]))
        let decision = buffer.evaluate(
            transcript: "Climb now.",
            snapshot: snap,
            stationName: "Greer Approach",
            facilityRole: "approach"
        )
        XCTAssertFalse(decision.accepted)
        XCTAssertTrue(decision.audioToPlay.isEmpty)
        XCTAssertTrue(buffer.pcmChunks.isEmpty)
    }

    // MARK: - Disconnect on provider switch / hybrid / key removal

    func testSwitchingProviderDisconnectsActiveRealtimeSessions() async throws {
        let atc = ATCEngine()
        atc.aiProvider = .grok
        atc.aiPipelineMode = .liveRealtime
        let grokSocket = MockRealtimeSocket()
        atc.grokRealtimeSession.replaceSocketForTests(grokSocket)
        try await atc.grokRealtimeSession.connect(
            apiKey: "gk",
            systemInstruction: "FAA",
            snapshotJSON: "{}"
        )
        XCTAssertTrue(atc.grokRealtimeSession.isConnected)

        atc.aiProvider = .openai
        XCTAssertFalse(atc.grokRealtimeSession.isConnected)
        XCTAssertFalse(atc.liveSession.isConnected)
        XCTAssertFalse(atc.openaiRealtimeSession.isConnected)
    }

    func testSwitchingToHybridAndRemovingKeyDisconnectRealtime() async throws {
        let atc = ATCEngine()
        ProviderKeychain.save("gk", slot: .grok)
        let grokSocket = MockRealtimeSocket()
        atc.grokRealtimeSession.replaceSocketForTests(grokSocket)
        atc.aiProvider = .grok
        atc.aiPipelineMode = .liveRealtime
        try await atc.grokRealtimeSession.connect(
            apiKey: "gk",
            systemInstruction: "FAA",
            snapshotJSON: "{}"
        )
        XCTAssertTrue(atc.grokRealtimeSession.isConnected)

        atc.aiPipelineMode = .structured
        XCTAssertFalse(atc.grokRealtimeSession.isConnected)

        try await atc.grokRealtimeSession.connect(
            apiKey: "gk",
            systemInstruction: "FAA",
            snapshotJSON: "{}"
        )
        atc.clearProviderAPIKey(.grok)
        XCTAssertFalse(atc.grokRealtimeSession.isConnected)
    }

    // MARK: - Consent gating

    func testConsentIsRequiredBeforeRealtimeConnection() async throws {
        ProviderKeychain.save("gk", slot: .grok)
        let atc = ATCEngine()
        let socket = MockRealtimeSocket()
        atc.grokRealtimeSession.replaceSocketForTests(socket)
        atc.aiProvider = .grok
        atc.aiPipelineMode = .liveRealtime
        let flight = FiledIFRFlight(departure: "KGSP", destination: "KGMU", alternate: "", route: "Direct", cruiseAltitudeFt: 6000)
        atc.filedIFRFlight = flight

        XCTAssertFalse(AIThirdPartyConsent.hasConsented(.grok))
        let connect = Task { await atc.connectRealtimeSession() }
        let deadline = Date().addingTimeInterval(2)
        while atc.pendingAIConsentProvider != .grok && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(atc.pendingAIConsentProvider, .grok)
        XCTAssertNil(socket.openedRequest, "Realtime WebSocket must not open before consent")
        XCTAssertFalse(atc.grokRealtimeSession.isConnected)

        atc.resolveAIConsent(granted: false)
        await connect.value
        XCTAssertNil(socket.openedRequest)
        XCTAssertFalse(atc.grokRealtimeSession.isConnected)
        XCTAssertFalse(AIThirdPartyConsent.hasConsented(.grok))
        XCTAssertFalse(
            ATCRealtimeConnectGate.canOpenSocket(provider: .grok, hasKey: true, hasConsent: false)
        )
        XCTAssertTrue(
            ATCRealtimeConnectGate.canOpenSocket(provider: .openai, hasKey: true, hasConsent: true)
        )
        XCTAssertFalse(
            ATCRealtimeConnectGate.canOpenSocket(provider: .claude, hasKey: true, hasConsent: true)
        )
    }

    // MARK: - Bugbot realtime turn lifecycle

    func testSpokenReplyFinalizesOnceOnResponseDone() async throws {
        let socket = MockRealtimeSocket()
        let session = GrokRealtimeATCSession(socket: socket)
        var finals: [String] = []
        session.onModelTranscript = { text, isFinal in
            if isFinal { finals.append(text) }
        }
        try await session.connect(apiKey: "gk", systemInstruction: "FAA", snapshotJSON: "{}")
        session.ingestServerEventForTests(#"{"type":"response.created","response":{"id":"resp_1"}}"#)
        session.ingestServerEventForTests(#"{"type":"response.output_audio_transcript.done","response_id":"resp_1","transcript":"Cirrus 4SR, radar contact."}"#)
        XCTAssertTrue(finals.isEmpty, "Transcript completion must wait for response.done")
        session.ingestServerEventForTests(#"{"type":"response.done","response":{"id":"resp_1"}}"#)
        session.ingestServerEventForTests(#"{"type":"response.done","response":{"id":"resp_1"}}"#)
        XCTAssertEqual(finals, ["Cirrus 4SR, radar contact."])
        session.disconnect()
    }

    func testCommitClearanceDoesNotRequestFollowUpAfterSpokenReply() async throws {
        let socket = MockRealtimeSocket()
        let session = OpenAIRealtimeATCSession(socket: socket)
        try await session.connect(apiKey: "ok", systemInstruction: "FAA", snapshotJSON: "{}")
        session.ingestServerEventForTests(#"{"type":"response.created","response":{"id":"resp_2"}}"#)
        session.ingestServerEventForTests(#"{"type":"response.output_audio_transcript.delta","response_id":"resp_2","delta":"Climb and maintain 6000."}"#)
        session.ingestServerEventForTests(#"{"type":"response.function_call_arguments.done","response_id":"resp_2","call_id":"call_1","name":"commit_clearance","arguments":"{\"assignedAltFt\":6000}"}"#)
        try await waitForSentCount(socket, atLeast: 3)
        try await Task.sleep(nanoseconds: 50_000_000)
        let types = socket.sentObjects().compactMap { $0["type"] as? String }
        XCTAssertTrue(types.contains("conversation.item.create"))
        XCTAssertEqual(types.filter { $0 == "response.create" }.count, 0)
        session.disconnect()
    }

    func testCommitClearanceRequestsFollowUpWhenNoSpeechYet() async throws {
        let socket = MockRealtimeSocket()
        let session = OpenAIRealtimeATCSession(socket: socket)
        try await session.connect(apiKey: "ok", systemInstruction: "FAA", snapshotJSON: "{}")
        let before = socket.sent.count
        session.ingestServerEventForTests(#"{"type":"response.created","response":{"id":"resp_3"}}"#)
        session.ingestServerEventForTests(#"{"type":"response.function_call_arguments.done","response_id":"resp_3","call_id":"call_2","name":"commit_clearance","arguments":"{\"assignedAltFt\":4000}"}"#)
        try await waitForSentCount(socket, atLeast: before + 2)
        let later = Array(socket.sentObjects().suffix(from: before))
        XCTAssertTrue(later.contains(where: { ($0["type"] as? String) == "response.create" }))
        session.disconnect()
    }

    func testLateClearanceIsHeldUntilResponseDone() async throws {
        let socket = MockRealtimeSocket()
        let session = GrokRealtimeATCSession(socket: socket)
        var held: ActiveClearanceDelta?
        var finalized = false
        session.onClearanceUpdate = { held = $0 }
        session.onModelTranscript = { _, isFinal in
            if isFinal { finalized = true }
        }
        try await session.connect(apiKey: "gk", systemInstruction: "FAA", snapshotJSON: "{}")
        session.ingestServerEventForTests(#"{"type":"response.created","response":{"id":"resp_4"}}"#)
        session.ingestServerEventForTests(#"{"type":"response.output_audio_transcript.done","response_id":"resp_4","transcript":"Climb and maintain 6000."}"#)
        XCTAssertFalse(finalized)
        session.ingestServerEventForTests(#"{"type":"response.function_call_arguments.done","response_id":"resp_4","call_id":"call_3","name":"commit_clearance","arguments":"{\"assignedAltFt\":6000}"}"#)
        XCTAssertEqual(held?.assignedAltFt, 6000)
        XCTAssertFalse(finalized, "Clearance must be held before the turn finalizes")
        session.ingestServerEventForTests(#"{"type":"response.done","response":{"id":"resp_4"}}"#)
        XCTAssertTrue(finalized)
        session.disconnect()
    }

    func testLateClearanceAfterAcceptedTurnIsApplied() throws {
        let atc = ATCEngine()
        atc.realtimeTurnFinalized = true
        atc.realtimeTurnAccepted = true
        var delta = ActiveClearanceDelta()
        delta.assignedAltFt = 7000
        atc.ifrDirector.applyClearanceDelta(delta)
        XCTAssertEqual(atc.ifrDirector.clearance.assignedAltFt, 7000)
    }

    func testNewTurnCancelsInFlightResponseAndIgnoresLateEvents() async throws {
        let socket = MockRealtimeSocket()
        let session = GrokRealtimeATCSession(socket: socket)
        var audio: [Data] = []
        var finals: [String] = []
        session.onAudioPCM = { audio.append($0) }
        session.onModelTranscript = { text, isFinal in
            if isFinal { finals.append(text) }
        }
        try await session.connect(apiKey: "gk", systemInstruction: "FAA", snapshotJSON: "{}")
        session.ingestServerEventForTests(#"{"type":"response.created","response":{"id":"resp_old"}}"#)
        session.beginPTT()
        try await waitForSentCount(socket, atLeast: 3)
        let types = socket.sentObjects().compactMap { $0["type"] as? String }
        XCTAssertTrue(types.contains("response.cancel"))
        session.ingestServerEventForTests(#"{"type":"response.output_audio.delta","response_id":"resp_old","delta":"\#(Data([0x01, 0x00]).base64EncodedString())"}"#)
        session.ingestServerEventForTests(#"{"type":"response.output_audio_transcript.done","response_id":"resp_old","transcript":"Stale reply"}"#)
        session.ingestServerEventForTests(#"{"type":"response.done","response":{"id":"resp_old"}}"#)
        XCTAssertTrue(audio.isEmpty)
        XCTAssertTrue(finals.isEmpty)
        session.disconnect()
    }

    func testConsentWaitDoesNotOpenSocketAfterProviderOrModeChange() async throws {
        ProviderKeychain.save("gk", slot: .grok)
        ProviderKeychain.save("ok", slot: .openai)
        let atc = ATCEngine()
        let grokSocket = MockRealtimeSocket()
        let openaiSocket = MockRealtimeSocket()
        atc.grokRealtimeSession.replaceSocketForTests(grokSocket)
        atc.openaiRealtimeSession.replaceSocketForTests(openaiSocket)
        atc.aiProvider = .grok
        atc.aiPipelineMode = .liveRealtime
        atc.filedIFRFlight = FiledIFRFlight(departure: "KGSP", destination: "KGMU", alternate: "", route: "Direct", cruiseAltitudeFt: 6000)

        let connect = Task { await atc.connectRealtimeSession() }
        let deadline = Date().addingTimeInterval(2)
        while atc.pendingAIConsentProvider != .grok && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        // Leave realtime before granting so the stale waiter cannot open a socket.
        atc.aiPipelineMode = .structured
        atc.aiProvider = .openai
        atc.resolveAIConsent(granted: true)
        await connect.value
        XCTAssertNil(grokSocket.openedRequest, "Stale Grok connect must not open after provider switch")
        XCTAssertNil(openaiSocket.openedRequest, "Provider switch during consent must not open the new provider either")
        XCTAssertFalse(atc.grokRealtimeSession.isConnected)
        XCTAssertFalse(atc.openaiRealtimeSession.isConnected)

        atc.aiProvider = .grok
        atc.aiPipelineMode = .liveRealtime
        AIThirdPartyConsent.revoke(.grok)
        let connectAgain = Task { await atc.connectRealtimeSession() }
        let deadline2 = Date().addingTimeInterval(2)
        while atc.pendingAIConsentProvider != .grok && Date() < deadline2 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        atc.aiPipelineMode = .structured
        atc.resolveAIConsent(granted: true)
        await connectAgain.value
        XCTAssertNil(grokSocket.openedRequest)
        XCTAssertFalse(atc.usesRealtimeVoice)
    }

    func testProviderDidSetOwnsDisconnectAndReconnect() async throws {
        let atc = ATCEngine()
        ProviderKeychain.save("gk", slot: .grok)
        AIThirdPartyConsent.grant(.grok)
        let grokSocket = MockRealtimeSocket()
        atc.grokRealtimeSession.replaceSocketForTests(grokSocket)
        atc.aiPipelineMode = .liveRealtime
        atc.filedIFRFlight = FiledIFRFlight(departure: "KGSP", destination: "KGMU", alternate: "", route: "Direct", cruiseAltitudeFt: 6000)
        atc.aiProvider = .gemini
        atc.aiProvider = .grok
        let deadline = Date().addingTimeInterval(2)
        while grokSocket.openedRequest == nil && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNotNil(grokSocket.openedRequest)
        XCTAssertTrue(atc.grokRealtimeSession.isConnected)
        // A second disconnect after reconnect would close this socket; provider change handling must not do that.
        XCTAssertFalse(grokSocket.closed)
    }

    func testOpenAIModelSwitchReconnectsActiveRealtimeSession() async throws {
        let atc = ATCEngine()
        ProviderKeychain.save("ok", slot: .openai)
        AIThirdPartyConsent.grant(.openai)
        let socket = MockRealtimeSocket()
        atc.openaiRealtimeSession.replaceSocketForTests(socket)
        atc.aiProvider = .openai
        atc.aiPipelineMode = .liveRealtime
        atc.filedIFRFlight = FiledIFRFlight(departure: "KGSP", destination: "KGMU", alternate: "", route: "Direct", cruiseAltitudeFt: 6000)
        await atc.connectRealtimeSession()
        XCTAssertTrue(atc.openaiRealtimeSession.isConnected)
        atc.openaiRealtimeModel = .mini
        let deadline = Date().addingTimeInterval(2)
        while (!atc.openaiRealtimeSession.isConnected || socket.openedRequest?.url?.absoluteString.contains("mini") != true) && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(atc.openaiRealtimeSession.isConnected)
        XCTAssertEqual(socket.openedRequest?.url?.absoluteString, "wss://api.openai.com/v1/realtime?model=gpt-realtime-2.1-mini")
    }

    func testRevokingConsentDisconnectsRealtimeSession() async throws {
        let atc = ATCEngine()
        ProviderKeychain.save("gk", slot: .grok)
        AIThirdPartyConsent.grant(.grok)
        let socket = MockRealtimeSocket()
        atc.grokRealtimeSession.replaceSocketForTests(socket)
        atc.aiProvider = .grok
        atc.aiPipelineMode = .liveRealtime
        try await atc.grokRealtimeSession.connect(apiKey: "gk", systemInstruction: "FAA", snapshotJSON: "{}")
        XCTAssertTrue(atc.grokRealtimeSession.isConnected)
        atc.revokeProviderConsent(.grok)
        XCTAssertFalse(AIThirdPartyConsent.hasConsented(.grok))
        XCTAssertFalse(atc.grokRealtimeSession.isConnected)
        XCTAssertTrue(socket.closed)
    }

    func testCancelledResponseBeforeCreatedIsIgnoredOnNextTurn() async throws {
        let socket = MockRealtimeSocket()
        let session = GrokRealtimeATCSession(socket: socket)
        var audio: [Data] = []
        var finals: [String] = []
        session.onAudioPCM = { audio.append($0) }
        session.onModelTranscript = { text, isFinal in
            if isFinal { finals.append(text) }
        }
        try await session.connect(apiKey: "gk", systemInstruction: "FAA", snapshotJSON: "{}")
        session.beginPTT()
        session.endPTT()
        try await waitForSentCount(socket, atLeast: 5)
        session.beginPTT()
        session.ingestServerEventForTests(#"{"type":"response.created","response":{"id":"resp_cancelled","metadata":{"xavionics_turn":"1"}}}"#)
        session.ingestServerEventForTests(#"{"type":"response.output_audio.delta","response_id":"resp_cancelled","delta":"\#(Data([0x01, 0x00]).base64EncodedString())"}"#)
        session.ingestServerEventForTests(#"{"type":"response.output_audio_transcript.done","response_id":"resp_cancelled","transcript":"Stale cancelled reply"}"#)
        session.ingestServerEventForTests(#"{"type":"response.done","response":{"id":"resp_cancelled","metadata":{"xavionics_turn":"1"}}}"#)
        XCTAssertTrue(audio.isEmpty, "Cancelled reply audio must not become the next turn")
        XCTAssertTrue(finals.isEmpty, "Cancelled reply transcript must not finalize the next turn")

        session.endPTT()
        session.ingestServerEventForTests(#"{"type":"response.created","response":{"id":"resp_new","metadata":{"xavionics_turn":"2"}}}"#)
        session.ingestServerEventForTests(#"{"type":"response.output_audio_transcript.done","response_id":"resp_new","transcript":"Cirrus 4SR, radar contact."}"#)
        session.ingestServerEventForTests(#"{"type":"response.done","response":{"id":"resp_new","metadata":{"xavionics_turn":"2"}}}"#)
        XCTAssertEqual(finals, ["Cirrus 4SR, radar contact."])
        session.disconnect()
    }

    func testCancelledTurnDoesNotSendToolFollowUp() async throws {
        let socket = MockRealtimeSocket()
        let session = OpenAIRealtimeATCSession(socket: socket)
        try await session.connect(apiKey: "ok", systemInstruction: "FAA", snapshotJSON: "{}")
        session.ingestServerEventForTests(#"{"type":"response.created","response":{"id":"resp_tool"}}"#)
        let before = socket.sent.count
        session.ingestServerEventForTests(#"{"type":"response.function_call_arguments.done","response_id":"resp_tool","call_id":"call_cancel","name":"commit_clearance","arguments":"{\"assignedAltFt\":4000}"}"#)
        session.beginPTT()
        try await Task.sleep(nanoseconds: 80_000_000)
        let later = Array(socket.sentObjects().suffix(from: min(before, socket.sentObjects().count)))
        let followUps = later.filter {
            let type = $0["type"] as? String
            if type == "response.create" { return true }
            if type == "conversation.item.create",
               let item = $0["item"] as? [String: Any],
               (item["type"] as? String) == "function_call_output" {
                return true
            }
            return false
        }
        XCTAssertTrue(followUps.isEmpty, "Cancelled turn must not send tool output or response.create")
        session.disconnect()
    }

    func testQueuedToolFollowUpIsDroppedWhenPTTCancelsBeforeSend() async throws {
        let socket = PausableSendRealtimeSocket()
        let session = OpenAIRealtimeATCSession(socket: socket)
        try await session.connect(apiKey: "ok", systemInstruction: "FAA", snapshotJSON: "{}")
        session.ingestServerEventForTests(#"{"type":"response.created","response":{"id":"resp_tool"}}"#)

        socket.pauseSends = true
        session.sendSilentContext("{\"hold\":true}")
        try await Task.sleep(nanoseconds: 40_000_000)

        session.ingestServerEventForTests(#"{"type":"response.function_call_arguments.done","response_id":"resp_tool","call_id":"call_queued","name":"commit_clearance","arguments":"{\"assignedAltFt\":4000}"}"#)
        try await Task.sleep(nanoseconds: 80_000_000)
        session.beginPTT()
        socket.resumeSends()
        try await Task.sleep(nanoseconds: 120_000_000)

        let followUps = socket.sentObjects().filter {
            let type = $0["type"] as? String
            if type == "response.create" { return true }
            if type == "conversation.item.create",
               let item = $0["item"] as? [String: Any],
               (item["type"] as? String) == "function_call_output" {
                return true
            }
            return false
        }
        XCTAssertTrue(followUps.isEmpty, "Queued tool output and response.create must drop after the turn is cancelled")
        XCTAssertTrue(socket.sentObjects().contains(where: { ($0["type"] as? String) == "response.cancel" }))
        session.disconnect()
    }

    func testQueuedToolOutputStillSendsWhenActiveResponseAdvances() async throws {
        let socket = PausableSendRealtimeSocket()
        let session = OpenAIRealtimeATCSession(socket: socket)
        try await session.connect(apiKey: "ok", systemInstruction: "FAA", snapshotJSON: "{}")
        session.ingestServerEventForTests(#"{"type":"response.created","response":{"id":"resp_tool"}}"#)

        socket.pauseSends = true
        session.sendSilentContext("{\"hold\":true}")
        try await Task.sleep(nanoseconds: 40_000_000)

        session.ingestServerEventForTests(#"{"type":"response.function_call_arguments.done","response_id":"resp_tool","call_id":"call_queued","name":"commit_clearance","arguments":"{\"assignedAltFt\":4000}"}"#)
        try await Task.sleep(nanoseconds: 80_000_000)
        session.ingestServerEventForTests(#"{"type":"response.created","response":{"id":"resp_followup"}}"#)
        socket.resumeSends()
        try await Task.sleep(nanoseconds: 120_000_000)

        let outputs = socket.sentObjects().filter {
            ($0["type"] as? String) == "conversation.item.create"
                && (($0["item"] as? [String: Any])?["type"] as? String) == "function_call_output"
        }
        XCTAssertFalse(outputs.isEmpty, "Queued tool output must still send when the turn stays active after the response ID advances")
        session.disconnect()
    }

    func testLateUserTranscriptFromPreviousTurnIsIgnored() async throws {
        let socket = MockRealtimeSocket()
        let session = GrokRealtimeATCSession(socket: socket)
        var heard: [String] = []
        session.onUserTranscript = { heard.append($0) }
        try await session.connect(apiKey: "gk", systemInstruction: "FAA", snapshotJSON: "{}")
        session.beginPTT()
        session.endPTT()
        session.beginPTT()
        session.ingestServerEventForTests(#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"item_old","transcript":"Previous PTT call"}"#)
        XCTAssertTrue(heard.isEmpty, "Late transcript from the previous PTT must not be treated as the new call")
        session.endPTT()
        let initialItemId = try initialClientItemId(from: socket)
        session.ingestServerEventForTests(#"{"type":"input_audio_buffer.committed","previous_item_id":"\#(initialItemId)","item_id":"item_old"}"#)
        session.ingestServerEventForTests(#"{"type":"input_audio_buffer.committed","previous_item_id":"item_old","item_id":"item_new"}"#)
        session.ingestServerEventForTests(#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"item_new","transcript":"Greer Approach, Cirrus 224SR"}"#)
        XCTAssertEqual(heard, ["Greer Approach, Cirrus 224SR"])
        session.ingestServerEventForTests(#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"item_old","transcript":"Previous PTT call"}"#)
        XCTAssertEqual(heard, ["Greer Approach, Cirrus 224SR"])
        session.disconnect()
    }

    func testLateUnobservedPriorPTTItemDoesNotBindAfterNextCommit() async throws {
        let socket = MockRealtimeSocket()
        let session = GrokRealtimeATCSession(socket: socket)
        var heard: [String] = []
        session.onUserTranscript = { heard.append($0) }
        try await session.connect(apiKey: "gk", systemInstruction: "FAA", snapshotJSON: "{}")
        try await waitForSentCount(socket, atLeast: 2)
        let initialItemId = try initialClientItemId(from: socket)

        session.beginPTT()
        session.endPTT()
        session.beginPTT()
        session.endPTT()
        session.ingestServerEventForTests(#"{"type":"input_audio_buffer.committed","previous_item_id":"\#(initialItemId)","item_id":"item_old"}"#)
        session.ingestServerEventForTests(#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"item_old","transcript":"Previous PTT call"}"#)
        XCTAssertTrue(heard.isEmpty, "A late prior PTT item must not bind after the next commit")

        session.ingestServerEventForTests(#"{"type":"input_audio_buffer.committed","previous_item_id":"item_old","item_id":"item_new"}"#)
        session.ingestServerEventForTests(#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"item_new","transcript":"Cirrus 224SR, request taxi"}"#)
        XCTAssertEqual(heard, ["Cirrus 224SR, request taxi"])
        session.disconnect()
    }

    func testCancelledCreateWithoutCreatedDoesNotDropNextResponse() async throws {
        let socket = MockRealtimeSocket()
        let session = OpenAIRealtimeATCSession(socket: socket)
        var finals: [String] = []
        session.onModelTranscript = { text, isFinal in
            if isFinal { finals.append(text) }
        }
        try await session.connect(apiKey: "ok", systemInstruction: "FAA", snapshotJSON: "{}")
        session.beginPTT()
        session.endPTT()
        try await waitForSentCount(socket, atLeast: 5)
        session.beginPTT()
        session.endPTT()
        try await waitForSentCount(socket, atLeast: 8)

        let creates = socket.sentObjects().filter { ($0["type"] as? String) == "response.create" }
        XCTAssertGreaterThanOrEqual(creates.count, 2)
        for create in creates {
            let response = try XCTUnwrap(create["response"] as? [String: Any])
            let metadata = try XCTUnwrap(response["metadata"] as? [String: Any])
            XCTAssertNotNil(metadata["xavionics_turn"], "Every response.create must carry a turn ID")
        }

        let types = socket.sentObjects().compactMap { $0["type"] as? String }
        if let cancelIndex = types.firstIndex(of: "response.cancel"),
           let secondCreateIndex = types.lastIndex(of: "response.create") {
            XCTAssertLessThan(cancelIndex, secondCreateIndex, "Cancel must be serialized before the next response.create")
        }

        // The cancelled create never produced response.created. The next turn must still be accepted.
        session.ingestServerEventForTests(#"{"type":"response.created","response":{"id":"resp_next"}}"#)
        session.ingestServerEventForTests(#"{"type":"response.output_audio_transcript.done","response_id":"resp_next","transcript":"Cirrus 4SR, radar contact."}"#)
        session.ingestServerEventForTests(#"{"type":"response.done","response":{"id":"resp_next"}}"#)
        XCTAssertEqual(finals, ["Cirrus 4SR, radar contact."])
        session.disconnect()
    }

    func testStaleConnectFailureDoesNotCancelModelReconnect() async throws {
        let atc = ATCEngine()
        ProviderKeychain.save("ok", slot: .openai)
        AIThirdPartyConsent.grant(.openai)
        let socket = HangThenFailRealtimeSocket()
        atc.openaiRealtimeSession.replaceSocketForTests(socket)
        atc.aiProvider = .openai
        atc.aiPipelineMode = .liveRealtime
        atc.filedIFRFlight = FiledIFRFlight(departure: "KGSP", destination: "KGMU", alternate: "", route: "Direct", cruiseAltitudeFt: 6000)

        let staleConnect = Task { await atc.connectRealtimeSession() }
        let hangDeadline = Date().addingTimeInterval(2)
        while socket.hangNextOpen && Date() < hangDeadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(socket.hangNextOpen, "First connect should be waiting on the hung socket open")

        atc.openaiRealtimeModel = .mini
        await staleConnect.value
        let deadline = Date().addingTimeInterval(2)
        while (!atc.openaiRealtimeSession.isConnected || socket.openedRequest?.url?.absoluteString.contains("mini") != true) && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(atc.aiPipelineMode, .liveRealtime, "Stale connect failure must not drop the pipeline to Hybrid PTT")
        XCTAssertTrue(atc.openaiRealtimeSession.isConnected)
        XCTAssertEqual(socket.openedRequest?.url?.absoluteString, "wss://api.openai.com/v1/realtime?model=gpt-realtime-2.1-mini")
        XCTAssertNil(atc.frequencyWarning)
    }

    func testLateClearanceMustPassReplyValidator() async throws {
        let atc = ATCEngine()
        ProviderKeychain.save("gk", slot: .grok)
        AIThirdPartyConsent.grant(.grok)
        let socket = MockRealtimeSocket()
        atc.grokRealtimeSession.replaceSocketForTests(socket)
        let link = makeBenchLink()
        atc.link = link
        atc.book = makeBook()
        let flight = FiledIFRFlight(departure: "KGSP", destination: "KGMU", alternate: "", route: "Direct", cruiseAltitudeFt: 6000)
        atc.filedIFRFlight = flight
        atc.aiProvider = .grok
        atc.aiPipelineMode = .liveRealtime
        atc.ifrDirector.terrainElevationFtProvider = { _ in 1000.0 }
        atc.ifrDirector.obstacleDatabaseOverride = .empty
        atc.ifrDirector.startSession(flight: flight, book: atc.book, link: link, navigator: nil)
        atc.ifrDirector.clearance.activeFacilityName = "KGSP GREER APP/DEP"
        atc.ifrDirector.clearance.activeFacilityRole = "approach"
        atc.ifrDirector.clearance.activeFacilityFreqKhz = 118800
        atc.ifrDirector.clearance.assignedAltFt = 6000
        atc.activeIFRClearance = atc.ifrDirector.clearance
        await atc.connectRealtimeSession()
        XCTAssertTrue(atc.grokRealtimeSession.isConnected)

        let snap = atc.ifrDirector.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: atc.book, triggerReason: "pilot_transmission")
        atc.finishRealtimeControllerTurn(transcript: "\(snap.shortCallsign), Greer Approach, climb and maintain 6000.")
        XCTAssertTrue(atc.realtimeTurnAccepted)

        var invalid = ActiveClearanceDelta()
        invalid.clearedRunway = "27"
        atc.grokRealtimeSession.onClearanceUpdate?(invalid)
        XCTAssertNil(atc.ifrDirector.clearance.clearedRunway, "Invalid late runway must not skip ATCReplyValidator")

        var unsafeAlt = ActiveClearanceDelta()
        unsafeAlt.assignedAltFt = 500
        atc.grokRealtimeSession.onClearanceUpdate?(unsafeAlt)
        XCTAssertEqual(atc.ifrDirector.clearance.assignedAltFt, 6000, "Unsafe late altitude must not be applied")

        var valid = ActiveClearanceDelta()
        valid.assignedSquawk = 4271
        atc.grokRealtimeSession.onClearanceUpdate?(valid)
        XCTAssertEqual(atc.ifrDirector.clearance.assignedSquawk, 4271)
        XCTAssertEqual(atc.activeIFRClearance.assignedSquawk, 4271)
        atc.disconnectAllRealtimeSessions()
    }

    func testGeminiLiveSessionConformsToRealtimeProvider() {
        let session: any ATCRealtimeProvider = GeminiLiveATCSession()
        XCTAssertEqual(session.id, .gemini)
        XCTAssertFalse(session.isConnected)
        session.beginPTT()
        session.appendPCM16k(Data([0x00, 0x01]))
        session.endPTT()
        session.sendSilentContext("{}")
        session.disconnect()
    }

    // MARK: - Fixtures

    private func initialClientItemId(from socket: MockRealtimeSocket) throws -> String {
        let create = try XCTUnwrap(socket.sentObjects().first(where: { ($0["type"] as? String) == "conversation.item.create" }))
        let item = try XCTUnwrap(create["item"] as? [String: Any])
        return try XCTUnwrap(item["id"] as? String)
    }

    private func waitForSentCount(_ socket: MockRealtimeSocket, atLeast count: Int) async throws {
        let deadline = Date().addingTimeInterval(2)
        while socket.sent.count < count && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertGreaterThanOrEqual(socket.sent.count, count)
    }

    private func makeBenchLink() -> XPlaneLink {
        let link = XPlaneLink()
        links.append(link)
        link.onBenchStateChange = { _ in }
        UserDefaults.standard.set(true, forKey: "bench")
        link.start(host: "")
        UserDefaults.standard.removeObject(forKey: "bench")
        return link
    }

    private func makeBook() -> AirportBook {
        var book = AirportBook()
        book.entries["KGSP"] = AirportBook.Entry(
            name: "Greenville Spartanburg Intl",
            radios: [
                .init(code: "ATIS", khz: 134250, label: "ATIS"),
                .init(code: "GND", khz: 121900, label: "GREER GND"),
                .init(code: "TWR", khz: 120100, label: "GREER TWR"),
                .init(code: "APP", khz: 118800, label: "GREER APP/DEP"),
            ],
            runways: [
                .init(ends: "04/22", lengthFt: 11009, widthFt: 150, surface: "Asphalt", lighted: true)
            ],
            taxiways: ["A", "B", "D"]
        )
        book.entries["KGMU"] = AirportBook.Entry(
            name: "Greenville Downtown",
            radios: [
                .init(code: "TWR", khz: 119900, label: "TWR"),
                .init(code: "APP", khz: 118800, label: "GREER APP"),
            ],
            runways: [
                .init(ends: "01/19", lengthFt: 5393, widthFt: 100, surface: "Asphalt", lighted: true)
            ],
            taxiways: ["A", "C"]
        )
        return book
    }

    private func makeSnapshot() throws -> IFRWorldSnapshot {
        let director = IFRControllerDirector()
        let link = makeBenchLink()
        let book = makeBook()
        director.terrainElevationFtProvider = { _ in 1000.0 }
        director.obstacleDatabaseOverride = .empty
        link.seedOfflineValues([
            .latitude: 34.89, .longitude: -82.22, .altitude: 5500, .groundSpeed: 110,
            .radioAltitude: 2000, .com1Active: 118800, .micSelect: 6,
        ])
        let flight = FiledIFRFlight(departure: "KGSP", destination: "KGMU", alternate: "", route: "Direct", cruiseAltitudeFt: 6000)
        director.startSession(flight: flight, book: book, link: link, navigator: nil)
        director.clearance.activeFacilityName = "KGSP GREER APP/DEP"
        director.clearance.activeFacilityRole = "approach"
        director.clearance.activeFacilityFreqKhz = 118800
        return director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")
    }
}
