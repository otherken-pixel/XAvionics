import Foundation
import AVFoundation
import QuartzCore
import Speech

/// Operating mode for XAvionics's ATC & Radio Coach.
enum ATCMode: String, CaseIterable, Identifiable, Codable {
    case scenarios = "Scenarios"
    case freeFlightAI = "AI IFR"

    var id: String { rawValue }
}

/// Free-Flight AI IFR Controller extension for `ATCEngine`.
/// Connects `IFRControllerDirector`, `GeminiATCClient`, `GeminiLiveATCSession`, and `VHFRadioAudioDSP`
/// to live X-Plane 12 or Offline Bench Mode with seamless offline fallback.
extension ATCEngine {

    // MARK: - API Key & Settings

    func refreshOnlineAIKeyState() {
        hasActiveProviderKey = ProviderKeychain.hasKey(aiProvider.keySlot)
        hasGeminiAPIKey = hasActiveProviderKey
        hasElevenLabsKey = ProviderKeychain.hasKey(.elevenlabs)
    }

    func saveProviderAPIKey(_ key: String, provider: AIProviderID) {
        ProviderKeychain.save(key, slot: provider.keySlot)
        refreshOnlineAIKeyState()
        aiTestStatus = nil
        guard provider == aiProvider else { return }
        if hasActiveProviderKey {
            aiUsingOfflineFallback = false
            atcMode = .freeFlightAI
            aiStatusLine = "\(aiProvider.displayName) Ready (\(aiPipelineMode.shortLabel))"
        } else {
            aiStatusLine = "No API Key · Offline IFR Fallback"
        }
    }

    func saveGeminiAPIKey(_ key: String) {
        saveProviderAPIKey(key, provider: .gemini)
        if aiProvider != .gemini {
            aiProvider = .gemini
            refreshOnlineAIKeyState()
        }
    }

    func clearProviderAPIKey(_ provider: AIProviderID) {
        ProviderKeychain.delete(provider.keySlot)
        refreshOnlineAIKeyState()
        aiTestStatus = nil
        if provider == aiProvider || provider == .gemini {
            disconnectAllRealtimeSessions()
        } else if provider == .grok {
            grokRealtimeSession.disconnect()
        } else if provider == .openai {
            openaiRealtimeSession.disconnect()
        }
        if !hasActiveProviderKey {
            aiUsingOfflineFallback = true
            aiStatusLine = "Offline IFR Fallback"
        }
    }

    func saveElevenLabsAPIKey(_ key: String) {
        ProviderKeychain.save(key, slot: .elevenlabs)
        refreshOnlineAIKeyState()
        aiTestStatus = nil
    }

    func clearElevenLabsAPIKey() {
        ProviderKeychain.delete(.elevenlabs)
        refreshOnlineAIKeyState()
        aiTestStatus = nil
    }

    func resolveAIConsent(granted: Bool) {
        if granted, let provider = pendingAIConsentProvider {
            AIThirdPartyConsent.grant(provider)
        }
        pendingAIConsentProvider = nil
        let waiters = aiConsentWaiters
        aiConsentWaiters.removeAll()
        for waiter in waiters {
            waiter.resume(returning: granted)
        }
    }

    func resolveElevenLabsConsent(granted: Bool) {
        if granted { AIThirdPartyConsent.grantElevenLabs() }
        pendingElevenLabsConsent = false
        let waiters = elevenLabsConsentWaiters
        elevenLabsConsentWaiters.removeAll()
        for waiter in waiters {
            waiter.resume(returning: granted)
        }
    }

    func ensureProviderConsent(_ provider: AIProviderID) async -> Bool {
        if AIThirdPartyConsent.hasConsented(provider) { return true }
        if let pending = pendingAIConsentProvider, pending != provider {
            _ = await withCheckedContinuation { continuation in
                aiConsentWaiters.append(continuation)
            }
            return await ensureProviderConsent(provider)
        }
        pendingAIConsentProvider = provider
        return await withCheckedContinuation { continuation in
            aiConsentWaiters.append(continuation)
        }
    }

    func ensureElevenLabsConsent() async -> Bool {
        if AIThirdPartyConsent.hasElevenLabsConsent() { return true }
        pendingElevenLabsConsent = true
        return await withCheckedContinuation { continuation in
            elevenLabsConsentWaiters.append(continuation)
        }
    }

    /// Prompts for consent before hybrid TTS sends controller text to a third party.
    func prepareHybridTTSConsent() async {
        switch aiVoiceEngine {
        case .appleOnDevice:
            return
        case .gemini:
            _ = await ensureProviderConsent(.gemini)
        case .openai:
            _ = await ensureProviderConsent(.openai)
        case .grok:
            _ = await ensureProviderConsent(.grok)
        case .elevenLabs:
            _ = await ensureElevenLabsConsent()
        }
    }

    /// Setup Radio Check: plays a VHF-filtered phrase on the selected TTS engine, then Apple speech if needed.
    func playSetupRadioCheck() async -> String {
        let phrase = "radio check, loud and clear"
        let wasMuted = CockpitAudio.shared.setupMuted
        CockpitAudio.shared.setupMuted = false
        defer { CockpitAudio.shared.setupMuted = wasMuted }
        await prepareHybridTTSConsent()
        if aiVoiceEngine != .appleOnDevice {
            if let wav = await atcTTSRouter.synthesize(
                engine: aiVoiceEngine,
                text: phrase,
                facilityRole: "tower",
                pace: controllerPace,
                geminiQuality: aiTTSQuality,
                elevenLabsQuality: elevenLabsQuality
            ) {
                CockpitAudio.shared.playRadioAudioData(wav, distanceFactor: 0.12)
                return "Radio check played on \(aiVoiceEngine.displayName)"
            }
        }
        CockpitAudio.shared.speakRadio(phrase)
        return "Radio check played on Apple On-Device"
    }

    /// Live diagnostic ping for the selected provider key. Gemini still checks TTS when that voice is selected.
    func testSelectedProviderKey() {
        testProviderKey(aiProvider)
    }

    func testProviderKey(_ provider: AIProviderID) {
        guard !aiIsTestingKey else { return }
        aiIsTestingKey = true
        aiTestStatus = "Testing \(provider.displayName) API key..."
        Task { @MainActor in
            defer { aiIsTestingKey = false }
            guard await ensureProviderConsent(provider) else {
                aiTestStatus = "✗ Consent required before contacting \(provider.displayName)"
                return
            }
            guard let key = ProviderKeychain.load(provider.keySlot), !key.isEmpty else {
                aiTestStatus = "✗ \(provider.displayName) API key not configured"
                return
            }
            do {
                let started = Date()
                try await atcProviderRouter.validateKey(key, provider: provider)
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                if provider == aiProvider {
                    aiUsingOfflineFallback = false
                }
                if provider == .gemini {
                    let res = try await geminiClient.testConnectionAndVoice(callsign: spokenCallsign, quality: aiTTSQuality)
                    if let wav = res.audioData {
                        CockpitAudio.shared.playRadioAudioData(wav, distanceFactor: 0.12)
                        aiTestStatus = "✓ Connected (\(res.latencyMs) ms · Gemini TTS OK): \"\(res.replyText)\""
                    } else {
                        CockpitAudio.shared.speakRadio(res.replyText)
                        aiTestStatus = "✓ Key valid (\(res.latencyMs) ms · System voice fallback): \"\(res.replyText)\""
                    }
                } else {
                    aiTestStatus = "✓ \(provider.displayName) key valid (\(ms) ms)"
                }
            } catch {
                aiTestStatus = "✗ \(error.localizedDescription)"
            }
        }
    }

