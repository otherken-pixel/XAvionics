import Foundation
import SwiftUI

enum ReadbackDrillCategory: String, CaseIterable, Identifiable {
    case all = "All"
    // IFR Drills
    case craft = "CRAFT"
    case ptac = "PTAC Vectors"
    case holds = "Holds"
    case taxi = "Taxi & Hold-Short"
    case amendments = "Crossing & Amend"
    // VFR Drills (Spec 6.1)
    case vfrInitialCall = "VFR Initial"
    case airspaceBCD = "Class B/C/D"
    case vfrPattern = "VFR Pattern"
    case ctaf = "CTAF"
    case flightFollowing = "Flight Following"

    var id: String { rawValue }

    var isVFR: Bool {
        switch self {
        case .vfrInitialCall, .airspaceBCD, .vfrPattern, .ctaf, .flightFollowing:
            return true
        case .all, .craft, .ptac, .holds, .taxi, .amendments:
            return false
        }
    }

    static let drillableCategories: [ReadbackDrillCategory] = [
        .craft, .ptac, .holds, .taxi, .amendments,
        .vfrInitialCall, .airspaceBCD, .vfrPattern, .ctaf, .flightFollowing
    ]
}

struct ReadbackDrillPrompt: Identifiable, Equatable {
    let id: UUID
    let category: ReadbackDrillCategory
    let airportIdent: String
    let station: String
    let facilityRole: String
    let frequencyKhz: Int?
    let runway: String?
    let fix: String?
    let holdRadialDeg: Int?
    let holdDirection: String?
    let clearanceText: String
    let segments: [String]
    let numbersSummary: String
    let requiredTokens: [String]
    let expectedItems: [ReadbackItem]
    let idealReadback: String
    /// When set (for `.ctaf`), `evaluatePilotReadback` also runs `CTAFCallGrader`.
    let ctafAirportName: String?

    init(
        id: UUID = UUID(),
        category: ReadbackDrillCategory,
        airportIdent: String = "",
        station: String,
        facilityRole: String,
        frequencyKhz: Int? = nil,
        runway: String? = nil,
        fix: String? = nil,
        holdRadialDeg: Int? = nil,
        holdDirection: String? = nil,
        clearanceText: String,
        segments: [String],
        numbersSummary: String,
        requiredTokens: [String],
        expectedItems: [ReadbackItem] = [],
        idealReadback: String,
        ctafAirportName: String? = nil
    ) {
        self.id = id
        self.category = category
        self.airportIdent = airportIdent
        self.station = station
        self.facilityRole = facilityRole
        self.frequencyKhz = frequencyKhz
        self.runway = runway
        self.fix = fix
        self.holdRadialDeg = holdRadialDeg
        self.holdDirection = holdDirection
        self.clearanceText = clearanceText
        self.segments = segments
        self.numbersSummary = numbersSummary
        self.requiredTokens = requiredTokens
        self.expectedItems = expectedItems
        self.idealReadback = idealReadback
        self.ctafAirportName = ctafAirportName
    }
}

struct ReadbackDrillResult: Equatable {
    let spokenText: String
    let matched: [String]
    let missed: [String]
    let scorePct: Int
    let passed: Bool
    let controllerReply: String
}

/// Rapid-fire IFR & VFR Radio Drill trainer powered by Gemini TTS + `VHFRadioAudioDSP`
/// (with 100% offline fallback). Grounded in real `AirportBook` runways/frequencies and
/// `NavDatabase` fixes, with spaced repetition of missed drills (Spec 6.1).
@MainActor
final class ReadbackDrillEngine: ObservableObject {
    @Published var category: ReadbackDrillCategory = .all
    @Published var selectedAirport: String = ""
    @Published var currentDrill: ReadbackDrillPrompt? = nil
    @Published var lastResult: ReadbackDrillResult? = nil
    @Published var isClearanceRevealed: Bool = false
    @Published var isBusy: Bool = false
    @Published var drillsCompleted: Int = 0
    @Published var currentStreak: Int = 0
    @Published var totalScoreSum: Int = 0
    @Published private(set) var missedQueue: [ReadbackDrillPrompt] = []
    @Published private(set) var isRepeatingMissed: Bool = false

    var averageScorePct: Int {
        drillsCompleted == 0 ? 0 : Int((Double(totalScoreSum) / Double(drillsCompleted)).rounded())
    }

    private var cachedAudio: Data? = nil

    init() {
        restorePersistedStats()
    }

    func restorePersistedStats() {
        guard let profileID = PilotProfileStore.shared.activeProfileID else { return }
        CoachingSessionStore.shared.bootstrap(profileID: profileID)
        let stats = CoachingSessionStore.shared.stats(for: profileID)
        drillsCompleted = stats.drillCount
        currentStreak = stats.currentDrillStreak
        totalScoreSum = CoachingSessionStore.shared.sessions(for: profileID)
            .filter { $0.kind == .readbackDrill }
            .compactMap(\.overallScore)
            .reduce(0, +)
    }

