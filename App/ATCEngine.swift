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
        case .prompted: return "Copy-by-ear cues (tap Peek/Reveal if stuck)"
        case .checkride: return "No hints — look up freqs, copy on EFB & execute"
        }
    }
}

/// Controller delivery speed for copying onto an external EFB scratchpad.
enum ControllerPace: String, CaseIterable, Identifiable, Codable {
    case slow = "Slow"
    case normal = "Normal"
    case brisk = "Brisk"

    var id: String { rawValue }

    var speechRate: Float {
        switch self {
        case .slow: return 0.45
        case .normal: return 0.51
        case .brisk: return 0.56
        }
    }

    var segmentPauseSeconds: TimeInterval {
        switch self {
        case .slow: return 0.85
        case .normal: return 0.55
        case .brisk: return 0.30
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
    /// Segmented clearance chunks spoken with brief pauses so pilots can copy onto an external EFB scratchpad.
    var clearanceSegments: [String] = []
    /// Concise numbers-only repeat (altitudes, heading, frequency, squawk, runway) for "Say Again Numbers".
    var numbersSummary: String? = nil
    /// Spoken ATC confirmation when readback is correct.
    var readbackConfirmSpeech: String? = nil
    /// If true, transcript masks ATC clearance text in Copy-by-Ear mode until read back (or manually revealed).
    var maskClearanceText: Bool = false
    let pilotReadbackScript: String?
    /// Key tokens checked during voice readback (e.g. ["4512", "3000", "270", "120.050"]).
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

    var effectiveSegments: [String] {
        clearanceSegments.isEmpty ? (atcResponse.isEmpty ? [] : [atcResponse]) : clearanceSegments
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
    var isMasked: Bool = false
    var stepID: String? = nil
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
/// external-EFB Copy-by-Ear clearance trainer, and optional on-device Speech Recognition readback grader.
@MainActor
final class ATCEngine: ObservableObject {
    @Published var activeScenario: FlightScenario? = nil
    @Published var steps: [ATCStep] = []
    @Published var currentStepIndex: Int = 0
    @Published var liveChecks: [CockpitCheck] = []
    @Published var transcript: [RadioTranscriptEntry] = []
    @Published var debriefReports: [MissionDebriefReport] = []

    /// Persisted best grade per scenario ID so ScenarioPickerView shows completion badges (`X/22 Completed`).
    @Published private(set) var completedScenarioGrades: [String: String] = {
        (UserDefaults.standard.dictionary(forKey: "completedScenarioGrades") as? [String: String]) ?? [:]
    }()

    @Published var coachMode: RadioCoachMode = {
        if let raw = UserDefaults.standard.string(forKey: "radioCoachMode"),
           let mode = RadioCoachMode(rawValue: raw) { return mode }
        return .guided
    }() {
        didSet {
            UserDefaults.standard.set(coachMode.rawValue, forKey: "radioCoachMode")
            // Default Copy-by-Ear ON for Prompted & Checkride, OFF for Guided (user can override anytime)
            copyByEarEnabled = (coachMode != .guided)
        }
    }

    @Published var controllerPace: ControllerPace = {
        if let raw = UserDefaults.standard.string(forKey: "atcControllerPace"),
           let pace = ControllerPace(rawValue: raw) { return pace }
        return .normal
    }() {
        didSet { UserDefaults.standard.set(controllerPace.rawValue, forKey: "atcControllerPace") }
    }

    /// Masks ATC clearance text until read back (or tapped to reveal) so pilots copy onto their own EFB scratchpad by ear.
    @Published var copyByEarEnabled: Bool = {
        if UserDefaults.standard.object(forKey: "atcCopyByEar") != nil {
            return UserDefaults.standard.bool(forKey: "atcCopyByEar")
        }
        let modeRaw = UserDefaults.standard.string(forKey: "radioCoachMode") ?? RadioCoachMode.guided.rawValue
        return modeRaw != RadioCoachMode.guided.rawValue
    }() {
        didSet { UserDefaults.standard.set(copyByEarEnabled, forKey: "atcCopyByEar") }
    }

    /// Optional auto-pause when an airborne clearance (hold / vectors / approach) is spoken so you can jot on your EFB.
    @Published var autoPauseWhileCopying: Bool = {
        UserDefaults.standard.bool(forKey: "atcAutoPauseCopying")
    }() {
        didSet { UserDefaults.standard.set(autoPauseWhileCopying, forKey: "atcAutoPauseCopying") }
    }

    /// When ON, ATC proactively initiates handoffs at real flight milestones (climbout, arrival, final, landing rollout).
    @Published var proactiveHandoffsEnabled: Bool = {
        UserDefaults.standard.object(forKey: "atcProactiveHandoffs") == nil
            ? true : UserDefaults.standard.bool(forKey: "atcProactiveHandoffs")
    }() {
        didSet { UserDefaults.standard.set(proactiveHandoffsEnabled, forKey: "atcProactiveHandoffs") }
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
    /// Counts microphone starts. Opening it takes time (permission, audio session), and the pilot may
    /// let go meanwhile: a start whose number is no longer `micStart` must not open the microphone.
    private(set) var micStart = 0
    private(set) var isStartingMic = false

    /// nil when the microphone is already open or opening.
    func beginMicStart() -> Int? {
        guard !isListeningMic, !isStartingMic else { return nil }
        micStart += 1
        isStartingMic = true
        return micStart
    }

    func isCurrentMicStart(_ start: Int) -> Bool { isStartingMic && start == micStart }

    /// Ends the start, because the microphone opened or could not.
    func finishMicStart(_ start: Int) {
        if start == micStart { isStartingMic = false }
    }

    /// The pilot let go before the microphone opened.
    func cancelMicStart() {
        isStartingMic = false
        micStart += 1
    }
    @Published var micInputLevel: Float = 0.0
    @Published var liveSpokenText: String = ""
    @Published var lastReadbackEvaluation: (matched: [String], missed: [String])? = nil
    @Published var needsReadbackCorrection: Bool = false
    /// In silent (non-mic) Copy-by-Ear mode, lets pilot read back from their EFB notes then compare against exact ATC text.
    @Published var awaitingScratchpadSelfCheck: Bool = false
    @Published var frequencyWarning: String? = nil
    @Published var activeATISStation: String? = nil
    @Published var copiedDepartureATIS: Bool = false
    @Published var copiedDestinationATIS: Bool = false
    @Published var missionComplete: Bool = false
    @Published var hasUnreadATC: Bool = false

    // MARK: - Free-Flight AI IFR Controller State (Gemini + Offline Fallback)
    @Published var atcMode: ATCMode = {
        if let raw = UserDefaults.standard.string(forKey: "atcOperatingMode"),
           let mode = ATCMode(rawValue: raw) { return mode }
        return .scenarios
    }() {
        didSet { UserDefaults.standard.set(atcMode.rawValue, forKey: "atcOperatingMode") }
    }
    @Published var filedIFRFlight: FiledIFRFlight? = nil
    @Published var activeIFRClearance = ActiveIFRClearance()
    @Published var aiPipelineMode: GeminiATCPipelineMode = {
        if let raw = UserDefaults.standard.string(forKey: "atcGeminiPipelineMode"),
           let mode = GeminiATCPipelineMode(rawValue: raw) { return mode }
        return .structured
    }() {
        didSet { UserDefaults.standard.set(aiPipelineMode.rawValue, forKey: "atcGeminiPipelineMode") }
    }
    @Published var aiTTSQuality: GeminiTTSQuality = {
        if let raw = UserDefaults.standard.string(forKey: "atcGeminiTTSQuality"),
           let q = GeminiTTSQuality(rawValue: raw) { return q }
        return .fast
    }() {
        didSet { UserDefaults.standard.set(aiTTSQuality.rawValue, forKey: "atcGeminiTTSQuality") }
    }
    @Published var aiPartyLineEnabled: Bool = {
        UserDefaults.standard.object(forKey: "atcPartyLineEnabled") == nil
            ? true : UserDefaults.standard.bool(forKey: "atcPartyLineEnabled")
    }() {
        didSet { UserDefaults.standard.set(aiPartyLineEnabled, forKey: "atcPartyLineEnabled") }
    }
    @Published var aiTestStatus: String? = nil
    @Published var aiIsTestingKey: Bool = false
    @Published var aiIsThinking: Bool = false
    /// Changes when an AI flight starts or ends: a reply that arrives after that is dropped.
    var aiSession = 0
    var aiPendingTurns = 0 {
        didSet { if aiIsThinking != (aiPendingTurns > 0) { aiIsThinking = aiPendingTurns > 0 } }
    }
    /// The last turn asked for. Each waits for the one before, so that replies keep their order.
    var aiLastTurn: Task<Void, Never>?
    var liveReconnect: Task<Void, Never>?
    var lastMetarFetch = Date.distantPast
    @Published var aiStatusLine: String = "Idle"
    @Published var aiLastSuggestion: String? = nil
    @Published var aiLastResponse: GeminiATCResponse? = nil
    @Published var aiUsingOfflineFallback: Bool = false
    @Published var hasGeminiAPIKey: Bool = (GeminiKeychain.loadAPIKey()?.isEmpty == false)

    let geminiClient = GeminiATCClient()
    let liveSession = GeminiLiveATCSession()
    let ifrDirector = IFRControllerDirector()
    var aiLastAudioData: Data? = nil
    var freeFlightPCM16Buffer = Data()
    var lastFreeFlightATISAt: Date = .distantPast
    var freeFlightATISLoopCount: Int = 0
    var freeFlightATISConfirmed: Bool = false
    var lastPartyLineAt: Date = .distantPast
    var onATCSyncBroadcast: ((ATCSyncSnapshot) -> Void)?
    var onCompanionPTTPress: (() -> Void)?
    var onCompanionPTTBegin: (() -> Void)?
    var onCompanionPTTEnd: (() -> Void)?

    // Telemetry / scoring counters
    private var wrongFreqAttempts = 0
    private var readbackChecksTotal = 0
    private var readbackChecksMatched = 0
    private var eventTriggered = false
    private var missedPromptTriggered = false
    private var firedHandoffs: Set<String> = []
    private var scenarioLoadedAt: Date = Date()
    private var lastPreloadSetting: Bool = true
    private var lastStartPoint: SimStartPoint = .ramp
    /// The scenario was picked while connected to X-Plane, so its route is not loaded yet.
    private(set) var needsLoadInTrainer = false

    weak var link: XPlaneLink?
    weak var navigator: Navigator?
    weak var simulator: FlightSimulator?
    var book: AirportBook = AirportBook()
    private var runways: RunwayDatabase = .empty
    private var databasesLoaded = false
    private var dbLoadTask: Task<Void, Never>?

    private var monitorTimer: Timer?
    private var lastATISSpokenAt: Date = .distantPast
    private var tunedATISSeconds: Double = 0
    private var depAtisKhz: Int? = nil
    private var dstAtisKhz: Int? = nil

    // On-device Speech Recognition
    var speechAudioEngine: AVAudioEngine?
    var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    var recognitionTask: SFSpeechRecognitionTask?
    let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))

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

    var completedCount: Int {
        FlightScenario.all.filter { completedScenarioGrades[$0.id] != nil }.count
    }

    func attach(link: XPlaneLink, navigator: Navigator, simulator: FlightSimulator) {
        self.link = link
        self.navigator = navigator
        self.simulator = simulator
        if !databasesLoaded {
            databasesLoaded = true
            dbLoadTask = Task {
                await simulator.ensureDatabasesLoaded()
                self.book = simulator.book.entries.isEmpty ? await Task.detached { AirportBook.load() }.value : simulator.book
                self.runways = simulator.runways.byAirport.isEmpty ? await Task.detached { RunwayDatabase.load() }.value : simulator.runways
            }
        }
        startMonitor()
    }

    /// Awaits AirportBook & RunwayDatabase so initial cold-boot scenarios never build with empty airport frequencies.
    func ensureDatabasesLoaded() async {
        if let task = dbLoadTask {
            await task.value
        } else if book.entries.isEmpty {
            await simulator?.ensureDatabasesLoaded()
            if let sim = simulator, !sim.book.entries.isEmpty {
                self.book = sim.book
                self.runways = sim.runways
            } else {
                async let b = Task.detached { AirportBook.load() }.value
                async let r = Task.detached { RunwayDatabase.load() }.value
                self.book = await b
                self.runways = await r
            }
        }
    }

    func startMonitor() {
        monitorTimer?.invalidate()
        monitorTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stopAll() {
        cancelMicStart()
        stopVoiceRecognition(evaluate: false)
        CockpitAudio.shared.stopRadioSpeech()
        activeATISStation = nil
    }

    func markATCRead() {
        if hasUnreadATC { hasUnreadATC = false }
    }

    // MARK: - Load, Restart & Reposition Sync

    func loadScenario(_ scenario: FlightScenario, startPoint: SimStartPoint = .ramp, preloadPlan: Bool = true) {
        stopAll()
        activeScenario = scenario
        lastPreloadSetting = preloadPlan
        lastStartPoint = startPoint
        UserDefaults.standard.set(scenario.id, forKey: "lastPracticeScenarioID")

        transcript = []
        lastReadbackEvaluation = nil
        needsReadbackCorrection = false
        awaitingScratchpadSelfCheck = false
        frequencyWarning = nil
        copiedDepartureATIS = (startPoint != .ramp)
        copiedDestinationATIS = false
        missionComplete = false
        hasUnreadATC = false
        wrongFreqAttempts = 0
        readbackChecksTotal = 0
        readbackChecksMatched = 0
        eventTriggered = false
        missedPromptTriggered = false
        firedHandoffs = []
        scenarioLoadedAt = Date()

        // Connected to X-Plane, the route being flown stays: the scenario loads when the trainer starts.
        let inTrainer = link?.isBench == true
        needsLoadInTrainer = !inTrainer
        if inTrainer { navigator?.setAsideLivePlan() }
        let navDB = navigator?.database ?? .none
        let built = scenario.buildWaypoints(database: navDB, includeApproach: preloadPlan)
        if inTrainer && preloadPlan && !built.waypoints.isEmpty {
            navigator?.loadScenarioPlan(built.waypoints, destination: scenario.destination)
        } else if inTrainer && !preloadPlan {
            navigator?.clear()
            UserDefaults.standard.set(scenario.destination, forKey: "destination")
        }

        if case .coldTempComp(let tempC) = scenario.event, inTrainer {
            navigator?.destTempC = Double(tempC)
        } else if inTrainer {
            navigator?.tempCompEnabled = false
            navigator?.destTempC = nil
        }

        // Resolve real frequencies from AirportBook
        depAtisKhz = lookupFreq(airport: scenario.departure, codes: ["ATIS"])
        dstAtisKhz = lookupFreq(airport: scenario.destination, codes: ["ATIS"])
        steps = buildSteps(for: scenario)
        currentStepIndex = initialStepIndex(for: startPoint, in: steps)

        let firstFreq = currentStep?.frequencyKhz ?? depAtisKhz ?? lookupFreq(airport: scenario.departure, codes: ["UNICOM", "CLNC", "GND"]) ?? 123050
        let nextFreq = steps.indices.contains(currentStepIndex + 1) ? steps[currentStepIndex + 1].frequencyKhz
            : (lookupFreq(airport: scenario.departure, codes: ["CLNC", "GND", "TWR", "APP", "UNICOM"], excluding: firstFreq) ?? 121900)

        simulator?.configureFlight(
            departure: scenario.departure,
            destination: scenario.destination,
            depRunway: scenario.depRunway,
            destRunway: scenario.destRunway,
            cruiseAltFt: scenario.cruiseAltitudeFt,
            weather: scenario.weather,
            startPoint: startPoint,
            initialCom1Khz: firstFreq,
            standbyCom1Khz: nextFreq,
            initialNav1Khz: built.localizerKhz ?? 11090,
            squawk: startPoint == .ramp ? 1200 : scenario.assignedSquawk,
            database: navDB,
            runwayDB: runways.byAirport.isEmpty ? nil : runways,
            airportBook: book.entries.isEmpty ? nil : book
        )

        // Mark prior steps completed if jumping straight to mid-flight
        for i in 0..<currentStepIndex where steps.indices.contains(i) {
            steps[i].completed = true
            steps[i].initialTransmitted = true
            steps[i].atcSpoken = true
            steps[i].readbackCompleted = true
        }

        appendLog(.coach, station: "BRIEFING", text: "\(scenario.routeBadge) · \(scenario.title). \(scenario.briefing)", badge: scenario.isIFR ? "IFR" : "VFR")
        if !inTrainer {
            appendLog(.coach, station: "BRIEFING", text: "Turn on the Offline Flight Trainer in Settings to fly this scenario. Your flight plan has not been changed.", badge: nil)
        }
        refreshLiveChecks()
    }

    /// Repositions the aircraft AND keeps ATC step, squawk, baro, and standby frequency synced!
    func repositionAndSync(to start: SimStartPoint) {
        guard let scenario = activeScenario else {
            simulator?.reposition(to: start)
            return
        }
        stopAll()
        lastStartPoint = start
        scenarioLoadedAt = Date()
        eventTriggered = false
        missedPromptTriggered = false
        needsReadbackCorrection = false
        awaitingScratchpadSelfCheck = false
        lastReadbackEvaluation = nil
        frequencyWarning = nil
        missionComplete = false

        simulator?.reposition(to: start)
        if let link {
            link.set(.squawk, to: Double(start == .ramp ? 1200 : scenario.assignedSquawk))
        }

        let targetIdx = initialStepIndex(for: start, in: steps)
        currentStepIndex = targetIdx
        for i in steps.indices {
            let done = i < targetIdx
            steps[i].completed = done
            steps[i].initialTransmitted = done
            steps[i].atcSpoken = done
            steps[i].readbackCompleted = done
        }

        if let link, let step = currentStep {
            link.set(.com1Active, to: Double(step.frequencyKhz))
            if steps.indices.contains(currentStepIndex + 1) {
                link.set(.com1Standby, to: Double(steps[currentStepIndex + 1].frequencyKhz))
            }
        }
        appendLog(.coach, station: "REPOSITION", text: "Repositioned to \(start.rawValue) — ATC synced to Step \(currentStepIndex + 1): \(currentStep?.title ?? "Ready").", badge: "SYNC")
        refreshLiveChecks()
    }

    /// Restarts the active scenario cleanly (great for repeating an approach or full flight).
    func restartCurrentScenario(at startPoint: SimStartPoint? = nil) {
        guard let scenario = activeScenario else { return }
        loadScenario(scenario, startPoint: startPoint ?? lastStartPoint, preloadPlan: lastPreloadSetting)
    }

    /// Ensures a scenario is ready whenever Offline Mode turns on — resumes last flown scenario if saved!
    func ensureDefaultScenarioLoaded() async {
        await ensureDatabasesLoaded()
        guard activeScenario == nil else { return }
        let savedID = UserDefaults.standard.string(forKey: "lastPracticeScenarioID")
        let chosen = FlightScenario.all.first(where: { $0.id == savedID })
            ?? FlightScenario.all.first(where: { $0.id == "ifr-05-kuza-kgsp" })
            ?? FlightScenario.all.first
        if let chosen {
            loadScenario(chosen, startPoint: .ramp, preloadPlan: true)
        }
    }

    // MARK: - Push-to-Talk, Copy-by-Ear & Readback Interaction

    /// Primary PTT tap action (silent mode or tap-to-toggle mic).
    func handlePTTPress() {
        if link?.isCompanionRelayed == true {
            onCompanionPTTPress?()
            return
        }
        if atcMode == .freeFlightAI {
            toggleFreeFlightPTT()
            return
        }
        guard link?.isBench == true, activeScenario != nil else { return }
        CockpitAudio.shared.stopRadioSpeech()
        frequencyWarning = nil
        hasUnreadATC = false

        if voiceRecognitionEnabled {
            if isStartingMic {
                cancelMicStart()
            } else if isListeningMic {
                stopVoiceRecognition(evaluate: true)
            } else {
                startVoiceRecognition()
            }
        } else {
            executeCurrentTransmission(spokenTranscript: nil)
        }
    }

    /// Yoke-style press-and-hold PTT begin (only activates mic when Voice Mic Check is ON).
    func beginHoldPTT() {
        if link?.isCompanionRelayed == true {
            onCompanionPTTBegin?()
            return
        }
        if atcMode == .freeFlightAI {
            if !isListeningMic { beginFreeFlightPTT() }
            return
        }
        guard link?.isBench == true, activeScenario != nil, voiceRecognitionEnabled, !isListeningMic else { return }
        CockpitAudio.shared.stopRadioSpeech()
        frequencyWarning = nil
        hasUnreadATC = false
        startVoiceRecognition()
    }

    /// Yoke-style press-and-hold PTT release.
    func endHoldPTT() {
        if link?.isCompanionRelayed == true {
            onCompanionPTTEnd?()
            return
        }
        if atcMode == .freeFlightAI {
            endFreeFlightPTT()
            return
        }
        if isStartingMic { cancelMicStart() }
        guard isListeningMic else { return }
        stopVoiceRecognition(evaluate: true)
    }

    /// Silent fallback button ("1-Tap") always available even when voice recognition is on.
    func simulateTransmissionNow() {
        if isStartingMic { cancelMicStart() }
        if isListeningMic { stopVoiceRecognition(evaluate: false) }
        executeCurrentTransmission(spokenTranscript: nil)
    }

    /// Escape hatch if dictation misheard a word during the ATC readback correction loop.
    func acceptReadbackOverride() {
        guard steps.indices.contains(currentStepIndex) else { return }
        needsReadbackCorrection = false
        awaitingScratchpadSelfCheck = false
        unmaskTranscript(forStepID: steps[currentStepIndex].id)
        if let confirm = steps[currentStepIndex].readbackConfirmSpeech {
            appendLog(.atc, station: steps[currentStepIndex].facilityName, text: confirm, badge: "OK")
            CockpitAudio.shared.speakRadio(confirm, pitch: steps[currentStepIndex].facility.voicePitch, rate: controllerPace.speechRate)
        }
        steps[currentStepIndex].readbackCompleted = true
        steps[currentStepIndex].completed = true
        advanceStepIfNeeded()
    }

    /// Completes the silent "Compare With My Scratchpad" self-check after reading back from your EFB notes.
    func confirmScratchpadSelfCheck() {
        guard steps.indices.contains(currentStepIndex) else { return }
        let step = steps[currentStepIndex]
        awaitingScratchpadSelfCheck = false
        unmaskTranscript(forStepID: step.id)
        readbackChecksTotal += max(1, step.readbackKeywords.count)
        readbackChecksMatched += max(1, step.readbackKeywords.count)
        let readbackText = step.pilotReadbackScript ?? "Roger, \(shortCallsign)."
        appendLog(.pilot, station: "YOU (\(step.frequencyMHz))", text: readbackText, badge: "EFB ✓")
        if let confirm = step.readbackConfirmSpeech {
            appendLog(.atc, station: step.facilityName, text: confirm, badge: "ROGER")
            CockpitAudio.shared.speakRadio(confirm, pitch: step.facility.voicePitch, rate: controllerPace.speechRate)
        }
        steps[currentStepIndex].readbackCompleted = true
        steps[currentStepIndex].completed = true
        advanceStepIfNeeded()
    }

    /// Reveals a masked Copy-by-Ear transcript entry on tap.
    func revealTranscriptEntry(_ id: UUID) {
        if let idx = transcript.firstIndex(where: { $0.id == id }) {
            transcript[idx].isMasked = false
        }
    }

    /// Advances to the next step manually if the pilot wants to skip ahead.
    func skipCurrentStep() {
        guard steps.indices.contains(currentStepIndex) else { return }
        needsReadbackCorrection = false
        awaitingScratchpadSelfCheck = false
        unmaskTranscript(forStepID: steps[currentStepIndex].id)
        steps[currentStepIndex].completed = true
        advanceStepIfNeeded()
    }

    /// Replays the full ATC transmission at the current Controller Pace.
    func sayAgain() {
        if atcMode == .freeFlightAI {
            sayAgainFreeFlight(numbersOnly: false)
            return
        }
        guard let step = currentStep else { return }
        if step.atcSpoken {
            CockpitAudio.shared.speakRadioSegments(
                step.effectiveSegments,
                pitch: step.facility.voicePitch,
                rate: controllerPace.speechRate,
                pauseSeconds: controllerPace.segmentPauseSeconds
            )
        } else if step.facility == .atis {
            speakATISBroadcast(forDestination: step.id.contains("dest"))
        }
    }

    /// Replays the clearance at Slow / Student pace with generous breath pauses for EFB scratchpad copying.
    func sayAgainSlower() {
        guard let step = currentStep else { return }
        if step.atcSpoken {
            CockpitAudio.shared.speakRadioSegments(
                step.effectiveSegments,
                pitch: step.facility.voicePitch,
                rate: ControllerPace.slow.speechRate,
                pauseSeconds: 1.05
            )
        } else if step.facility == .atis {
            speakATISBroadcast(forDestination: step.id.contains("dest"), slower: true)
        }
    }

    /// Repeats ONLY the key numbers (altitudes, heading, departure freq, squawk, runway) — like asking "Say again squawk / altitudes".
    func sayAgainNumbers() {
        if atcMode == .freeFlightAI {
            sayAgainFreeFlight(numbersOnly: true)
            return
        }
        guard let step = currentStep else { return }
        if let nums = step.numbersSummary, !nums.isEmpty {
            let parts = nums.components(separatedBy: " | ")
            CockpitAudio.shared.speakRadioSegments(
                parts,
                pitch: step.facility.voicePitch,
                rate: ControllerPace.slow.speechRate,
                pauseSeconds: 0.75
            )
            appendLog(.atc, station: step.facilityName, text: "(Numbers repeat) \(nums.replacingOccurrences(of: " | ", with: ". "))", badge: "NUMS", isMasked: copyByEarEnabled && step.maskClearanceText, stepID: step.id)
        } else {
            sayAgainSlower()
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
            // 1. Pilot Initial Call -> ATC Responds with segmented copyable cadence!
            let pilotText = spokenTranscript?.isEmpty == false ? spokenTranscript! : step.pilotInitialScript
            appendLog(.pilot, station: "YOU (\(step.frequencyMHz))", text: pilotText, badge: nil)
            steps[currentStepIndex].initialTransmitted = true

            if !step.atcResponse.isEmpty {
                steps[currentStepIndex].atcSpoken = true
                let shouldMask = copyByEarEnabled && step.maskClearanceText
                appendLog(.atc, station: step.facilityName, text: step.atcResponse, badge: step.frequencyMHz, isMasked: shouldMask, stepID: step.id)
                CockpitAudio.shared.speakRadioSegments(
                    step.effectiveSegments,
                    pitch: step.facility.voicePitch,
                    rate: controllerPace.speechRate,
                    pauseSeconds: controllerPace.segmentPauseSeconds
                )
                // Optional auto-pause when copying a complex airborne clearance onto your EFB
                if autoPauseWhileCopying && step.maskClearanceText, let sim = simulator, !sim.phase.isOnGround {
                    sim.isPaused = true
                }
            }
            if step.singleTransmission || step.pilotReadbackScript == nil {
                steps[currentStepIndex].readbackCompleted = true
                steps[currentStepIndex].completed = true
                advanceStepIfNeeded()
            }
        } else if !step.readbackCompleted {
            // 2. Pilot Readback (from external EFB scratchpad!)
            if let spoken = spokenTranscript, !spoken.isEmpty {
                let eval = Self.evaluateReadback(spoken: spoken, requiredKeywords: step.readbackKeywords)
                lastReadbackEvaluation = eval
                readbackChecksTotal += max(1, step.readbackKeywords.count)
                readbackChecksMatched += eval.matched.count

                if !eval.missed.isEmpty {
                    // Authentic ATC correction loop: ATC catches the missed item and waits for corrected readback!
                    needsReadbackCorrection = true
                    appendLog(.pilot, station: "YOU (\(step.frequencyMHz))", text: spoken, badge: "\(eval.matched.count)/\(step.readbackKeywords.count)")
                    let correction = "\(shortCallsign), negative — verify \(eval.missed.joined(separator: ", ")). Read back."
                    appendLog(.atc, station: step.facilityName, text: correction, badge: "VERIFY", isMasked: false, stepID: step.id)
                    CockpitAudio.shared.speakRadio(correction, pitch: step.facility.voicePitch, rate: controllerPace.speechRate)
                    refreshLiveChecks()
                    return
                }

                // All mandatory readback items matched!
                needsReadbackCorrection = false
                unmaskTranscript(forStepID: step.id)
                appendLog(.pilot, station: "YOU (\(step.frequencyMHz))", text: spoken, badge: "READBACK ✓")
                if let confirm = step.readbackConfirmSpeech {
                    appendLog(.atc, station: step.facilityName, text: confirm, badge: "ROGER")
                    CockpitAudio.shared.speakRadio(confirm, pitch: step.facility.voicePitch, rate: controllerPace.speechRate)
                }
                steps[currentStepIndex].readbackCompleted = true
                steps[currentStepIndex].completed = true
                advanceStepIfNeeded()
            } else {
                // Silent / Paper EFB mode (Voice Mic OFF):
                // If Copy-by-Ear is active on a masked clearance, let pilot read back aloud from their EFB
                // and compare with the exact clearance card before advancing!
                if copyByEarEnabled && step.maskClearanceText && !awaitingScratchpadSelfCheck {
                    awaitingScratchpadSelfCheck = true
                    unmaskTranscript(forStepID: step.id)
                    refreshLiveChecks()
                    return
                }
                confirmScratchpadSelfCheck()
            }
        }
        refreshLiveChecks()
    }

    private func unmaskTranscript(forStepID stepID: String) {
        for i in transcript.indices where transcript[i].stepID == stepID {
            transcript[i].isMasked = false
        }
    }

    private func advanceStepIfNeeded() {
        needsReadbackCorrection = false
        awaitingScratchpadSelfCheck = false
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

    // MARK: - 1 Hz Background Monitor (ATIS Loop, Auto-ATIS, Proactive Handoffs, Scripted Events)

    private func tick() {
        if atcMode == .freeFlightAI {
            tickFreeFlightAI()
            return
        }
        guard let link, link.isBench, let scenario = activeScenario else { return }
        let v = link.values

        // 1. Live ATIS frequency monitoring + auto-complete once listened & Baro set
        checkATISBroadcast(values: v, scenario: scenario)

        // 2. Proactive ATC handoffs at real flight milestones
        if proactiveHandoffsEnabled {
            checkProactiveHandoffs(values: v, scenario: scenario)
        }

        // 3. Scripted mid-flight events (with 15s settle grace period!) & Missed Approach DA check
        checkScriptedScenarioEvent(values: v, scenario: scenario)

        // 4. Refresh live cockpit-action checks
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
            if tunedATISSeconds >= 4.0 {
                if isDest { copiedDestinationATIS = true } else { copiedDepartureATIS = true }
                // Auto-complete the active ATIS step once pilot listened >= 4s AND set PFD Baro!
                if let step = currentStep, step.facility == .atis,
                   step.id.contains("dest") == isDest {
                    let baro = values[.baro] ?? 29.92
                    if abs(baro - scenario.weather.altimeterInHg) <= 0.025 {
                        steps[currentStepIndex].initialTransmitted = true
                        steps[currentStepIndex].atcSpoken = true
                        steps[currentStepIndex].readbackCompleted = true
                        steps[currentStepIndex].completed = true
                        unmaskTranscript(forStepID: step.id)
                        advanceStepIfNeeded()
                    }
                }
            }
            let alreadyCopied = isDest ? copiedDestinationATIS : copiedDepartureATIS
            if !alreadyCopied && !CockpitAudio.shared.isRadioSpeaking && Date().timeIntervalSince(lastATISSpokenAt) > 26.0 && !isListeningMic {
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

    private func speakATISBroadcast(forDestination: Bool, slower: Bool = false) {
        guard let scenario = activeScenario else { return }
        lastATISSpokenAt = Date()
        let apt = forDestination ? scenario.destination : scenario.departure
        let aptName = book.entries[apt]?.name ?? apt
        let rwy = forDestination ? scenario.destRunway : scenario.depRunway
        let wx = scenario.weather
        let wDir = String(format: "%03.0f", wx.windDirectionMag == 0 ? 360 : wx.windDirectionMag)
        let gustStr = wx.windGustKt.map { ", gusts \(Int($0))" } ?? ""
        let altStr = String(format: "%.2f", wx.altimeterInHg).replacingOccurrences(of: ".", with: " point ")
        let appNote = forDestination && scenario.isIFR ? "Expect \(scenario.approachName)." : ""
        let segments = [
            "\(aptName) information \(wx.atisLetter).",
            "Wind \(wDir) at \(Int(wx.windSpeedKt))\(gustStr). Visibility \(Int(wx.visibilitySM)).",
            "Sky condition \(wx.skyCondition). Temperature \(wx.tempC), dewpoint \(wx.dewpointC).",
            "Altimeter \(altStr).",
            "Landing and departing Runway \(rwy). \(appNote)",
            "Advise on initial contact you have information \(wx.atisLetter)."
        ]
        let fullText = segments.joined(separator: " ")
        let shouldMask = copyByEarEnabled && !(forDestination ? copiedDestinationATIS : copiedDepartureATIS)
        appendLog(.atis, station: "\(apt) ATIS", text: fullText, badge: "INFO \(wx.atisLetter.prefix(1))", isMasked: shouldMask, stepID: forDestination ? "dest-atis" : "dep-atis")
        let pace = slower ? ControllerPace.slow : controllerPace
        CockpitAudio.shared.speakRadioSegments(segments, pitch: 0.94, rate: pace.speechRate, pauseSeconds: pace.segmentPauseSeconds, interrupt: true)
    }

    private func checkProactiveHandoffs(values: [DataRef: Double], scenario: FlightScenario) {
        guard let sim = simulator, !sim.isPaused, Date().timeIntervalSince(scenarioLoadedAt) > 6.0 else { return }
        let agl = values[.radioAltitude] ?? 0
        let gs = values[.groundSpeed] ?? 0

        // 1. Tower -> Departure handoff climbing through 700 ft AGL
        if !firedHandoffs.contains("dep"), sim.phase == .climb, agl >= 700,
           let depStep = steps.first(where: { $0.id == "departure" }), !depStep.completed {
            firedHandoffs.insert("dep")
            let msg = "\(shortCallsign), contact \(depStep.facilityName) on \(depStep.frequencyMHz)."
            announceProactive(station: "\(scenario.departure) Tower", text: msg, pitch: 1.02, badge: depStep.frequencyMHz)
        }

        // 2. Center -> Approach handoff within 25 NM of destination
        if !firedHandoffs.contains("app"), scenario.departure != scenario.destination,
           !sim.phase.isOnGround, sim.distanceToDestinationNM > 8, sim.distanceToDestinationNM <= 25,
           let appStep = steps.first(where: { $0.id == "approach" }), !appStep.completed {
            firedHandoffs.insert("app")
            let msg = "\(shortCallsign), contact \(appStep.facilityName) on \(appStep.frequencyMHz) with \(scenario.destination) weather."
            announceProactive(station: "Center", text: msg, pitch: 1.08, badge: appStep.frequencyMHz)
        }

        // 3. Approach -> Tower handoff established within 6.5 NM on approach
        if !firedHandoffs.contains("twr"), sim.phase == .approach,
           sim.distanceToDestinationNM > 1.5, sim.distanceToDestinationNM <= 6.5,
           let twrStep = steps.first(where: { $0.id == "tower-final" || $0.id == "missed-final" }), !twrStep.completed {
            firedHandoffs.insert("twr")
            let msg = "\(shortCallsign), contact \(twrStep.facilityName) on \(twrStep.frequencyMHz)."
            announceProactive(station: "\(scenario.destination) Approach", text: msg, pitch: 0.95, badge: twrStep.frequencyMHz)
        }

        // 4. Tower -> Ground handoff after landing rollout slows below 25 kt
        if !firedHandoffs.contains("gnd"), sim.phase == .landingRoll, gs < 25,
           let gndStep = steps.first(where: { $0.id == "dest-ground" }), !gndStep.completed {
            firedHandoffs.insert("gnd")
            let msg = "\(shortCallsign), turn off when able, contact \(gndStep.facilityName) on \(gndStep.frequencyMHz)."
            announceProactive(station: "\(scenario.destination) Tower", text: msg, pitch: 1.02, badge: gndStep.frequencyMHz)
        }
    }

    private func announceProactive(station: String, text: String, pitch: Float, badge: String) {
        hasUnreadATC = true
        appendLog(.atc, station: station, text: text, badge: badge)
        if !isListeningMic {
            CockpitAudio.shared.speakRadio(text, pitch: pitch, rate: controllerPace.speechRate, interrupt: false)
        }
    }

    private func checkScriptedScenarioEvent(values: [DataRef: Double], scenario: FlightScenario) {
        guard let sim = simulator, !sim.phase.isOnGround else { return }

        // Special Missed Approach DA monitor (Scenario #11 or any LIFR scenario below minimums)
        if case .missedApproach = scenario.event, !missedPromptTriggered {
            let indAlt = values[.altitude] ?? 9999
            let da = Double(scenario.minimumsFt ?? 250)
            let togaPressed = (values[.togaStatus] ?? 0) >= 1
            if togaPressed || (sim.phase == .approach && indAlt <= da + 40 && sim.isInIMC) {
                missedPromptTriggered = true
                hasUnreadATC = true
                if let missedIdx = steps.firstIndex(where: { $0.id == "missed-final" }) {
                    currentStepIndex = missedIdx
                }
                let cue = togaPressed
                    ? "TO/GA active! Climbing published missed — report 'Going Missed' to Tower."
                    : "MINIMUMS (\(Int(da)) ft) — Still IMC, runway NOT in sight! Press TO/GA and call Going Missed!"
                appendLog(.coach, station: "MINIMUMS", text: cue, badge: "GO AROUND")
            }
        }

        guard !eventTriggered else { return }
        // Require at least 15 seconds after loading/repositioning so cruise starts don't fire instantaneously!
        guard Date().timeIntervalSince(scenarioLoadedAt) >= 15.0 else { return }
        let agl = values[.radioAltitude] ?? 0
        guard agl > 1500 else { return }
        guard sim.distanceFromDepartureNM > 8.0 || sim.phase == .cruise else { return }

        switch scenario.event {
        case .none, .missedApproach, .coldTempComp:
            break
        case .enrouteHold(let fix, let radial, let rightTurns, let efc):
            eventTriggered = true
            hasUnreadATC = true
            let dir = rightTurns ? "right" : "left"
            let segs = [
                "\(spokenCallsign), expect holding at \(fix).",
                "Hold on the \(radial) radial, \(dir) turns, 1 minute legs.",
                "Maintain \(Int(scenario.cruiseAltitudeFt)), expect further clearance in \(efc) minutes."
            ]
            appendLog(.atc, station: "CENTER", text: segs.joined(separator: " "), badge: "HOLD", isMasked: copyByEarEnabled, stepID: "enroute-hold")
            CockpitAudio.shared.speakRadioSegments(segs, pitch: 1.05, rate: controllerPace.speechRate, pauseSeconds: controllerPace.segmentPauseSeconds)
            if autoPauseWhileCopying { sim.isPaused = true }
        case .com1Failure:
            eventTriggered = true
            hasUnreadATC = true
            link?.set(.failCom1, to: 6)
            appendLog(.coach, station: "EVENT", text: "COM 1 transceiver has failed! Squawk 7600 and switch PMA1000BT Audio Panel to MIC 2 / COM 2 to re-establish contact.", badge: "FAIL")
        case .ahrsFailure:
            eventTriggered = true
            hasUnreadATC = true
            link?.set(.failAhars, to: 6)
            appendLog(.coach, station: "EVENT", text: "Primary AHRS attitude failure (Red-X)! Transition your instrument scan to the GI 275 Standby and notify Approach.", badge: "FAIL")
        case .engineFailure:
            eventTriggered = true
            hasUnreadATC = true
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
            label: coachMode == .checkride ? "Tune \(step.facility.rawValue) freq" : "Tune \(step.facilityName) \(step.frequencyMHz)",
            detail: "COM\(mic == 7 ? "2" : "1") active",
            satisfied: freqTuned
        ))

        if step.id.contains("atis") || step.id.contains("clearance") {
            checks.append(CockpitCheck(
                id: "baro",
                label: coachMode == .checkride ? "Set PFD Altimeter from ATIS" : String(format: "Set Baro %.2f inHg", scenario.weather.altimeterInHg),
                detail: String(format: "Current %.2f", baro),
                satisfied: abs(baro - scenario.weather.altimeterInHg) <= 0.025
            ))
        }

        if step.id.contains("clearance") && scenario.isIFR {
            checks.append(CockpitCheck(
                id: "sqk",
                label: coachMode == .checkride ? "Set Assigned Squawk" : String(format: "Set Squawk %04d", scenario.assignedSquawk),
                detail: String(format: "Current %04d", squawk),
                satisfied: squawk == scenario.assignedSquawk
            ))
            checks.append(CockpitCheck(
                id: "altsel",
                label: coachMode == .checkride ? "Set Initial Cleared ALT SEL" : "Set ALT SEL \(Int(scenario.initialAltitudeFt)) ft",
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
                label: coachMode == .checkride ? "Set Cleared Cruise ALT SEL" : "Set ALT SEL \(Int(scenario.cruiseAltitudeFt)) ft",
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

    // MARK: - On-Device Speech Recognition (Non-Blocking Audio Session + Live Mic Meter)

    func startVoiceRecognition() {
        guard let start = beginMicStart() else { return }
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.finishMicStart(start) }
                guard self.isCurrentMicStart(start) else { return }
                guard status == .authorized else {
                    self.frequencyWarning = "Speech recognition permission denied — using 1-tap PTT mode instead."
                    self.voiceRecognitionEnabled = false
                    self.executeCurrentTransmission(spokenTranscript: nil)
                    return
                }
                await self.beginAudioCaptureAsync(start: start)
            }
        }
    }

    private func beginAudioCaptureAsync(start: Int) async {
        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            frequencyWarning = "Speech recognizer unavailable — completing call via 1-tap PTT."
            executeCurrentTransmission(spokenTranscript: nil)
            return
        }

        #if os(iOS)
        let sessionOK = await Task.detached(priority: .userInitiated) { () -> Bool in
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetooth])
                try session.setActive(true, options: .notifyOthersOnDeactivation)
                return true
            } catch {
                return false
            }
        }.value
        guard isCurrentMicStart(start) else { return }
        guard sessionOK else {
            frequencyWarning = "Microphone session unavailable — using 1-tap PTT."
            executeCurrentTransmission(spokenTranscript: nil)
            return
        }
        #endif

        do {
            let audioEngine = AVAudioEngine()
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            if recognizer.supportsOnDeviceRecognition {
                request.requiresOnDeviceRecognition = true
            }

            let inputNode = audioEngine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                request.append(buffer)
                // Compute RMS level for live PTT mic bar
                guard let ch = buffer.floatChannelData?[0] else { return }
                let count = Int(buffer.frameLength)
                guard count > 0 else { return }
                var sum: Float = 0
                for i in 0..<count { sum += ch[i] * ch[i] }
                let rms = sqrt(sum / Float(count))
                let normalizedLvl = min(1.0, max(0.0, rms * 14.0))
                Task { @MainActor [weak self] in
                    self?.micInputLevel = normalizedLvl
                }
            }

            audioEngine.prepare()
            try audioEngine.start()

            self.speechAudioEngine = audioEngine
            self.recognitionRequest = request
            self.liveSpokenText = ""
            self.micInputLevel = 0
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
            micInputLevel = 0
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
        micInputLevel = 0
        #if os(iOS)
        Task.detached(priority: .utility) {
            try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
        }
        #endif
        if evaluate {
            executeCurrentTransmission(spokenTranscript: captured.isEmpty ? nil : captured)
        }
    }

    // MARK: - Aviation Readback Normalization & Scoring

    nonisolated static func evaluateReadback(spoken: String, requiredKeywords: [String]) -> (matched: [String], missed: [String]) {
        let norm = normalizeAviationSpeech(spoken)
        let normDigits = digitsOnly(norm)
        var matched: [String] = []
        var missed: [String] = []
        for kw in requiredKeywords {
            let target = normalizeAviationSpeech(kw)
            let targetDigits = digitsOnly(target)
            let hitText = !target.isEmpty && norm.contains(target)
            let hitDigits = !targetDigits.isEmpty && normDigits.contains(targetDigits)
            // Also match frequencies with trailing zero omitted ("120.05" matches "120.050")
            let trimmedTarget = targetDigits.hasSuffix("0") && targetDigits.count >= 5 ? String(targetDigits.dropLast()) : targetDigits
            let hitTrimmedFreq = !trimmedTarget.isEmpty && trimmedTarget.count >= 4 && normDigits.contains(trimmedTarget)
            if hitText || hitDigits || hitTrimmedFreq {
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

    // MARK: - Scenario Step Graph Builder (Uses Real AirportBook Frequencies + CRAFT Pacing)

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
                situationCue: "Tune \(s.departure) ATIS/AWOS, copy weather onto your EFB scratchpad, and dial the altimeter into the PFD Baro.",
                pilotInitialScript: "(Listen to ATIS broadcast on \(Self.fmt(depAtis)) and set PFD Baro \(String(format: "%.2f", s.weather.altimeterInHg)))",
                atcResponse: "",
                maskClearanceText: true,
                pilotReadbackScript: nil,
                readbackKeywords: [],
                singleTransmission: true
            ))
        }

        // 2. Clearance Delivery (IFR) or Untowered IFR Release — segmented for EFB CRAFT copying!
        if s.isIFR {
            let clncFreq = depTowered ? (depClnc ?? depGnd ?? depDep) : depDep
            let clncName = depTowered ? "\(s.departure) Clearance" : "\(s.departure) Approach (IFR Release)"
            let depHdgText = s.departureHeadingMag.map { String(format: "fly heading %03d", $0) } ?? "fly runway heading"
            let voidSeg = depTowered ? nil : "Released for departure, clearance void if not off in 10 minutes."
            let sqkStr = String(format: "%04d", s.assignedSquawk)
            let depFreqStr = Self.fmt(depDep)
            var segments = [
                "\(cs), cleared to \(dstName) airport,",
                "via \(s.routeString).",
                "On departure \(depHdgText),",
                "climb and maintain \(Int(s.initialAltitudeFt)), expect \(Int(s.cruiseAltitudeFt)) ten minutes after departure.",
                "Departure frequency \(depFreqStr),",
                "squawk \(sqkStr)."
            ]
            if let voidSeg { segments.append(voidSeg) }

            var keywords = [String(Int(s.initialAltitudeFt)), String(Int(s.cruiseAltitudeFt)), depFreqStr, sqkStr]
            if let hdg = s.departureHeadingMag { keywords.append(String(format: "%03d", hdg)) }

            let nextFreqHint = depTowered ? (depGnd.map { "Contact \(s.departure) Ground on \(Self.fmt($0)) when ready to taxi." } ?? "Ready to taxi.") : "Advise when airborne."
            let nums = [
                s.departureHeadingMag.map { String(format: "Heading %03d", $0) },
                "Climb and maintain \(Int(s.initialAltitudeFt))",
                "Expect \(Int(s.cruiseAltitudeFt)) in ten",
                "Departure frequency \(depFreqStr)",
                "Squawk \(sqkStr)"
            ].compactMap { $0 }.joined(separator: " | ")

            list.append(ATCStep(
                id: "clearance",
                title: depTowered ? "IFR Clearance (CRAFT)" : "Untowered IFR Clearance & Release",
                facility: .clearance,
                facilityName: clncName,
                frequencyKhz: clncFreq,
                situationCue: "Call \(clncName) requesting IFR clearance to \(s.destination) with Information \(s.weather.atisLetter), copy CRAFT onto your EFB, and read back.",
                pilotInitialScript: "\(clncName), \(cs), at the ramp with information \(s.weather.atisLetter), IFR to \(dstName), ready to copy.",
                atcResponse: segments.joined(separator: " "),
                clearanceSegments: segments,
                numbersSummary: nums,
                readbackConfirmSpeech: "\(shortCS), readback correct. \(nextFreqHint)",
                maskClearanceText: true,
                pilotReadbackScript: "Cleared to \(dstName) via \(s.routeString), \(depHdgText), climb and maintain \(Int(s.initialAltitudeFt)), expect \(Int(s.cruiseAltitudeFt)) in ten, departure \(depFreqStr), squawk \(sqkStr), \(shortCS).",
                readbackKeywords: keywords,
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
                clearanceSegments: ["\(shortCS), \(s.departure) Ground,", "Runway \(s.depRunway), taxi via Alpha,", "hold short Runway \(s.depRunway)."],
                numbersSummary: "Runway \(s.depRunway) via Alpha | Hold short Runway \(s.depRunway)",
                readbackConfirmSpeech: "\(shortCS), readback correct.",
                maskClearanceText: true,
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
            var kws = [s.depRunway, "takeoff"]
            if let h = s.departureHeadingMag { kws.append(String(format: "%03d", h)) }
            list.append(ATCStep(
                id: "takeoff",
                title: "Takeoff Clearance — RWY \(s.depRunway)",
                facility: .tower,
                facilityName: "\(s.departure) Tower",
                frequencyKhz: twr,
                situationCue: "Switch to \(s.departure) Tower, verify GTX 345 ALT, report holding short Runway \(s.depRunway).",
                pilotInitialScript: "\(s.departure) Tower, \(cs), holding short Runway \(s.depRunway), ready for departure.",
                atcResponse: "\(shortCS), \(s.departure) Tower, wind \(Int(s.weather.windDirectionMag)) at \(Int(s.weather.windSpeedKt)), \(hdgInstr)Runway \(s.depRunway), cleared for takeoff.",
                clearanceSegments: ["\(shortCS), \(s.departure) Tower,", "wind \(Int(s.weather.windDirectionMag)) at \(Int(s.weather.windSpeedKt)),", "\(hdgInstr)Runway \(s.depRunway), cleared for takeoff."],
                numbersSummary: "\(hdgInstr)Runway \(s.depRunway) cleared for takeoff",
                readbackConfirmSpeech: nil,
                maskClearanceText: false,
                pilotReadbackScript: "\(hdgInstr)Runway \(s.depRunway) cleared for takeoff, \(shortCS).",
                readbackKeywords: kws,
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
                pilotInitialScript: "\(depName) traffic, \(cs), departing Runway \(s.depRunway), \(s.departure == s.destination ? "remaining in the pattern" : "departing toward \(s.destination)"), \(depName).",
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
            numbersSummary: s.isIFR ? "Climb and maintain \(Int(s.cruiseAltitudeFt))" : "Squawk \(String(format: "%04d", s.assignedSquawk)) | Altimeter \(String(format: "%.2f", s.weather.altimeterInHg))",
            readbackConfirmSpeech: "\(shortCS), roger.",
            maskClearanceText: true,
            pilotReadbackScript: depReadback,
            readbackKeywords: [s.isIFR ? String(Int(s.cruiseAltitudeFt)) : String(format: "%04d", s.assignedSquawk)],
            singleTransmission: false
        ))

        // 6. Enroute / Special Event Step
        switch s.event {
        case .enrouteHold(let fix, let radial, let rightTurns, let efc):
            let turnStr = rightTurns ? "right" : "left"
            let holdSegs = [
                "\(shortCS), hold at \(fix),",
                "on the \(radial) radial, \(turnStr) turns, 1 minute legs.",
                "Maintain \(Int(s.cruiseAltitudeFt)),",
                "expect further clearance in \(efc) minutes."
            ]
            list.append(ATCStep(
                id: "enroute-hold",
                title: "ATC Holding Clearance at \(fix)",
                facility: .center,
                facilityName: "Center",
                frequencyKhz: dstApp,
                situationCue: "Copy the unpublished holding clearance onto your EFB scratchpad, read back, and program the Hold in GTN!",
                pilotInitialScript: "Center, \(cs), level \(Int(s.cruiseAltitudeFt)).",
                atcResponse: holdSegs.joined(separator: " "),
                clearanceSegments: holdSegs,
                numbersSummary: "Hold at \(fix) | \(radial) radial | \(turnStr) turns | Maintain \(Int(s.cruiseAltitudeFt)) | EFC \(efc) minutes",
                readbackConfirmSpeech: "\(shortCS), readback correct. Report established in the hold.",
                maskClearanceText: true,
                pilotReadbackScript: "Hold at \(fix) on the \(radial) radial, \(turnStr) turns, maintain \(Int(s.cruiseAltitudeFt)), EFC in \(efc), \(shortCS).",
                readbackKeywords: [fix, String(radial), turnStr, String(Int(s.cruiseAltitudeFt))],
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
                numbersSummary: "Reset squawk \(String(format: "%04d", s.assignedSquawk)) | Expect \(s.approachName)",
                readbackConfirmSpeech: "\(shortCS), roger.",
                maskClearanceText: true,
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
                numbersSummary: "Maintain \(Int(s.cruiseAltitudeFt)) | Vectors for \(s.approachName)",
                readbackConfirmSpeech: "\(shortCS), roger.",
                maskClearanceText: false,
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
                readbackConfirmSpeech: "\(shortCS), emergency equipment standing by.",
                maskClearanceText: false,
                pilotReadbackScript: "Two souls on board, gliding for landing, \(shortCS).",
                readbackKeywords: ["souls"],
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
                numbersSummary: "Altimeter \(String(format: "%.2f", s.weather.altimeterInHg))",
                readbackConfirmSpeech: "\(shortCS), roger.",
                maskClearanceText: true,
                pilotReadbackScript: "Altimeter \(String(format: "%.2f", s.weather.altimeterInHg)), descend at pilot's discretion, \(shortCS).",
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
                    numbersSummary: "Altimeter \(String(format: "%.2f", s.weather.altimeterInHg))",
                    readbackConfirmSpeech: "\(shortCS), roger.",
                    maskClearanceText: true,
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
                    clearanceSegments: ["\(shortCS), cleared into the Charlotte Class Bravo airspace.", "Maintain \(Int(s.cruiseAltitudeFt)), fly heading 210,", "expect visual Runway \(s.destRunway)."],
                    numbersSummary: "Cleared Class Bravo | Maintain \(Int(s.cruiseAltitudeFt)) | Heading 210 | Runway \(s.destRunway)",
                    readbackConfirmSpeech: "\(shortCS), readback correct.",
                    maskClearanceText: true,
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
                situationCue: "Tune \(s.destination) ATIS (\(Self.fmt(dstAtis))) on COM2 or COM1, copy onto your EFB, set Baro & Minimums, and pre-tune NAV1 if ILS.",
                pilotInitialScript: "(Copy \(s.destination) ATIS on \(Self.fmt(dstAtis)), verify Baro & Minimums)",
                atcResponse: "",
                maskClearanceText: true,
                pilotReadbackScript: nil,
                readbackKeywords: [],
                singleTransmission: true
            ))
        }

        // 8. Approach Clearance
        let appTitle = s.isIFR ? "Approach Clearance — \(s.approachName)" : "Terminal Arrival — \(s.destination)"
        let appElev = runways.elevations[s.destination] ?? 700
        let interceptAlt = Int(((appElev + 2000) / 100).rounded() * 100)
        let appSegs = s.isIFR
            ? ["\(shortCS), \(s.destination) Approach,", "maintain \(interceptAlt) until established,", "cleared \(s.approachName) approach.", "Contact Tower when established."]
            : ["\(shortCS), \(s.destination) Approach,", "cleared visual approach Runway \(s.destRunway),", "contact Tower."]
        list.append(ATCStep(
            id: "approach",
            title: appTitle,
            facility: .approach,
            facilityName: "\(s.destination) Approach",
            frequencyKhz: dstApp,
            situationCue: "Check in with \(s.destination) Approach with Information \(s.weather.atisLetter). Copy clearance, read back, and arm APR / VNAV.",
            pilotInitialScript: "\(s.destination) Approach, \(cs), descending to \(interceptAlt) with information \(s.weather.atisLetter).",
            atcResponse: appSegs.joined(separator: " "),
            clearanceSegments: appSegs,
            numbersSummary: s.isIFR ? "Maintain \(interceptAlt) until established | Cleared \(s.approachName)" : "Cleared visual Runway \(s.destRunway)",
            readbackConfirmSpeech: "\(shortCS), readback correct.",
            maskClearanceText: true,
            pilotReadbackScript: s.isIFR
                ? "Maintain \(interceptAlt) until established, cleared \(s.approachName), \(shortCS)."
                : "Cleared visual Runway \(s.destRunway), \(shortCS).",
            readbackKeywords: s.isIFR ? [String(interceptAlt), "cleared"] : [s.destRunway, "cleared"],
            singleTransmission: false
        ))

        // 9. Final Tower / CTAF / Missed Approach
        if case .missedApproach(let divertTo) = s.event {
            let missedSegs = [
                "\(shortCS), roger missed approach,",
                "climb and maintain 3000, fly published missed,",
                "contact Departure on \(Self.fmt(dstApp)) for diversion to \(divertTo)."
            ]
            list.append(ATCStep(
                id: "missed-final",
                title: "Minimums! TO/GA Missed Approach & Divert",
                facility: .tower,
                facilityName: "\(s.destination) Tower",
                frequencyKhz: dstTwr ?? dstCtaf,
                situationCue: "Still IMC at DA! Press TO/GA, verify auto-GPS missed approach, report 'Going Missed' & request diversion to \(divertTo).",
                pilotInitialScript: "\(s.destination) Tower, \(cs), going missed approach on the \(s.approachName), climbing published missed, requesting diversion to \(divertTo).",
                atcResponse: missedSegs.joined(separator: " "),
                clearanceSegments: missedSegs,
                numbersSummary: "Climb and maintain 3000 | Departure \(Self.fmt(dstApp)) | Divert \(divertTo)",
                readbackConfirmSpeech: "\(shortCS), readback correct, good day.",
                maskClearanceText: true,
                pilotReadbackScript: "Climb and maintain 3000, published missed, over to Departure \(Self.fmt(dstApp)), \(shortCS).",
                readbackKeywords: ["3000", "missed", Self.fmt(dstApp)],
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
                numbersSummary: "Runway \(s.destRunway), cleared to land",
                readbackConfirmSpeech: nil,
                maskClearanceText: false,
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
                    numbersSummary: "Taxi to FBO via Alpha",
                    readbackConfirmSpeech: nil,
                    maskClearanceText: false,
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

        // Persist best scenario completion badge
        completedScenarioGrades[s.id] = grade
        UserDefaults.standard.set(completedScenarioGrades, forKey: "completedScenarioGrades")

        appendLog(.coach, station: "COMPLETE", text: "Flight complete — \(grade)! View full Radio + ACS Approach scorecard in Instructor (🎓).", badge: "DONE")
    }

    // MARK: - Helpers

    func isListeningTo(frequencyKhz: Int, values: [DataRef: Double]) -> Bool {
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

    func appendLog(_ speaker: RadioTranscriptEntry.Speaker, station: String, text: String, badge: String?, isMasked: Bool = false, stepID: String? = nil) {
        transcript.insert(RadioTranscriptEntry(timestamp: Date(), speaker: speaker, station: station, text: text, badge: badge, isMasked: isMasked, stepID: stepID), at: 0)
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