    func testElevenLabsKey() {
        guard !aiIsTestingKey else { return }
        aiIsTestingKey = true
        aiTestStatus = "Testing ElevenLabs API key..."
        Task { @MainActor in
            defer { aiIsTestingKey = false }
            guard await ensureElevenLabsConsent() else {
                aiTestStatus = "✗ Consent required before contacting ElevenLabs"
                return
            }
            guard let key = ProviderKeychain.load(.elevenlabs), !key.isEmpty else {
                aiTestStatus = "✗ ElevenLabs API key not configured"
                return
            }
            do {
                try await ElevenLabsTTSClient.validateKey(key, session: ATCURLSession.make())
                aiTestStatus = "✓ ElevenLabs key valid"
            } catch {
                aiTestStatus = "✗ \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Flight Filing & Session Lifecycle

    /// Files an IFR flight plan (from GTN active plan or custom sheet) and initializes the AI IFR Director.
    func startFreeFlightIFR(flight: FiledIFRFlight) {
        Task { @MainActor in
            await ensureDatabasesLoaded()
            beginAISession()
            atcMode = .freeFlightAI
            filedIFRFlight = flight
            transcript.removeAll()
            aiLastResponse = nil
            aiLastSuggestion = nil
            aiLastAudioData = nil
            frequencyWarning = nil
            missionComplete = false
            freeFlightATISLoopCount = 0
            freeFlightATISConfirmed = false
            // Allow first ambient traffic callout within ~15s so the frequency feels alive right away
            lastPartyLineAt = Date().addingTimeInterval(-32)

            ifrDirector.startSession(flight: flight, book: book, link: link, navigator: navigator)
            ifrDirector.trainerWeather = link?.isBench == true ? simulator?.weather : nil
            activeIFRClearance = ifrDirector.clearance
            refreshOnlineAIKeyState()
            aiUsingOfflineFallback = !hasActiveProviderKey

            let freqStr = activeIFRClearance.activeFacilityFreqKhz > 0
                ? String(format: "%.3f", Double(activeIFRClearance.activeFacilityFreqKhz) / 1000.0)
                : "Unavailable"
            let modeLabel = hasActiveProviderKey ? "\(aiProvider.displayName) \(aiPipelineMode.shortLabel)" : "Offline IFR Fallback"
            aiStatusLine = "\(modeLabel) · \(activeIFRClearance.activeFacilityName) (\(freqStr))"

            appendLog(
                .coach,
                station: "AI IFR FILED",
                text: "Filed \(flight.departure) → \(flight.destination) via \(flight.route.isEmpty ? "Direct" : flight.route) at \(flight.cruiseAltitudeFt) ft (\(flight.equipmentSuffix)). Tune \(activeIFRClearance.activeFacilityName) \(freqStr) MHz (or ATIS) and press PTT.",
                badge: hasActiveProviderKey ? aiProvider.displayName.uppercased() : "OFFLINE"
            )

            // Real weather for ATIS and the runway in use; the monitor fetches it.
            lastMetarFetch = .distantPast

            if usesRealtimeVoice && ProviderKeychain.hasKey(aiProvider.keySlot) {
                await connectRealtimeSession()
            } else {
                disconnectAllRealtimeSessions()
            }

            refreshFreeFlightLiveChecks()
            broadcastATCSync()
        }
    }

    /// 1-tap filing directly from the currently loaded GTN 650Xi flight plan.
    func fileActiveGTNFlightPlan(flightRules: FlightRules = .ifr, cruiseAltitudeFt: Int = 6000, practiceLoop: Bool = false) {
        let dep = navigator?.plan.first?.ident ?? nearestAirportIdent() ?? "KUZA"
        let dst = practiceLoop ? dep : (navigator?.plan.last?.ident ?? dep)
        let routeIdents = navigator?.plan.map(\.ident) ?? []
        let route = routeIdents.count > 2 ? routeIdents.dropFirst().dropLast().joined(separator: " ") : "Direct"
        let flight = FiledIFRFlight(
            departure: dep,
            destination: dst,
            alternate: "",
            route: route,
            cruiseAltitudeFt: cruiseAltitudeFt,
            equipmentSuffix: "/G",
            practiceApproachLoop: practiceLoop,
            flightRules: flightRules
        )
        startFreeFlightIFR(flight: flight)
    }

    /// Whatever is still running for the previous flight is ignored from here on.
    func beginAISession() {
        aiSession += 1
        aiPendingTurns = 0
        aiLastTurn = nil
        liveReconnect?.cancel()
    }

    func endFreeFlightIFR() {
        beginAISession()
        cancelMicStart()
        _ = stopFreeFlightMicCapture()
        disconnectAllRealtimeSessions()
        if let flight = filedIFRFlight {
            let scores = ifrDirector.buildDebriefCategoryScores()
            let rbPct = scores.readbacksPct
            let devs = ifrDirector.altitudeDeviations + ifrDirector.headingDeviations + ifrDirector.squawkWarnings + ifrDirector.airspaceViolations.count
            let grade: String
            if let rbPct {
                if rbPct >= 90 && devs == 0 && ifrDirector.frequencyErrorsCount == 0 { grade = "A (Checkride Ready)" }
                else if rbPct >= 75 && devs <= 2 { grade = "B (Proficient)" }
                else { grade = "C (Review Debrief)" }
            } else if scores.frequencyUsePct != nil || scores.altitudeHeadingPct != nil || scores.airspacePct != nil || scores.phraseologyPct != nil {
                grade = devs == 0 && ifrDirector.frequencyErrorsCount == 0 ? "Completed (No readbacks graded)" : "Review Debrief (\(ifrDirector.debriefDeductions.count) deductions)"
            } else {
                grade = "Completed (Not graded)"
            }
            let rbHighlight = rbPct.map { "Readbacks verified: \(ifrDirector.readbacksAccurate)/\(ifrDirector.readbacksEvaluated) (\($0)%)" }
                ?? "Readbacks: Not graded"
            let report = MissionDebriefReport(
                scenarioTitle: "AI \(flight.flightRules == .ifr ? "IFR" : "VFR") · \(flight.routeBadge)",
                route: flight.route.isEmpty ? "Direct" : flight.route,
                completedAt: Date(),
                stepsCompleted: max(1, transcript.filter { $0.speaker == .pilot }.count),
                totalSteps: max(1, transcript.filter { $0.speaker == .pilot }.count),
                wrongFreqAttempts: ifrDirector.frequencyErrorsCount,
                readbackScorePct: rbPct,
                cockpitChecksPassed: liveChecks.filter(\.satisfied).count,
                cockpitChecksTotal: liveChecks.count,
                grade: grade,
                highlights: [
                    "Readbacks: \(DebriefCategoryScores.formatted(scores.readbacksPct))",
                    "Frequency Use: \(DebriefCategoryScores.formatted(scores.frequencyUsePct))",
                    "Altitude & Heading: \(DebriefCategoryScores.formatted(scores.altitudeHeadingPct))",
                    "Airspace: \(DebriefCategoryScores.formatted(scores.airspacePct))",
                    "Phraseology: \(DebriefCategoryScores.formatted(scores.phraseologyPct))",
                    rbHighlight
                ],
                categoryScores: scores,
                deductions: ifrDirector.debriefDeductions
            )
            debriefReports.insert(report, at: 0)
            var categoryScores: [String: Int] = [:]
            if let value = scores.readbacksPct { categoryScores["readbacks"] = value }
            if let value = scores.frequencyUsePct { categoryScores["frequencyUse"] = value }
            if let value = scores.altitudeHeadingPct { categoryScores["altitudeHeading"] = value }
            if let value = scores.airspacePct { categoryScores["airspace"] = value }
            if let value = scores.phraseologyPct { categoryScores["phraseology"] = value }
            recordCoachingSession(
                scenarioID: flight.routeBadge,
                kind: .debrief,
                grade: grade,
                overallScore: rbPct,
                categoryScores: categoryScores,
                readbackAccuracy: rbPct,
                mistakes: ifrDirector.debriefDeductions.map(\.pilotDid),
                title: report.scenarioTitle,
                route: report.route,
                stepsCompleted: report.stepsCompleted,
                totalSteps: report.totalSteps,
                wrongFreqAttempts: report.wrongFreqAttempts,
                cockpitChecksPassed: report.cockpitChecksPassed,
                cockpitChecksTotal: report.cockpitChecksTotal,
                highlights: report.highlights,
                deductions: report.deductions
            )
        }
        filedIFRFlight = nil
        aiStatusLine = "Idle"
        liveChecks = []
        CockpitAudio.shared.stopRadioSpeech()
        broadcastATCSync()
    }

    // MARK: - 1 Hz Free-Flight AI Monitor (Live X-Plane 12 & Offline Bench Mode)

    func tickFreeFlightAI() {
        guard let link, link.isLive, let flight = filedIFRFlight else { return }
        let v = link.values

        ifrDirector.trainerWeather = link.isBench ? simulator?.weather : nil
        if !link.isBench, Date().timeIntervalSince(lastMetarFetch) > 900 {
            lastMetarFetch = Date()
            Task { await fetchFreeFlightMetars(dep: flight.departure, dst: flight.destination) }
        }

        // 1. Live COM1/COM2 ATIS Monitoring (works independently on COM2 while flying on COM1!)
        checkFreeFlightATIS(values: v, flight: flight)

        // 2. Live Cockpit Checks from ActiveIFRClearance
        refreshFreeFlightLiveChecks()

        // 3. Closed-Loop Proactive Milestones & Compliance Deviations
        if proactiveHandoffsEnabled && !aiIsThinking && !isListeningMic && !CockpitAudio.shared.isRadioSpeaking {
            if let trigger = ifrDirector.evaluateProactiveTrigger(link: link, navigator: navigator, book: book) {
                Task { @MainActor in
                    await sendFreeFlightTurn(pilotText: nil, triggerReason: trigger)
                }
                return
            }
        }

        // 4. Ambient "Party-Line" Traffic Chatter (first callout ~15s after start, then every ~45s)
        if aiPartyLineEnabled && !aiIsThinking && !isListeningMic && !CockpitAudio.shared.isRadioSpeaking {
            let interval = Date().timeIntervalSince(lastPartyLineAt)
            if interval > 45 {
                lastPartyLineAt = Date()
                Task { @MainActor in await playAmbientPartyLineChatter(flight: flight) }
            }
        }
    }

    func refreshFreeFlightLiveChecks() {
        liveChecks = ifrDirector.buildLiveChecks(link: link, navigator: navigator)
    }

    // MARK: - Free-Flight PTT & Audio Capture (16 kHz PCM + Live 1 Streaming + On-Device Fallback)

    func beginFreeFlightPTT() {
        // Auto-file a quick local/GTN session if user presses PTT (e.g. Spacebar) before filing
        if filedIFRFlight == nil {
            let dep = navigator?.plan.first?.ident ?? nearestAirportIdent() ?? "KUZA"
            let dst = navigator?.plan.last?.ident ?? dep
            let flight = FiledIFRFlight(departure: dep, destination: dst, alternate: "", route: "Direct", cruiseAltitudeFt: 6000)
            filedIFRFlight = flight
            ifrDirector.startSession(flight: flight, book: book, link: link, navigator: navigator)
            activeIFRClearance = ifrDirector.clearance
            let freqStr = String(format: "%.3f", Double(activeIFRClearance.activeFacilityFreqKhz) / 1000.0)
            aiStatusLine = "Auto-tuned \(activeIFRClearance.activeFacilityName) (\(freqStr))"
        }
        guard let start = beginMicStart() else { return }
        CockpitAudio.shared.stopRadioSpeech()
        frequencyWarning = nil
        hasUnreadATC = false

        if usesRealtimeVoice, let realtime = activeRealtimeProvider, realtime.isConnected {
            guard AIThirdPartyConsent.hasConsented(aiProvider) else {
                disconnectAllRealtimeSessions()
                finishMicStart(start)
                return
            }
            let snap = ifrDirector.buildSnapshot(
                callsign: tailNumber, link: link, navigator: navigator,
                book: book, triggerReason: "pilot_transmission"
            )
            // Apply the exact same frequency check & two-state handoffs before realtime PTT (Spec 2.5)
            guard gateFrequencyForPilotTransmission(snapshot: snap, pilotText: nil) else {
                finishMicStart(start)
                return
            }
            if let snapJSON = try? String(data: JSONEncoder().encode(snap), encoding: .utf8) {
                realtime.sendSilentContext(snapJSON)
            }
            livePendingPCMChunks.removeAll(keepingCapacity: true)
            livePendingDelta = nil
            realtimeReplyBuffer.reset()
            realtimeTurnFinalized = false
            realtimeTurnAccepted = false
            realtimeAcceptedTranscript = nil
            realtime.beginPTT()
        }
        Task { @MainActor in
            await startFreeFlightMicCaptureAsync(start: start)
            finishMicStart(start)
        }
    }

    func endFreeFlightPTT() {
        if isStartingMic {
            // Let go before the microphone opened: nothing was said.
            cancelMicStart()
            if usesRealtimeVoice, let realtime = activeRealtimeProvider, realtime.isConnected { realtime.endPTT() }
            return
        }
        guard isListeningMic else { return }
        let (wavData, localTranscript) = stopFreeFlightMicCapture()

        if usesRealtimeVoice, let realtime = activeRealtimeProvider, realtime.isConnected {
            realtime.endPTT()
            return
        }

        Task { @MainActor in
            await handleRecordedFreeFlightPTT(wavData: wavData, fallbackTranscript: localTranscript)
        }
    }

    func toggleFreeFlightPTT() {
        if isListeningMic || isStartingMic {
            endFreeFlightPTT()
        } else {
            beginFreeFlightPTT()
        }
    }

    /// Sends a typed or quick-chip pilot transmission (e.g. "Say again", "Unable", or custom text).
    func sendFreeFlightTextCall(_ text: String) {
        guard filedIFRFlight != nil else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        CockpitAudio.shared.stopRadioSpeech()
        frequencyWarning = nil
        hasUnreadATC = false

        if usesRealtimeVoice, let realtime = activeRealtimeProvider, realtime.isConnected {
            let snap = ifrDirector.buildSnapshot(
                callsign: tailNumber, link: link, navigator: navigator,
                book: book, triggerReason: "pilot_transmission"
            )
            appendLog(.pilot, station: currentTxBadge(), text: trimmed, badge: "LIVE")
            guard gateFrequencyForPilotTransmission(snapshot: snap, pilotText: trimmed) else {
                broadcastATCSync()
                return
            }
            if let audit = ifrDirector.gradePendingReadback(pilotText: trimmed) {
                lastReadbackEvaluation = (audit.matchedItems, audit.missedItems)
                needsReadbackCorrection = audit.requiresCorrection
            }
            if let snapJSON = try? String(data: JSONEncoder().encode(snap), encoding: .utf8) {
                realtime.sendSilentContext(snapJSON)
            }
            livePendingPCMChunks.removeAll(keepingCapacity: true)
            livePendingDelta = nil
            realtimeReplyBuffer.reset()
            realtimeTurnFinalized = false
            realtimeTurnAccepted = false
            realtimeAcceptedTranscript = nil
            realtime.sendTextTurn(trimmed, immediate: true)
            broadcastATCSync()
            return
        }

        Task { @MainActor in
            await sendFreeFlightTurn(pilotText: trimmed, triggerReason: "pilot_transmission")
        }
    }

    func sayAgainFreeFlight(numbersOnly: Bool = false) {
        guard let last = aiLastResponse else { return }
        if numbersOnly, let nums = last.numbersSummary, !nums.isEmpty {
            appendLog(.atc, station: last.stationName, text: "(Numbers) \(nums)", badge: "NUMS", isMasked: copyByEarEnabled && last.maskInTranscript)
            speakFreeFlightText(nums, facilityRole: last.facilityRole, slower: true)
            return
        }
        if let audio = aiLastAudioData {
            CockpitAudio.shared.playRadioAudioData(audio, distanceFactor: 0.12)
        } else {
            speakFreeFlightText(last.spokenText, facilityRole: last.facilityRole, slower: false)
        }
    }

    // MARK: - Core Turn Execution (STT -> Gemini Helium -> Gemini TTS / Offline Fallback)

    private func handleRecordedFreeFlightPTT(wavData: Data?, fallbackTranscript: String) async {
        let session = aiSession
        aiPendingTurns += 1
        defer { if session == aiSession { aiPendingTurns -= 1 } }

        var pilotText = fallbackTranscript.trimmingCharacters(in: .whitespacesAndNewlines)

        // Prefer `gemini-transcribe-1` with dynamic aviation custom_vocabulary when Gemini is the selected provider
        if aiProvider == .gemini, ProviderKeychain.hasKey(.gemini), let wav = wavData, wav.count > 1600 {
            guard await ensureProviderConsent(.gemini) else {
                if pilotText.isEmpty {
                    aiStatusLine = "Consent required before sending audio to Gemini"
                    return
                }
                // Keep the on-device transcript and continue without sending audio.
                await sendFreeFlightTurn(pilotText: pilotText, triggerReason: "pilot_transmission")
                return
            }
            aiStatusLine = "Transcribing (Aviation STT)..."
            let vocab = ifrDirector.buildCustomVocabulary(callsign: tailNumber, navigator: navigator, book: book, link: link)
            do {
                let transcribed = try await geminiClient.transcribeAudio(wavData: wav, customVocabulary: vocab)
                if !transcribed.isEmpty {
                    pilotText = transcribed
                }
            } catch {
                // Fall back seamlessly to on-device Apple SFSpeechRecognizer transcript
                if pilotText.isEmpty {
                    frequencyWarning = "STT fallback: \(error.localizedDescription)"
                }
            }
        }

        guard session == aiSession else { return }
        guard !pilotText.isEmpty else {
            aiStatusLine = "Didn't catch audio — hold PTT and speak clearly"
            return
        }

        await sendFreeFlightTurn(pilotText: pilotText, triggerReason: "pilot_transmission")
    }

    /// One controller turn at a time: two at once would each miss the other's clearance.
    func sendFreeFlightTurn(pilotText: String?, triggerReason: String) async {
        guard filedIFRFlight != nil else { return }
        let session = aiSession
        let previous = aiLastTurn
        aiPendingTurns += 1
        let turn = Task { @MainActor in
            await previous?.value
            guard session == aiSession else { return }
            await performFreeFlightTurn(pilotText: pilotText, triggerReason: triggerReason, session: session)
            if session == aiSession { aiPendingTurns -= 1 }
        }
        aiLastTurn = turn
        await turn.value
    }

    private func performFreeFlightTurn(pilotText: String?, triggerReason: String, session: Int) async {
        guard filedIFRFlight != nil else { return }

        if let pilotText, !pilotText.isEmpty {
            appendLog(.pilot, station: currentTxBadge(), text: pilotText, badge: "TX")
        }

        let snapshot = ifrDirector.buildSnapshot(
            callsign: tailNumber,
            link: link,
            navigator: navigator,
            book: book,
            triggerReason: triggerReason
        )

        // Enforce real COM1/COM2 frequency tuning, CTAF silence, and two-state handoffs (Spec 1.3 & 1.5)
        if triggerReason == "pilot_transmission" {
            guard gateFrequencyForPilotTransmission(snapshot: snapshot, pilotText: pilotText) else {
                return
            }
        }

        let response: GeminiATCResponse
        if hasGeminiAPIKey {
            guard await ensureProviderConsent(aiProvider) else {
                aiUsingOfflineFallback = true
                frequencyWarning = "AI ATC needs consent before sending flight data to \(aiProvider.displayName). Offline fallback is active."
                response = ifrDirector.offlineFallbackResponse(snapshot: snapshot, pilotText: pilotText, coachMode: coachMode)
                // Continue through apply/speak using the offline reply.
                await finishFreeFlightTurn(response: response, pilotText: pilotText, session: session)
                return
            }
            guard let apiKey = ProviderKeychain.load(aiProvider.keySlot), !apiKey.isEmpty else {
                aiUsingOfflineFallback = true
                response = ifrDirector.offlineFallbackResponse(snapshot: snapshot, pilotText: pilotText, coachMode: coachMode)
                await finishFreeFlightTurn(response: response, pilotText: pilotText, session: session)
                return
            }
            aiStatusLine = "\(activeIFRClearance.activeFacilityName) thinking..."
            let history = transcript.suffix(12).map { "\($0.speaker == .pilot ? "PILOT" : "ATC"): \($0.text)" }
            let provider = aiProvider
            let previousId = ifrDirector.previousInteractionId
            response = await resolveValidatedControllerTurn(
                snapshot: snapshot,
                pilotText: pilotText,
                session: session
            ) { [atcProviderRouter, coachMode] snap, text, rejectionReason in
                return try await atcProviderRouter.controllerTurn(
                    provider: provider,
                    snapshot: snap,
                    pilotText: text,
                    history: history,
                    rejectionReason: rejectionReason,
                    apiKey: apiKey,
                    coachMode: coachMode,
                    previousInteractionId: previousId
                )
            }
            guard session == aiSession else { return }
        } else {
            aiUsingOfflineFallback = true
            response = ifrDirector.offlineFallbackResponse(snapshot: snapshot, pilotText: pilotText, coachMode: coachMode)
        }

        await finishFreeFlightTurn(response: response, pilotText: pilotText, session: session)
    }

    private func finishFreeFlightTurn(response: GeminiATCResponse, pilotText: String?, session: Int) async {

        guard response.shouldRespond, !response.spokenText.isEmpty else {
            aiStatusLine = "Standby (\(activeIFRClearance.activeFacilityName))"
            return
        }

        ifrDirector.apply(response, pilotText: pilotText)
        activeIFRClearance = ifrDirector.clearance
        aiLastResponse = response
        aiLastSuggestion = (coachMode == .checkride) ? nil : response.pilotSuggestion

        if let audit = response.readbackAudit, !audit.expectedItems.isEmpty {
            lastReadbackEvaluation = (audit.matchedItems, audit.missedItems)
            needsReadbackCorrection = audit.requiresCorrection
        } else {
            needsReadbackCorrection = false
        }

        let badge: String? = {
            if response.readbackAudit?.requiresCorrection == true { return "CORRECTION" }
            if response.handoff != nil { return "HANDOFF" }
            if response.maskInTranscript { return "CLEARANCE" }
            return aiUsingOfflineFallback ? "OFFLINE" : "ATC"
        }()

        appendLog(
            .atc,
            station: response.stationName,
            text: response.spokenText,
            badge: badge,
            isMasked: copyByEarEnabled && response.maskInTranscript
        )

        if autoPauseWhileCopying && response.maskInTranscript && link?.isBench == true {
            simulator?.isPaused = true
        }

        let displayFreq = activeIFRClearance.pendingHandoff?.frequencyKhz ?? activeIFRClearance.activeFacilityFreqKhz
        let displayName = activeIFRClearance.pendingHandoff?.stationName ?? activeIFRClearance.activeFacilityName
        let freqStr = displayFreq > 0 ? String(format: "%.3f", Double(displayFreq) / 1000.0) : "---"
        aiStatusLine = activeIFRClearance.handoffState == .issued
            ? "Switch → \(displayName) · \(freqStr)"
            : "\(displayName) · \(freqStr)"
        refreshFreeFlightLiveChecks()
        broadcastATCSync()

        // Speak via Gemini 3.8 TTS through VHF AM DSP (or AVSpeechSynthesizer offline)
        await synthesizeAndPlayControllerAudio(response, session: session)
    }

    /// Shared frequency gate & two-state handoff handler used by Precision IFR, Offline, and Live 1 (Spec 1.3, 1.5, 2.5).
    /// Returns `true` if a controller may respond; `false` on ATIS, CTAF/UNICOM, or unmonitored frequency.
    func gateFrequencyForPilotTransmission(snapshot: IFRWorldSnapshot, pilotText: String?) -> Bool {
        let activeTx = snapshot.radios.activeTxKhz
        if let low = pilotText?.lowercased(),
           (low.contains("information ") || low.contains("with information") || low.contains("have information") || low.contains("atis")) {
            freeFlightATISConfirmed = true
        }

        // 1. Completing a pending handoff when pilot tunes the new frequency
        if ifrDirector.completeHandoffIfTuned(activeTxKhz: activeTx) {
            ifrDirector.recordFrequencyCheck(passed: true)
            activeIFRClearance = ifrDirector.clearance
            if activeIFRClearance.activeFacilityRole == "ctaf" {
                let freqStr = String(format: "%.3f", Double(activeTx) / 1000.0)
                aiStatusLine = "CTAF \(freqStr) · Advisory Only (No ATC)"
                refreshFreeFlightLiveChecks()
                broadcastATCSync()
                return false
            }
            return true
        }

        // Prefer an active ATC facility over a shared part-time CTAF/UNICOM on the same frequency (e.g. KGSP 120.100)
        let matchedFacility = snapshot.nearbyFacilities.first(where: {
            abs($0.frequencyKhz - activeTx) < 6 && $0.role != "ctaf" && $0.role != "atis"
        }) ?? snapshot.nearbyFacilities.first(where: { abs($0.frequencyKhz - activeTx) < 6 })

        if let tunedFacility = matchedFacility {
            if tunedFacility.role == "atis" {
                let expectedStr = String(format: "%.3f", Double(activeIFRClearance.activeFacilityFreqKhz) / 1000.0)
                ifrDirector.recordFrequencyCheck(
                    passed: false,
                    atcSaid: "Active facility: \(activeIFRClearance.activeFacilityName) \(expectedStr)",
                    pilotDid: "Transmitted on ATIS (\(String(format: "%.3f", Double(activeTx) / 1000.0)))",
                    correctResponse: "Tune \(activeIFRClearance.activeFacilityName) on \(expectedStr) MHz"
                )
                frequencyWarning = "You are transmitting on ATIS (receive-only). Tune \(activeIFRClearance.activeFacilityName) on \(expectedStr) MHz to talk."
                aiStatusLine = "ATIS is receive-only · Tune \(expectedStr)"
                broadcastATCSync()
                return false
            }
            if tunedFacility.role == "ctaf" {
                let freqStr = String(format: "%.3f", Double(activeTx) / 1000.0)
                ifrDirector.recordFrequencyCheck(passed: true)
                if let spoken = pilotText, !spoken.isEmpty {
                    let aptName = book.entries[tunedFacility.airport]?.name ?? tunedFacility.airport
                    let grade = CTAFCallGrader.grade(
                        spoken: spoken,
                        airportName: aptName,
                        airportIdent: tunedFacility.airport
                    )
                    ifrDirector.recordCTAFGrade(grade, spoken: spoken, airportName: aptName)
                    if !grade.passed && coachMode != .checkride {
                        appendLog(
                            .coach,
                            station: "CTAF COACH",
                            text: "CTAF call \(grade.scorePct)% — missing: \(grade.missedElements.joined(separator: ", ")).",
                            badge: "CTAF"
                        )
                    }
                }
                aiStatusLine = "\(tunedFacility.name) (\(freqStr)) · CTAF/UNICOM (No ATC)"
                broadcastATCSync()
                return false
            }
            // Keep pending handoff intact if pilot is reading back on the old frequency
            let onOldFreq = activeIFRClearance.activeFacilityFreqKhz > 0
                && abs(activeTx - activeIFRClearance.activeFacilityFreqKhz) < 6
            if !onOldFreq {
                ifrDirector.clearance.activeFacilityName = tunedFacility.name
                ifrDirector.clearance.activeFacilityFreqKhz = tunedFacility.frequencyKhz
                ifrDirector.clearance.activeFacilityRole = tunedFacility.role
                ifrDirector.clearExpectedReadbacks()
                activeIFRClearance = ifrDirector.clearance
            }
            ifrDirector.recordFrequencyCheck(passed: true)
            return true
        }

        if activeIFRClearance.activeFacilityFreqKhz > 0 && abs(activeTx - activeIFRClearance.activeFacilityFreqKhz) >= 6 {
            let targetFreq = activeIFRClearance.pendingHandoff?.frequencyKhz ?? activeIFRClearance.activeFacilityFreqKhz
            let targetName = activeIFRClearance.pendingHandoff?.stationName ?? activeIFRClearance.activeFacilityName
            let expectedStr = String(format: "%.3f", Double(targetFreq) / 1000.0)
            let curStr = String(format: "%.3f", Double(activeTx) / 1000.0)
            ifrDirector.recordFrequencyCheck(
                passed: false,
                atcSaid: "Expected facility: \(targetName) on \(expectedStr)",
                pilotDid: "Transmitted on unmonitored frequency \(curStr)",
                correctResponse: "Tune \(targetName) on \(expectedStr) MHz"
            )
            if coachMode != .checkride {
                frequencyWarning = "No response on \(curStr) — tune \(targetName) on \(expectedStr)."
            }
            aiStatusLine = "No reply (check frequency)"
            broadcastATCSync()
            return false
        }
        ifrDirector.recordFrequencyCheck(passed: true)
        return true
    }

    /// Runs `onlineResponder`, validates with `ATCReplyValidator`, retries ONCE with the rejection reason on failure,
    /// logs every rejection, and falls back to the deterministic offline reply if still invalid (Spec 2.3).
    func resolveValidatedControllerTurn(
        snapshot: IFRWorldSnapshot,
        pilotText: String?,
        session: Int,
        onlineResponder: @escaping (IFRWorldSnapshot, String?, String?) async throws -> (GeminiATCResponse, String?)
    ) async -> GeminiATCResponse {
        var lastRejectionReason: String? = nil
        for attempt in 1...2 {
            do {
                let (candidate, newId) = try await onlineResponder(snapshot, pilotText, lastRejectionReason)
                guard session == aiSession else { return candidate }
                let check = ATCReplyValidator.validate(response: candidate, snapshot: snapshot)
                if check.isValid {
                    ifrDirector.previousInteractionId = newId ?? ifrDirector.previousInteractionId
                    aiUsingOfflineFallback = false
                    return candidate
                }
                let record = RejectedReplyRecord(
                    timestamp: Date(),
                    attempt: attempt,
                    spokenText: candidate.spokenText,
                    reasons: check.reasons
                )
                ifrDirector.recordRejection(record)
                let joined = check.reasons.joined(separator: " ")
                Log.ai.warning("ATC reply rejected (attempt \(attempt)): \(joined, privacy: .public)")
                lastRejectionReason = joined
            } catch {
                guard session == aiSession else {
                    return ifrDirector.offlineFallbackResponse(snapshot: snapshot, pilotText: pilotText, coachMode: coachMode)
                }
                Log.ai.error("Controller turn failed: \(error.localizedDescription, privacy: .public)")
                aiUsingOfflineFallback = true
                frequencyWarning = "Gemini offline fallback: \(error.localizedDescription)"
                return ifrDirector.offlineFallbackResponse(snapshot: snapshot, pilotText: pilotText, coachMode: coachMode)
            }
        }
        // Retry also failed validation -> use safe deterministic offline wording (Spec 2.3)
        aiUsingOfflineFallback = true
        return ifrDirector.offlineFallbackResponse(snapshot: snapshot, pilotText: pilotText, coachMode: coachMode)
    }

    private func synthesizeAndPlayControllerAudio(_ response: GeminiATCResponse, session: Int) async {
        let distanceFactor: Float = {
            guard let dist = navigator?.guidance?.distance else { return 0.12 }
            return Float(min(0.85, max(0.08, dist / 90.0)))
        }()

        if aiVoiceEngine != .appleOnDevice {
            await prepareHybridTTSConsent()
            if let wav = await atcTTSRouter.synthesize(
                engine: aiVoiceEngine,
                text: response.spokenText,
                facilityRole: response.facilityRole,
                pace: controllerPace,
                geminiQuality: aiTTSQuality,
                elevenLabsQuality: elevenLabsQuality
            ) {
                guard session == aiSession else { return }
                aiLastAudioData = wav
                // The pilot started to talk: the reply stays readable, and Say Again plays it.
                guard !isListeningMic, !isStartingMic else { return }
                CockpitAudio.shared.playRadioAudioData(wav, distanceFactor: distanceFactor)
                return
            }
        }

        guard session == aiSession else { return }
        aiLastAudioData = nil
        guard !isListeningMic, !isStartingMic else { return }
        let rawSegs = response.clearanceSegments.isEmpty ? [response.spokenText] : response.clearanceSegments
        let segs = rawSegs.map { ATCSpeechFormatter.formatForSpeech($0) }
        CockpitAudio.shared.speakRadioSegments(
            segs,
            pitch: 1.0,
            rate: controllerPace.speechRate,
            pauseSeconds: controllerPace.segmentPauseSeconds
        )
    }

    private func speakFreeFlightText(_ text: String, facilityRole: String, slower: Bool) {
        let session = aiSession
        Task { @MainActor in
            if aiVoiceEngine != .appleOnDevice {
                await prepareHybridTTSConsent()
                if let wav = await atcTTSRouter.synthesize(
                    engine: aiVoiceEngine,
                    text: text,
                    facilityRole: facilityRole,
                    pace: slower ? .slow : controllerPace,
                    geminiQuality: aiTTSQuality,
                    elevenLabsQuality: elevenLabsQuality
                ) {
                    guard session == aiSession, !isListeningMic, !isStartingMic else { return }
                    CockpitAudio.shared.playRadioAudioData(wav, distanceFactor: 0.12)
                    return
                }
            }
            guard session == aiSession, !isListeningMic, !isStartingMic else { return }
            let formatted = ATCSpeechFormatter.formatForSpeech(text)
            CockpitAudio.shared.speakRadio(formatted, pitch: 1.0, rate: slower ? ControllerPace.slow.speechRate : controllerPace.speechRate)
        }
    }

    // MARK: - Realtime Voice Connection (Gemini Live / Grok / OpenAI)

    func connectGeminiLiveSession() async {
        await connectRealtimeSession()
    }

    func connectRealtimeSession() async {
        guard usesRealtimeVoice, filedIFRFlight != nil else { return }
        realtimeConnectGeneration += 1
        let connectAttempt = realtimeConnectGeneration
        let provider = aiProvider
        let session = aiSession
        guard ProviderKeychain.hasKey(provider.keySlot) else {
            aiStatusLine = "\(provider.displayName) API key not configured"
            return
        }
        // Guideline 5.1.2(i): consent before any realtime WebSocket leaves the device.
        guard await ensureProviderConsent(provider) else {
            aiStatusLine = "Consent required before \(provider.displayName) realtime voice"
            return
        }
        // Consent can take arbitrarily long; re-check the live session before opening a socket.
        guard connectAttempt == realtimeConnectGeneration,
              session == aiSession,
              filedIFRFlight != nil,
              usesRealtimeVoice,
              aiProvider == provider,
              ProviderKeychain.hasKey(provider.keySlot),
              AIThirdPartyConsent.hasConsented(provider) else { return }
        guard ATCRealtimeConnectGate.canOpenSocket(
            provider: provider,
            hasKey: true,
            hasConsent: AIThirdPartyConsent.hasConsented(provider)
        ) else { return }
        guard let apiKey = ProviderKeychain.load(provider.keySlot), !apiKey.isEmpty else { return }
        guard let realtime = activeRealtimeProvider, realtime.id == provider else { return }

        let snap = ifrDirector.buildSnapshot(
            callsign: tailNumber,
            link: link,
            navigator: navigator,
            book: book,
            triggerReason: "session_init"
        )
        let snapJSON = (try? String(data: JSONEncoder().encode(snap), encoding: .utf8)) ?? "{}"
        bindRealtimeCallbacks(realtime)
        if provider == .openai {
            openaiRealtimeSession.selectModel(openaiRealtimeModel)
        }
        do {
            if provider == .gemini {
                let voice = GeminiATCClient.voiceName(for: activeIFRClearance.activeFacilityRole)
                try await liveSession.connect(
                    voice: voice,
                    systemInstruction: GeminiATCClient.ifrSystemInstruction(coachMode: coachMode),
                    initialSnapshotJSON: snapJSON,
                    apiKey: apiKey
                )
            } else {
                try await realtime.connect(
                    apiKey: apiKey,
                    systemInstruction: GeminiATCClient.ifrSystemInstruction(coachMode: coachMode),
                    snapshotJSON: snapJSON
                )
            }
            guard connectAttempt == realtimeConnectGeneration,
                  session == aiSession,
                  filedIFRFlight != nil,
                  usesRealtimeVoice,
                  aiProvider == provider,
                  AIThirdPartyConsent.hasConsented(provider) else {
                if connectAttempt == realtimeConnectGeneration {
                    disconnectAllRealtimeSessions()
                }
                return
            }
            aiStatusLine = "\(provider.displayName) Realtime Ready · \(activeIFRClearance.activeFacilityName)"
        } catch {
            guard connectAttempt == realtimeConnectGeneration else { return }
            guard session == aiSession, !(error is CancellationError) else { return }
            if liveReconnect != nil { return }
            frequencyWarning = "\(provider.displayName) realtime failed (\(error.localizedDescription)) — using Hybrid PTT pipeline."
            aiPipelineMode = .structured
        }
    }

    private func bindRealtimeCallbacks(_ realtime: any ATCRealtimeProvider) {
        realtime.onUserTranscript = { [weak self] text in
            guard let self, !text.isEmpty else { return }
            self.appendLog(.pilot, station: self.currentTxBadge(), text: text, badge: "LIVE")
            if let audit = self.ifrDirector.gradePendingReadback(pilotText: text) {
                self.lastReadbackEvaluation = (audit.matchedItems, audit.missedItems)
                self.needsReadbackCorrection = audit.requiresCorrection
            }
            self.broadcastATCSync()
        }
        realtime.onAudioPCM = { [weak self] pcm in
            // Buffer realtime audio until transcript passes ATCReplyValidator (Spec 2.5).
            self?.realtimeReplyBuffer.appendAudio(pcm)
            self?.livePendingPCMChunks.append(pcm)
        }
        realtime.onClearanceUpdate = { [weak self] delta in
            guard let self else { return }
            if self.realtimeTurnFinalized {
                // Late commit_clearance after the spoken turn: apply only if that turn was accepted
                // and the delta still passes ATCReplyValidator.
                if self.realtimeTurnAccepted {
                    self.applyValidatedLateClearance(delta)
                }
                return
            }
            self.realtimeReplyBuffer.holdClearance(delta)
            self.livePendingDelta = delta
        }
        realtime.onModelTranscript = { [weak self] text, isFinal in
            guard let self, isFinal, !text.isEmpty else { return }
            self.finishRealtimeControllerTurn(transcript: text)
        }
        realtime.onError = { error in
            Log.ai.error("Realtime session error: \(error.localizedDescription, privacy: .public)")
        }
        liveSession.onTurnIdle = nil
        liveSession.onConnectionLost = { [weak self] in self?.reconnectLiveSession() }
        grokRealtimeSession.onConnectionLost = { [weak self] in self?.reconnectLiveSession() }
        openaiRealtimeSession.onConnectionLost = { [weak self] in self?.reconnectLiveSession() }
    }

    /// Applies a validated realtime reply, or falls back to the deterministic offline director.
    func finishRealtimeControllerTurn(transcript: String) {
        let currentSnap = ifrDirector.buildSnapshot(
            callsign: tailNumber, link: link, navigator: navigator,
            book: book, triggerReason: "live_validation"
        )
        if livePendingDelta != nil, realtimeReplyBuffer.pendingDelta == nil {
            realtimeReplyBuffer.holdClearance(livePendingDelta!)
        }
        if realtimeReplyBuffer.pcmChunks.isEmpty {
            for chunk in livePendingPCMChunks {
                realtimeReplyBuffer.appendAudio(chunk)
            }
        }
        let decision = realtimeReplyBuffer.evaluate(
            transcript: transcript,
            snapshot: currentSnap,
            stationName: activeIFRClearance.activeFacilityName,
            facilityRole: activeIFRClearance.activeFacilityRole
        )
        livePendingPCMChunks.removeAll(keepingCapacity: true)
        livePendingDelta = nil
        realtimeTurnFinalized = true
        realtimeTurnAccepted = decision.accepted
        realtimeAcceptedTranscript = decision.accepted ? transcript : nil

        if decision.accepted {
            ifrDirector.apply(decision.candidate)
            activeIFRClearance = ifrDirector.clearance
            appendLog(
                .atc,
                station: decision.candidate.stationName,
                text: transcript,
                badge: "LIVE",
                isMasked: copyByEarEnabled && decision.candidate.maskInTranscript
            )
            for chunk in decision.audioToPlay {
                CockpitAudio.shared.enqueueLiveRadioPCM(chunk, distanceFactor: 0.10)
            }
        } else {
            ifrDirector.recordRejection(RejectedReplyRecord(
                timestamp: Date(), attempt: 1, spokenText: transcript, reasons: decision.reasons
            ))
            Log.ai.warning("Realtime reply rejected: \(decision.reasons.joined(separator: " "), privacy: .public)")
            let safe = ifrDirector.offlineFallbackResponse(snapshot: currentSnap, pilotText: nil, coachMode: coachMode)
            ifrDirector.apply(safe)
            activeIFRClearance = ifrDirector.clearance
            appendLog(
                .atc,
                station: safe.stationName,
                text: safe.spokenText,
                badge: "OFFLINE",
                isMasked: copyByEarEnabled && safe.maskInTranscript
            )
            speakFreeFlightText(safe.spokenText, facilityRole: safe.facilityRole, slower: false)
        }
        refreshFreeFlightLiveChecks()
        broadcastATCSync()
    }

    /// Late `commit_clearance` updates must pass the same reply validator used for in-turn deltas.
    func applyValidatedLateClearance(_ delta: ActiveClearanceDelta) {
        let transcript = (realtimeAcceptedTranscript ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !transcript.isEmpty else { return }
        let snapshot = ifrDirector.buildSnapshot(
            callsign: tailNumber,
            link: link,
            navigator: navigator,
            book: book,
            triggerReason: "late_clearance_validation"
        )
        let candidate = GeminiATCResponse(
            shouldRespond: true,
            stationName: activeIFRClearance.activeFacilityName,
            facilityRole: activeIFRClearance.activeFacilityRole,
            spokenText: transcript,
            clearanceSegments: [transcript],
            numbersSummary: nil,
            maskInTranscript: true,
            updatedClearance: delta,
            handoff: nil,
            readbackAudit: nil,
            pilotSuggestion: nil
        )
        let check = ATCReplyValidator.validate(response: candidate, snapshot: snapshot)
        guard check.isValid else {
            ifrDirector.recordRejection(RejectedReplyRecord(
                timestamp: Date(),
                attempt: 1,
                spokenText: transcript,
                reasons: check.reasons
            ))
            Log.ai.warning("Late realtime clearance rejected: \(check.reasons.joined(separator: " "), privacy: .public)")
            return
        }
        ifrDirector.applyClearanceDelta(delta)
        activeIFRClearance = ifrDirector.clearance
        refreshFreeFlightLiveChecks()
        broadcastATCSync()
    }

    /// A dropped session starts again with the current clearance. Meanwhile, and when it does not come
    /// back, push-to-talk uses the Hybrid PTT pipeline.
    private func reconnectLiveSession() {
        guard usesRealtimeVoice, filedIFRFlight != nil, liveReconnect == nil else { return }
        let session = aiSession
        aiStatusLine = "\(aiProvider.displayName) realtime lost · reconnecting"
        liveReconnect = Task { @MainActor in
            defer { liveReconnect = nil }
            Log.ai.notice("Realtime session lost, reconnecting")
            for delay in [1, 3, 8] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, session == aiSession, usesRealtimeVoice else { return }
                await connectRealtimeSession()
                if isRealtimeSessionConnected { return }
            }
            guard session == aiSession else { return }
            frequencyWarning = "\(aiProvider.displayName) realtime did not come back — using Hybrid PTT pipeline."
            aiPipelineMode = .structured
        }
    }

    // MARK: - Dual-Radio ATIS & Ambient Party-Line Chatter

    private func checkFreeFlightATIS(values: [DataRef: Double], flight: FiledIFRFlight) {
        let depAtis = IFRControllerDirector.facilities(for: flight.departure, book: book).first(where: { $0.role == "atis" })
        let dstAtis = IFRControllerDirector.facilities(for: flight.destination, book: book).first(where: { $0.role == "atis" })

        var matched: (ident: String, letter: String)? = nil
        if let d = depAtis, isListeningTo(frequencyKhz: d.frequencyKhz, values: values) {
            matched = (flight.departure, ifrDirector.depAtisLetter)
        } else if let a = dstAtis, isListeningTo(frequencyKhz: a.frequencyKhz, values: values) {
            matched = (flight.destination, ifrDirector.dstAtisLetter)
        }

        if let m = matched {
            let station = "\(m.ident) ATIS · Info \(m.letter)"
            if activeATISStation != station {
                // Another station, or tuned again: the pilot wants to hear it.
                activeATISStation = station
                freeFlightATISLoopCount = 0
                freeFlightATISConfirmed = false
            }
            // Cap automatic ATIS broadcast to 2 loops per tuning and stop immediately once pilot confirms ATIS
            if !freeFlightATISConfirmed && freeFlightATISLoopCount < 2 &&
               !CockpitAudio.shared.isRadioSpeaking && Date().timeIntervalSince(lastFreeFlightATISAt) > 28 && !isListeningMic {
                lastFreeFlightATISAt = Date()
                freeFlightATISLoopCount += 1
                let weather = ifrDirector.weather(at: m.ident, values: values, variation: navigator?.variation ?? 0)
                let runway = book.entries[m.ident]?.runways.isEmpty == false
                    ? ifrDirector.runway(at: m.ident, weather: weather, book: book) : nil
                let text = weather.atisText(ident: m.ident, letter: m.letter, runway: runway)
                appendLog(.atis, station: "\(m.ident) ATIS", text: text, badge: "INFO \(m.letter.prefix(1))")
                speakFreeFlightText(text, facilityRole: "atis", slower: false)
            }
        } else if activeATISStation != nil {
            activeATISStation = nil
        }
    }

    private func playAmbientPartyLineChatter(flight: FiledIFRFlight) async {
        // Never play ATC party-line chatter on CTAF/ATIS or when no active controller frequency is tuned
        let role = activeIFRClearance.activeFacilityRole
        guard role != "ctaf" && role != "atis" && activeIFRClearance.activeFacilityFreqKhz > 0 else { return }
        let session = aiSession
        let trafficList = Array((link?.traffic ?? [:]).values).filter(\.isThere)
        let station = activeIFRClearance.activeFacilityName
        let rwy = activeIFRClearance.clearedRunway
            ?? ifrDirector.runway(at: flight.destination, weather: ifrDirector.weather(at: flight.destination, values: link?.values ?? [:], variation: navigator?.variation ?? 0), book: book)
            ?? ""

        var line: String? = nil
        if aiProvider == .gemini, ProviderKeychain.hasKey(.gemini), !aiUsingOfflineFallback,
           AIThirdPartyConsent.hasConsented(.gemini) {
            line = try? await geminiClient.generateAmbientChatterLine(
                stationName: station,
                airportIdent: flight.destination,
                activeRunway: rwy,
                trafficCount: trafficList.count
            )
        }
        let candidate = line ?? Self.groundedPartyLineCallout(
            station: station,
            role: role,
            airport: flight.destination,
            runway: rwy,
            traffic: trafficList,
            ownClearance: activeIFRClearance,
            ownCallsign: tailNumber
        )
        // Guard: party-line chatter must NEVER address the pilot's callsign or contradict active runway/clearance (Spec Phase 5)
        guard let spoken = Self.validatePartyLine(candidate, ownCallsign: tailNumber, ownClearance: activeIFRClearance) else {
            return
        }
        guard session == aiSession, !isListeningMic, !isStartingMic, !CockpitAudio.shared.isRadioSpeaking else { return }

        appendLog(.coach, station: "TRAFFIC · \(station)", text: spoken, badge: "PARTY-LINE")

        var wav: Data?
        if aiVoiceEngine != .appleOnDevice {
            await prepareHybridTTSConsent()
            wav = await atcTTSRouter.synthesize(
                engine: aiVoiceEngine,
                text: spoken,
                facilityRole: activeIFRClearance.activeFacilityRole,
                pace: .brisk,
                geminiQuality: .fast,
                elevenLabsQuality: elevenLabsQuality
            )
            guard session == aiSession, !isListeningMic, !isStartingMic, !aiIsThinking else { return }
        }
        if let wav {
            CockpitAudio.shared.playRadioAudioData(wav, distanceFactor: 0.45, volume: 0.48, interrupt: false)
        } else {
            let formatted = ATCSpeechFormatter.formatForSpeech(spoken)
            CockpitAudio.shared.speakRadio(formatted, pitch: 0.94, rate: ControllerPace.brisk.speechRate, interrupt: false)
        }
    }

    /// Generates a party-line transmission grounded in real traffic, current facility role, and active runway (Spec Phase 5).
    static func groundedPartyLineCallout(
        station: String,
        role: String,
        airport: String,
        runway: String,
        traffic: [Target],
        ownClearance: ClearanceState,
        ownCallsign: String
    ) -> String {
        let rwyDisplay = runway.isEmpty ? nil : ReadbackItem.displayRunway(runway)
        let trafficAlt = traffic.first.map { max(2000, Int((($0.elevation * 3.28084) / 1000.0).rounded()) * 1000) }
        // Pick an altitude separated by >= 1000 ft from the pilot's own assigned altitude so chatter never contradicts
        let safeAlt: Int = {
            let base = trafficAlt ?? 5000
            if let own = ownClearance.assignedAltFt, abs(base - own) < 1000 {
                return own + 2000
            }
            return base
        }()
        switch role {
        case "ground":
            return rwyDisplay.map { "SkyWest 4218, \(station), runway \($0), hold short of runway \($0)." }
                ?? "SkyWest 4218, \(station), taxi to the ramp."
        case "tower":
            return rwyDisplay.map { "Delta 1482, \(station), runway \($0), traffic departing prior to your arrival." }
                ?? "Delta 1482, \(station), report midfield downwind."
        case "approach", "departure":
            return rwyDisplay.map { "American 2041, \(station), reduce speed to 180 knots, expect runway \($0)." }
                ?? "American 2041, \(station), maintain \(safeAlt)."
        default:
            return "Citation 525 Lima Juliet, \(station), maintain \(safeAlt)."
        }
    }

    /// Rejects any party-line line that mentions the pilot's callsign or contradicts the pilot's active runway/clearance.
    static func validatePartyLine(_ line: String, ownCallsign: String, ownClearance: ClearanceState) -> String? {
        let low = line.lowercased().replacingOccurrences(of: "niner", with: "nine")
        let upperCallsign = ownCallsign.uppercased()
        let tailBody = upperCallsign.hasPrefix("N") ? String(upperCallsign.dropFirst()) : upperCallsign
        let tailLow = tailBody.lowercased()
        let last3 = String(tailBody.suffix(3))
        let last3Low = last3.lowercased()

        // Helper: expand letters to NATO phonetic while keeping digit runs intact (e.g. "224SR" -> "224 sierra romeo", "4SR" -> "4 sierra romeo")
        func hybridPhonetic(_ s: String) -> String {
            var out: [String] = []
            var digitRun = ""
            func flushDigits() {
                if !digitRun.isEmpty { out.append(digitRun); digitRun = "" }
            }
            for ch in s.uppercased() {
                if ch.isNumber {
                    digitRun.append(ch)
                } else {
                    flushDigits()
                    out.append(ATCEngine.phoneticDigits(String(ch)).lowercased())
                }
            }
            flushDigits()
            return out.joined(separator: " ").replacingOccurrences(of: "niner", with: "nine")
        }

        if !tailLow.isEmpty {
            let fullPhonetic = ATCEngine.phoneticDigits(tailBody).lowercased().replacingOccurrences(of: "niner", with: "nine")
            let last3Phonetic = ATCEngine.phoneticDigits(last3).lowercased().replacingOccurrences(of: "niner", with: "nine")
            let hybridFull = hybridPhonetic(tailBody)
            let hybridLast3 = hybridPhonetic(last3)

            let forbidden = [
                ownCallsign.lowercased(),
                tailLow,
                last3Low,
                fullPhonetic,
                last3Phonetic,
                hybridFull,
                hybridLast3
            ].filter { $0.count >= 3 }

            for pattern in forbidden where low.contains(pattern) {
                return nil
            }
        }
        // If pilot has a cleared runway, reject party-line naming a conflicting opposite runway
        if let ownRwy = ownClearance.clearedRunway, !ownRwy.isEmpty {
            let ownCanon = ReadbackItem.canonicalRunway(ownRwy)
            let parsed = ATCEngine.parseAviationReadback(line)
            for mentioned in parsed.runways where mentioned != ownCanon {
                let ownNum = Double(ownCanon.prefix(2)) ?? 0
                let menNum = Double(mentioned.prefix(2)) ?? 0
                if ownNum > 0 && menNum > 0 && abs(IFRControllerDirector.headingDelta(from: ownNum * 10, to: menNum * 10)) > 90 {
                    return nil
                }
            }
        }
        return line
    }

    private func fetchFreeFlightMetars(dep: String, dst: String) async {
        let idents = dep == dst ? dep : "\(dep),\(dst)"
        guard let url = URL(string: "https://aviationweather.gov/api/data/metar?ids=\(idents)&format=raw") else { return }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let raw = String(data: data, encoding: .utf8) else { return }
        guard filedIFRFlight?.departure == dep, filedIFRFlight?.destination == dst else { return }
        let reports = StationWeather.reports(in: raw)
        if let report = reports[dep] { ifrDirector.depMetarRaw = report }
        if let report = reports[dst] { ifrDirector.dstMetarRaw = report }
    }

    // MARK: - 16 kHz PCM16 Mic Recorder (Dual-Feeds Gemini Transcribe / Live 1 + Local Speech Fallback)

    private func startFreeFlightMicCaptureAsync(start: Int) async {
        // 1. Explicitly request Microphone permission before touching AVAudioEngine
        let micGranted = await AVAudioApplication.requestRecordPermission()
        guard isCurrentMicStart(start) else { return }
        guard micGranted else {
            frequencyWarning = "Microphone permission denied. Enable Microphone for XAVIONICS in System Settings → Privacy."
            return
        }

        // 2. Request Speech permission (non-blocking if denied — Gemini STT still works!)
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            await withCheckedContinuation { cont in
                SFSpeechRecognizer.requestAuthorization { _ in cont.resume() }
            }
        }

        // 3. Activate playAndRecord AVAudioSession BEFORE reading inputNode.outputFormat!
        #if os(iOS)
        let sessionOK = await Task.detached(priority: .userInitiated) { () -> Bool in
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .bluetoothHeadset, .mixWithOthers])
                try session.setActive(true)
                return true
            } catch {
                return false
            }
        }.value
        guard sessionOK else {
            frequencyWarning = "Audio session failed to activate microphone."
            return
        }
        #endif
        // Nothing below waits, so the microphone cannot open after the pilot has let go.
        guard isCurrentMicStart(start) else { return }