    func nextDrill(atc: ATCEngine, speak: Bool = true) {
        lastResult = nil
        cachedAudio = nil
        isClearanceRevealed = !atc.copyByEarEnabled

        // Spec 6.1: Repeat drills the pilot missed before drawing a new random drill.
        if let idx = missedQueue.firstIndex(where: { category == .all || $0.category == category }) {
            let repeated = missedQueue.remove(at: idx)
            isRepeatingMissed = true
            currentDrill = repeated
            if speak { speakDrill(repeated, atc: atc, numbersOnly: false) }
            return
        }

        isRepeatingMissed = false
        let preferred = selectedAirport.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let fallbackApt = preferred.isEmpty ? (atc.filedIFRFlight?.departure ?? atc.navigator?.plan.first?.ident) : preferred
        let drill = generateDrill(
            category: category,
            callsign: atc.tailNumber,
            book: atc.book,
            navDB: atc.navigator?.database,
            preferredAirport: fallbackApt
        )
        currentDrill = drill
        if speak { speakDrill(drill, atc: atc, numbersOnly: false) }
    }

    func replay(atc: ATCEngine, numbersOnly: Bool = false) {
        guard let drill = currentDrill else { return }
        if !numbersOnly, let audio = cachedAudio {
            CockpitAudio.shared.playRadioAudioData(audio, distanceFactor: 0.14)
            return
        }
        speakDrill(drill, atc: atc, numbersOnly: numbersOnly)
    }

    func evaluatePilotReadback(_ spoken: String, atc: ATCEngine, speakReply: Bool = true) {
        guard let drill = currentDrill else { return }
        let trimmed = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let matched: [String]
        let missed: [String]

        if drill.category == .ctaf, let aptName = drill.ctafAirportName {
            let grade = CTAFCallGrader.grade(
                spoken: trimmed,
                airportName: aptName,
                airportIdent: drill.airportIdent,
                expectedRunway: drill.runway
            )
            matched = grade.matchedElements
            missed = grade.missedElements
        } else if !drill.expectedItems.isEmpty {
            let eval = ATCEngine.evaluateTypedReadback(spoken: trimmed, expected: drill.expectedItems)
            matched = eval.matched.map(\.displayLabel)
            missed = eval.missed.map(\.displayLabel)
        } else {
            let eval = ATCEngine.evaluateReadback(spoken: trimmed, requiredKeywords: drill.requiredTokens)
            matched = eval.matched
            missed = eval.missed
        }

        let total = max(1, matched.count + missed.count)
        let pct = Int((Double(matched.count) / Double(total) * 100.0).rounded())
        let passed = missed.isEmpty

        drillsCompleted += 1
        totalScoreSum += pct
        currentStreak = passed ? (currentStreak + 1) : 0
        isClearanceRevealed = true
        if let profileID = PilotProfileStore.shared.activeProfileID {
            CoachingSessionStore.shared.bootstrap(profileID: profileID)
            CoachingSessionStore.shared.append(
                CoachingSessionRecord(
                    sessionID: UUID(),
                    profileID: profileID,
                    timestamp: Date(),
                    scenarioID: drill.category.rawValue,
                    kind: .readbackDrill,
                    overallScore: pct,
                    grade: passed ? "PASS" : "PRACTICE AGAIN",
                    categoryScores: ["readbacks": pct],
                    readbackAccuracy: pct,
                    mistakes: missed,
                    deviceClass: DeviceClass.current(),
                    title: drill.station,
                    route: drill.clearanceText
                )
            )
        }

        // Enqueue missed drill for repetition on a subsequent `nextDrill` call (Spec 6.1).
        if !passed {
            if !missedQueue.contains(where: { $0.clearanceText == drill.clearanceText }) {
                missedQueue.append(drill)
            }
        }

        let reply: String
        if drill.category == .ctaf {
            reply = passed
                ? "Good CTAF call — airport at start and end, position, runway, and intentions included."
                : "CTAF call incomplete — missing \(missed.joined(separator: ", "))."
        } else if passed {
            reply = "\(atc.shortCallsign), readback correct."
        } else {
            reply = "\(atc.shortCallsign), check readback — verify \(missed.prefix(3).joined(separator: ", "))."
        }

        lastResult = ReadbackDrillResult(
            spokenText: trimmed,
            matched: matched,
            missed: missed,
            scorePct: pct,
            passed: passed,
            controllerReply: reply
        )

        if speakReply {
            Task { @MainActor in
                await atc.prepareHybridTTSConsent()
                if atc.aiVoiceEngine != .appleOnDevice,
                   let wav = await atc.atcTTSRouter.synthesize(
                    engine: atc.aiVoiceEngine,
                    text: reply,
                    facilityRole: drill.facilityRole,
                    pace: atc.controllerPace,
                    geminiQuality: atc.aiTTSQuality,
                    elevenLabsQuality: atc.elevenLabsQuality
                   ) {
                    CockpitAudio.shared.playRadioAudioData(wav, distanceFactor: 0.12)
                } else {
                    let formatted = ATCSpeechFormatter.formatForSpeech(reply)
                    CockpitAudio.shared.speakRadio(formatted, pitch: 1.0, rate: atc.controllerPace.speechRate)
                }
            }
        }
    }

