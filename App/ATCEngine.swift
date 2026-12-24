import Foundation
import AVFoundation
import Speech

/// Progressive radio-call coaching level.
enum RadioCoachMode: String, CaseIterable, Identifiable, Codable {
    case guided = "Guided"
    case prompted = "Prompted"
    case checkride = "Checkride"

    var id: String { rawValue }

    var detail: String {
        switch self {
        case .guided: return "Full FAA phraseology script & frequency hints"
        case .prompted: return "Situation cue only (tap Peek for script)"
        case .checkride: return "No hints — look up freqs, listen & execute"
        }
    }
}

/// One real-world cockpit action verified live against the avionics state.
struct CockpitCheck: Identifiable, Equatable {
    let id: String
    let label: String
    let detail: String
    var satisfied: Bool
}

/// One ATC radio exchange step in a flight's real-world lifecycle.
struct ATCStep: Identifiable, Equatable {
    enum Facility: String, Codable {
        case atis = "ATIS / AWOS"
        case clearance = "Clearance"
        case ground = "Ground"
        case tower = "Tower"
        case ctaf = "CTAF"
        case departure = "Departure"
        case center = "Center"
        case approach = "Approach"

        var voicePitch: Float {
            switch self {
            case .atis: return 0.94
            case .clearance: return 1.06
            case .ground: return 0.96
            case .tower: return 1.02
            case .ctaf: return 1.0
            case .departure: return 0.92
            case .center: return 1.08
            case .approach: return 0.95
            }
        }
    }

    let id: String
    let title: String
    let facility: Facility
    let facilityName: String
    let frequencyKhz: Int
    let situationCue: String
    let pilotInitialScript: String
    let atcResponse: String
    let pilotReadbackScript: String?
    /// Key tokens checked during voice readback (e.g. ["4512", "3000", "270", "bravo"]).
    let readbackKeywords: [String]
    /// If true, step is complete once the initial call is made (no readback exchange needed, e.g., CTAF or ATIS).
    let singleTransmission: Bool
    var initialTransmitted: Bool = false
    var atcSpoken: Bool = false
    var readbackCompleted: Bool = false
    var completed: Bool = false

    var frequencyMHz: String {
        String(format: "%.3f", Double(frequencyKhz) / 1000.0)
    }
}

/// Transcript entry displayed in the ATC & Radio Coach log.
struct RadioTranscriptEntry: Identifiable, Equatable {
    enum Speaker: String { case pilot, atc, atis, coach }
    let id = UUID()
    let timestamp: Date
    let speaker: Speaker
    let station: String
    let text: String
    let badge: String?
}

/// Post-flight Radio & Procedural Debrief report shown alongside ApproachTracker.
struct MissionDebriefReport: Identifiable {
    let id = UUID()
    let scenarioTitle: String
    let route: String
    let completedAt: Date
    let stepsCompleted: Int
    let totalSteps: Int
    let wrongFreqAttempts: Int
    let readbackScorePct: Int
    let cockpitChecksPassed: Int
    let cockpitChecksTotal: Int
    let grade: String
    let highlights: [String]
}

/// Virtual ATC controller, real-frequency ATIS broadcaster, live cockpit-action step verifier,
/// and optional on-device Speech Recognition readback grader.
@MainActor
final class ATCEngine: ObservableObject {
    @Published var activeScenario: FlightScenario? = nil
    @Published var steps: [ATCStep] = []
    @Published var currentStepIndex: Int = 0
    @Published var liveChecks: [CockpitCheck] = []
    @Published var transcript: [RadioTranscriptEntry] = []
    @Published var debriefReports: [MissionDebriefReport] = []

    @Published var coachMode: RadioCoachMode = {
        if let raw = UserDefaults.standard.string(forKey: "radioCoachMode"),
           let mode = RadioCoachMode(rawValue: raw) { return mode }
        return .guided
    }() {
        didSet { UserDefaults.standard.set(coachMode.rawValue, forKey: "radioCoachMode") }
    }

    @Published var tailNumber: String = {
        UserDefaults.standard.string(forKey: "practiceTailNumber") ?? "N224SR"
    }() {
        didSet { UserDefaults.standard.set(tailNumber.uppercased(), forKey: "practiceTailNumber") }
    }

    @Published var voiceRecognitionEnabled: Bool = {
        UserDefaults.standard.bool(forKey: "voiceReadbackEnabled")
    }() {
        didSet { UserDefaults.standard.set(voiceRecognitionEnabled, forKey: "voiceReadbackEnabled") }
    }

    @Published var isListeningMic: Bool = false
    @Published var liveSpokenText: String = ""
    @Published var lastReadbackEvaluation: (matched: [String], missed: [String])? = nil
    @Published var frequencyWarning: String? = nil
    @Published var activeATISStation: String? = nil
    @Published var copiedDepartureATIS: Bool = false
    @Published var copiedDestinationATIS: Bool = false
    @Published var missionComplete: Bool = false

    // Telemetry / scoring counters
    private var wrongFreqAttempts = 0
    private var readbackChecksTotal = 0
    private var readbackChecksMatched = 0
    private var eventTriggered = false

    private weak var link: XPlaneLink?
    private weak var navigator: Navigator?
    private weak var simulator: FlightSimulator?
    private var book: AirportBook = AirportBook()
    private var runways: RunwayDatabase = .empty
    private var databasesLoaded = false

    private var monitorTimer: Timer?
    private var lastATISSpokenAt: Date = .distantPast
    private var tunedATISSeconds: Double = 0
    private var depAtisKhz: Int? = nil
    private var dstAtisKhz: Int? = nil

