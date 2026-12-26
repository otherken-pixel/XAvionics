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

/// Five graded debrief categories (Spec 6.2).
enum DebriefCategory: String, CaseIterable, Codable, Identifiable, Sendable {
    case readbacks = "Readbacks"
    case frequencyUse = "Frequency Use"
    case altitudeHeading = "Altitude & Heading"
    case airspace = "Airspace"
    case phraseology = "Phraseology"

    var id: String { rawValue }
}

/// One graded deduction recording exact time, ATC instruction, pilot action, and correct response (Spec 6.2).
struct DebriefDeduction: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    let timestamp: Date
    let category: DebriefCategory
    let atcSaid: String
    let pilotDid: String
    let correctResponse: String

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        category: DebriefCategory,
        atcSaid: String,
        pilotDid: String,
        correctResponse: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.category = category
        self.atcSaid = atcSaid
        self.pilotDid = pilotDid
        self.correctResponse = correctResponse
    }
}

/// Separate category scores; any category not tested during the flight is `nil` ("Not graded", Spec 6.2).
struct DebriefCategoryScores: Equatable, Codable, Sendable {
    let readbacksPct: Int?
    let frequencyUsePct: Int?
    let altitudeHeadingPct: Int?
    let airspacePct: Int?
    let phraseologyPct: Int?

    static func formatted(_ pct: Int?) -> String {
        pct.map { "\($0)%" } ?? "Not graded"
    }

    func score(for category: DebriefCategory) -> Int? {
        switch category {
        case .readbacks:       return readbacksPct
        case .frequencyUse:    return frequencyUsePct
        case .altitudeHeading: return altitudeHeadingPct
        case .airspace:        return airspacePct
        case .phraseology:     return phraseologyPct
        }
    }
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
    /// `nil` when no readbacks were graded during the flight ("Not graded", Spec 1.6).
    let readbackScorePct: Int?
    let cockpitChecksPassed: Int
    let cockpitChecksTotal: Int
    let grade: String
    let highlights: [String]
    /// Separate per-category scores (Spec 6.2); `nil` categories display "Not graded".
    let categoryScores: DebriefCategoryScores
    /// Every deduction with time, what ATC said, what pilot did, and correct response (Spec 6.2).
    let deductions: [DebriefDeduction]