    private func speakDrill(_ drill: ReadbackDrillPrompt, atc: ATCEngine, numbersOnly: Bool) {
        let text = numbersOnly ? drill.numbersSummary : drill.clearanceText
        isBusy = true
        Task { @MainActor in
            defer { isBusy = false }
            await atc.prepareHybridTTSConsent()
            if atc.aiVoiceEngine != .appleOnDevice {
                if let wav = await atc.atcTTSRouter.synthesize(
                    engine: atc.aiVoiceEngine,
                    text: text,
                    facilityRole: drill.facilityRole,
                    pace: numbersOnly ? .slow : atc.controllerPace,
                    geminiQuality: atc.aiTTSQuality,
                    elevenLabsQuality: atc.elevenLabsQuality
                ) {
                    if !numbersOnly { cachedAudio = wav }
                    CockpitAudio.shared.playRadioAudioData(wav, distanceFactor: 0.14)
                    return
                }
            }
            let segs = (numbersOnly ? [text] : drill.segments).map { ATCSpeechFormatter.formatForSpeech($0) }
            CockpitAudio.shared.speakRadioSegments(
                segs,
                pitch: 1.0,
                rate: numbersOnly ? ControllerPace.slow.speechRate : atc.controllerPace.speechRate,
                pauseSeconds: atc.controllerPace.segmentPauseSeconds
            )
        }
    }

    // MARK: - Grounded FAA 7110.65BB IFR & VFR Drill Generator (Spec 6.1)

