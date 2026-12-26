import XCTest
@testable import XAvionics

final class MockATCURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data, String))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (code, data, mime) = try handler(request)
            let response = HTTPURLResponse(
                url: request.url ?? URL(string: "https://example.invalid")!,
                statusCode: code,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": mime]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@MainActor
final class Phase2BYOKTests: XCTestCase {
    private var links: [XPlaneLink] = []

    override func setUp() {
        super.setUp()
        ProviderKeychain.resetForTests()
        AIThirdPartyConsent.resetAllForTests()
        MockATCURLProtocol.handler = nil
    }

    override func tearDown() {
        for link in links { link.stop() }
        links.removeAll()
        ProviderKeychain.resetForTests()
        AIThirdPartyConsent.resetAllForTests()
        MockATCURLProtocol.handler = nil
        super.tearDown()
    }

    // MARK: - ProviderKeychain

    func testProviderKeychainStoresEachProviderSeparately() {
        _ = ProviderKeychain.save("gem-key", slot: .gemini)
        _ = ProviderKeychain.save("grok-key", slot: .grok)
        _ = ProviderKeychain.save("oai-key", slot: .openai)
        _ = ProviderKeychain.save("claude-key", slot: .claude)
        _ = ProviderKeychain.save("el-key", slot: .elevenlabs)

        XCTAssertEqual(ProviderKeychain.load(.gemini), "gem-key")
        XCTAssertEqual(ProviderKeychain.load(.grok), "grok-key")
        XCTAssertEqual(ProviderKeychain.load(.openai), "oai-key")
        XCTAssertEqual(ProviderKeychain.load(.claude), "claude-key")
        XCTAssertEqual(ProviderKeychain.load(.elevenlabs), "el-key")
        XCTAssertEqual(GeminiKeychain.loadAPIKey(), "gem-key")

        ProviderKeychain.delete(.grok)
        XCTAssertNil(ProviderKeychain.load(.grok))
        XCTAssertEqual(ProviderKeychain.load(.gemini), "gem-key")
    }

    func testLegacyGeminiKeyMigratesIntoProviderKeychain() {
        ProviderKeychain.resetForTests()
        ProviderKeychain.saveLegacyGeminiKeyForTests("legacy-gemini-key")
        XCTAssertEqual(ProviderKeychain.load(.gemini), "legacy-gemini-key")
        XCTAssertEqual(GeminiKeychain.loadAPIKey(), "legacy-gemini-key")
    }

    func testKeysAreNotWrittenToUserDefaults() {
        ProviderKeychain.save("secret-should-not-land-in-defaults", slot: .openai)
        let defaults = UserDefaults.standard.dictionaryRepresentation()
        for (_, value) in defaults {
            if let text = value as? String {
                XCTAssertFalse(text.contains("secret-should-not-land-in-defaults"))
            }
        }
    }

    // MARK: - Request building & decoding

    func testGeminiRequestBodyAndInteractionsDecoding() throws {
        let snap = try makeSnapshot()
        let body = try GeminiATCClient.buildControllerTurnBody(
            snapshot: snap,
            pilotTransmission: "Greer Approach, Cirrus 224SR, with information Alpha",
            previousInteractionId: "prev-1",
            coachMode: .guided,
            rejectionReason: nil,
            history: ["PILOT: radio check"]
        )
        XCTAssertEqual(body["model"] as? String, "gemini-helium")
        XCTAssertEqual(body["previous_interaction_id"] as? String, "prev-1")
        let input = try XCTUnwrap(body["input"] as? String)
        XCTAssertTrue(input.contains("WORLD_SNAPSHOT_JSON"))
        XCTAssertTrue(input.contains("PILOT_TRANSMISSION"))
        XCTAssertTrue(input.contains("RECENT_RADIO_HISTORY"))

        let json = sampleATCJSON(callsign: snap.shortCallsign)
        let root: [String: Any] = [
            "id": "ix-99",
            "steps": [
                [
                    "type": "model_output",
                    "content": [["type": "text", "text": json]],
                ]
            ],
        ]
        let (decoded, interactionId) = try GeminiATCClient.decodeInteractionsResponse(root)
        XCTAssertEqual(interactionId, "ix-99")
        XCTAssertEqual(decoded.facilityRole, "approach")
        XCTAssertTrue(decoded.spokenText.contains(snap.shortCallsign) || decoded.shouldRespond)
        XCTAssertEqual(decoded as ATCControllerResponse, decoded)
    }

    func testGrokAndOpenAIChatCompletionsRequestAndDecoding() throws {
        let snap = try makeSnapshot()
        for (provider, model) in [(AIProviderID.grok, "grok-4.7"), (AIProviderID.openai, "gpt-4.1-mini")] {
            let body = try OpenAICompatibleATCClient.buildChatCompletionsBody(
                provider: provider,
                model: model,
                snapshot: snap,
                pilotText: "request taxi",
                history: [],
                rejectionReason: "invented frequency",
                coachMode: .guided
            )
            XCTAssertEqual(body["model"] as? String, model)
            let format = try XCTUnwrap(body["response_format"] as? [String: Any])
            XCTAssertEqual(format["type"] as? String, "json_schema")
            let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
            XCTAssertEqual(messages.count, 2)
            let user = try XCTUnwrap(messages[1]["content"] as? String)
            XCTAssertTrue(user.contains("PREVIOUS_REPLY_REJECTED_REASON"))

            let payload: [String: Any] = [
                "choices": [
                    ["message": ["role": "assistant", "content": sampleATCJSON(callsign: snap.shortCallsign)]]
                ]
            ]
            let data = try JSONSerialization.data(withJSONObject: payload)
            let decoded = try OpenAICompatibleATCClient.decodeChatCompletionsResponse(data, provider: provider)
            XCTAssertEqual(decoded.stationName, "Greer Approach")
            XCTAssertEqual(decoded.facilityRole, "approach")
        }
    }

    func testClaudeMessagesRequestAndDecoding() throws {
        let snap = try makeSnapshot()
        let body = try ClaudeATCClient.buildMessagesBody(
            snapshot: snap,
            pilotText: "ready to taxi",
            history: ["ATC: taxi to runway 04"],
            rejectionReason: nil,
            coachMode: .checkride
        )
        XCTAssertEqual(body["model"] as? String, ClaudeATCClient.modelName)
        XCTAssertNil(body["temperature"], "Claude Sonnet 5.5 rejects sampling parameters")
        XCTAssertEqual(body["max_tokens"] as? Int, 8192)
        let output = try XCTUnwrap(body["output_config"] as? [String: Any])
        let format = try XCTUnwrap(output["format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "json_schema")
        let schema = try XCTUnwrap(format["schema"] as? [String: Any])
        XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
        let props = try XCTUnwrap(schema["properties"] as? [String: Any])
        let handoff = try XCTUnwrap(props["handoff"] as? [String: Any])
        XCTAssertEqual(handoff["additionalProperties"] as? Bool, false)

        let payload: [String: Any] = [
            "content": [
                ["type": "text", "text": sampleATCJSON(callsign: snap.shortCallsign)]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let decoded = try ClaudeATCClient.decodeMessagesResponse(data)
        XCTAssertTrue(decoded.shouldRespond)
        XCTAssertFalse(decoded.spokenText.isEmpty)
    }

    func testURLProtocolRoundTripForHybridAdapters() async throws {
        let snap = try makeSnapshot()
        let json = sampleATCJSON(callsign: snap.shortCallsign)
        MockATCURLProtocol.handler = { request in
            let host = request.url?.host ?? ""
            if host.contains("openai.com") || host.contains("x.ai") {
                let payload: [String: Any] = [
                    "choices": [["message": ["content": json]]]
                ]
                return (200, try JSONSerialization.data(withJSONObject: payload), "application/json")
            }
            if host.contains("anthropic.com") {
                let payload: [String: Any] = [
                    "content": [["type": "text", "text": json]]
                ]
                return (200, try JSONSerialization.data(withJSONObject: payload), "application/json")
            }
            if host.contains("googleapis.com") {
                let payload: [String: Any] = [
                    "id": "g-1",
                    "steps": [["type": "model_output", "content": [["type": "text", "text": json]]]],
                ]
                return (200, try JSONSerialization.data(withJSONObject: payload), "application/json")
            }
            return (404, Data("missing".utf8), "text/plain")
        }

        let session = ATCURLSession.make(protocolClasses: [MockATCURLProtocol.self])
        let grok = OpenAICompatibleATCClient.grok(session: session)
        let openai = OpenAICompatibleATCClient.openAI(session: session)
        let claude = ClaudeATCClient(session: session)
        let gemini = GeminiATCClient(session: session)

        let grokReply = try await grok.controllerTurn(
            snapshot: snap, pilotText: "hello", history: [], rejectionReason: nil, apiKey: "gk"
        )
        let openaiReply = try await openai.controllerTurn(
            snapshot: snap, pilotText: "hello", history: [], rejectionReason: nil, apiKey: "ok"
        )
        let claudeReply = try await claude.controllerTurn(
            snapshot: snap, pilotText: "hello", history: [], rejectionReason: nil, apiKey: "ck"
        )
        let geminiReply = try await gemini.controllerTurn(
            snapshot: snap, pilotText: "hello", history: [], rejectionReason: nil, apiKey: "gem"
        )
        XCTAssertEqual(grokReply.facilityRole, "approach")
        XCTAssertEqual(openaiReply.facilityRole, "approach")
        XCTAssertEqual(claudeReply.facilityRole, "approach")
        XCTAssertEqual(geminiReply.facilityRole, "approach")
    }

    // MARK: - TTS

    func testElevenLabsRequestFormationUsesFlashAndAPIKeyHeader() throws {
        let request = try ElevenLabsTTSClient.makeRequest(
            text: "Cirrus 224SR, taxi to runway 04",
            facilityRole: "ground",
            pace: .normal,
            apiKey: "el-test-key",
            quality: .flash
        )
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "xi-api-key"), "el-test-key")
        XCTAssertTrue(request.url?.absoluteString.contains("/v1/text-to-speech/") == true)
        XCTAssertTrue(request.url?.absoluteString.contains("output_format=pcm_24000") == true)
        let body = try XCTUnwrap(request.httpBody)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(obj["model_id"] as? String, "eleven_flash_v2_5")
        XCTAssertEqual(ATCVoiceMapping.elevenLabsVoiceID(for: "tower"), ATCVoiceMapping.elevenLabsVoiceID(for: "tower"))
        XCTAssertNotEqual(
            ATCVoiceMapping.elevenLabsVoiceID(for: "ground"),
            ATCVoiceMapping.elevenLabsVoiceID(for: "tower")
        )
    }

    func testTTSRouterFallsBackWhenProviderErrors() async {
        ProviderKeychain.save("el-key", slot: .elevenlabs)
        AIThirdPartyConsent.grantElevenLabs()
        MockATCURLProtocol.handler = { _ in
            (500, Data("nope".utf8), "text/plain")
        }
        let session = ATCURLSession.make(protocolClasses: [MockATCURLProtocol.self])
        let router = ATCTTSRouter(session: session)
        let audio = await router.synthesize(
            engine: .elevenLabs,
            text: "radar contact",
            facilityRole: "approach",
            pace: .normal,
            geminiQuality: .fast,
            elevenLabsQuality: .flash
        )
        XCTAssertNil(audio, "ElevenLabs errors must fall back to Apple on-device speech")

        let apple = await router.synthesize(
            engine: .appleOnDevice,
            text: "radar contact",
            facilityRole: "approach",
            pace: .normal,
            geminiQuality: .fast,
            elevenLabsQuality: .flash
        )
        XCTAssertNil(apple)
    }

    func testVoiceEngineDefaultIsAppleOnDevice() {
        XCTAssertEqual(ATCVoiceEngine.appleOnDevice.displayName.contains("Apple"), true)
        let stored = UserDefaults.standard.string(forKey: "atcVoiceEngine")
        if stored == nil {
            XCTAssertEqual(ATCEngine().aiVoiceEngine, .appleOnDevice)
        }
    }

    // MARK: - Guideline 5.1.2(i) consent

    func testConsentBlocksUntilGrantedAndResetsOnRevoke() async throws {
        XCTAssertFalse(AIThirdPartyConsent.hasConsented(.openai))
        let atc = ATCEngine()
        atc.aiProvider = .openai

        let blocked = Task { await atc.ensureProviderConsent(.openai) }
        try await waitForPendingConsent(atc, provider: .openai)
        XCTAssertEqual(atc.pendingAIConsentProvider, .openai)
        atc.resolveAIConsent(granted: false)
        let denied = await blocked.value
        XCTAssertFalse(denied)
        XCTAssertFalse(AIThirdPartyConsent.hasConsented(.openai))

        let allowedTask = Task { await atc.ensureProviderConsent(.openai) }
        try await waitForPendingConsent(atc, provider: .openai)
        atc.resolveAIConsent(granted: true)
        let allowed = await allowedTask.value
        XCTAssertTrue(allowed)
        XCTAssertTrue(AIThirdPartyConsent.hasConsented(.openai))

        // After consent, a later turn proceeds without prompting.
        let again = await atc.ensureProviderConsent(.openai)
        XCTAssertTrue(again)
        XCTAssertNil(atc.pendingAIConsentProvider)

        AIThirdPartyConsent.revoke(.openai)
        XCTAssertFalse(AIThirdPartyConsent.hasConsented(.openai))
        XCTAssertFalse(AIThirdPartyConsent.hasConsented(.gemini), "Consent is stored per provider")
    }

    func testConcurrentConsentWaitersShareOnePrompt() async throws {
        let atc = ATCEngine()
        let first = Task { await atc.ensureProviderConsent(.grok) }
        let second = Task { await atc.ensureProviderConsent(.grok) }
        try await waitForPendingConsent(atc, provider: .grok)
        atc.resolveAIConsent(granted: true)
        let firstGranted = await first.value
        let secondGranted = await second.value
        XCTAssertTrue(firstGranted)
        XCTAssertTrue(secondGranted)
        XCTAssertTrue(AIThirdPartyConsent.hasConsented(.grok))
    }

    func testSavingAndTestingAKeyDoesNotSwitchTheActiveProvider() {
        let atc = ATCEngine()
        atc.aiProvider = .gemini
        atc.saveProviderAPIKey("grok-test-key", provider: .grok)
        XCTAssertEqual(atc.aiProvider, .gemini)
        XCTAssertEqual(ProviderKeychain.load(.grok), "grok-test-key")
        atc.testProviderKey(.grok)
        XCTAssertEqual(atc.aiProvider, .gemini)
        atc.resolveAIConsent(granted: false)
    }

    func testSwitchingProviderUpdatesOfflineFallbackAndDropsLiveSession() {
        let atc = ATCEngine()
        ProviderKeychain.save("gem-key", slot: .gemini)
        atc.aiProvider = .gemini
        atc.refreshOnlineAIKeyState()
        atc.aiUsingOfflineFallback = false
        atc.aiProvider = .openai
        XCTAssertTrue(atc.aiUsingOfflineFallback)
        XCTAssertFalse(atc.liveSession.isConnected)
    }

    func testFreeFlightTurnUsesOfflineFallbackWhenConsentDenied() async throws {
        ProviderKeychain.save("oai-key", slot: .openai)
        let atc = ATCEngine()
        let link = makeBenchLink()
        atc.attach(link: link, navigator: Navigator(), simulator: FlightSimulator())
        atc.aiProvider = .openai
        atc.hasGeminiAPIKey = true
        atc.hasActiveProviderKey = true
        let flight = FiledIFRFlight(departure: "KGSP", destination: "KGMU", alternate: "", route: "Direct", cruiseAltitudeFt: 6000)
        atc.filedIFRFlight = flight
        atc.ifrDirector.startSession(flight: flight, book: makeBook(), link: link, navigator: nil)
        atc.ifrDirector.clearance.activeFacilityFreqKhz = 118800
        atc.ifrDirector.clearance.activeFacilityName = "GREER APP/DEP"
        atc.ifrDirector.clearance.activeFacilityRole = "approach"
        link.seedOfflineValues([
            .latitude: 34.89, .longitude: -82.22, .altitude: 5500, .groundSpeed: 110,
            .radioAltitude: 2000, .com1Active: 118800, .micSelect: 6,
        ])

        let turn = Task { await atc.sendFreeFlightTurn(pilotText: "Greer Approach, Cirrus 224SR, level 5500", triggerReason: "pilot_transmission") }
        let deadline = Date().addingTimeInterval(2)
        while atc.pendingAIConsentProvider != .openai && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(atc.pendingAIConsentProvider, .openai, "AI turn must wait for provider consent")
        atc.resolveAIConsent(granted: false)
        await turn.value
        XCTAssertTrue(atc.aiUsingOfflineFallback)
        XCTAssertFalse(AIThirdPartyConsent.hasConsented(.openai))
    }

    // MARK: - Fixtures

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

    private func waitForPendingConsent(_ atc: ATCEngine, provider: AIProviderID) async throws {
        let deadline = Date().addingTimeInterval(2)
        while atc.pendingAIConsentProvider != provider && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func sampleATCJSON(callsign: String) -> String {
        """
        {"shouldRespond":true,"stationName":"Greer Approach","facilityRole":"approach","spokenText":"\(callsign), Greer Approach, radar contact.","clearanceSegments":["\(callsign), Greer Approach, radar contact."],"maskInTranscript":false}
        """
    }
}