    init(
        scenarioTitle: String,
        route: String,
        completedAt: Date,
        stepsCompleted: Int,
        totalSteps: Int,
        wrongFreqAttempts: Int,
        readbackScorePct: Int?,
        cockpitChecksPassed: Int,
        cockpitChecksTotal: Int,
        grade: String,
        highlights: [String],
        categoryScores: DebriefCategoryScores? = nil,
        deductions: [DebriefDeduction] = []
    ) {
        self.scenarioTitle = scenarioTitle
        self.route = route
        self.completedAt = completedAt
        self.stepsCompleted = stepsCompleted
        self.totalSteps = totalSteps
        self.wrongFreqAttempts = wrongFreqAttempts
        self.readbackScorePct = readbackScorePct
        self.cockpitChecksPassed = cockpitChecksPassed
        self.cockpitChecksTotal = cockpitChecksTotal
        self.grade = grade
        self.highlights = highlights
        self.categoryScores = categoryScores ?? DebriefCategoryScores(
            readbacksPct: readbackScorePct,
            frequencyUsePct: nil,
            altitudeHeadingPct: nil,
            airspacePct: nil,
            phraseologyPct: nil
        )
        self.deductions = deductions
    }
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
    @Published var completedScenarioGrades: [String: String] = {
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
            if !isReloadingProfile {
                copyByEarEnabled = (coachMode != .guided)
            }
            PilotProfileStore.shared.captureActiveProfileFromRuntime()
        }
    }

    @Published var controllerPace: ControllerPace = {
        if let raw = UserDefaults.standard.string(forKey: "atcControllerPace"),
           let pace = ControllerPace(rawValue: raw) { return pace }
        return .normal
    }() {
        didSet {
            UserDefaults.standard.set(controllerPace.rawValue, forKey: "atcControllerPace")
            if !isReloadingProfile { PilotProfileStore.shared.captureActiveProfileFromRuntime() }
        }
    }

    /// Masks ATC clearance text until read back (or tapped to reveal) so pilots copy onto their own EFB scratchpad by ear.
    @Published var copyByEarEnabled: Bool = {
        if UserDefaults.standard.object(forKey: "atcCopyByEar") != nil {
            return UserDefaults.standard.bool(forKey: "atcCopyByEar")
        }
        let modeRaw = UserDefaults.standard.string(forKey: "radioCoachMode") ?? RadioCoachMode.guided.rawValue
        return modeRaw != RadioCoachMode.guided.rawValue
    }() {
        didSet {
            UserDefaults.standard.set(copyByEarEnabled, forKey: "atcCopyByEar")
            if !isReloadingProfile { PilotProfileStore.shared.captureActiveProfileFromRuntime() }
        }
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
        didSet {
            UserDefaults.standard.set(tailNumber.uppercased(), forKey: "practiceTailNumber")
            if !isReloadingProfile { PilotProfileStore.shared.captureActiveProfileFromRuntime() }
        }
    }

    /// Optional custom ATC aircraft telephony (e.g. "Skyhawk", "Baron", "Mooney").
    /// Blank uses the selected AircraftProfile's telephony name.
    @Published var customAircraftType: String = {
        UserDefaults.standard.string(forKey: SettingKey.customATCAircraftType) ?? ""
    }() {
        didSet {
            UserDefaults.standard.set(customAircraftType.trimmingCharacters(in: .whitespaces), forKey: SettingKey.customATCAircraftType)
            if !isReloadingProfile { PilotProfileStore.shared.captureActiveProfileFromRuntime() }
        }
    }

    var activeAircraftTelephony: String {
        let custom = customAircraftType.trimmingCharacters(in: .whitespacesAndNewlines)
        return custom.isEmpty ? AircraftProfile.current.atcTelephony : custom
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
        didSet {
            UserDefaults.standard.set(aiPipelineMode.rawValue, forKey: "atcGeminiPipelineMode")
            if aiPipelineMode != .liveRealtime {
                disconnectAllRealtimeSessions()
            }
            if !isReloadingProfile { PilotProfileStore.shared.captureActiveProfileFromRuntime() }
        }
    }
    @Published var aiTTSQuality: GeminiTTSQuality = {
        if let raw = UserDefaults.standard.string(forKey: "atcGeminiTTSQuality"),
           let q = GeminiTTSQuality(rawValue: raw) { return q }
        return .fast
    }() {
        didSet { UserDefaults.standard.set(aiTTSQuality.rawValue, forKey: "atcGeminiTTSQuality") }
    }
    @Published var aiProvider: AIProviderID = {
        if let raw = UserDefaults.standard.string(forKey: "atcAIProvider"),
           let provider = AIProviderID(rawValue: raw) { return provider }
        return .gemini
    }() {
        didSet {
            UserDefaults.standard.set(aiProvider.rawValue, forKey: "atcAIProvider")
            refreshOnlineAIKeyState()
            aiUsingOfflineFallback = !hasActiveProviderKey
            disconnectAllRealtimeSessions()
            if usesRealtimeVoice, filedIFRFlight != nil, ProviderKeychain.hasKey(aiProvider.keySlot) {
                Task { await connectRealtimeSession() }
            }
            if !isReloadingProfile { PilotProfileStore.shared.captureActiveProfileFromRuntime() }
        }
    }
    @Published var aiVoiceEngine: ATCVoiceEngine = {
        if let raw = UserDefaults.standard.string(forKey: "atcVoiceEngine"),
           let engine = ATCVoiceEngine(rawValue: raw) { return engine }
        return .appleOnDevice
    }() {
        didSet {
            UserDefaults.standard.set(aiVoiceEngine.rawValue, forKey: "atcVoiceEngine")
            if !isReloadingProfile { PilotProfileStore.shared.captureActiveProfileFromRuntime() }
        }
    }
    @Published var elevenLabsQuality: ElevenLabsQuality = {
        if let raw = UserDefaults.standard.string(forKey: "atcElevenLabsQuality"),
           let q = ElevenLabsQuality(rawValue: raw) { return q }
        return .flash
    }() {
        didSet { UserDefaults.standard.set(elevenLabsQuality.rawValue, forKey: "atcElevenLabsQuality") }
    }
    @Published var pendingAIConsentProvider: AIProviderID? = nil
    @Published var pendingElevenLabsConsent: Bool = false
    var aiConsentWaiters: [CheckedContinuation<Bool, Never>] = []
    var elevenLabsConsentWaiters: [CheckedContinuation<Bool, Never>] = []
    @Published var aiPartyLineEnabled: Bool = {
        UserDefaults.standard.object(forKey: "atcPartyLineEnabled") == nil
            ? true : UserDefaults.standard.bool(forKey: "atcPartyLineEnabled")
    }() {
        didSet {
            UserDefaults.standard.set(aiPartyLineEnabled, forKey: "atcPartyLineEnabled")
            if !isReloadingProfile { PilotProfileStore.shared.captureActiveProfileFromRuntime() }
        }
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
    @Published var hasGeminiAPIKey: Bool = {
        let raw = UserDefaults.standard.string(forKey: "atcAIProvider") ?? AIProviderID.gemini.rawValue
        let provider = AIProviderID(rawValue: raw) ?? .gemini
        return ProviderKeychain.hasKey(provider.keySlot)
    }()
    @Published var hasActiveProviderKey: Bool = {
        let raw = UserDefaults.standard.string(forKey: "atcAIProvider") ?? AIProviderID.gemini.rawValue
        let provider = AIProviderID(rawValue: raw) ?? .gemini
        return ProviderKeychain.hasKey(provider.keySlot)
    }()
    @Published var hasElevenLabsKey: Bool = (ProviderKeychain.load(.elevenlabs)?.isEmpty == false)
    /// Suppresses coach-mode side effects while a profile is applied atomically.
    var isReloadingProfile = false

    /// Re-reads UserDefaults after a profile switch or first-launch migration.
    func reloadPersistedSettings() {
        isReloadingProfile = true
        defer { isReloadingProfile = false }
        if let raw = UserDefaults.standard.string(forKey: "radioCoachMode"),
           let mode = RadioCoachMode(rawValue: raw) {
            coachMode = mode
        }
        if let raw = UserDefaults.standard.string(forKey: "atcControllerPace"),
           let pace = ControllerPace(rawValue: raw) {
            controllerPace = pace
        }
        if UserDefaults.standard.object(forKey: "atcCopyByEar") != nil {
            copyByEarEnabled = UserDefaults.standard.bool(forKey: "atcCopyByEar")
        }
        tailNumber = UserDefaults.standard.string(forKey: "practiceTailNumber") ?? "N224SR"
        customAircraftType = UserDefaults.standard.string(forKey: SettingKey.customATCAircraftType) ?? ""
        if let raw = UserDefaults.standard.string(forKey: "atcAIProvider"),
           let provider = AIProviderID(rawValue: raw) {
            aiProvider = provider
        }
        if let raw = UserDefaults.standard.string(forKey: "atcGeminiPipelineMode"),
           let mode = GeminiATCPipelineMode(rawValue: raw) {
            aiPipelineMode = mode
        }
        if let raw = UserDefaults.standard.string(forKey: "atcVoiceEngine"),
           let engine = ATCVoiceEngine(rawValue: raw) {
            aiVoiceEngine = engine
        }
        if UserDefaults.standard.object(forKey: "atcPartyLineEnabled") != nil {
            aiPartyLineEnabled = UserDefaults.standard.bool(forKey: "atcPartyLineEnabled")
        }
        refreshOnlineAIKeyState()
        restoreCoachingHistory()
    }

    func restoreCoachingHistory() {
        guard let profileID = PilotProfileStore.shared.activeProfileID else { return }
        restoreCoachingHistory(from: .shared, profileID: profileID)
    }

    func restoreCoachingHistory(from store: CoachingSessionStore, profileID: UUID) {
        store.bootstrap(profileID: profileID)
        let stats = store.stats(for: profileID)
        completedScenarioGrades = stats.bestGrades
        if store === CoachingSessionStore.shared {
            UserDefaults.standard.set(completedScenarioGrades, forKey: "completedScenarioGrades")
        }
        debriefReports = store.debriefReports(for: profileID)
    }

    func recordCoachingSession(
        scenarioID: String,
        kind: CoachingSessionKind,
        grade: String,
        overallScore: Int? = nil,
        categoryScores: [String: Int] = [:],
        readbackAccuracy: Int? = nil,
        mistakes: [String] = [],
        title: String? = nil,
        route: String? = nil,
        stepsCompleted: Int? = nil,
        totalSteps: Int? = nil,
        wrongFreqAttempts: Int? = nil,
        cockpitChecksPassed: Int? = nil,
        cockpitChecksTotal: Int? = nil,
        highlights: [String]? = nil,
        deductions: [DebriefDeduction]? = nil
    ) {
        guard let profileID = PilotProfileStore.shared.activeProfileID else { return }
        CoachingSessionStore.shared.bootstrap(profileID: profileID)
        CoachingSessionStore.shared.append(
            CoachingSessionRecord(
                sessionID: UUID(),
                profileID: profileID,
                timestamp: Date(),
                scenarioID: scenarioID,
                kind: kind,
                overallScore: overallScore,
                grade: grade,
                categoryScores: categoryScores,
                readbackAccuracy: readbackAccuracy,
                mistakes: mistakes,
                deviceClass: DeviceClass.current(),
                title: title,
                route: route,
                stepsCompleted: stepsCompleted,
                totalSteps: totalSteps,
                wrongFreqAttempts: wrongFreqAttempts,
                cockpitChecksPassed: cockpitChecksPassed,
                cockpitChecksTotal: cockpitChecksTotal,
                highlights: highlights,
                deductions: deductions
            )
        )
        let stats = CoachingSessionStore.shared.stats(for: profileID)
        completedScenarioGrades = stats.bestGrades.isEmpty ? completedScenarioGrades : stats.bestGrades
        UserDefaults.standard.set(completedScenarioGrades, forKey: "completedScenarioGrades")
        Task { await CloudProfileSyncEngine.shared.sync() }
    }

    let geminiClient = GeminiATCClient()
    let atcProviderRouter = ATCProviderRouter()
    let atcTTSRouter = ATCTTSRouter()
    let liveSession = GeminiLiveATCSession()
    let grokRealtimeSession = GrokRealtimeATCSession()
    let openaiRealtimeSession = OpenAIRealtimeATCSession()
    @Published var openaiRealtimeModel: OpenAIRealtimeModel = {
        if let raw = UserDefaults.standard.string(forKey: "atcOpenAIRealtimeModel"),
           let model = OpenAIRealtimeModel(rawValue: raw) { return model }
        return .standard
    }() {
        didSet {
            UserDefaults.standard.set(openaiRealtimeModel.rawValue, forKey: "atcOpenAIRealtimeModel")
            openaiRealtimeSession.selectModel(openaiRealtimeModel)
            openaiRealtimeSession.disconnect()
            realtimeConnectGeneration += 1
            if aiProvider == .openai,
               usesRealtimeVoice,
               filedIFRFlight != nil,
               ProviderKeychain.hasKey(.openai) {
                Task { await connectRealtimeSession() }
            }
        }
    }
    var realtimeReplyBuffer = ATCRealtimeReplyBuffer()
    var realtimeTurnFinalized = false
    var realtimeTurnAccepted = false
    var realtimeAcceptedTranscript: String?
    var realtimeConnectGeneration = 0

    var usesRealtimeVoice: Bool {
        aiPipelineMode == .liveRealtime && ATCRealtimeCapability.supportsRealtimeVoice(aiProvider)
    }

    var activeRealtimeProvider: (any ATCRealtimeProvider)? {
        switch aiProvider {
        case .gemini: return liveSession
        case .grok: return grokRealtimeSession
        case .openai: return openaiRealtimeSession
        case .claude: return nil
        }
    }

    var isRealtimeSessionConnected: Bool {
        activeRealtimeProvider?.isConnected == true
    }

    func disconnectAllRealtimeSessions() {
        realtimeConnectGeneration += 1
        liveSession.disconnect()
        grokRealtimeSession.disconnect()
        openaiRealtimeSession.disconnect()
        realtimeReplyBuffer.reset()
        livePendingPCMChunks.removeAll(keepingCapacity: true)
        livePendingDelta = nil
        realtimeTurnFinalized = false
        realtimeTurnAccepted = false
        realtimeAcceptedTranscript = nil
    }

    func revokeProviderConsent(_ provider: AIProviderID) {
        AIThirdPartyConsent.revoke(provider)
        if aiProvider == provider {
            disconnectAllRealtimeSessions()
        }
    }
    let ifrDirector = IFRControllerDirector()
    var aiLastAudioData: Data? = nil
    var freeFlightPCM16Buffer = Data()
    var livePendingPCMChunks: [Data] = []
    var livePendingDelta: ActiveClearanceDelta? = nil
    var lastFreeFlightATISAt: Date = .distantPast
    var freeFlightATISLoopCount: Int = 0
    var freeFlightATISConfirmed: Bool = false
    var lastPartyLineAt: Date = .distantPast
    var onATCSyncBroadcast: ((ATCSyncSnapshot) -> Void)?
    var onCompanionPTTPress: (() -> Void)?
    var onCompanionPTTBegin: (() -> Void)?
    var onCompanionPTTEnd: (() -> Void)?

    // Telemetry / scoring counters
    var wrongFreqAttempts = 0
    var scenarioFreqChecksTotal = 0
    var readbackChecksTotal = 0
    var readbackChecksMatched = 0
    var scenarioDeductions: [DebriefDeduction] = []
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
    var runways: RunwayDatabase = .empty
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
        Self.phoneticCallsign(tailNumber, aircraftType: activeAircraftTelephony)
    }

    var shortCallsign: String {
        Self.abbreviatedCallsign(tailNumber, aircraftType: activeAircraftTelephony)
    }

    var completedCount: Int {
        FlightScenario.all.filter { completedScenarioGrades[$0.id] != nil }.count
    }

    func attach(link: XPlaneLink, navigator: Navigator, simulator: FlightSimulator) {
        self.link = link
        self.navigator = navigator
        self.simulator = simulator
        refreshOnlineAIKeyState()
        if !databasesLoaded {
            databasesLoaded = true
            dbLoadTask = Task {
                await simulator.ensureDatabasesLoaded()
                let loaded = await NavLibrary.airports()
                // Keep a fixture or already-loaded book if the bundle has no airport file.
                if self.book.entries.isEmpty || !loaded.entries.isEmpty {
                    self.book = loaded
                }
                self.runways = await NavLibrary.runways()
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
            let loaded = await NavLibrary.airports()
            if self.book.entries.isEmpty || !loaded.entries.isEmpty {
                self.book = loaded
            }
            self.runways = await NavLibrary.runways()
        }
    }

    func startMonitor() {
        monitorTimer?.invalidate()
        monitorTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    /// Back to X-Plane, with the pilot's own plan: the scenario's route has to be loaded again next time.
    func trainerEnded() {
        needsLoadInTrainer = activeScenario != nil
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
        scenarioFreqChecksTotal = 0
        readbackChecksTotal = 0
        readbackChecksMatched = 0
        scenarioDeductions = []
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
            UserDefaults.standard.set(scenario.destination, forKey: SettingKey.destination)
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

        let firstFreq = currentStep?.frequencyKhz ?? depAtisKhz ?? lookupFreq(airport: scenario.departure, codes: ["UNICOM", "CLNC", "GND"]) ?? 0
        let nextFreq = steps.indices.contains(currentStepIndex + 1) ? steps[currentStepIndex + 1].frequencyKhz
            : (lookupFreq(airport: scenario.departure, codes: ["CLNC", "GND", "TWR", "APP", "UNICOM"], excluding: firstFreq) ?? firstFreq)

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

    func executeCurrentTransmission(spokenTranscript: String?) {
        guard let step = currentStep, let link else { return }

        // Special case: ATIS step just requires listening / copying ATIS
        if step.facility == .atis {
            scenarioFreqChecksTotal += 1
            let tuned = isListeningTo(frequencyKhz: step.frequencyKhz, values: link.values)
            if !tuned {
                wrongFreqAttempts += 1
                scenarioDeductions.append(DebriefDeduction(
                    category: .frequencyUse,
                    atcSaid: step.situationCue,
                    pilotDid: "Attempted ATIS without tuning \(step.frequencyMHz)",
                    correctResponse: "Tune \(step.facilityName) \(step.frequencyMHz) on COM1 or COM2"
                ))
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
        scenarioFreqChecksTotal += 1
        let mic = Int(link.values[.micSelect] ?? 6) // 6 = COM1, 7 = COM2
        let com1Failed = (link.values[.failCom1] ?? 0) >= 6
        if mic == 6 && com1Failed {
            wrongFreqAttempts += 1
            scenarioDeductions.append(DebriefDeduction(
                category: .frequencyUse,
                atcSaid: step.situationCue,
                pilotDid: "Transmitted on failed COM1",
                correctResponse: "Switch to MIC 2 / COM2 and tune \(step.facilityName) \(step.frequencyMHz)"
            ))
            frequencyWarning = "COM 1 has failed! Switch PMA1000BT Audio Panel to MIC 2 + COM 2 and tune \(step.frequencyMHz)."
            CockpitAudio.shared.playRadioSquelch(keyDown: true)
            return
        }
        let activeKhz = Int((mic == 7 ? (link.values[.com2Active] ?? 0) : (link.values[.com1Active] ?? 0)).rounded())
        let tunedMatch = abs(activeKhz - step.frequencyKhz) <= 10
        if !tunedMatch {
            wrongFreqAttempts += 1
            let curStr = String(format: "%.3f", Double(activeKhz) / 1000.0)
            scenarioDeductions.append(DebriefDeduction(
                category: .frequencyUse,
                atcSaid: step.situationCue,
                pilotDid: "Transmitted on \(curStr) (MIC \(mic == 7 ? "2" : "1"))",
                correctResponse: "Tune \(step.facilityName) on \(step.frequencyMHz)"
            ))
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
                    scenarioDeductions.append(DebriefDeduction(
                        category: .readbacks,
                        atcSaid: step.atcResponse,
                        pilotDid: spoken,
                        correctResponse: step.pilotReadbackScript ?? "Read back: \(eval.missed.joined(separator: ", "))"
                    ))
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
            let cardinal = Self.cardinalDirection(forRadial: radial)
            let turnClause = rightTurns ? "" : ", left turns"
            let efcTime = Self.utcClockTime(minutesFromNow: efc)
            let segs = [
                "\(spokenCallsign), expect holding \(cardinal) of \(fix),",
                "on the \(String(format: "%03d", radial)) radial\(turnClause), 1 minute legs.",
                "Maintain \(Int(scenario.cruiseAltitudeFt)), expect further clearance at \(efcTime) Zulu."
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
        let mins = UserDefaults.standard.integer(forKey: SettingKey.minimums)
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

    // MARK: - Helpers

    func isListeningTo(frequencyKhz: Int, values: [DataRef: Double]) -> Bool {
        let com1 = Int((values[.com1Active] ?? 0).rounded())
        let com2 = Int((values[.com2Active] ?? 0).rounded())
        let l1 = (values[.listenCom1] ?? 1) >= 1
        let l2 = (values[.listenCom2] ?? 0) >= 1
        return (l1 && abs(com1 - frequencyKhz) <= 10) || (l2 && abs(com2 - frequencyKhz) <= 10)
    }

    func lookupFreq(airport: String, codes: [String], excluding: Int? = nil) -> Int? {
        guard let radios = book.entries[airport]?.radios else { return nil }
        for code in codes {
            if let r = radios.first(where: { $0.code == code && $0.isVhfCom && $0.khz != excluding }) {
                return r.khz
            }
        }
        return nil
    }

    func appendLog(_ speaker: RadioTranscriptEntry.Speaker, station: String, text: String, badge: String?, isMasked: Bool = false, stepID: String? = nil) {
        transcript.insert(RadioTranscriptEntry(timestamp: Date(), speaker: speaker, station: station, text: text, badge: badge, isMasked: isMasked, stepID: stepID), at: 0)
        if transcript.count > 40 { transcript = Array(transcript.prefix(40)) }
    }

    static func fmt(_ khz: Int) -> String {
        String(format: "%.3f", Double(khz) / 1000.0)
    }

    /// Cardinal/intercardinal holding direction matching a radial from a fix (FAA JO 7110.65BB 4-6-4).
    nonisolated static func cardinalDirection(forRadial radial: Int) -> String {
        let deg = ((radial % 360) + 360) % 360
        let dirs = ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"]
        let idx = Int(((Double(deg) + 22.5) / 45.0).rounded(.down)) % 8
        return dirs[idx]
    }

    /// UTC clock time formatted as HHmm (e.g. "1830") for FAA 7110.65BB 4-6-1 EFC / 4-3-4 void times.
    nonisolated static func utcClockTime(minutesFromNow minutes: Int, now: Date = Date()) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "HHmm"
        fmt.timeZone = TimeZone(identifier: "UTC")
        return fmt.string(from: now.addingTimeInterval(Double(minutes) * 60.0))
    }

    nonisolated static func phoneticCallsign(_ tail: String, aircraftType: String? = nil) -> String {
        let clean = tail.uppercased().trimmingCharacters(in: .whitespaces)
        let body = clean.hasPrefix("N") ? String(clean.dropFirst()) : clean
        let make = aircraftType?.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = (make?.isEmpty == false) ? make! : AircraftProfile.effectiveATCTelephony
        return "\(prefix) \(phoneticDigits(body))"
    }

    nonisolated static func abbreviatedCallsign(_ tail: String, aircraftType: String? = nil) -> String {
        let clean = tail.uppercased().trimmingCharacters(in: .whitespaces)
        let body = clean.hasPrefix("N") ? String(clean.dropFirst()) : clean
        let suffix = String(body.suffix(3))
        let make = aircraftType?.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = (make?.isEmpty == false) ? make! : AircraftProfile.effectiveATCTelephony
        return "\(prefix) \(phoneticDigits(suffix))"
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