    /// Generates a drill grounded strictly in real runways, frequencies, and fixes for the chosen airport.
    func generateDrill(
        category: ReadbackDrillCategory,
        callsign: String,
        book: AirportBook,
        navDB: NavDatabase? = nil,
        preferredAirport: String? = nil
    ) -> ReadbackDrillPrompt {
        let chosen: ReadbackDrillCategory = (category == .all)
            ? (ReadbackDrillCategory.drillableCategories.randomElement() ?? .craft)
            : category

        let picked = resolveAirport(for: chosen, preferredAirport: preferredAirport, book: book)
        let apt = picked.ident
        let entry = picked.entry
        let runways = runwayEnds(for: entry)
        let rwy = runways.randomElement() ?? "04"
        let rwyDisplay = ReadbackItem.displayRunway(rwy)

        let aptPoint = navDB?.find(apt, near: nil).first(where: { $0.type == "A" })?.point
        let realFix = resolveFix(near: apt, airportPoint: aptPoint, navDB: navDB)
        let sqkInt = [4512, 3241, 5126, 2364, 6215, 1743, 4127, 0421].randomElement() ?? 4512
        let sqk = String(format: "%04d", sqkInt)
        let alt = [3000, 4000, 5000, 6000, 7000, 8000].randomElement() ?? 4000
        let cruise = alt + ([2000, 3000, 4000].randomElement() ?? 2000)

        let towerFreq = firstVhfFreq(in: entry, codes: ["TWR"])
        let groundFreq = firstVhfFreq(in: entry, codes: ["GND"])
        let clearanceFreq = firstVhfFreq(in: entry, codes: ["CLNC", "GND"])
        let appDepFreq = firstVhfFreq(in: entry, codes: ["DEP", "APP"])
        let ctafFreq = firstVhfFreq(in: entry, codes: ["UNICOM", "CTAF", "MULTICOM"]) ?? towerFreq
        let centerLookup = aptPoint.map { ARTCCDatabase.lookup(at: $0, altitudeFt: 8000) }
        let centerFreq: Int? = centerLookup.flatMap { $0.frequencyKhz > 0 ? $0.frequencyKhz : nil }
        let centerName = centerLookup?.sector.name ?? "Center"

        let depFreqKhz = appDepFreq ?? centerFreq
        let depFreqStr = depFreqKhz.map { formatFreq($0) }

        let towerStation = ATCSpeechFormatter.spokenFacilityName(airportIdent: apt, airportName: entry?.name, role: "tower")
        let groundStation = ATCSpeechFormatter.spokenFacilityName(airportIdent: apt, airportName: entry?.name, role: "ground")
        let clearanceStation = ATCSpeechFormatter.spokenFacilityName(airportIdent: apt, airportName: entry?.name, role: "clearance")
        let approachStation = ATCSpeechFormatter.spokenFacilityName(airportIdent: apt, airportName: entry?.name, role: "approach")
        let airportSpokenName = entry?.name.isEmpty == false ? ATCSpeechFormatter.cleanAirportName(entry!.name) : apt

        switch chosen {
        case .craft, .all:
            let destIdent = pickDestinationAirport(differentFrom: apt, book: book)
            let routeClause = realFix != nil ? "via radar vectors \(realFix!), then as filed" : "as filed"
            let freqClause = depFreqStr.map { "Departure frequency \($0), " } ?? ""
            let text = "\(callsign), cleared to \(destIdent) airport \(routeClause). Climb and maintain \(alt), expect \(cruise) one zero minutes after departure. \(freqClause)squawk \(sqk)."
            var segs = [
                "\(callsign), cleared to \(destIdent) airport,",
                "\(routeClause),",
                "climb and maintain \(alt), expect \(cruise) one zero minutes after departure,"
            ]
            if let f = depFreqStr { segs.append("departure frequency \(f),") }
            segs.append("squawk \(sqk).")

            var items: [ReadbackItem] = [.fix(destIdent)]
            if let fx = realFix { items.append(.fix(fx)) }
            items.append(contentsOf: [.altitude(alt), .expectAltitude(cruise)])
            if let fk = depFreqKhz { items.append(.frequency(fk)) }
            items.append(.squawk(sqkInt))

            var tokens = [destIdent]
            if let fx = realFix { tokens.append(fx) }
            tokens.append(contentsOf: ["\(alt)", "\(cruise)"])
            if let f = depFreqStr { tokens.append(f) }
            tokens.append(sqk)

            let numSum = depFreqStr.map { "Maintain \(alt), expect \(cruise), departure \($0), squawk \(sqk)." }
                ?? "Maintain \(alt), expect \(cruise), squawk \(sqk)."
            let idealFreq = depFreqStr.map { ", departure \($0)" } ?? ""
            return ReadbackDrillPrompt(
                category: .craft,
                airportIdent: apt,
                station: clearanceStation,
                facilityRole: "clearance",
                frequencyKhz: clearanceFreq ?? depFreqKhz,
                runway: rwy,
                fix: realFix,
                clearanceText: text,
                segments: segs,
                numbersSummary: numSum,
                requiredTokens: tokens,
                expectedItems: items,
                idealReadback: "Cleared to \(destIdent) \(routeClause), maintain \(alt), expect \(cruise) in 10 minutes\(idealFreq), squawk \(sqk), \(callsign)."
            )

        case .ptac:
            let app = ["ILS", "RNAV"].randomElement() ?? "ILS"
            let rwyHeading = runwayHeadingDeg(rwy)
            let sideSign = Bool.random() ? 1 : -1
            let intercept = ((rwyHeading + sideSign * 30) % 360 + 360) % 360
            let hdgInt = intercept == 0 ? 360 : intercept
            let hdg = String(format: "%03d", hdgInt)
            let turn = sideSign > 0 ? "left" : "right"
            let miles = [5, 6, 7, 8].randomElement() ?? 6
            let fixRef = realFix ?? "\(apt)"
            let courseWord = app == "ILS" ? "localizer" : "final approach course"
            let appSpoken = IFRControllerDirector.spokenApproachName(approachTitle: app, runway: rwy)
            let text = "\(callsign), \(miles) miles from \(fixRef), turn \(turn) heading \(hdg), maintain \(alt) until established on the \(courseWord), cleared \(appSpoken)."
            let items: [ReadbackItem] = [
                .heading(hdgInt),
                .altitude(alt),
                .approach(app),
                .runway(rwy)
            ]
            return ReadbackDrillPrompt(
                category: .ptac,
                airportIdent: apt,
                station: approachStation,
                facilityRole: "approach",
                frequencyKhz: appDepFreq,
                runway: rwy,
                fix: fixRef,
                clearanceText: text,
                segments: [
                    "\(callsign), \(miles) miles from \(fixRef),",
                    "turn \(turn) heading \(hdg),",
                    "maintain \(alt) until established on the \(courseWord),",
                    "cleared \(appSpoken)."
                ],
                numbersSummary: "Heading \(hdg), maintain \(alt) until established, \(appSpoken).",
                requiredTokens: [hdg, "\(alt)", app, rwyDisplay],
                expectedItems: items,
                idealReadback: "Heading \(hdg), maintain \(alt) until established, cleared \(appSpoken), \(callsign)."
            )

        case .holds:
            // Spec 6.1: Hold direction and radial MUST agree (derived deterministically from radial).
            let radialInt = [30, 60, 90, 120, 150, 180, 210, 240, 270, 300, 330, 360].randomElement() ?? 240
            let dir = ATCEngine.cardinalDirection(forRadial: radialInt)
            let radialStr = String(format: "%03d", radialInt)
            let turn = ["left", "right"].randomElement() ?? "right"
            let efc = ["1830", "1915", "2045", "1420"].randomElement() ?? "1830"
            let fixRef = realFix ?? apt
            let text = "\(callsign), cleared to \(fixRef), hold \(dir) of \(fixRef) on the \(radialStr) radial, \(turn) turns, maintain \(alt), expect further clearance at \(efc) Zulu."
            let items: [ReadbackItem] = [
                .keyword(dir),
                .fix(fixRef),
                .keyword(radialStr),
                .keyword(turn),
                .altitude(alt),
                .keyword(efc)
            ]
            return ReadbackDrillPrompt(
                category: .holds,
                airportIdent: apt,
                station: centerName,
                facilityRole: "center",
                frequencyKhz: centerFreq,
                fix: fixRef,
                holdRadialDeg: radialInt,
                holdDirection: dir,
                clearanceText: text,
                segments: [
                    "\(callsign), cleared to \(fixRef), hold \(dir) of \(fixRef) on the \(radialStr) radial,",
                    "\(turn) turns, maintain \(alt),",
                    "expect further clearance at \(efc) Zulu."
                ],
                numbersSummary: "Hold \(dir) of \(fixRef), \(radialStr) radial, \(turn) turns, \(alt), EFC \(efc).",
                requiredTokens: [dir, fixRef, radialStr, turn, "\(alt)", efc],
                expectedItems: items,
                idealReadback: "Hold \(dir) of \(fixRef) on the \(radialStr) radial, \(turn) turns, maintain \(alt), EFC \(efc) Zulu, \(callsign)."
            )

        case .taxi:
            let realTwys = (entry?.taxiways ?? []).prefix(2).map { $0 }
            let viaClause = realTwys.isEmpty ? "" : ", taxi via \(realTwys.joined(separator: ", "))"
            // Only assign a crossing runway hold-short if the airport actually has a non-reciprocal second runway!
            let crossingRwy = nonReciprocalRunway(otherThan: rwy, in: runways)
            let holdShortRwy = crossingRwy ?? rwy
            let holdShortDisplay = ReadbackItem.displayRunway(holdShortRwy)
            let text: String
            if let cross = crossingRwy {
                let crossDisp = ReadbackItem.displayRunway(cross)
                text = "\(callsign), runway \(rwyDisplay)\(viaClause), hold short of runway \(crossDisp)."
            } else {
                text = "\(callsign), taxi to runway \(rwyDisplay)\(viaClause), hold short of runway \(rwyDisplay)."
            }
            let items: [ReadbackItem] = [
                .runway(rwy),
                .holdShort(holdShortRwy)
            ]
            return ReadbackDrillPrompt(
                category: .taxi,
                airportIdent: apt,
                station: groundStation,
                facilityRole: "ground",
                frequencyKhz: groundFreq,
                runway: rwy,
                clearanceText: text,
                segments: [text],
                numbersSummary: "Runway \(rwyDisplay), hold short runway \(holdShortDisplay).",
                requiredTokens: [rwyDisplay, "hold short", holdShortDisplay],
                expectedItems: items,
                idealReadback: "Runway \(rwyDisplay)\(viaClause), hold short of runway \(holdShortDisplay), \(callsign)."
            )

        case .amendments:
            let fixRef = realFix ?? apt
            let handoffFreqKhz = centerFreq ?? appDepFreq
            let handoffFreqStr = handoffFreqKhz.map { formatFreq($0) }
            let contactClause = handoffFreqStr.map { ", contact \(centerName) on \($0)" } ?? ""
            let text = "\(callsign), cleared direct \(fixRef), cross \(fixRef) at or above \(alt)\(contactClause)."
            var items: [ReadbackItem] = [.fix(fixRef), .altitude(alt)]
            var tokens = [fixRef, "\(alt)"]
            if let fk = handoffFreqKhz, let fs = handoffFreqStr {
                items.append(.frequency(fk))
                tokens.append(fs)
            }
            var segs = [
                "\(callsign), cleared direct \(fixRef),",
                "cross \(fixRef) at or above \(alt),"
            ]
            if let fs = handoffFreqStr { segs.append("contact \(centerName) on \(fs).") }
            let numSum = handoffFreqStr.map { "Direct \(fixRef), cross at or above \(alt), frequency \($0)." }
                ?? "Direct \(fixRef), cross at or above \(alt)."
            let idealContact = handoffFreqStr.map { ", over to \(centerName) \($0)" } ?? ""
            return ReadbackDrillPrompt(
                category: .amendments,
                airportIdent: apt,
                station: centerName,
                facilityRole: "center",
                frequencyKhz: handoffFreqKhz,
                fix: fixRef,
                clearanceText: text,
                segments: segs,
                numbersSummary: numSum,
                requiredTokens: tokens,
                expectedItems: items,
                idealReadback: "Direct \(fixRef), cross \(fixRef) at or above \(alt)\(idealContact), \(callsign)."
            )

        // MARK: VFR Drills (Spec 6.1)

        case .vfrInitialCall:
            let altimeter = [2992, 3004, 3012, 2986].randomElement() ?? 3004
            let altimeterStr = String(format: "%.2f", Double(altimeter) / 100.0)
            let patternDir = ["left", "right"].randomElement() ?? "left"
            let text = "\(callsign), \(towerStation), enter \(patternDir) downwind runway \(rwyDisplay), report midfield downwind, altimeter \(altimeterStr)."
            let items: [ReadbackItem] = [
                .keyword("\(patternDir) downwind"),
                .runway(rwy),
                .altimeter(altimeter)
            ]
            return ReadbackDrillPrompt(
                category: .vfrInitialCall,
                airportIdent: apt,
                station: towerStation,
                facilityRole: "tower",
                frequencyKhz: towerFreq,
                runway: rwy,
                clearanceText: text,
                segments: [
                    "\(callsign), \(towerStation),",
                    "enter \(patternDir) downwind runway \(rwyDisplay),",
                    "report midfield downwind, altimeter \(altimeterStr)."
                ],
                numbersSummary: "\(patternDir.capitalized) downwind runway \(rwyDisplay), altimeter \(altimeterStr).",
                requiredTokens: ["\(patternDir) downwind", rwyDisplay, altimeterStr],
                expectedItems: items,
                idealReadback: "Enter \(patternDir) downwind runway \(rwyDisplay), report midfield, altimeter \(altimeterStr), \(callsign)."
            )

        case .airspaceBCD:
            let isBravo = ["KATL", "KCLT", "KDFW", "KDEN", "KORD", "KLAX", "KSFO", "KJFK", "KBOS", "KSEA", "KPHX", "KMIA"].contains(apt)
            let vfrAlt = [3500, 4500, 5500].randomElement() ?? 4500
            let hdgInt = [090, 120, 180, 240, 270, 330].randomElement() ?? 270
            let hdg = String(format: "%03d", hdgInt)
            if isBravo {
                let text = "\(callsign), \(approachStation), cleared into the Class Bravo airspace, maintain VFR at or below \(vfrAlt), fly heading \(hdg), squawk \(sqk)."
                let items: [ReadbackItem] = [
                    .keyword("class bravo"),
                    .altitude(vfrAlt),
                    .heading(hdgInt),
                    .squawk(sqkInt)
                ]
                return ReadbackDrillPrompt(
                    category: .airspaceBCD,
                    airportIdent: apt,
                    station: approachStation,
                    facilityRole: "approach",
                    frequencyKhz: appDepFreq ?? towerFreq,
                    clearanceText: text,
                    segments: [
                        "\(callsign), \(approachStation), cleared into the Class Bravo airspace,",
                        "maintain VFR at or below \(vfrAlt),",
                        "fly heading \(hdg), squawk \(sqk)."
                    ],
                    numbersSummary: "Cleared Class Bravo, VFR at or below \(vfrAlt), heading \(hdg), squawk \(sqk).",
                    requiredTokens: ["class bravo", "\(vfrAlt)", hdg, sqk],
                    expectedItems: items,
                    idealReadback: "Cleared into the Class Bravo, VFR at or below \(vfrAlt), heading \(hdg), squawk \(sqk), \(callsign)."
                )
            } else {
                let twrFreqStr = towerFreq.map { formatFreq($0) }
                let handoff = twrFreqStr.map { ", contact \(towerStation) on \($0)" } ?? ""
                let text = "\(callsign), \(approachStation), radar contact, remain outside the Class Charlie surface area until advised, maintain VFR at \(vfrAlt)\(handoff)."
                var items: [ReadbackItem] = [.keyword("remain outside"), .altitude(vfrAlt)]
                var tokens = ["remain outside", "\(vfrAlt)"]
                if let tf = towerFreq, let tfs = twrFreqStr {
                    items.append(.frequency(tf))
                    tokens.append(tfs)
                }
                return ReadbackDrillPrompt(
                    category: .airspaceBCD,
                    airportIdent: apt,
                    station: approachStation,
                    facilityRole: "approach",
                    frequencyKhz: appDepFreq ?? towerFreq,
                    clearanceText: text,
                    segments: [text],
                    numbersSummary: "Remain outside, VFR at \(vfrAlt)" + (twrFreqStr.map { ", tower \($0)." } ?? "."),
                    requiredTokens: tokens,
                    expectedItems: items,
                    idealReadback: "Remain outside, maintain VFR at \(vfrAlt)" + (twrFreqStr.map { ", over to tower \($0)" } ?? "") + ", \(callsign)."
                )
            }

        case .vfrPattern:
            let options: [(instruction: String, keyword: String, ideal: String)] = [
                ("runway \(rwyDisplay), cleared for the option, make left closed traffic", "option", "Cleared for the option runway \(rwyDisplay), left closed traffic, \(callsign)."),
                ("runway \(rwyDisplay), cleared touch-and-go, extend downwind, I will call your base", "touch", "Cleared touch-and-go runway \(rwyDisplay), extend downwind, \(callsign)."),
                ("runway \(rwyDisplay), line up and wait, traffic departing prior", "line up and wait", "Runway \(rwyDisplay), line up and wait, \(callsign).")
            ]
            let choice = options.randomElement() ?? options[0]
            let text = "\(callsign), \(towerStation), \(choice.instruction)."
            let items: [ReadbackItem] = [
                .runway(rwy),
                .keyword(choice.keyword)
            ]
            return ReadbackDrillPrompt(
                category: .vfrPattern,
                airportIdent: apt,
                station: towerStation,
                facilityRole: "tower",
                frequencyKhz: towerFreq,
                runway: rwy,
                clearanceText: text,
                segments: [text],
                numbersSummary: "Runway \(rwyDisplay), \(choice.keyword).",
                requiredTokens: [rwyDisplay, choice.keyword],
                expectedItems: items,
                idealReadback: choice.ideal
            )

        case .ctaf:
            let ctafStr = ctafFreq.map { formatFreq($0) } ?? "CTAF"
            let pos = ["left downwind", "left base", "ten miles south inbound"].randomElement() ?? "left downwind"
            let intent = ["full stop", "touch-and-go"].randomElement() ?? "full stop"
            let text = "Self-announce on \(airportSpokenName) CTAF (\(ctafStr)): report \(pos) for runway \(rwyDisplay), \(intent). Include airport name at start and end."
            return ReadbackDrillPrompt(
                category: .ctaf,
                airportIdent: apt,
                station: "\(airportSpokenName) Traffic",
                facilityRole: "ctaf",
                frequencyKhz: ctafFreq,
                runway: rwy,
                clearanceText: text,
                segments: [text],
                numbersSummary: "\(airportSpokenName) traffic, \(pos), runway \(rwyDisplay), \(intent), \(airportSpokenName).",
                requiredTokens: [airportSpokenName, pos, rwyDisplay, intent],
                expectedItems: [],
                idealReadback: "\(airportSpokenName) traffic, \(callsign), \(pos) runway \(rwyDisplay), \(intent), \(airportSpokenName).",
                ctafAirportName: airportSpokenName
            )

        case .flightFollowing:
            let altimeter = [2996, 3008, 3015, 2989].randomElement() ?? 3008
            let altimeterStr = String(format: "%.2f", Double(altimeter) / 100.0)
            let vfrAlt = [4500, 5500, 6500].randomElement() ?? 5500
            let nextFreqKhz = centerFreq ?? appDepFreq
            let nextFreqStr = nextFreqKhz.map { formatFreq($0) }
            let stationName = appDepFreq != nil ? approachStation : centerName
            let text: String
            var items: [ReadbackItem] = [.squawk(sqkInt), .altimeter(altimeter)]
            var tokens = [sqk, altimeterStr]
            if let nf = nextFreqKhz, let nfs = nextFreqStr {
                text = "\(callsign), \(stationName), squawk \(sqk) and ident, altimeter \(altimeterStr), advise altitude \(vfrAlt), contact \(centerName) on \(nfs) in ten miles."
                items.append(.frequency(nf))
                tokens.append(nfs)
            } else {
                text = "\(callsign), \(stationName), squawk \(sqk) and ident, altimeter \(altimeterStr), maintain VFR at \(vfrAlt)."
                items.append(.altitude(vfrAlt))
                tokens.append("\(vfrAlt)")
            }
            return ReadbackDrillPrompt(
                category: .flightFollowing,
                airportIdent: apt,
                station: stationName,
                facilityRole: appDepFreq != nil ? "approach" : "center",
                frequencyKhz: nextFreqKhz,
                clearanceText: text,
                segments: [text],
                numbersSummary: "Squawk \(sqk), altimeter \(altimeterStr)" + (nextFreqStr.map { ", frequency \($0)." } ?? "."),
                requiredTokens: tokens,
                expectedItems: items,
                idealReadback: "Squawk \(sqk), altimeter \(altimeterStr)" + (nextFreqStr.map { ", \(nfsClause($0))" } ?? ", VFR at \(vfrAlt)") + ", \(callsign)."
            )
        }
    }