        freeFlightPCM16Buffer.removeAll(keepingCapacity: true)
        liveSpokenText = ""
        micInputLevel = 0

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0,
              let targetFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: hwFormat, to: targetFormat) else {
            frequencyWarning = "Microphone input format unavailable (\(Int(hwFormat.sampleRate)) Hz, \(hwFormat.channelCount) ch)."
            return
        }

        // Also feed on-device SFSpeechRecognizer for instant live captions & offline fallback
        let localReq = SFSpeechAudioBufferRecognitionRequest()
        localReq.shouldReportPartialResults = true
        if SFSpeechRecognizer.authorizationStatus() == .authorized,
           let rec = speechRecognizer, rec.isAvailable {
            if rec.supportsOnDeviceRecognition { localReq.requiresOnDeviceRecognition = true }
            recognitionRequest = localReq
            recognitionTask = rec.recognitionTask(with: localReq) { [weak self] result, _ in
                if let text = result?.bestTranscription.formattedString {
                    Task { @MainActor [weak self] in self?.liveSpokenText = text }
                }
            }
        }

        let isLiveMode = usesRealtimeVoice && isRealtimeSessionConnected
        var lastMeterUpdate: CFTimeInterval = 0
        var lastQuantizedLevel: Float = -1
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { [weak self] buffer, _ in
            localReq.append(buffer)

            // RMS mic meter, throttled to ~15 Hz and quantized to 5% steps (decoupled from PCM streaming)
            let now = CACurrentMediaTime()
            if now - lastMeterUpdate >= 0.066 {
                var norm: Float = 0
                if let ch = buffer.floatChannelData?[0], buffer.frameLength > 0 {
                    let n = Int(buffer.frameLength)
                    var sum: Float = 0
                    for i in 0..<n { sum += ch[i] * ch[i] }
                    norm = min(1.0, max(0.0, sqrt(sum / Float(n)) * 14.0))
                }
                let quantized = (norm * 20).rounded() / 20
                lastMeterUpdate = now
                if quantized != lastQuantizedLevel {
                    lastQuantizedLevel = quantized
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if self.micInputLevel != quantized {
                            self.micInputLevel = quantized
                        }
                    }
                }
            }

            // Convert to 16 kHz Int16 mono PCM
            let ratio = 16_000.0 / hwFormat.sampleRate
            let outFrames = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 32
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outFrames) else { return }
            var provided = false
            var err: NSError?
            converter.convert(to: outBuf, error: &err) { _, status in
                if provided { status.pointee = .noDataNow; return nil }
                provided = true
                status.pointee = .haveData
                return buffer
            }
            if err == nil, outBuf.frameLength > 0, let int16Ptr = outBuf.int16ChannelData?[0] {
                let byteCount = Int(outBuf.frameLength) * 2
                let chunk = Data(bytes: int16Ptr, count: byteCount)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if isLiveMode {
                        self.activeRealtimeProvider?.appendPCM16k(chunk)
                    } else {
                        self.freeFlightPCM16Buffer.append(chunk)
                    }
                }
            }
        }

        do {
            engine.prepare()
            try engine.start()
            speechAudioEngine = engine
            isListeningMic = true
            CockpitAudio.shared.playRadioSquelch(keyDown: true)
        } catch {
            frequencyWarning = "Mic start failed: \(error.localizedDescription)"
            inputNode.removeTap(onBus: 0)
            recognitionTask?.cancel()
            recognitionRequest = nil
            recognitionTask = nil
            isListeningMic = false
        }
    }

    private func stopFreeFlightMicCapture() -> (wavData: Data?, localTranscript: String) {
        let local = liveSpokenText
        speechAudioEngine?.stop()
        speechAudioEngine?.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        speechAudioEngine = nil
        recognitionRequest = nil
        recognitionTask = nil
        isListeningMic = false
        micInputLevel = 0
        // Keep AVAudioSession active in playAndRecord/mixWithOthers so VHFRadioAudioDSP never gets interrupted!
        let pcm = freeFlightPCM16Buffer
        freeFlightPCM16Buffer.removeAll(keepingCapacity: true)
        let wav = pcm.isEmpty ? nil : Self.wrapPCM16AsWAV(pcm, sampleRate: 16_000)
        return (wav, local)
    }

    private static func wrapPCM16AsWAV(_ pcm: Data, sampleRate: UInt32) -> Data {
        var header = Data()
        let byteRate = sampleRate * 2
        let blockAlign: UInt16 = 2
        let bitsPerSample: UInt16 = 16
        let dataSize = UInt32(pcm.count)
        let riffSize = 36 + dataSize

        func appendU32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { header.append(contentsOf: $0) } }
        func appendU16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { header.append(contentsOf: $0) } }

        header.append("RIFF".data(using: .ascii)!)
        appendU32(riffSize)
        header.append("WAVE".data(using: .ascii)!)
        header.append("fmt ".data(using: .ascii)!)
        appendU32(16)
        appendU16(1) // PCM
        appendU16(1) // Mono
        appendU32(sampleRate)
        appendU32(byteRate)
        appendU16(blockAlign)
        appendU16(bitsPerSample)
        header.append("data".data(using: .ascii)!)
        appendU32(dataSize)
        header.append(pcm)
        return header
    }

    private func currentTxBadge() -> String {
        let v = link?.values ?? [:]
        let mic = Int((v[.micSelect] ?? 6).rounded())
        let khz = Int(((mic == 7 ? v[.com2Active] : v[.com1Active]) ?? 121900).rounded())
        return String(format: "YOU (%.3f)", Double(khz) / 1000.0)
    }

    private func nearestAirportIdent() -> String? {
        guard let lat = link?.values[.latitude], let lon = link?.values[.longitude] else { return nil }
        let pos = GeoPoint(lat: lat, lon: lon)
        return navigator?.database.nearby(pos, radius: 30)
            .filter { $0.type == "A" }
            .min { pos.distance(to: $0.point) < pos.distance(to: $1.point) }?
            .ident
    }

    // MARK: - PanelSync Relay (Mac Master <-> iPad Companion)

    func makeSyncSnapshot() -> ATCSyncSnapshot {
        ATCSyncSnapshot(
            atcMode: atcMode,
            filedFlight: filedIFRFlight,
            clearance: activeIFRClearance,
            statusLine: aiStatusLine,
            isListeningMic: isListeningMic,
            isThinking: aiIsThinking,
            recentTranscript: transcript.suffix(12).map {
                ATCSyncTranscriptItem(speaker: $0.speaker.rawValue, station: $0.station, text: $0.text, badge: $0.badge, isMasked: $0.isMasked)
            }
        )
    }

    func applySyncSnapshot(_ snap: ATCSyncSnapshot) {
        atcMode = snap.atcMode
        filedIFRFlight = snap.filedFlight
        activeIFRClearance = snap.clearance
        aiStatusLine = snap.statusLine
        isListeningMic = snap.isListeningMic
        aiIsThinking = snap.isThinking
        transcript = snap.recentTranscript.map {
            RadioTranscriptEntry(
                timestamp: Date(),
                speaker: RadioTranscriptEntry.Speaker(rawValue: $0.speaker) ?? .atc,
                station: $0.station,
                text: $0.text,
                badge: $0.badge,
                isMasked: $0.isMasked
            )
        }
    }

    func broadcastATCSync() {
        onATCSyncBroadcast?(makeSyncSnapshot())
    }
}