    // On-device Speech Recognition
    private var speechAudioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))

    var currentStep: ATCStep? {
        steps.indices.contains(currentStepIndex) ? steps[currentStepIndex] : nil
    }

    var spokenCallsign: String {
        Self.phoneticCallsign(tailNumber)
    }

    var shortCallsign: String {
        let clean = tailNumber.uppercased().replacingOccurrences(of: "N", with: "")
        let suffix = String(clean.suffix(3))
        return "Cirrus \(Self.phoneticDigits(suffix))"
    }

    func attach(link: XPlaneLink, navigator: Navigator, simulator: FlightSimulator) {
        self.link = link
        self.navigator = navigator
        self.simulator = simulator
        if !databasesLoaded {
            databasesLoaded = true
            Task {
                async let b = Task.detached { AirportBook.load() }.value
                async let r = Task.detached { RunwayDatabase.load() }.value
                self.book = await b
                self.runways = await r
            }
        }
        startMonitor()
    }

    func startMonitor() {
        monitorTimer?.invalidate()
        monitorTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stopAll() {
        stopVoiceRecognition(evaluate: false)
        CockpitAudio.shared.stopRadioSpeech()
        activeATISStation = nil
    }

    // MARK: - Load & Initialize Scenario

    func loadScenario(_ scenario: FlightScenario, startPoint: SimStartPoint = .ramp, preloadPlan: Bool = true) {
        stopAll()
        activeScenario = scenario
        transcript = []
        lastReadbackEvaluation = nil
        frequencyWarning = nil
        copiedDepartureATIS = (startPoint != .ramp)
        copiedDestinationATIS = false
        missionComplete = false
        wrongFreqAttempts = 0
        readbackChecksTotal = 0
        readbackChecksMatched = 0
        eventTriggered = false

        let navDB = navigator?.database ?? .none
        let built = scenario.buildWaypoints(database: navDB, includeApproach: preloadPlan)
        if preloadPlan && !built.waypoints.isEmpty {
            navigator?.loadScenarioPlan(built.waypoints, destination: scenario.destination)
        } else if !preloadPlan {
            navigator?.clear()
            UserDefaults.standard.set(scenario.destination, forKey: "destination")
        }

        // Configure Cold Temp Comp defaults cleanly
        if case .coldTempComp(let tempC) = scenario.event {
            navigator?.destTempC = Double(tempC)
        } else {
            navigator?.tempCompEnabled = false
            navigator?.destTempC = nil
        }

        // Resolve real frequencies from AirportBook
        depAtisKhz = lookupFreq(airport: scenario.departure, codes: ["ATIS"])
        dstAtisKhz = lookupFreq(airport: scenario.destination, codes: ["ATIS"])
        let initCom1 = depAtisKhz ?? lookupFreq(airport: scenario.departure, codes: ["UNICOM", "CLNC", "GND"]) ?? 123050
        let stbyCom1 = lookupFreq(airport: scenario.departure, codes: ["CLNC", "GND", "TWR", "APP", "UNICOM"], excluding: initCom1) ?? 121900

        simulator?.configureFlight(
            departure: scenario.departure,
            destination: scenario.destination,
            depRunway: scenario.depRunway,
            destRunway: scenario.destRunway,
            cruiseAltFt: scenario.cruiseAltitudeFt,
            weather: scenario.weather,
            startPoint: startPoint,
            initialCom1Khz: initCom1,
            standbyCom1Khz: stbyCom1,
            initialNav1Khz: built.localizerKhz ?? 11090,
            squawk: startPoint == .ramp ? 1200 : scenario.assignedSquawk,
            database: navDB,
            runwayDB: runways.byAirport.isEmpty ? nil : runways,
            airportBook: book.entries.isEmpty ? nil : book
        )

        steps = buildSteps(for: scenario)
        currentStepIndex = initialStepIndex(for: startPoint, in: steps)
        // Mark prior steps completed if jumping straight to mid-flight
        for i in 0..<currentStepIndex where steps.indices.contains(i) {
            steps[i].completed = true
            steps[i].initialTransmitted = true
            steps[i].atcSpoken = true
            steps[i].readbackCompleted = true
        }

        appendLog(.coach, station: "BRIEFING", text: "\(scenario.routeBadge) · \(scenario.title). \(scenario.briefing)", badge: scenario.isIFR ? "IFR" : "VFR")
        refreshLiveChecks()
    }

    /// Ensures a default scenario is ready whenever Offline Mode turns on with none loaded yet.
    func ensureDefaultScenarioLoaded() {
        guard activeScenario == nil else { return }
        if let first = FlightScenario.all.first(where: { $0.id == "ifr-05-kuza-kgsp" }) ?? FlightScenario.all.first {
            loadScenario(first, startPoint: .ramp, preloadPlan: true)
        }
    }

    // MARK: - Push-to-Talk & Radio Interaction

    /// Primary PTT action (works silently in 1 tap, or starts/stops live microphone recognition if enabled).
    func handlePTTPress() {
        guard link?.isBench == true, activeScenario != nil else { return }
        CockpitAudio.shared.stopRadioSpeech()
        frequencyWarning = nil

        if voiceRecognitionEnabled {
            if isListeningMic {
                stopVoiceRecognition(evaluate: true)
            } else {
                startVoiceRecognition()
            }
        } else {
            executeCurrentTransmission(spokenTranscript: nil)
        }
    }

    /// Silent fallback button ("Simulate / Complete Call") always available even when voice recognition is on.
    func simulateTransmissionNow() {
        if isListeningMic { stopVoiceRecognition(evaluate: false) }
        executeCurrentTransmission(spokenTranscript: nil)
    }

    /// Advances to the next step manually if the pilot wants to skip ahead.
    func skipCurrentStep() {
        guard steps.indices.contains(currentStepIndex) else { return }
        steps[currentStepIndex].completed = true
        advanceStepIfNeeded()
    }

    /// Replays the last ATC controller transmission audio.
    func sayAgain() {
        guard let step = currentStep else { return }
        if step.atcSpoken {
            CockpitAudio.shared.speakRadio(step.atcResponse, pitch: step.facility.voicePitch)
            appendLog(.atc, station: step.facilityName, text: "(Say again) \(step.atcResponse)", badge: step.frequencyMHz)
        } else if step.facility == .atis {
            speakATISBroadcast(forDestination: step.id.contains("dest"))
        }
    }

    private func executeCurrentTransmission(spokenTranscript: String?) {
        guard let step = currentStep, let link else { return }

        // Special case: ATIS step just requires listening / copying ATIS
        if step.facility == .atis {
            let tuned = isListeningTo(frequencyKhz: step.frequencyKhz, values: link.values)
            if !tuned {
                wrongFreqAttempts += 1
                frequencyWarning = "Tune \(step.facilityName) \(step.frequencyMHz) on COM1 or COM2 (and turn monitor ON) to copy ATIS."
                CockpitAudio.shared.playRadioSquelch(keyDown: true)
                return
            }
            speakATISBroadcast(forDestination: step.id.contains("dest"))
            if step.id.contains("dest") { copiedDestinationATIS = true } else { copiedDepartureATIS = true }
            steps[currentStepIndex].initialTransmitted = true
            steps[currentStepIndex].atcSpoken = true
            steps[currentStepIndex].readbackCompleted = true
            steps[currentStepIndex].completed = true
            advanceStepIfNeeded()
            return
        }

        // Verify COM1/COM2 active frequency & PMA1000BT MIC selection!
        let mic = Int(link.values[.micSelect] ?? 6) // 6 = COM1, 7 = COM2
        let com1Failed = (link.values[.failCom1] ?? 0) >= 6
        if mic == 6 && com1Failed {
            wrongFreqAttempts += 1
            frequencyWarning = "COM 1 has failed! Switch PMA1000BT Audio Panel to MIC 2 + COM 2 and tune \(step.frequencyMHz)."
            CockpitAudio.shared.playRadioSquelch(keyDown: true)
            return
        }
        let activeKhz = Int((mic == 7 ? (link.values[.com2Active] ?? 0) : (link.values[.com1Active] ?? 0)).rounded())
        let tunedMatch = abs(activeKhz - step.frequencyKhz) <= 10
        if !tunedMatch {
            wrongFreqAttempts += 1
            let curStr = String(format: "%.3f", Double(activeKhz) / 1000.0)
            frequencyWarning = "Transmitting on \(curStr) (MIC \(mic == 7 ? "2" : "1")). Tune \(step.facilityName) on \(step.frequencyMHz) and swap to Active!"
            CockpitAudio.shared.playRadioSquelch(keyDown: true)
            return
        }

        CockpitAudio.shared.playRadioSquelch(keyDown: true)

        if !step.initialTransmitted {
            // 1. Pilot Initial Call -> ATC Responds
            let pilotText = spokenTranscript?.isEmpty == false ? spokenTranscript! : step.pilotInitialScript
            appendLog(.pilot, station: "YOU (\(step.frequencyMHz))", text: pilotText, badge: nil)
            steps[currentStepIndex].initialTransmitted = true

            if !step.atcResponse.isEmpty {
                steps[currentStepIndex].atcSpoken = true
                appendLog(.atc, station: step.facilityName, text: step.atcResponse, badge: step.frequencyMHz)
                CockpitAudio.shared.speakRadio(step.atcResponse, pitch: step.facility.voicePitch)
            }
            if step.singleTransmission || step.pilotReadbackScript == nil {
                steps[currentStepIndex].readbackCompleted = true
                steps[currentStepIndex].completed = true
                advanceStepIfNeeded()
            }
        } else if !step.readbackCompleted {
            // 2. Pilot Readback
            let readbackText = spokenTranscript?.isEmpty == false ? spokenTranscript! : (step.pilotReadbackScript ?? "Roger, \(shortCallsign).")
            var badge: String? = nil
            if let spoken = spokenTranscript, !spoken.isEmpty, !step.readbackKeywords.isEmpty {
                let eval = Self.evaluateReadback(spoken: spoken, requiredKeywords: step.readbackKeywords)
                lastReadbackEvaluation = eval
                readbackChecksTotal += step.readbackKeywords.count
                readbackChecksMatched += eval.matched.count
                badge = eval.missed.isEmpty ? "READBACK ✓" : "\(eval.matched.count)/\(step.readbackKeywords.count)"
                if !eval.missed.isEmpty {
                    appendLog(.coach, station: "COACH", text: "Readback note — double-check: \(eval.missed.joined(separator: ", "))", badge: "TIP")
                }
            } else {
                readbackChecksTotal += max(1, step.readbackKeywords.count)
                readbackChecksMatched += max(1, step.readbackKeywords.count)
                badge = "READBACK ✓"
            }
            appendLog(.pilot, station: "YOU (\(step.frequencyMHz))", text: readbackText, badge: badge)
            steps[currentStepIndex].readbackCompleted = true
            steps[currentStepIndex].completed = true
            advanceStepIfNeeded()
        }
        refreshLiveChecks()
    }

    private func advanceStepIfNeeded() {
        if currentStepIndex + 1 < steps.count {
            currentStepIndex += 1
            lastReadbackEvaluation = nil
            frequencyWarning = nil
        } else if !missionComplete {
            missionComplete = true
            recordDebriefReport()
        }
        refreshLiveChecks()
    }

    // MARK: - 1 Hz Background Monitor (ATIS Loop, Cockpit Checks, Scripted Events)

    private func tick() {
        guard let link, link.isBench, let scenario = activeScenario else { return }
        let v = link.values

        // 1. Check live ATIS frequency monitoring (COM1 or COM2)
        checkATISBroadcast(values: v, scenario: scenario)

        // 2. Trigger scripted mid-flight events automatically at cruise / midpoint
        checkScriptedScenarioEvent(values: v, scenario: scenario)

        // 3. Auto-refresh live cockpit-action checks
        refreshLiveChecks()
    }

    private func checkATISBroadcast(values: [DataRef: Double], scenario: FlightScenario) {
        var matchedDest: Bool? = nil
        if let depK = depAtisKhz, isListeningTo(frequencyKhz: depK, values: values) {
            matchedDest = false
        } else if let dstK = dstAtisKhz, isListeningTo(frequencyKhz: dstK, values: values) {
            matchedDest = true
        }

        if let isDest = matchedDest {
            let ident = isDest ? scenario.destination : scenario.departure
            activeATISStation = "\(ident) ATIS/AWOS · Info \(scenario.weather.atisLetter)"
            tunedATISSeconds += 1.0
            if tunedATISSeconds >= 3.0 {
                if isDest { copiedDestinationATIS = true } else { copiedDepartureATIS = true }
            }
            if !CockpitAudio.shared.isRadioSpeaking && Date().timeIntervalSince(lastATISSpokenAt) > 22.0 && !isListeningMic {
                speakATISBroadcast(forDestination: isDest)
            }
        } else {
            if activeATISStation != nil {
                activeATISStation = nil
                tunedATISSeconds = 0
                CockpitAudio.shared.stopRadioSpeech()
            }
        }
    }

    private func speakATISBroadcast(forDestination: Bool) {
        guard let scenario = activeScenario else { return }
        lastATISSpokenAt = Date()
        let apt = forDestination ? scenario.destination : scenario.departure
        let aptName = book.entries[apt]?.name ?? apt
        let rwy = forDestination ? scenario.destRunway : scenario.depRunway
        let wx = scenario.weather
        let wDir = String(format: "%03.0f", wx.windDirectionMag == 0 ? 360 : wx.windDirectionMag)
        let gustStr = wx.windGustKt.map { ", gusts \(Int($0))" } ?? ""
        let altStr = String(format: "%.2f", wx.altimeterInHg).replacingOccurrences(of: ".", with: " point ")
        let appNote = forDestination && scenario.isIFR ? " Expect \(scenario.approachName)." : ""
        let text = "\(aptName) information \(wx.atisLetter). Wind \(wDir) at \(Int(wx.windSpeedKt))\(gustStr). Visibility \(Int(wx.visibilitySM)). Sky condition \(wx.skyCondition). Temperature \(wx.tempC), dewpoint \(wx.dewpointC). Altimeter \(altStr). Landing and departing Runway \(rwy).\(appNote) Advise on initial contact you have information \(wx.atisLetter)."
        appendLog(.atis, station: "\(apt) ATIS", text: text, badge: "INFO \(wx.atisLetter.prefix(1))")
        CockpitAudio.shared.speakRadio(text, pitch: 0.94, rate: 0.54, interrupt: true)
    }

    private func checkScriptedScenarioEvent(values: [DataRef: Double], scenario: FlightScenario) {
        guard !eventTriggered, let sim = simulator, !sim.phase.isOnGround else { return }
        let agl = values[.radioAltitude] ?? 0
        guard agl > 1500 else { return }

        // Trigger once airborne in cruise or approaching event step
        let distFromDep: Double = {
            guard let lat = values[.latitude], let lon = values[.longitude],
                  let dep = navigator?.database.find(scenario.departure, near: nil).first(where: { $0.type == "A" }) else { return 0 }
            return GeoPoint(lat: lat, lon: lon).distance(to: dep.point)
        }()
        guard distFromDep > 8.0 || sim.phase == .cruise else { return }

        switch scenario.event {
        case .none, .missedApproach, .coldTempComp:
            break
        case .enrouteHold(let fix, let radial, let rightTurns, let efc):
            eventTriggered = true
            let dir = rightTurns ? "right" : "left"
            let msg = "\(spokenCallsign), expect holding at \(fix). Hold on the \(radial) radial, \(dir) turns, 1 minute legs. Expect further clearance in \(efc) minutes."
            appendLog(.atc, station: "CENTER", text: msg, badge: "HOLD")
            CockpitAudio.shared.speakRadio(msg, pitch: 1.05)
        case .com1Failure:
            eventTriggered = true
            link?.set(.failCom1, to: 6)
            appendLog(.coach, station: "EVENT", text: "COM 1 transceiver has failed! Squawk 7600 and switch PMA1000BT Audio Panel to MIC 2 / COM 2 to re-establish contact.", badge: "FAIL")
        case .ahrsFailure:
            eventTriggered = true
            link?.set(.failAhars, to: 6)
            appendLog(.coach, station: "EVENT", text: "Primary AHRS attitude failure (Red-X)! Transition your instrument scan to the GI 275 Standby and notify Approach.", badge: "FAIL")
        case .engineFailure:
            eventTriggered = true
            sim.setEngineFailure(true)
            appendLog(.coach, station: "EMERGENCY", text: "Engine power loss! Pitch for Vg (\(AircraftProfile.current.vg) kt), activate Garmin Smart Glide, squawk 7700, and transmit Mayday.", badge: "MAYDAY")
        }
    }

    // MARK: - Live Cockpit-Action Step Verifier

    func refreshLiveChecks() {
        guard let link, let scenario = activeScenario, let step = currentStep else {
            liveChecks = []
            return
        }
        let v = link.values
        let baro = v[.baro] ?? 29.92
        let squawk = Int((v[.squawk] ?? 1200).rounded())
        let xpdr = Int((v[.transponderMode] ?? 1).rounded())
        let altSel = Int((v[.selectedAltitude] ?? 0).rounded())
        let mins = UserDefaults.standard.integer(forKey: "minimums")
        let mic = Int((v[.micSelect] ?? 6).rounded())
        let activeFreq = Int((mic == 7 ? (v[.com2Active] ?? 0) : (v[.com1Active] ?? 0)).rounded())
        let freqTuned = abs(activeFreq - step.frequencyKhz) <= 10 || isListeningTo(frequencyKhz: step.frequencyKhz, values: v)

        var checks: [CockpitCheck] = []
        checks.append(CockpitCheck(
            id: "freq",
            label: "Tune \(step.facilityName) \(step.frequencyMHz)",
            detail: "COM\(mic == 7 ? "2" : "1") active",
            satisfied: freqTuned
        ))

        if step.id.contains("atis") || step.id.contains("clearance") {
            checks.append(CockpitCheck(
                id: "baro",
                label: String(format: "Set Baro %.2f inHg", scenario.weather.altimeterInHg),
                detail: String(format: "Current %.2f", baro),
                satisfied: abs(baro - scenario.weather.altimeterInHg) <= 0.025
            ))
        }

        if step.id.contains("clearance") && scenario.isIFR {
            checks.append(CockpitCheck(
                id: "sqk",
                label: String(format: "Set Squawk %04d", scenario.assignedSquawk),
                detail: String(format: "Current %04d", squawk),
                satisfied: squawk == scenario.assignedSquawk
            ))
            checks.append(CockpitCheck(
                id: "altsel",
                label: "Set ALT SEL \(Int(scenario.initialAltitudeFt)) ft",
                detail: "Current \(altSel) ft",
                satisfied: abs(altSel - Int(scenario.initialAltitudeFt)) <= 100
            ))
            checks.append(CockpitCheck(
                id: "fpl",
                label: "Route loaded in GTN 650Xi",
                detail: "\(navigator?.plan.count ?? 0) waypoints",
                satisfied: (navigator?.plan.count ?? 0) >= 2
            ))
        }

        if step.id.contains("ground") {
            checks.append(CockpitCheck(
                id: "xpdr-gnd",
                label: "GTX 345 to GND or ALT",
                detail: xpdr == 5 ? "GND" : xpdr == 3 ? "ALT" : "STBY",
                satisfied: xpdr == 5 || xpdr == 3
            ))
        }

        if step.id.contains("takeoff") {
            checks.append(CockpitCheck(
                id: "xpdr-alt",
                label: "GTX 345 Mode ALT",
                detail: xpdr == 3 ? "ALT" : "Not ALT",
                satisfied: xpdr == 3
            ))
        }

        if step.id.contains("departure") {
            checks.append(CockpitCheck(
                id: "cruise-alt",
                label: "Set ALT SEL \(Int(scenario.cruiseAltitudeFt)) ft",
                detail: "Current \(altSel) ft",
                satisfied: abs(altSel - Int(scenario.cruiseAltitudeFt)) <= 100
            ))
        }

        if step.id.contains("enroute") {
            switch scenario.event {
            case .com1Failure:
                checks.append(CockpitCheck(id: "sqk7600", label: "Squawk 7600 (Lost Comms)", detail: String(format: "%04d", squawk), satisfied: squawk == 7600))
                checks.append(CockpitCheck(id: "mic2", label: "Switch PMA1000BT to MIC 2", detail: mic == 7 ? "MIC 2" : "MIC 1", satisfied: mic == 7))
            case .engineFailure:
                checks.append(CockpitCheck(id: "sqk7700", label: "Squawk 7700 (Emergency)", detail: String(format: "%04d", squawk), satisfied: squawk == 7700))
                checks.append(CockpitCheck(id: "sg", label: "Activate Garmin Smart Glide", detail: SmartGlide.shared.isActive ? "ACTIVE" : "Off", satisfied: SmartGlide.shared.isActive))
            case .coldTempComp:
                checks.append(CockpitCheck(id: "ctc", label: "Enable GTN Cold Temp Comp", detail: navigator?.tempCompEnabled == true ? "ON" : "OFF", satisfied: navigator?.tempCompEnabled == true))
            case .enrouteHold:
                checks.append(CockpitCheck(id: "hold", label: "Program Hold in GTN", detail: navigator?.pattern != nil ? "Holding" : "Check FPL", satisfied: navigator?.pattern != nil || (navigator?.plan.contains { $0.hold != nil } ?? false)))
            default:
                break
            }
        }

        if step.id.contains("approach") || step.id.contains("dest-atis") {
            if let m = scenario.minimumsFt {
                checks.append(CockpitCheck(
                    id: "mins",
                    label: "Set PFD Minimums \(m) ft",
                    detail: mins > 0 ? "\(mins) ft" : "Unset",
                    satisfied: abs(mins - m) <= 50
                ))
            }
            if let loc = navigator?.loadedLocalizer {
                let nav1 = Int((v[.nav1Active] ?? 0).rounded())
                checks.append(CockpitCheck(
                    id: "nav1",
                    label: String(format: "Tune NAV1 LOC %.2f", Double(loc.frequency) / 100.0),
                    detail: String(format: "NAV1 %.2f", Double(nav1) / 100.0),
                    satisfied: nav1 == loc.frequency
                ))
            }
            if scenario.isIFR {
                checks.append(CockpitCheck(
                    id: "apr",
                    label: "Arm GFC 500 APR / VNAV",
                    detail: (v[.approachMode] ?? 0) >= 1 ? "APR" : (navigator?.vnavArmed == true ? "VNAV" : "Not armed"),
                    satisfied: (v[.approachMode] ?? 0) >= 1 || (navigator?.vnavArmed == true)
                ))
            }
        }

        liveChecks = checks
    }

    // MARK: - On-Device Speech Recognition (Optional Voice Readback Check)

    func startVoiceRecognition() {
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard status == .authorized else {
                    self.frequencyWarning = "Speech recognition permission denied — using 1-tap PTT mode instead."
                    self.voiceRecognitionEnabled = false
                    self.executeCurrentTransmission(spokenTranscript: nil)
                    return
                }
                self.beginAudioCapture()
            }
        }
    }

    private func beginAudioCapture() {
        stopVoiceRecognition(evaluate: false)
        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            frequencyWarning = "Speech recognizer unavailable — completing call via 1-tap PTT."
            executeCurrentTransmission(spokenTranscript: nil)
            return
        }

        do {
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            #endif

            let audioEngine = AVAudioEngine()
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            if recognizer.supportsOnDeviceRecognition {
                request.requiresOnDeviceRecognition = true
            }

            let inputNode = audioEngine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
            }

            audioEngine.prepare()
            try audioEngine.start()

            self.speechAudioEngine = audioEngine
            self.recognitionRequest = request
            self.liveSpokenText = ""
            self.isListeningMic = true
            CockpitAudio.shared.playRadioSquelch(keyDown: true)

            self.recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let result {
                        self.liveSpokenText = result.bestTranscription.formattedString
                    }
                    if error != nil && self.isListeningMic {
                        self.stopVoiceRecognition(evaluate: !self.liveSpokenText.isEmpty)
                    }
                }
            }
        } catch {
            frequencyWarning = "Microphone capture error — using 1-tap PTT."
            isListeningMic = false
            executeCurrentTransmission(spokenTranscript: nil)
        }
    }

    func stopVoiceRecognition(evaluate: Bool) {
        let captured = liveSpokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        speechAudioEngine?.stop()
        speechAudioEngine?.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        speechAudioEngine = nil
        recognitionRequest = nil
        recognitionTask = nil
        isListeningMic = false
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
        #endif
        if evaluate {
            executeCurrentTransmission(spokenTranscript: captured.isEmpty ? nil : captured)
        }
    }

    // MARK: - Aviation Readback Normalization & Scoring

    nonisolated static func evaluateReadback(spoken: String, requiredKeywords: [String]) -> (matched: [String], missed: [String]) {
        let norm = normalizeAviationSpeech(spoken)
        var matched: [String] = []
        var missed: [String] = []
        for kw in requiredKeywords {
            let target = normalizeAviationSpeech(kw)
            if norm.contains(target) || digitsOnly(norm).contains(digitsOnly(target)) && !digitsOnly(target).isEmpty {
                matched.append(kw)
            } else {
                missed.append(kw)
            }
        }
        return (matched, missed)
    }

    nonisolated static func normalizeAviationSpeech(_ raw: String) -> String {
        let wordMap: [String: String] = [
            "zero": "0", "oh": "0", "one": "1", "two": "2", "to": "2", "too": "2",
            "three": "3", "tree": "3", "four": "4", "for": "4", "five": "5", "fife": "5",
            "six": "6", "seven": "7", "eight": "8", "nine": "9", "niner": "9",
            "thousand": "000", "hundred": "00", "point": ".", "decimal": "."
        ]
        var cleaned = raw.lowercased()
            .replacingOccurrences(of: ",", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        let tokens = cleaned.split(separator: " ").map { tok -> String in
            let s = String(tok)
            return wordMap[s] ?? s
        }
        cleaned = tokens.joined(separator: " ")
        // Collapse spaced digits like "4 5 1 2" -> "4512" and "3 000" -> "3000"
        var compact = ""
        let arr = Array(cleaned)
        for i in arr.indices {
            if arr[i] == " ", i > 0, i + 1 < arr.count, arr[i - 1].isNumber, arr[i + 1].isNumber {
                continue
            }
            compact.append(arr[i])
        }
        return compact
    }

    private nonisolated static func digitsOnly(_ s: String) -> String {
        String(s.filter(\.isNumber))
    }

    // MARK: - Scenario Step Graph Builder (Uses Real AirportBook Frequencies)

    private func buildSteps(for s: FlightScenario) -> [ATCStep] {
        var list: [ATCStep] = []
        let depName = book.entries[s.departure]?.name ?? s.departure
        let dstName = book.entries[s.destination]?.name ?? s.destination
        let cs = spokenCallsign
        let shortCS = shortCallsign

        let depAtis = lookupFreq(airport: s.departure, codes: ["ATIS"])
        let depClnc = lookupFreq(airport: s.departure, codes: ["CLNC", "GND", "APP"])
        let depGnd  = lookupFreq(airport: s.departure, codes: ["GND"])
        let depTwr  = lookupFreq(airport: s.departure, codes: ["TWR"])
        let depCtaf = lookupFreq(airport: s.departure, codes: ["UNICOM", "TWR"]) ?? 122800
        let depDep  = lookupFreq(airport: s.departure, codes: ["DEP", "APP"]) ?? 120050
        let dstAtis = lookupFreq(airport: s.destination, codes: ["ATIS"])
        let dstApp  = lookupFreq(airport: s.destination, codes: ["APP", "DEP"]) ?? depDep
        let dstTwr  = lookupFreq(airport: s.destination, codes: ["TWR"])
        let dstGnd  = lookupFreq(airport: s.destination, codes: ["GND"])
        let dstCtaf = lookupFreq(airport: s.destination, codes: ["UNICOM", "TWR"]) ?? 122800

        let depTowered = depTwr != nil
        let dstTowered = dstTwr != nil

        // 1. Departure ATIS / AWOS
        if let depAtis {
            list.append(ATCStep(
                id: "dep-atis",
                title: "Copy \(s.departure) ATIS / AWOS",
                facility: .atis,
                facilityName: "\(s.departure) ATIS",
                frequencyKhz: depAtis,
                situationCue: "Tune \(s.departure) ATIS/AWOS, copy weather & active runway, and set PFD altimeter to \(String(format: "%.2f", s.weather.altimeterInHg)).",
                pilotInitialScript: "(Listen to ATIS broadcast on \(Self.fmt(depAtis)) and set Baro \(String(format: "%.2f", s.weather.altimeterInHg)))",
                atcResponse: "",
                pilotReadbackScript: nil,
                readbackKeywords: [],
                singleTransmission: true
            ))
        }

        // 2. Clearance Delivery (IFR) or Untowered IFR Release
        if s.isIFR {
            let clncFreq = depTowered ? (depClnc ?? depGnd ?? depDep) : depDep
            let clncName = depTowered ? "\(s.departure) Clearance" : "\(s.departure) Approach (IFR Release)"
            let depHdgText = s.departureHeadingMag.map { String(format: "fly heading %03d", $0) } ?? "fly runway heading"
            let voidNote = depTowered ? "" : " Released for departure, clearance void if not off in 10 minutes."
            let sqkStr = String(format: "%04d", s.assignedSquawk)
            list.append(ATCStep(
                id: "clearance",
                title: depTowered ? "IFR Clearance (CRAFT)" : "Untowered IFR Clearance & Release",
                facility: .clearance,
                facilityName: clncName,
                frequencyKhz: clncFreq,
                situationCue: "Call \(clncName) requesting IFR clearance to \(s.destination) with Information \(s.weather.atisLetter).",
                pilotInitialScript: "\(clncName), \(cs), at the ramp with information \(s.weather.atisLetter), IFR to \(dstName), ready to copy.",
                atcResponse: "\(cs), cleared to \(dstName) airport via \(s.routeString). On departure \(depHdgText), climb and maintain \(Int(s.initialAltitudeFt)), expect \(Int(s.cruiseAltitudeFt)) ten minutes after departure. Departure frequency \(Self.fmt(depDep)), squawk \(sqkStr).\(voidNote)",
                pilotReadbackScript: "Cleared to \(dstName) via \(s.routeString), \(depHdgText), climb and maintain \(Int(s.initialAltitudeFt)), expect \(Int(s.cruiseAltitudeFt)) in ten, departure \(Self.fmt(depDep)), squawk \(sqkStr), \(shortCS).",
                readbackKeywords: [String(Int(s.initialAltitudeFt)), String(Int(s.cruiseAltitudeFt)), sqkStr],
                singleTransmission: false
            ))
        }

        // 3. Ground Taxi / CTAF Taxi
        if depTowered, let gnd = depGnd {
            list.append(ATCStep(
                id: "ground",
                title: "Taxi to Runway \(s.depRunway)",
                facility: .ground,
                facilityName: "\(s.departure) Ground",
                frequencyKhz: gnd,
                situationCue: "Call \(s.departure) Ground ready to taxi with Information \(s.weather.atisLetter). Switch GTX 345 to GND.",
                pilotInitialScript: "\(s.departure) Ground, \(cs), at the FBO with information \(s.weather.atisLetter), ready to taxi.",
                atcResponse: "\(shortCS), \(s.departure) Ground, Runway \(s.depRunway), taxi via Alpha, hold short Runway \(s.depRunway).",
                pilotReadbackScript: "Runway \(s.depRunway) via Alpha, hold short Runway \(s.depRunway), \(shortCS).",
                readbackKeywords: [s.depRunway, "hold short"],
                singleTransmission: false
            ))
        } else {
            list.append(ATCStep(
                id: "ground-ctaf",
                title: "CTAF Taxi Announcement",
                facility: .ctaf,
                facilityName: "\(s.departure) CTAF",
                frequencyKhz: depCtaf,
                situationCue: "Self-announce taxi to Runway \(s.depRunway) on \(s.departure) CTAF.",
                pilotInitialScript: "\(depName) traffic, \(cs), taxiing to Runway \(s.depRunway), \(depName).",
                atcResponse: "",
                pilotReadbackScript: nil,
                readbackKeywords: [s.depRunway],
                singleTransmission: true
            ))
        }

        // 4. Tower / CTAF Takeoff
        if depTowered, let twr = depTwr {
            let hdgInstr = s.departureHeadingMag.map { String(format: "fly heading %03d, ", $0) } ?? ""
            list.append(ATCStep(
                id: "takeoff",
                title: "Takeoff Clearance — RWY \(s.depRunway)",
                facility: .tower,
                facilityName: "\(s.departure) Tower",
                frequencyKhz: twr,
                situationCue: "Switch to \(s.departure) Tower, verify GTX 345 ALT, report holding short Runway \(s.depRunway).",
                pilotInitialScript: "\(s.departure) Tower, \(cs), holding short Runway \(s.depRunway), ready for departure.",
                atcResponse: "\(shortCS), \(s.departure) Tower, wind \(Int(s.weather.windDirectionMag)) at \(Int(s.weather.windSpeedKt)), \(hdgInstr)Runway \(s.depRunway), cleared for takeoff.",
                pilotReadbackScript: "\(hdgInstr)Runway \(s.depRunway) cleared for takeoff, \(shortCS).",
                readbackKeywords: [s.depRunway, "takeoff"],
                singleTransmission: false
            ))
        } else {
            list.append(ATCStep(
                id: "takeoff-ctaf",
                title: "CTAF Departure Call — RWY \(s.depRunway)",
                facility: .ctaf,
                facilityName: "\(s.departure) CTAF",
                frequencyKhz: depCtaf,
                situationCue: "Verify final clear, set GTX 345 ALT, announce departing Runway \(s.depRunway) on CTAF.",
                pilotInitialScript: "\(depName) traffic, \(cs), departing Runway \(s.depRunway), \(s.departure == s.destination ? "remaining in the pattern" : "departing to the \(s.destination)"), \(depName).",
                atcResponse: "",
                pilotReadbackScript: nil,
                readbackKeywords: [s.depRunway],
                singleTransmission: true
            ))
        }

        // Local Pattern scenario stops after pattern calls!
        if s.departure == s.destination {
            list.append(ATCStep(
                id: "pattern-downwind",
                title: "Pattern — Downwind & Base Calls",
                facility: .ctaf,
                facilityName: "\(s.departure) CTAF",
                frequencyKhz: depCtaf,
                situationCue: "Make midfield downwind and turning base calls on CTAF at pattern altitude (\(Int(s.cruiseAltitudeFt)) ft).",
                pilotInitialScript: "\(depName) traffic, \(shortCS), left downwind Runway \(s.depRunway), full stop, \(depName).",
                atcResponse: "",
                pilotReadbackScript: nil,
                readbackKeywords: [s.depRunway, "downwind"],
                singleTransmission: true
            ))
            list.append(ATCStep(
                id: "final-ctaf",
                title: "Final & Clear of Runway",
                facility: .ctaf,
                facilityName: "\(s.departure) CTAF",
                frequencyKhz: depCtaf,
                situationCue: "Announce final Runway \(s.depRunway), land, and report clear of the runway.",
                pilotInitialScript: "\(depName) traffic, \(shortCS), final Runway \(s.depRunway), full stop, \(depName).",
                atcResponse: "",
                pilotReadbackScript: nil,
                readbackKeywords: [s.depRunway, "final"],
                singleTransmission: true
            ))
            return list
        }

        // 5. Departure / Flight Following Check-In
        let depCallTitle = s.isIFR ? "Departure Check-In & Climb" : "VFR Flight Following Check-In"
        let depPilotScript = s.isIFR
            ? "Departure, \(cs), climbing through \(Int((runways.elevations[s.departure] ?? 700) + 1000)) for \(Int(s.initialAltitudeFt))."
            : "Approach, \(cs), off \(s.departure) climbing to \(Int(s.cruiseAltitudeFt)), request VFR flight following to \(dstName)."
        let depAtcResp = s.isIFR
            ? "\(shortCS), radar contact. Climb and maintain \(Int(s.cruiseAltitudeFt)), proceed on course."
            : "\(shortCS), radar contact, squawk \(String(format: "%04d", s.assignedSquawk)), altimeter \(String(format: "%.2f", s.weather.altimeterInHg))."
        let depReadback = s.isIFR
            ? "Climb and maintain \(Int(s.cruiseAltitudeFt)), on course, \(shortCS)."
            : "Squawk \(String(format: "%04d", s.assignedSquawk)), roger, \(shortCS)."
        list.append(ATCStep(
            id: "departure",
            title: depCallTitle,
            facility: .departure,
            facilityName: "\(s.departure) Departure",
            frequencyKhz: depDep,
            situationCue: "Once safely airborne (>500 ft AGL), tune Departure \(Self.fmt(depDep)) and check in.",
            pilotInitialScript: depPilotScript,
            atcResponse: depAtcResp,
            pilotReadbackScript: depReadback,
            readbackKeywords: [s.isIFR ? String(Int(s.cruiseAltitudeFt)) : String(format: "%04d", s.assignedSquawk)],
            singleTransmission: false
        ))

        // 6. Enroute / Special Event Step
        switch s.event {
        case .enrouteHold(let fix, let radial, let rightTurns, let efc):
            let turnStr = rightTurns ? "right" : "left"
            list.append(ATCStep(
                id: "enroute-hold",
                title: "ATC Holding Clearance at \(fix)",
                facility: .center,
                facilityName: "Center",
                frequencyKhz: dstApp,
                situationCue: "Check in with Center — expect an unpublished holding clearance at \(fix). Program the Hold in GTN!",
                pilotInitialScript: "Center, \(cs), level \(Int(s.cruiseAltitudeFt)).",
                atcResponse: "\(shortCS), hold at \(fix) on the \(radial) radial, \(turnStr) turns, 1 minute legs, maintain \(Int(s.cruiseAltitudeFt)), expect further clearance in \(efc) minutes.",
                pilotReadbackScript: "Hold at \(fix) on the \(radial) radial, \(turnStr) turns, maintain \(Int(s.cruiseAltitudeFt)), EFC in \(efc), \(shortCS).",
                readbackKeywords: [fix, String(radial), turnStr],
                singleTransmission: false
            ))
        case .com1Failure:
            list.append(ATCStep(
                id: "enroute-lostcom",
                title: "COM 1 Fail — Switch to MIC 2 / COM 2",
                facility: .approach,
                facilityName: "\(s.destination) Approach (COM2)",
                frequencyKhz: dstApp,
                situationCue: "COM 1 failed! Squawk 7600, switch PMA1000BT to MIC 2 + COM 2, tune \(Self.fmt(dstApp)), and re-establish comms.",
                pilotInitialScript: "\(s.destination) Approach, \(cs), level \(Int(s.cruiseAltitudeFt)), lost COM 1, now on COM 2.",
                atcResponse: "\(shortCS), loud and clear on COM 2. Reset squawk \(String(format: "%04d", s.assignedSquawk)), expect \(s.approachName).",
                pilotReadbackScript: "Squawk \(String(format: "%04d", s.assignedSquawk)), expect \(s.approachName), \(shortCS).",
                readbackKeywords: [String(format: "%04d", s.assignedSquawk)],
                singleTransmission: false
            ))
        case .ahrsFailure:
            list.append(ATCStep(
                id: "enroute-ahrs",
                title: "Partial Panel AHRS Fail — Declare Abnormal",
                facility: .approach,
                facilityName: "\(s.destination) Approach",
                frequencyKhz: dstApp,
                situationCue: "Primary PFD AHRS failed! Cross-check GI 275 Standby and notify Approach you are partial panel.",
                pilotInitialScript: "\(s.destination) Approach, \(cs), we have a primary AHRS failure, operating on standby GI 275, request vectors for \(s.approachName).",
                atcResponse: "\(shortCS), roger, advise if you need no-gyro vectors. Maintain \(Int(s.cruiseAltitudeFt)), vectors for \(s.approachName).",
                pilotReadbackScript: "Maintain \(Int(s.cruiseAltitudeFt)), vectors for \(s.approachName), \(shortCS).",
                readbackKeywords: [String(Int(s.cruiseAltitudeFt))],
                singleTransmission: false
            ))
        case .engineFailure:
            list.append(ATCStep(
                id: "enroute-mayday",
                title: "Engine Failure — Mayday & Smart Glide",
                facility: .approach,
                facilityName: "Charlotte Approach",
                frequencyKhz: depDep,
                situationCue: "Engine out! Pitch for Vg (\(AircraftProfile.current.vg) kt), activate Smart Glide, squawk 7700, transmit Mayday.",
                pilotInitialScript: "Mayday, Mayday, Mayday, Charlotte Approach, \(cs), engine failure at \(Int(s.cruiseAltitudeFt)) feet, gliding direct nearest airport via Smart Glide, squawking 7700.",
                atcResponse: "\(shortCS), roger Mayday, radar contact. All runways clear, advise souls on board and fuel remaining when able.",
                pilotReadbackScript: "Two souls on board, gliding for landing, \(shortCS).",
                readbackKeywords: ["mayday"],
                singleTransmission: false
            ))
            return list
        case .coldTempComp(let tempC):
            list.append(ATCStep(
                id: "enroute-coldtemp",
                title: "Cold Temp Comp (\(tempC)°C) & Descent",
                facility: .center,
                facilityName: "Denver Center",
                frequencyKhz: dstApp,
                situationCue: "Enable Cold Temperature Compensation (\(tempC)°C) in GTN FPL menu and advise Center of corrected altitudes.",
                pilotInitialScript: "Center, \(cs), level \(Int(s.cruiseAltitudeFt)), applying cold temperature altitude corrections for \(s.destination).",
                atcResponse: "\(shortCS), roger, altimeter \(String(format: "%.2f", s.weather.altimeterInHg)), descend at pilot's discretion for \(s.approachName).",
                pilotReadbackScript: "Descend at pilot's discretion for \(s.approachName), \(shortCS).",
                readbackKeywords: [String(format: "%.2f", s.weather.altimeterInHg)],
                singleTransmission: false
            ))
        case .none, .missedApproach:
            if s.id == "mtn-19-ksdl-ksez-sedona" {
                list.append(ATCStep(
                    id: "enroute-lean",
                    title: "Cruise Handoff & EIS Lean Assist Drill",
                    facility: .center,
                    facilityName: "Albuquerque Center",
                    frequencyKhz: dstApp,
                    situationCue: "Level at \(Int(s.cruiseAltitudeFt)) ft: open MFD Engine → Lean (ROP/LOP) and pull Mixture in Sim Controls to peak all 6 cylinders, then check in.",
                    pilotInitialScript: "Center, \(cs), level \(Int(s.cruiseAltitudeFt)) VFR to Sedona.",
                    atcResponse: "\(shortCS), Albuquerque Center, altimeter \(String(format: "%.2f", s.weather.altimeterInHg)), descend at pilot's discretion, advise when you have Sedona weather.",
                    pilotReadbackScript: "Altimeter \(String(format: "%.2f", s.weather.altimeterInHg)), will advise with weather, \(shortCS).",
                    readbackKeywords: [String(format: "%.2f", s.weather.altimeterInHg)],
                    singleTransmission: false
                ))
            } else if s.id == "vfr-04-kjqf-kclt" {
                list.append(ATCStep(
                    id: "enroute-bravo",
                    title: "Class Bravo Entry Clearance",
                    facility: .approach,
                    facilityName: "Charlotte Approach",
                    frequencyKhz: dstApp,
                    situationCue: "Contact Charlotte Approach before entering Class Bravo. Listen for explicit 'Cleared into Class Bravo'!",
                    pilotInitialScript: "Charlotte Approach, \(cs), 12 miles northeast at \(Int(s.cruiseAltitudeFt)) with information \(s.weather.atisLetter), landing Charlotte.",
                    atcResponse: "\(shortCS), cleared into the Charlotte Class Bravo airspace. Maintain \(Int(s.cruiseAltitudeFt)), fly heading 210, expect visual Runway \(s.destRunway).",
                    pilotReadbackScript: "Cleared into Class Bravo, maintain \(Int(s.cruiseAltitudeFt)), heading 210, \(shortCS).",
                    readbackKeywords: ["bravo", String(Int(s.cruiseAltitudeFt)), "210"],
                    singleTransmission: false
                ))
            }
        }

        // 7. Destination ATIS
        if let dstAtis, s.destination != s.departure {
            list.append(ATCStep(
                id: "dest-atis",
                title: "Copy \(s.destination) ATIS & Brief Approach",
                facility: .atis,
                facilityName: "\(s.destination) ATIS",
                frequencyKhz: dstAtis,
                situationCue: "Tune \(s.destination) ATIS (\(Self.fmt(dstAtis))) on COM2 or COM1, verify Baro, set Minimums, and pre-tune NAV1 if ILS.",
                pilotInitialScript: "(Copy \(s.destination) ATIS on \(Self.fmt(dstAtis)), verify Baro & Minimums)",
                atcResponse: "",
                pilotReadbackScript: nil,
                readbackKeywords: [],
                singleTransmission: true
            ))
        }

        // 8. Approach Clearance
        let appTitle = s.isIFR ? "Approach Clearance — \(s.approachName)" : "Terminal Arrival — \(s.destination)"
        let appElev = runways.elevations[s.destination] ?? 700
        let interceptAlt = Int(((appElev + 2000) / 100).rounded() * 100)
        list.append(ATCStep(
            id: "approach",
            title: appTitle,
            facility: .approach,
            facilityName: "\(s.destination) Approach",
            frequencyKhz: dstApp,
            situationCue: "Check in with \(s.destination) Approach with Information \(s.weather.atisLetter). Arm APR / VNAV once cleared.",
            pilotInitialScript: "\(s.destination) Approach, \(cs), descending to \(interceptAlt) with information \(s.weather.atisLetter).",
            atcResponse: s.isIFR
                ? "\(shortCS), \(s.destination) Approach, maintain \(interceptAlt) until established, cleared \(s.approachName) approach. Contact Tower when established."
                : "\(shortCS), \(s.destination) Approach, cleared visual approach Runway \(s.destRunway), contact Tower.",
            pilotReadbackScript: s.isIFR
                ? "Maintain \(interceptAlt) until established, cleared \(s.approachName), \(shortCS)."
                : "Cleared visual Runway \(s.destRunway), \(shortCS).",
            readbackKeywords: s.isIFR ? [String(interceptAlt), "cleared"] : [s.destRunway, "cleared"],
            singleTransmission: false
        ))

        // 9. Final Tower / CTAF / Missed Approach
        if case .missedApproach(let divertTo) = s.event {
            list.append(ATCStep(
                id: "missed-final",
                title: "Minimums! TO/GA Missed Approach & Divert",
                facility: .tower,
                facilityName: "\(s.destination) Tower",
                frequencyKhz: dstTwr ?? dstCtaf,
                situationCue: "Below minimums at DA! Press TO/GA, verify auto-GPS missed approach, report 'Going Missed' & request diversion to \(divertTo).",
                pilotInitialScript: "\(s.destination) Tower, \(cs), going missed approach on the \(s.approachName), climbing published missed, requesting diversion to \(divertTo).",
                atcResponse: "\(shortCS), roger missed approach, climb and maintain 3000, fly published missed, contact Departure on \(Self.fmt(dstApp)) for diversion to \(divertTo).",
                pilotReadbackScript: "Climb and maintain 3000, published missed, over to Departure \(Self.fmt(dstApp)), \(shortCS).",
                readbackKeywords: ["3000", "missed"],
                singleTransmission: false
            ))
        } else if dstTowered, let twr = dstTwr {
            list.append(ATCStep(
                id: "tower-final",
                title: "Landing Clearance — \(s.destination) RWY \(s.destRunway)",
                facility: .tower,
                facilityName: "\(s.destination) Tower",
                frequencyKhz: twr,
                situationCue: "Switch to \(s.destination) Tower and report established inbound on \(s.approachName).",
                pilotInitialScript: "\(s.destination) Tower, \(cs), \(s.isIFR ? "inbound on the \(s.approachName)" : "5 miles out for Runway \(s.destRunway)").",
                atcResponse: "\(shortCS), \(s.destination) Tower, wind \(Int(s.weather.windDirectionMag)) at \(Int(s.weather.windSpeedKt)), Runway \(s.destRunway), cleared to land.",
                pilotReadbackScript: "Runway \(s.destRunway), cleared to land, \(shortCS).",
                readbackKeywords: [s.destRunway, "land"],
                singleTransmission: false
            ))
            if let gnd = dstGnd {
                list.append(ATCStep(
                    id: "dest-ground",
                    title: "Clear of Runway & Taxi to Parking",
                    facility: .ground,
                    facilityName: "\(s.destination) Ground",
                    frequencyKhz: gnd,
                    situationCue: "After landing rollout, clear Runway \(s.destRunway) and contact \(s.destination) Ground for taxi to FBO.",
                    pilotInitialScript: "\(s.destination) Ground, \(cs), clear of Runway \(s.destRunway), taxi to the FBO.",
                    atcResponse: "\(shortCS), taxi to the FBO via Alpha. Welcome to \(dstName).",
                    pilotReadbackScript: "Taxi to FBO via Alpha, \(shortCS).",
                    readbackKeywords: ["alpha"],
                    singleTransmission: false
                ))
            }
        } else {
            list.append(ATCStep(
                id: "dest-ctaf",
                title: "CTAF Final & Cancel IFR",
                facility: .ctaf,
                facilityName: "\(s.destination) CTAF",
                frequencyKhz: dstCtaf,
                situationCue: "Switch to \(s.destination) CTAF (\(Self.fmt(dstCtaf))), announce final Runway \(s.destRunway), land & cancel IFR.",
                pilotInitialScript: "\(dstName) traffic, \(cs), 3 mile final Runway \(s.destRunway), full stop, \(dstName).",
                atcResponse: "",
                pilotReadbackScript: nil,
                readbackKeywords: [s.destRunway],
                singleTransmission: true
            ))
        }

        return list
    }

    private func initialStepIndex(for start: SimStartPoint, in steps: [ATCStep]) -> Int {
        switch start {
        case .ramp: return 0
        case .holdShort:
            return steps.firstIndex(where: { $0.id.contains("takeoff") }) ?? 0
        case .enroute:
            return steps.firstIndex(where: { $0.id.contains("enroute") || $0.id.contains("departure") }) ?? 0
        case .approach:
            return steps.firstIndex(where: { $0.id.contains("dest-atis") || $0.id.contains("approach") }) ?? max(0, steps.count - 3)
        case .finalApproach:
            return steps.firstIndex(where: { $0.id.contains("final") || $0.id.contains("missed") }) ?? max(0, steps.count - 1)
        }
    }

    private func recordDebriefReport() {
        guard let s = activeScenario else { return }
        let completed = steps.filter(\.completed).count
        let pct = readbackChecksTotal > 0 ? Int((Double(readbackChecksMatched) / Double(readbackChecksTotal) * 100).rounded()) : 100
        let checksPassed = liveChecks.filter(\.satisfied).count
        let grade: String
        if wrongFreqAttempts == 0 && pct >= 90 {
            grade = "CHECKRIDE PASS · SHARP"
        } else if wrongFreqAttempts <= 2 && pct >= 70 {
            grade = "PASS · GOOD COMMS"
        } else {
            grade = "PRACTICE AGAIN"
        }
        var notes: [String] = []
        notes.append("Completed \(completed)/\(steps.count) real-world ATC & flight steps")
        notes.append("Radio readback accuracy: \(pct)%")
        if wrongFreqAttempts > 0 {
            notes.append("Frequency/MIC tuning corrections needed: \(wrongFreqAttempts)")
        } else {
            notes.append("Zero wrong-frequency or wrong-MIC transmissions!")
        }
        let report = MissionDebriefReport(
            scenarioTitle: s.title,
            route: s.routeBadge,
            completedAt: Date(),
            stepsCompleted: completed,
            totalSteps: steps.count,
            wrongFreqAttempts: wrongFreqAttempts,
            readbackScorePct: pct,
            cockpitChecksPassed: checksPassed,
            cockpitChecksTotal: max(1, liveChecks.count),
            grade: grade,
            highlights: notes
        )
        debriefReports.insert(report, at: 0)
        if debriefReports.count > 15 { debriefReports = Array(debriefReports.prefix(15)) }
        appendLog(.coach, station: "COMPLETE", text: "Flight complete — \(grade)! View full Radio + ACS Approach scorecard in Instructor (🎓).", badge: "DONE")
    }

    // MARK: - Helpers

    private func isListeningTo(frequencyKhz: Int, values: [DataRef: Double]) -> Bool {
        let com1 = Int((values[.com1Active] ?? 0).rounded())
        let com2 = Int((values[.com2Active] ?? 0).rounded())
        let l1 = (values[.listenCom1] ?? 1) >= 1
        let l2 = (values[.listenCom2] ?? 0) >= 1
        return (l1 && abs(com1 - frequencyKhz) <= 10) || (l2 && abs(com2 - frequencyKhz) <= 10)
    }

    private func lookupFreq(airport: String, codes: [String], excluding: Int? = nil) -> Int? {
        guard let radios = book.entries[airport]?.radios else { return nil }
        for code in codes {
            if let r = radios.first(where: { $0.code == code && $0.isVhfCom && $0.khz != excluding }) {
                return r.khz
            }
        }
        return radios.first(where: { $0.isVhfCom && $0.khz != excluding })?.khz
    }

    private func appendLog(_ speaker: RadioTranscriptEntry.Speaker, station: String, text: String, badge: String?) {
        transcript.insert(RadioTranscriptEntry(timestamp: Date(), speaker: speaker, station: station, text: text, badge: badge), at: 0)
        if transcript.count > 40 { transcript = Array(transcript.prefix(40)) }
    }

    private static func fmt(_ khz: Int) -> String {
        String(format: "%.3f", Double(khz) / 1000.0)
    }

    nonisolated static func phoneticCallsign(_ tail: String) -> String {
        let clean = tail.uppercased().trimmingCharacters(in: .whitespaces)
        let body = clean.hasPrefix("N") ? String(clean.dropFirst()) : clean
        return "Cirrus \(phoneticDigits(body))"
    }

    nonisolated static func phoneticDigits(_ raw: String) -> String {
        let map: [Character: String] = [
            "A": "Alpha", "B": "Bravo", "C": "Charlie", "D": "Delta", "E": "Echo",
            "F": "Foxtrot", "G": "Golf", "H": "Hotel", "I": "India", "J": "Juliet",
            "K": "Kilo", "L": "Lima", "M": "Mike", "N": "November", "O": "Oscar",
            "P": "Papa", "Q": "Quebec", "R": "Romeo", "S": "Sierra", "T": "Tango",
            "U": "Uniform", "V": "Victor", "W": "Whiskey", "X": "X-ray", "Y": "Yankee", "Z": "Zulu",
            "9": "Niner"
        ]
        return raw.uppercased().map { map[$0] ?? String($0) }.joined(separator: " ")
    }
}