    // MARK: - Grounded NavData Helpers

    private func nfsClause(_ freq: String) -> String { "contact on \(freq)" }

    private func resolveAirport(
        for category: ReadbackDrillCategory,
        preferredAirport: String?,
        book: AirportBook
    ) -> (ident: String, entry: AirportBook.Entry?) {
        if let pref = preferredAirport?.uppercased(), !pref.isEmpty, let entry = book.entries[pref], !entry.runways.isEmpty {
            let hasTower = firstVhfFreq(in: entry, codes: ["TWR"]) != nil
            // If user explicitly picked an airport, respect it unless CTAF drill needs untowered & airport is towered
            if category != .ctaf || !hasTower {
                return (pref, entry)
            }
        }

        if category == .ctaf {
            let preferredUntowered = ["KUZA", "KSEZ", "KGMU", "KFFA", "KMQI", "KCEU", "KLQK", "KFQD"]
            for id in preferredUntowered {
                if let e = book.entries[id], !e.runways.isEmpty, firstVhfFreq(in: e, codes: ["TWR"]) == nil {
                    return (id, e)
                }
            }
            let anyUntowered = book.entries.filter {
                $0.key.hasPrefix("K") && $0.key.count == 4 && !$0.value.runways.isEmpty
                    && firstVhfFreq(in: $0.value, codes: ["TWR"]) == nil
                    && firstVhfFreq(in: $0.value, codes: ["UNICOM", "CTAF"]) != nil
            }
            if let pick = anyUntowered.randomElement() {
                return (pick.key, pick.value)
            }
        }

        let preferredTowered = ["KGSP", "KCLT", "KAVL", "KRDU", "KCHS", "KATL", "KPDK", "KTEB", "KBED", "KSNA", "KVNY", "KAPA", "KOMA"]
        let availablePreferred = preferredTowered.compactMap { id -> (String, AirportBook.Entry)? in
            guard let e = book.entries[id], !e.runways.isEmpty, firstVhfFreq(in: e, codes: ["TWR"]) != nil else { return nil }
            return (id, e)
        }
        if let pick = availablePreferred.randomElement() {
            return pick
        }

        let anyTowered = book.entries.filter {
            $0.key.hasPrefix("K") && $0.key.count == 4 && !$0.value.runways.isEmpty
                && firstVhfFreq(in: $0.value, codes: ["TWR"]) != nil
        }
        if let pick = anyTowered.randomElement() {
            return (pick.key, pick.value)
        }
        if let any = book.entries.first(where: { !$0.value.runways.isEmpty }) {
            return (any.key, any.value)
        }
        return ("KGSP", nil)
    }

    private func pickDestinationAirport(differentFrom dep: String, book: AirportBook) -> String {
        let candidates = ["KCLT", "KGSP", "KAVL", "KRDU", "KCHS", "KATL", "KPDK", "KSNA", "KAPA", "KOMA"]
            .filter { $0 != dep && book.entries[$0] != nil }
        if let pick = candidates.randomElement() { return pick }
        if let any = book.entries.keys.first(where: { $0 != dep && $0.hasPrefix("K") && $0.count == 4 }) {
            return any
        }
        return dep == "KCLT" ? "KGSP" : "KCLT"
    }

    private func runwayEnds(for entry: AirportBook.Entry?) -> [String] {
        guard let entry else { return [] }
        var ends: [String] = []
        for r in entry.runways {
            for part in r.ends.split(separator: "/") {
                let canon = ReadbackItem.canonicalRunway(String(part))
                if !canon.isEmpty && !ends.contains(canon) {
                    ends.append(canon)
                }
            }
        }
        return ends
    }

    private func nonReciprocalRunway(otherThan primary: String, in runways: [String]) -> String? {
        let pNum = Int(primary.prefix(while: \.isNumber)) ?? 0
        for r in runways where r != primary {
            let rNum = Int(r.prefix(while: \.isNumber)) ?? 0
            guard pNum > 0, rNum > 0 else { continue }
            if abs(rNum - pNum) != 18 && rNum != pNum {
                return r
            }
        }
        return nil
    }

    private func runwayHeadingDeg(_ rwy: String) -> Int {
        let num = Int(rwy.prefix(while: \.isNumber)) ?? 36
        let deg = (num * 10) % 360
        return deg == 0 ? 360 : deg
    }

    private func firstVhfFreq(in entry: AirportBook.Entry?, codes: [String]) -> Int? {
        guard let entry else { return nil }
        for code in codes {
            if let r = entry.radios.first(where: { $0.code.uppercased() == code && $0.isVhfCom }) {
                return r.khz
            }
        }
        return nil
    }

    private func resolveFix(near airport: String, airportPoint: GeoPoint?, navDB: NavDatabase?) -> String? {
        guard let navDB, let pt = airportPoint else { return nil }
        let candidates = navDB.nearbyFixes(pt, radius: 45) + navDB.nearby(pt, radius: 45).filter { $0.type == "V" || $0.type == "N" }
        let nearby = candidates.filter {
            $0.ident.count >= 3 && $0.ident.count <= 5
                && $0.ident.allSatisfy(\.isLetter)
                && pt.distance(to: $0.point) >= 3.0
        }
        return nearby.randomElement()?.ident
    }

    private func formatFreq(_ khz: Int) -> String {
        String(format: "%.3f", Double(khz) / 1000.0)
    }
}
