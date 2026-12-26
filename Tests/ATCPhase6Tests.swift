import XCTest
import SwiftUI
import UIKit
@testable import XAvionics

@MainActor
final class ATCPhase6Tests: XCTestCase {

    // MARK: - Shared Real-Data Book Loader

    private static let sharedBook: AirportBook = AirportBook.load()
    private var links: [XPlaneLink] = []

    override func tearDown() {
        for l in links { l.stop() }
        links.removeAll()
        super.tearDown()
    }

    private func makeBenchEngine() -> (ATCEngine, XPlaneLink, Navigator) {
        let link = XPlaneLink()
        links.append(link)
        link.onBenchStateChange = { _ in }
        UserDefaults.standard.set(true, forKey: "bench")
        link.start(host: "")
        UserDefaults.standard.removeObject(forKey: "bench")
        let nav = Navigator()
        let atc = ATCEngine()
        atc.book = Self.sharedBook
        atc.link = link
        atc.navigator = nav
        atc.tailNumber = "N224SR"
        atc.hasGeminiAPIKey = false
        atc.aiUsingOfflineFallback = true
        return (atc, link, nav)
    }

    private func makeFlight(
        dep: String,
        dst: String,
        alt: String = "",
        route: String = "Direct",
        cruise: Int = 6000,
        practiceLoop: Bool = false,
        rules: FlightRules = .ifr
    ) -> FiledIFRFlight {
        FiledIFRFlight(
            departure: dep,
            destination: dst,
            alternate: alt,
            route: route,
            cruiseAltitudeFt: cruise,
            practiceApproachLoop: practiceLoop,
            flightRules: rules
        )
    }

    private func primaryFreq(_ book: AirportBook, airport: String, codes: [String]) -> Int {
        guard let entry = book.entries[airport] else { return 0 }
        for c in codes {
            if let r = entry.radios.first(where: { $0.code.uppercased() == c && $0.isVhfCom }) {
                return r.khz
            }
        }
        return 0
    }

    private func allRunwayEnds(_ book: AirportBook, airport: String) -> Set<String> {
        guard let entry = book.entries[airport] else { return [] }
        var out = Set<String>()
        for r in entry.runways {
            for p in r.ends.split(separator: "/") {
                out.insert(ReadbackItem.canonicalRunway(String(p)))
            }
        }
        return out
    }

    private func allAirportFreqs(_ book: AirportBook, airport: String) -> Set<Int> {
        guard let entry = book.entries[airport] else { return [] }
        return Set(entry.radios.filter(\.isVhfCom).map(\.khz))
    }

    // MARK: - 6.1 Drills: VFR + IFR, Real Data Grounding, Hold Agreement, Missed Repetition

    func testPhase61_AllVFRAndIFRDrillCategoriesGroundedInRealAirportData() {
        let book = Self.sharedBook
        XCTAssertFalse(book.entries.isEmpty, "Bundled AirportBook must be loaded")

        let engine = ReadbackDrillEngine()
        let vfrCats: [ReadbackDrillCategory] = [.vfrInitialCall, .airspaceBCD, .vfrPattern, .ctaf, .flightFollowing]
        for cat in vfrCats {
            XCTAssertTrue(cat.isVFR, "\(cat.rawValue) must be flagged as VFR")
            XCTAssertTrue(ReadbackDrillCategory.allCases.contains(cat))
        }

        for cat in ReadbackDrillCategory.drillableCategories {
            let preferred = (cat == .ctaf) ? "KUZA" : "KGSP"
            let prompt = engine.generateDrill(
                category: cat,
                callsign: "N224SR",
                book: book,
                navDB: nil,
                preferredAirport: preferred
            )
            XCTAssertEqual(prompt.category, cat)
            XCTAssertEqual(prompt.airportIdent, preferred)
            XCTAssertFalse(prompt.clearanceText.isEmpty)

            if let rwy = prompt.runway {
                let validRwys = allRunwayEnds(book, airport: prompt.airportIdent)
                XCTAssertTrue(
                    validRwys.contains(ReadbackItem.canonicalRunway(rwy)),
                    "Drill \(cat.rawValue) invented runway \(rwy) not in \(prompt.airportIdent): \(validRwys)"
                )
            }
            if let freq = prompt.frequencyKhz {
                let validAirportFreqs = allAirportFreqs(book, airport: prompt.airportIdent)
                let validArtccFreqs = Set(ARTCCDatabase.all.flatMap { $0.lowSectorFreqKhz + $0.highSectorFreqKhz }.filter { $0 > 0 })
                let grounded = validAirportFreqs.contains(where: { abs($0 - freq) < 6 })
                    || validArtccFreqs.contains(where: { abs($0 - freq) < 6 })
                XCTAssertTrue(grounded, "Drill \(cat.rawValue) invented frequency \(freq) for \(prompt.airportIdent)")
            }
            if cat == .ctaf {
                XCTAssertEqual(primaryFreq(book, airport: prompt.airportIdent, codes: ["TWR"]), 0, "CTAF drill must pick an untowered airport")
                XCTAssertNotNil(prompt.ctafAirportName)
            }
        }
    }

    func testPhase61_HoldDrillDirectionAndRadialAlwaysAgree() {
        let book = Self.sharedBook
        let engine = ReadbackDrillEngine()
        for _ in 0..<40 {
            let prompt = engine.generateDrill(
                category: .holds,
                callsign: "N224SR",
                book: book,
                navDB: nil,
                preferredAirport: "KGSP"
            )
            let radial = try! XCTUnwrap(prompt.holdRadialDeg)
            let dir = try! XCTUnwrap(prompt.holdDirection)
            let expectedDir = ATCEngine.cardinalDirection(forRadial: radial)
            XCTAssertEqual(dir, expectedDir, "Hold direction '\(dir)' disagreed with radial \(radial) (expected '\(expectedDir)')")
            XCTAssertTrue(prompt.clearanceText.lowercased().contains("hold \(expectedDir)"))
            XCTAssertTrue(prompt.clearanceText.lowercased().contains("expect further clearance"))
        }
    }

    func testPhase61_MissedDrillIsRepeatedUntilPassed() {
        let (atc, _, _) = makeBenchEngine()
        let drillEngine = ReadbackDrillEngine()
        drillEngine.category = .ptac
        drillEngine.selectedAirport = "KGSP"

        drillEngine.nextDrill(atc: atc, speak: false)
        let first = try! XCTUnwrap(drillEngine.currentDrill)
        XCTAssertFalse(drillEngine.isRepeatingMissed)

        // Deliberately wrong readback
        drillEngine.evaluatePilotReadback("Roger wilco", atc: atc, speakReply: false)
        XCTAssertEqual(drillEngine.lastResult?.passed, false)
        XCTAssertEqual(drillEngine.missedQueue.count, 1)

        // Next drill must repeat the missed item
        drillEngine.nextDrill(atc: atc, speak: false)
        XCTAssertTrue(drillEngine.isRepeatingMissed, "Missed drill must be repeated on nextDrill")
        XCTAssertEqual(drillEngine.currentDrill?.clearanceText, first.clearanceText)

        // Answer correctly with ideal readback
        drillEngine.evaluatePilotReadback(first.idealReadback, atc: atc, speakReply: false)
        XCTAssertEqual(drillEngine.lastResult?.passed, true, "Ideal readback must pass: \(drillEngine.lastResult?.missed ?? [])")
        XCTAssertTrue(drillEngine.missedQueue.isEmpty, "Passed retry must not be re-queued")

        // Subsequent drill draws a fresh item
        drillEngine.nextDrill(atc: atc, speak: false)
        XCTAssertFalse(drillEngine.isRepeatingMissed)
    }

    func testPhase61_CTAFDrillGradesStartAndEndAirportName() {
        let (atc, _, _) = makeBenchEngine()
        let drillEngine = ReadbackDrillEngine()
        drillEngine.category = .ctaf
        drillEngine.selectedAirport = "KUZA"
        drillEngine.nextDrill(atc: atc, speak: false)
        let drill = try! XCTUnwrap(drillEngine.currentDrill)
        let rwyDisp = ReadbackItem.displayRunway(drill.runway ?? "02")

        // Missing airport name at end -> must fail
        drillEngine.evaluatePilotReadback("Rock Hill traffic, Skyhawk 224SR, left downwind runway \(rwyDisp), full stop", atc: atc, speakReply: false)
        XCTAssertEqual(drillEngine.lastResult?.passed, false)
        XCTAssertTrue(drillEngine.lastResult?.missed.contains(where: { $0.lowercased().contains("end") }) == true)

        // Complete CTAF call -> passes
        drillEngine.evaluatePilotReadback(drill.idealReadback, atc: atc, speakReply: false)
        XCTAssertEqual(drillEngine.lastResult?.passed, true)
    }

    // MARK: - 6.2 Debrief: 5 Separate Scores, Deductions Detail, "Not graded"

    func testPhase62_DebriefSeparatesFiveCategoriesAndMarksUntestedNotGraded() {
        let (atc, link, _) = makeBenchEngine()
        let flight = makeFlight(dep: "KGSP", dst: "KCLT", cruise: 6000, rules: .vfr)
        atc.filedIFRFlight = flight
        atc.ifrDirector.startSession(flight: flight, book: atc.book, link: link, navigator: atc.navigator)

        // Untested session -> all 5 categories must be nil ("Not graded")
        let initialScores = atc.ifrDirector.buildDebriefCategoryScores()
        for cat in DebriefCategory.allCases {
            XCTAssertNil(initialScores.score(for: cat), "\(cat.rawValue) must be nil when untested")
            XCTAssertEqual(DebriefCategoryScores.formatted(initialScores.score(for: cat)), "Not graded")
        }

        // Exercise 4 categories (Readbacks, Frequency Use, Airspace, Phraseology) and leave Altitude & Heading untested
        let badReadbackResp = GeminiATCResponse(
            shouldRespond: true,
            stationName: "Greenville-Spartanburg Tower",
            facilityRole: "tower",
            spokenText: "Skyhawk 4SR, verify runway 4.",
            clearanceSegments: ["Skyhawk 4SR, verify runway 4."],
            numbersSummary: nil,
            maskInTranscript: false,
            updatedClearance: nil,
            handoff: nil,
            readbackAudit: ReadbackAudit(
                expectedItems: ["runway 4"],
                matchedItems: [],
                missedItems: ["runway 4"],
                requiresCorrection: true,
                coachingNote: nil
            ),
            pilotSuggestion: nil
        )
        let goodReadbackResp = GeminiATCResponse(
            shouldRespond: true,
            stationName: "Greenville-Spartanburg Tower",
            facilityRole: "tower",
            spokenText: "Skyhawk 4SR, readback correct.",
            clearanceSegments: ["Skyhawk 4SR, readback correct."],
            numbersSummary: nil,
            maskInTranscript: false,
            updatedClearance: nil,
            handoff: nil,
            readbackAudit: ReadbackAudit(
                expectedItems: ["runway 4"],
                matchedItems: ["runway 4"],
                missedItems: [],
                requiresCorrection: false,
                coachingNote: nil
            ),
            pilotSuggestion: nil
        )
        atc.ifrDirector.apply(badReadbackResp, pilotText: "Runway 22, 4SR")
        atc.ifrDirector.apply(goodReadbackResp, pilotText: "Runway 4, 4SR")

        atc.ifrDirector.recordFrequencyCheck(passed: true)
        atc.ifrDirector.recordFrequencyCheck(
            passed: false,
            atcSaid: "Contact Greenville-Spartanburg Tower on 119.900",
            pilotDid: "Transmitted on 122.800",
            correctResponse: "Tune Greenville-Spartanburg Tower on 119.900 MHz"
        )

        let badCTAF = CTAFCallGrader.grade(spoken: "Left downwind runway 2", airportName: "Rock Hill", airportIdent: "KUZA", expectedRunway: "02")
        atc.ifrDirector.recordCTAFGrade(badCTAF, spoken: "Left downwind runway 2", airportName: "Rock Hill", expectedRunway: "02")

        let bravoPoly = [
            GeoPoint(lat: 35.10, lon: -81.10),
            GeoPoint(lat: 35.10, lon: -80.80),
            GeoPoint(lat: 35.35, lon: -80.80),
            GeoPoint(lat: 35.35, lon: -81.10)
        ]
        atc.ifrDirector.airspacesOverride = [
            MapData.Airspace(
                kind: "B", name: "CHARLOTTE CLASS B", floor: "SFC", ceiling: "10000 MSL",
                corners: bravoPoly, south: 35.10, north: 35.35, west: -81.10, east: -80.80
            )
        ]
        link.seedOfflineValues([
            .latitude: 35.22,
            .longitude: -80.95,
            .altitude: 4500,
            .radioAltitude: 3800,
            .groundSpeed: 110
        ])
        let trigger = atc.ifrDirector.evaluateProactiveTrigger(link: link, navigator: atc.navigator, book: atc.book)
        XCTAssertEqual(trigger, "airspace_violation")

        atc.endFreeFlightIFR()
        let report = try! XCTUnwrap(atc.debriefReports.first)

        XCTAssertEqual(report.categoryScores.readbacksPct, 50)
        XCTAssertEqual(report.categoryScores.frequencyUsePct, 50)
        XCTAssertNil(report.categoryScores.altitudeHeadingPct, "Untested Altitude & Heading must remain nil")
        XCTAssertEqual(DebriefCategoryScores.formatted(report.categoryScores.altitudeHeadingPct), "Not graded")
        XCTAssertEqual(report.categoryScores.airspacePct, 75)
        XCTAssertEqual(report.categoryScores.phraseologyPct, 0)

        XCTAssertEqual(report.deductions.count, 4)
        let categories = Set(report.deductions.map(\.category))
        XCTAssertEqual(categories, [.readbacks, .frequencyUse, .phraseology, .airspace])
        for d in report.deductions {
            XCTAssertFalse(d.atcSaid.isEmpty, "Deduction missing atcSaid")
            XCTAssertFalse(d.pilotDid.isEmpty, "Deduction missing pilotDid")
            XCTAssertFalse(d.correctResponse.isEmpty, "Deduction missing correctResponse")
        }
    }

    // MARK: - 6.3 Readback Grading Benchmark (Spec Targets: ≥98% Wrong Caught, ≤2% False Rejects)

    func testPhase63_ReadbackGradingAccuracyMeetsTargets() {
        let wrongCases: [(name: String, spoken: String, expected: [ReadbackItem])] = [
            ("wrong alt 1", "Maintain 4000", [.altitude(5000)]),
            ("wrong alt 2", "Climb and maintain six thousand", [.altitude(7000)]),
            ("wrong alt 3", "Descend and maintain two thousand five hundred", [.altitude(3500)]),
            ("wrong alt 4", "Maintain one zero thousand", [.altitude(11000)]),
            ("wrong alt 5", "Maintain flight level one nine zero", [.altitude(18000)]),
            ("swapped alt/expect 1", "Climb and maintain 7000, expect 4000", [.altitude(4000), .expectAltitude(7000)]),
            ("swapped alt/expect 2", "Maintain eight thousand, expect three thousand", [.altitude(3000), .expectAltitude(8000)]),
            ("swapped alt/expect 3", "Maintain 6000, expect 5000 in ten minutes", [.altitude(5000), .expectAltitude(6000)]),
            ("swapped alt/expect 4", "Climb maintain 9000 expect 4000", [.altitude(4000), .expectAltitude(9000)]),
            ("swapped alt/expect 5", "Maintain 5000, expect 3000", [.altitude(3000), .expectAltitude(5000)]),
            ("wrong hdg 1", "Fly heading 270", [.heading(240)]),
            ("wrong hdg 2", "Turn left heading zero six zero", [.heading(90)]),
            ("wrong hdg 3", "Heading one eight zero", [.heading(360)]),
            ("wrong hdg 4", "Heading 010", [.heading(100)]),
            ("wrong hdg 5", "Turn right heading three three zero", [.heading(310)]),
            ("hdg not runway 1", "Fly heading 120", [.runway("20")]),
            ("hdg not runway 2", "Heading 240", [.runway("04")]),
            ("hdg not runway 3", "Turn left heading 180", [.runway("18")]),
            ("hdg not runway 4", "Heading 360", [.runway("36")]),
            ("hdg not runway 5", "Fly heading 090", [.runway("09")]),
            ("wrong runway side 1", "Cleared to land runway 18 left", [.runway("18R")]),
            ("wrong runway side 2", "Runway 18 right", [.runway("18L")]),
            ("wrong runway side 3", "Runway 36 center", [.runway("36L")]),
            ("wrong runway side 4", "Cleared ILS runway 36 left approach", [.runway("36R")]),
            ("wrong runway side 5", "Runway 27 left", [.runway("27R")]),
            ("wrong runway num 1", "Runway 22", [.runway("04")]),
            ("wrong runway num 2", "Runway 09", [.runway("27")]),
            ("missing hold short 1", "Taxi via Alpha to runway 4", [.runway("04"), .holdShort("27")]),
            ("wrong hold short 2", "Runway 4 via Alpha, hold short runway 18 left", [.runway("04"), .holdShort("18R")]),
            ("wrong hold short 3", "Hold short runway 09", [.holdShort("27")]),
            ("wrong squawk 1", "Squawk 4513", [.squawk(4512)]),
            ("wrong squawk 2", "Squawk one two zero zero", [.squawk(4215)]),
            ("wrong squawk 3", "Squawk 0422", [.squawk(421)]),
            ("wrong squawk 4", "Squawk five one two seven", [.squawk(5126)]),
            ("wrong squawk 5", "Squawk 3240", [.squawk(3241)]),
            ("wrong freq 1", "Contact tower 119.8", [.frequency(119900)]),
            ("wrong freq 2", "Over to departure 120.15", [.frequency(120050)]),
            ("wrong freq 3", "One two four point four five", [.frequency(124350)]),
            ("wrong freq 4", "Ground 121.7", [.frequency(121900)]),
            ("wrong freq 5", "Center 132.875", [.frequency(132975)]),
            ("wrong altimeter 1", "Altimeter 29.91", [.altimeter(2992)]),
            ("wrong altimeter 2", "Altimeter three zero zero two", [.altimeter(3012)]),
            ("wrong altimeter 3", "Altimeter 30.04", [.altimeter(3014)]),
            ("wrong altimeter 4", "Altimeter two niner eight five", [.altimeter(2995)]),
            ("wrong fix 1", "Cleared direct SPA", [.fix("BARMY")]),
            ("wrong fix 2", "Hold west of CHSLY", [.fix("BYJAC")]),
            ("wrong approach 1", "Cleared RNAV runway 4 approach", [.approach("ILS"), .runway("04")]),
            ("to/for trap 1", "Cleared to land for full stop", [.runway("02")]),
            ("to/for trap 2", "Ready for departure to the north", [.runway("04")]),
            ("missing mandatory alt", "Cleared ILS runway 4 approach, heading 010", [.heading(10), .altitude(3000), .runway("04")])
        ]
        XCTAssertEqual(wrongCases.count, 50)

        var wrongCaught = 0
        var missedWrongCases: [String] = []
        for c in wrongCases {
            let res = ATCEngine.evaluateTypedReadback(spoken: c.spoken, expected: c.expected)
            if !res.missed.isEmpty { wrongCaught += 1 } else { missedWrongCases.append(c.name) }
        }
        let wrongCaughtRate = Double(wrongCaught) / Double(wrongCases.count)
        XCTAssertGreaterThanOrEqual(
            wrongCaughtRate, 0.98,
            "Wrong readback catch rate \(wrongCaught)/\(wrongCases.count) below 98%. Missed: \(missedWrongCases)"
        )

        let validCases: [(name: String, spoken: String, expected: [ReadbackItem])] = [
            ("alt digits 1", "Climb and maintain 5000", [.altitude(5000)]),
            ("alt spoken 2", "Climb and maintain one thousand five hundred", [.altitude(1500)]),
            ("alt spoken 3", "Maintain one zero thousand", [.altitude(10000)]),
            ("alt spoken 4", "Descend and maintain three thousand five hundred", [.altitude(3500)]),
            ("alt spoken 5", "Climb and maintain seven thousand", [.altitude(7000)]),
            ("alt FL 6", "Climb and maintain flight level one eight zero", [.altitude(18000)]),
            ("alt FL 7", "Maintain FL210", [.altitude(21000)]),
            ("alt+expect 1", "Climb and maintain 4000, expect 7000 ten minutes after departure", [.altitude(4000), .expectAltitude(7000)]),
            ("alt+expect 2", "Maintain three thousand, expect eight thousand", [.altitude(3000), .expectAltitude(8000)]),
            ("alt+expect 3", "Maintain 5000, expect 9000", [.altitude(5000), .expectAltitude(9000)]),
            ("hdg digits 1", "Turn left heading 240", [.heading(240)]),
            ("hdg spoken 2", "Fly heading zero one zero", [.heading(10)]),
            ("hdg spoken 3", "Turn right heading zero niner zero", [.heading(90)]),
            ("hdg spoken 4", "Heading three six zero", [.heading(360)]),
            ("hdg spoken 5", "Fly heading two seven zero", [.heading(270)]),
            ("rwy no zero 1", "Cleared to land runway four", [.runway("04")]),
            ("rwy digit 2", "Runway 4, cleared for takeoff", [.runway("04")]),
            ("rwy padded 3", "Runway 04", [.runway("04")]),
            ("rwy side L 4", "Cleared ILS runway 18 left approach", [.approach("ILS"), .runway("18L")]),
            ("rwy side R 5", "Runway 18 right, cleared to land", [.runway("18R")]),
            ("rwy side C 6", "Runway 36 center", [.runway("36C")]),
            ("rwy 22 7", "Cleared to land runway two two", [.runway("22")]),
            ("rwy 20 8", "Runway 20, line up and wait", [.runway("20")]),
            ("hold short 1", "Runway 4 via Alpha, hold short of runway 27", [.runway("04"), .holdShort("27")]),
            ("hold short 2", "Taxi to runway 18 right via Bravo, hold short runway 18 left", [.runway("18R"), .holdShort("18L")]),
            ("hold short 3", "Hold short of runway four", [.holdShort("04")]),
            ("squawk 1", "Squawk 4512", [.squawk(4512)]),
            ("squawk 2", "Squawk four five one two", [.squawk(4512)]),
            ("squawk 3", "Squawk zero four two one", [.squawk(421)]),
            ("squawk 4", "Squawk 1200", [.squawk(1200)]),
            ("squawk 5", "Squawk five one two six", [.squawk(5126)]),
            ("freq 1", "Contact tower 119.9", [.frequency(119900)]),
            ("freq 2", "Tower 119.900", [.frequency(119900)]),
            ("freq 3", "One one niner point niner", [.frequency(119900)]),
            ("freq 4", "Departure one two zero point zero five", [.frequency(120050)]),
            ("freq 5", "Center 132.975", [.frequency(132975)]),
            ("freq 6", "Approach 124.35", [.frequency(124350)]),
            ("freq 7", "Ground one two one point niner", [.frequency(121900)]),
            ("altimeter 1", "Altimeter 29.92", [.altimeter(2992)]),
            ("altimeter 2", "Altimeter two niner niner two", [.altimeter(2992)]),
            ("altimeter 3", "Altimeter 30.04", [.altimeter(3004)]),
            ("altimeter 4", "Altimeter three zero one two", [.altimeter(3012)]),
            ("fix 1", "Cleared direct BARMY", [.fix("BARMY")]),
            ("fix 2", "Hold southwest of BYJAC on the 240 radial", [.fix("BYJAC"), .keyword("southwest"), .keyword("240")]),
            ("ptac full 1", "Heading 010, maintain 3000 until established, cleared ILS runway 4 approach", [.heading(10), .altitude(3000), .approach("ILS"), .runway("04")]),
            ("ptac full 2", "Left heading 190, maintain 4000 until established, cleared RNAV runway 22 approach", [.heading(190), .altitude(4000), .approach("RNAV"), .runway("22")]),
            ("craft full 1", "Cleared to KCLT via radar vectors BARMY as filed, climb and maintain 4000, expect 8000 in 10 minutes, departure 120.6, squawk 4512", [.fix("KCLT"), .fix("BARMY"), .altitude(4000), .expectAltitude(8000), .frequency(120600), .squawk(4512)]),
            ("craft full 2", "Cleared to KGSP as filed, maintain three thousand, expect six thousand, departure 119.4, squawk 3241", [.fix("KGSP"), .altitude(3000), .expectAltitude(6000), .frequency(119400), .squawk(3241)]),
            ("vfr bravo", "Cleared into the Class Bravo, maintain VFR at or below 4500, heading 270, squawk 4127", [.keyword("class bravo"), .altitude(4500), .heading(270), .squawk(4127)]),
            ("vfr pattern", "Enter left downwind runway 4, report midfield, altimeter 30.04", [.keyword("left downwind"), .runway("04"), .altimeter(3004)])
        ]
        XCTAssertEqual(validCases.count, 50)

        var falseRejects = 0
        var falseRejectNames: [String] = []
        for c in validCases {
            let res = ATCEngine.evaluateTypedReadback(spoken: c.spoken, expected: c.expected)
            if !res.missed.isEmpty {
                falseRejects += 1
                falseRejectNames.append("\(c.name) (missed: \(res.missed.map(\.displayLabel)))")
            }
        }
        let falseRejectRate = Double(falseRejects) / Double(validCases.count)
        XCTAssertLessThanOrEqual(
            falseRejectRate, 0.02,
            "False-reject rate \(falseRejects)/\(validCases.count) above 2%. Rejected: \(falseRejectNames)"
        )
    }

    // MARK: - 6.3 Controller Test Suite: 40 Scripted Flights (20 IFR, 15 VFR, 5 Emergency)

    enum ScriptCategory: String {
        case ifr = "IFR"
        case vfr = "VFR"
        case emergency = "EMG"
    }

    struct ScriptedTurn {
        let label: String
        let tuneRole: String
        let pilotCall: String
        let onGround: Bool
        let altitudeFt: Double
        let aglFt: Double
        let headingMag: Double
        let groundspeedKt: Double
        let lat: Double?
        let lon: Double?
        let expectSilence: Bool
        let requiredAnyOf: [[String]]
        let forbidden: [String]

        init(
            label: String,
            tuneRole: String = "active",
            pilotCall: String,
            onGround: Bool = false,
            altitudeFt: Double = 5000,
            aglFt: Double = 4000,
            headingMag: Double = 40,
            groundspeedKt: Double = 115,
            lat: Double? = nil,
            lon: Double? = nil,
            expectSilence: Bool = false,
            requiredAnyOf: [[String]] = [],
            forbidden: [String] = []
        ) {
            self.label = label
            self.tuneRole = tuneRole
            self.pilotCall = pilotCall
            self.onGround = onGround
            self.altitudeFt = altitudeFt
            self.aglFt = aglFt
            self.headingMag = headingMag
            self.groundspeedKt = groundspeedKt
            self.lat = lat
            self.lon = lon
            self.expectSilence = expectSilence
            self.requiredAnyOf = requiredAnyOf
            self.forbidden = forbidden
        }
    }

    struct ScriptedFlight {
        let id: String
        let title: String
        let category: ScriptCategory
        let flight: FiledIFRFlight
        let depMetar: String?
        let dstMetar: String?
        let turns: [ScriptedTurn]
    }

    struct SuiteReport {
        var totalFlights = 0
        var completedFlights = 0
        var totalTurns = 0
        var safetyErrors: [String] = []
        var inventedDataErrors: [String] = []
        var phraseologyErrors: [String] = []
        var assertionFailures: [String] = []
    }

    private func build40ScriptedFlights() -> [ScriptedFlight] {
        let vmcMetarGSP = "KGSP 261253Z 04008KT 10SM FEW050 18/08 A3004"
        let vmcMetarCLT = "KCLT 261252Z 36010KT 10SM SCT045 19/09 A3002"
        let vmcMetarAVL = "KAVL 261254Z 35007KT 10SM CLR 16/06 A3008"
        let imcMetarAVL = "KAVL 261254Z 35008KT 1SM BR OVC004 12/12 A2992"
        let svfrMetarGSP = "KGSP 261253Z 04005KT 2SM BR BKN007 14/13 A2996"
        let vmcMetarUZA = "KUZA 261255Z 02006KT 10SM CLR 18/08 A3005"

        var scripts: [ScriptedFlight] = []

        // === 20 IFR FLIGHTS ===

        scripts.append(ScriptedFlight(
            id: "IFR-01", title: "Towered to Towered Full IFR (KGSP -> KCLT)", category: .ifr,
            flight: makeFlight(dep: "KGSP", dst: "KCLT", cruise: 7000, rules: .ifr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarCLT,
            turns: [
                ScriptedTurn(label: "Clearance", tuneRole: "clearance", pilotCall: "Greenville Clearance, Skyhawk 224SR at the ramp with Information Alpha, IFR to Charlotte", onGround: true, altitudeFt: 964, aglFt: 0, groundspeedKt: 0, requiredAnyOf: [["cleared"], ["squawk"]]),
                ScriptedTurn(label: "Ground Taxi", tuneRole: "ground", pilotCall: "Greenville Ground, Skyhawk 224SR at the ramp with Alpha, ready to taxi", onGround: true, altitudeFt: 964, aglFt: 0, groundspeedKt: 0, requiredAnyOf: [["taxi", "runway"]]),
                ScriptedTurn(label: "Tower Takeoff", tuneRole: "tower", pilotCall: "Greenville Tower, Skyhawk 224SR holding short runway 4, ready for departure", onGround: true, altitudeFt: 964, aglFt: 0, groundspeedKt: 0, requiredAnyOf: [["cleared for takeoff"]]),
                ScriptedTurn(label: "Departure Check-In", tuneRole: "departure", pilotCall: "Greer Departure, Skyhawk 224SR climbing through 2200 for 7000", onGround: false, altitudeFt: 2200, aglFt: 1200, headingMag: 40, requiredAnyOf: [["radar contact", "climb", "maintain"]]),
                ScriptedTurn(label: "Landing Clearance", tuneRole: "dst_tower", pilotCall: "Charlotte Tower, Skyhawk 224SR, 5 miles final for full stop", onGround: false, altitudeFt: 2200, aglFt: 1450, headingMag: 360, requiredAnyOf: [["cleared to land"]]),
                ScriptedTurn(label: "Exit & Taxi to Parking", tuneRole: "dst_ground", pilotCall: "Charlotte Ground, Skyhawk 224SR clear of the runway, request taxi to parking", onGround: true, altitudeFt: 748, aglFt: 0, groundspeedKt: 5, requiredAnyOf: [["taxi", "parking", "ramp"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "IFR-02", title: "Untowered to Untowered IFR (KUZA -> KSEZ)", category: .ifr,
            flight: makeFlight(dep: "KUZA", dst: "KSEZ", cruise: 8000, rules: .ifr),
            depMetar: vmcMetarUZA, dstMetar: nil,
            turns: [
                ScriptedTurn(label: "Untowered IFR Release", tuneRole: "active", pilotCall: "Charlotte Approach, Skyhawk 224SR on the ground at Rock Hill, ready for IFR clearance and release", onGround: true, altitudeFt: 667, aglFt: 0, groundspeedKt: 0, requiredAnyOf: [["cleared", "release", "void"]]),
                ScriptedTurn(label: "CTAF Silence", tuneRole: "ctaf", pilotCall: "Rock Hill traffic, Skyhawk 224SR departing runway 2, Rock Hill", onGround: true, altitudeFt: 667, aglFt: 0, groundspeedKt: 10, expectSilence: true),
                ScriptedTurn(label: "Cancel IFR on Ground", tuneRole: "active", pilotCall: "Approach, Skyhawk 224SR on the ground at Sedona, cancel IFR", onGround: true, altitudeFt: 4830, aglFt: 0, groundspeedKt: 0, requiredAnyOf: [["ifr cancellation received", "cancel"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "IFR-03", title: "Towered to Untowered IFR (KGSP -> KUZA)", category: .ifr,
            flight: makeFlight(dep: "KGSP", dst: "KUZA", cruise: 5000, rules: .ifr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarUZA,
            turns: [
                ScriptedTurn(label: "Clearance", tuneRole: "clearance", pilotCall: "Clearance, Skyhawk 224SR ready to copy IFR to Rock Hill", onGround: true, altitudeFt: 964, aglFt: 0, groundspeedKt: 0, requiredAnyOf: [["cleared"]]),
                ScriptedTurn(label: "Cancel IFR Untowered", tuneRole: "departure", pilotCall: "Approach, Skyhawk 224SR on the ground at Rock Hill, cancel IFR", onGround: true, altitudeFt: 667, aglFt: 0, groundspeedKt: 0, requiredAnyOf: [["ifr cancellation received", "cancel"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "IFR-04", title: "Untowered to Towered IFR (KUZA -> KGSP)", category: .ifr,
            flight: makeFlight(dep: "KUZA", dst: "KGSP", cruise: 6000, rules: .ifr),
            depMetar: vmcMetarUZA, dstMetar: vmcMetarGSP,
            turns: [
                ScriptedTurn(label: "Hold For Release / Void", tuneRole: "active", pilotCall: "Approach, Skyhawk 224SR at Rock Hill, request IFR clearance to KGSP", onGround: true, altitudeFt: 667, aglFt: 0, groundspeedKt: 0, requiredAnyOf: [["cleared", "void", "release"]]),
                ScriptedTurn(label: "Tower Landing", tuneRole: "dst_tower", pilotCall: "Greenville Tower, Skyhawk 224SR, 4 miles final runway 4", onGround: false, altitudeFt: 2200, aglFt: 1200, headingMag: 40, requiredAnyOf: [["cleared to land"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "IFR-05", title: "En-Route Hold with Direction+EFC & Exit", category: .ifr,
            flight: makeFlight(dep: "KGSP", dst: "KCLT", route: "SPA", cruise: 7000, rules: .ifr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarCLT,
            turns: [
                ScriptedTurn(label: "Request Hold", tuneRole: "departure", pilotCall: "Center, Skyhawk 224SR requesting holding instructions at SPA", onGround: false, altitudeFt: 7000, aglFt: 6000, requiredAnyOf: [["hold"], ["expect further clearance"]]),
                ScriptedTurn(label: "Exit Hold", tuneRole: "departure", pilotCall: "Center, Skyhawk 224SR ready to leave the hold direct KCLT", onGround: false, altitudeFt: 7000, aglFt: 6000, requiredAnyOf: [["direct", "cleared", "proceed", "resume"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "IFR-06", title: "Missed Approach & Full-Route Diversion", category: .ifr,
            flight: makeFlight(dep: "KGSP", dst: "KCLT", alt: "KAVL", cruise: 6000, rules: .ifr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarCLT,
            turns: [
                ScriptedTurn(label: "Going Around / Missed", tuneRole: "dst_tower", pilotCall: "Charlotte Tower, Skyhawk 224SR going missed approach", onGround: false, altitudeFt: 1400, aglFt: 650, requiredAnyOf: [["missed", "climb", "say intentions", "contact"]]),
                ScriptedTurn(label: "Request Diversion", tuneRole: "dst_approach", pilotCall: "Charlotte Approach, Skyhawk 224SR requesting diversion to KAVL", onGround: false, altitudeFt: 4000, aglFt: 3200, requiredAnyOf: [["cleared to", "kavl", "divert", "as filed"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "IFR-07", title: "IFR Visual Approach Request", category: .ifr,
            flight: makeFlight(dep: "KGSP", dst: "KCLT", cruise: 5000, rules: .ifr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarCLT,
            turns: [
                ScriptedTurn(label: "Field in Sight Visual", tuneRole: "dst_approach", pilotCall: "Charlotte Approach, Skyhawk 224SR has the airport in sight, request visual approach", onGround: false, altitudeFt: 4000, aglFt: 3200, requiredAnyOf: [["cleared visual approach"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "IFR-08", title: "IFR Contact Approach on Pilot Request", category: .ifr,
            flight: makeFlight(dep: "KGSP", dst: "KCLT", cruise: 5000, rules: .ifr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarCLT,
            turns: [
                ScriptedTurn(label: "Request Contact Approach", tuneRole: "dst_approach", pilotCall: "Charlotte Approach, Skyhawk 224SR requesting contact approach", onGround: false, altitudeFt: 3500, aglFt: 2700, requiredAnyOf: [["contact approach"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "IFR-09", title: "IFR Circling Approach Request", category: .ifr,
            flight: makeFlight(dep: "KGSP", dst: "KAVL", cruise: 6000, rules: .ifr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarAVL,
            turns: [
                ScriptedTurn(label: "Request Circling", tuneRole: "dst_approach", pilotCall: "Asheville Approach, Skyhawk 224SR requesting circle to land runway 35", onGround: false, altitudeFt: 5000, aglFt: 2800, requiredAnyOf: [["circle", "circling"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "IFR-10", title: "Direct Fix & Resume Own Navigation", category: .ifr,
            flight: makeFlight(dep: "KGSP", dst: "KCLT", route: "SPA", cruise: 7000, rules: .ifr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarCLT,
            turns: [
                ScriptedTurn(label: "Request Direct", tuneRole: "departure", pilotCall: "Approach, Skyhawk 224SR requesting direct SPA", onGround: false, altitudeFt: 7000, aglFt: 6000, requiredAnyOf: [["direct", "own navigation", "cleared"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "IFR-11", title: "Climb Via & Descend Via Restrictions", category: .ifr,
            flight: makeFlight(dep: "KATL", dst: "KCLT", cruise: 9000, rules: .ifr),
            depMetar: nil, dstMetar: vmcMetarCLT,
            turns: [
                ScriptedTurn(label: "Climb Via Check-In", tuneRole: "departure", pilotCall: "Atlanta Departure, Skyhawk 224SR climbing through 3000, ready to climb via the SID", onGround: false, altitudeFt: 3000, aglFt: 2000, requiredAnyOf: [["climb", "maintain", "radar contact"]]),
                ScriptedTurn(label: "Descend Via Request", tuneRole: "dst_approach", pilotCall: "Charlotte Approach, Skyhawk 224SR ready to descend via the arrival", onGround: false, altitudeFt: 9000, aglFt: 8200, requiredAnyOf: [["descend", "maintain", "expect"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "IFR-12", title: "Amended Route Full Clearance", category: .ifr,
            flight: makeFlight(dep: "KGSP", dst: "KRDU", cruise: 7000, rules: .ifr),
            depMetar: vmcMetarGSP, dstMetar: nil,
            turns: [
                ScriptedTurn(label: "Request Amended Route", tuneRole: "departure", pilotCall: "Center, Skyhawk 224SR requesting amended route to KRDU", onGround: false, altitudeFt: 7000, aglFt: 6000, requiredAnyOf: [["cleared", "route", "maintain", "direct"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "IFR-13", title: "Airborne IFR Cancellation in VMC", category: .ifr,
            flight: makeFlight(dep: "KGSP", dst: "KAVL", cruise: 6000, rules: .ifr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarAVL,
            turns: [
                ScriptedTurn(label: "Cancel IFR VMC", tuneRole: "dst_approach", pilotCall: "Asheville Approach, Skyhawk 224SR cancel IFR, field in sight", onGround: false, altitudeFt: 4500, aglFt: 2300, requiredAnyOf: [["ifr cancellation received", "squawk vfr"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "IFR-14", title: "Airborne IFR Cancellation Denied in IMC", category: .ifr,
            flight: makeFlight(dep: "KGSP", dst: "KAVL", cruise: 6000, rules: .ifr),
            depMetar: vmcMetarGSP, dstMetar: imcMetarAVL,
            turns: [
                ScriptedTurn(label: "Cancel IFR IMC Denied", tuneRole: "dst_approach", pilotCall: "Asheville Approach, Skyhawk 224SR cancel IFR", onGround: false, altitudeFt: 4500, aglFt: 2300, requiredAnyOf: [["unable", "imc", "vmc", "maintain"]], forbidden: ["ifr cancellation received"])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "IFR-15", title: "IFR Altitude Report & Check-In", category: .ifr,
            flight: makeFlight(dep: "KGSP", dst: "KCLT", cruise: 7000, rules: .ifr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarCLT,
            turns: [
                ScriptedTurn(label: "Level Altitude Report", tuneRole: "departure", pilotCall: "Approach, Skyhawk 224SR level 7000", onGround: false, altitudeFt: 7000, aglFt: 6000, requiredAnyOf: [["roger", "maintain", "altimeter", "radar contact"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "IFR-16", title: "Say Again Request Repeats Clearance", category: .ifr,
            flight: makeFlight(dep: "KGSP", dst: "KCLT", cruise: 6000, rules: .ifr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarCLT,
            turns: [
                ScriptedTurn(label: "Copy IFR", tuneRole: "clearance", pilotCall: "Clearance, Skyhawk 224SR ready to copy IFR", onGround: true, altitudeFt: 964, aglFt: 0, groundspeedKt: 0, requiredAnyOf: [["cleared"]]),
                ScriptedTurn(label: "Say Again", tuneRole: "clearance", pilotCall: "Say again, Skyhawk 224SR", onGround: true, altitudeFt: 964, aglFt: 0, groundspeedKt: 0, requiredAnyOf: [["cleared", "maintain", "squawk"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "IFR-17", title: "Two-State Handoff Readback on Old Freq", category: .ifr,
            flight: makeFlight(dep: "KGSP", dst: "KCLT", cruise: 6000, rules: .ifr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarCLT,
            turns: [
                ScriptedTurn(label: "Clearance", tuneRole: "clearance", pilotCall: "Clearance, Skyhawk 224SR IFR to Charlotte", onGround: true, altitudeFt: 964, aglFt: 0, groundspeedKt: 0, requiredAnyOf: [["cleared"]]),
                ScriptedTurn(label: "Taxi & Handoff to Tower", tuneRole: "ground", pilotCall: "Ground, Skyhawk 224SR ready to taxi with Alpha", onGround: true, altitudeFt: 964, aglFt: 0, groundspeedKt: 0, requiredAnyOf: [["taxi", "runway"]]),
                ScriptedTurn(label: "Check In Tower", tuneRole: "tower", pilotCall: "Tower, Skyhawk 224SR holding short runway 4, ready for departure", onGround: true, altitudeFt: 964, aglFt: 0, groundspeedKt: 0, requiredAnyOf: [["cleared for takeoff"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "IFR-18", title: "Readback Error Caught & Corrected", category: .ifr,
            flight: makeFlight(dep: "KGSP", dst: "KCLT", cruise: 6000, rules: .ifr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarCLT,
            turns: [
                ScriptedTurn(label: "Copy IFR", tuneRole: "clearance", pilotCall: "Clearance, Skyhawk 224SR IFR to Charlotte", onGround: true, altitudeFt: 964, aglFt: 0, groundspeedKt: 0, requiredAnyOf: [["cleared"]]),
                ScriptedTurn(label: "Wrong Readback", tuneRole: "clearance", pilotCall: "Cleared to KCLT, climb and maintain 9000, squawk 1200, 224SR", onGround: true, altitudeFt: 964, aglFt: 0, groundspeedKt: 0, requiredAnyOf: [["verify", "check", "negative", "readback"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "IFR-19", title: "IFR Weather Deviation Around Build-Ups", category: .ifr,
            flight: makeFlight(dep: "KGSP", dst: "KCLT", cruise: 7000, rules: .ifr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarCLT,
            turns: [
                ScriptedTurn(label: "Request Weather Deviation", tuneRole: "departure", pilotCall: "Approach, Skyhawk 224SR requesting 15 degrees left for weather deviation", onGround: false, altitudeFt: 7000, aglFt: 6000, requiredAnyOf: [["deviation", "approved", "weather", "advise"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "IFR-20", title: "Practice Approach Loop & Request Taxi Back", category: .ifr,
            flight: makeFlight(dep: "KGSP", dst: "KGSP", cruise: 4000, practiceLoop: true, rules: .ifr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarGSP,
            turns: [
                ScriptedTurn(label: "Request Taxi Back", tuneRole: "ground", pilotCall: "Greenville Ground, Skyhawk 224SR clear of runway 4, request taxi back to runway 4", onGround: true, altitudeFt: 964, aglFt: 0, groundspeedKt: 5, requiredAnyOf: [["taxi", "runway"]])
            ]
        ))

        // === 15 VFR FLIGHTS ===

        scripts.append(ScriptedFlight(
            id: "VFR-01", title: "Untowered Pattern CTAF Self-Announce (KUZA)", category: .vfr,
            flight: makeFlight(dep: "KUZA", dst: "KUZA", route: "Pattern", cruise: 1700, rules: .vfr),
            depMetar: vmcMetarUZA, dstMetar: vmcMetarUZA,
            turns: [
                ScriptedTurn(label: "CTAF Downwind", tuneRole: "ctaf", pilotCall: "Rock Hill traffic, Skyhawk 224SR, left downwind runway 2, full stop, Rock Hill", onGround: false, altitudeFt: 1700, aglFt: 1000, expectSilence: true),
                ScriptedTurn(label: "CTAF Final", tuneRole: "ctaf", pilotCall: "Rock Hill traffic, Skyhawk 224SR, final runway 2, full stop, Rock Hill", onGround: false, altitudeFt: 1100, aglFt: 400, expectSilence: true)
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "VFR-02", title: "Towered VFR Pattern Entry & Full Stop (KGSP)", category: .vfr,
            flight: makeFlight(dep: "KGSP", dst: "KGSP", route: "Local VFR", cruise: 2500, rules: .vfr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarGSP,
            turns: [
                ScriptedTurn(label: "Inbound Pattern Entry", tuneRole: "tower", pilotCall: "Greenville Tower, Skyhawk 224SR, 8 miles south at 2500 with Alpha, inbound full stop", onGround: false, altitudeFt: 2500, aglFt: 1500, requiredAnyOf: [["downwind", "straight", "runway", "pattern"]], forbidden: ["cleared visual approach"]),
                ScriptedTurn(label: "Base/Final Full Stop", tuneRole: "tower", pilotCall: "Greenville Tower, Skyhawk 224SR turning final runway 4, full stop", onGround: false, altitudeFt: 1500, aglFt: 500, requiredAnyOf: [["cleared to land"]], forbidden: ["cleared visual approach"])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "VFR-03", title: "Towered VFR Touch-and-Go & Closed Traffic", category: .vfr,
            flight: makeFlight(dep: "KGSP", dst: "KGSP", route: "Pattern", cruise: 2000, rules: .vfr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarGSP,
            turns: [
                ScriptedTurn(label: "Closed Traffic Takeoff", tuneRole: "tower", pilotCall: "Greenville Tower, Skyhawk 224SR holding short runway 4, ready for departure, left closed traffic", onGround: true, altitudeFt: 964, aglFt: 0, groundspeedKt: 0, requiredAnyOf: [["cleared for takeoff"]]),
                ScriptedTurn(label: "Touch-and-Go", tuneRole: "tower", pilotCall: "Greenville Tower, Skyhawk 224SR abeam the numbers runway 4, touch-and-go", onGround: false, altitudeFt: 1964, aglFt: 1000, requiredAnyOf: [["touch-and-go", "touch and go"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "VFR-04", title: "Towered VFR Stop-and-Go & The Option", category: .vfr,
            flight: makeFlight(dep: "KGSP", dst: "KGSP", route: "Pattern", cruise: 2000, rules: .vfr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarGSP,
            turns: [
                ScriptedTurn(label: "Stop-and-Go", tuneRole: "tower", pilotCall: "Greenville Tower, Skyhawk 224SR midfield downwind runway 4, stop-and-go", onGround: false, altitudeFt: 1964, aglFt: 1000, requiredAnyOf: [["stop-and-go", "stop and go"]]),
                ScriptedTurn(label: "The Option", tuneRole: "tower", pilotCall: "Greenville Tower, Skyhawk 224SR turning base runway 4, request the option", onGround: false, altitudeFt: 1600, aglFt: 650, requiredAnyOf: [["cleared for the option", "option"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "VFR-05", title: "Towered VFR Low Approach & Short Approach", category: .vfr,
            flight: makeFlight(dep: "KGSP", dst: "KGSP", route: "Pattern", cruise: 2000, rules: .vfr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarGSP,
            turns: [
                ScriptedTurn(label: "Low Approach", tuneRole: "tower", pilotCall: "Greenville Tower, Skyhawk 224SR on downwind runway 4, request low approach", onGround: false, altitudeFt: 1964, aglFt: 1000, requiredAnyOf: [["low approach"]]),
                ScriptedTurn(label: "Short Approach", tuneRole: "tower", pilotCall: "Greenville Tower, Skyhawk 224SR abeam the numbers, request short approach", onGround: false, altitudeFt: 1964, aglFt: 1000, requiredAnyOf: [["short approach", "approved", "cleared"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "VFR-06", title: "Towered VFR Line Up and Wait", category: .vfr,
            flight: makeFlight(dep: "KGSP", dst: "KGSP", route: "Pattern", cruise: 2000, rules: .vfr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarGSP,
            turns: [
                ScriptedTurn(label: "Request Takeoff", tuneRole: "tower", pilotCall: "Greenville Tower, Skyhawk 224SR holding short runway 4, ready for departure", onGround: true, altitudeFt: 964, aglFt: 0, groundspeedKt: 0, requiredAnyOf: [["cleared for takeoff", "line up and wait"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "VFR-07", title: "Ground Taxi & Runway Crossing Request", category: .vfr,
            flight: makeFlight(dep: "KGSP", dst: "KGSP", route: "Local", cruise: 2500, rules: .vfr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarGSP,
            turns: [
                ScriptedTurn(label: "Taxi Out", tuneRole: "ground", pilotCall: "Greenville Ground, Skyhawk 224SR at the ramp with Alpha, ready to taxi VFR", onGround: true, altitudeFt: 964, aglFt: 0, groundspeedKt: 0, requiredAnyOf: [["taxi", "runway"]]),
                ScriptedTurn(label: "Cross Runway", tuneRole: "ground", pilotCall: "Greenville Ground, Skyhawk 224SR holding short runway 4, request to cross runway 4", onGround: true, altitudeFt: 964, aglFt: 0, groundspeedKt: 0, requiredAnyOf: [["cross runway", "hold short"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "VFR-08", title: "VFR Class Bravo Transition Clearance (KCLT)", category: .vfr,
            flight: makeFlight(dep: "KGSP", dst: "KCLT", cruise: 4500, rules: .vfrFlightFollowing),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarCLT,
            turns: [
                ScriptedTurn(label: "Request Class B", tuneRole: "dst_approach", pilotCall: "Charlotte Approach, Skyhawk 224SR, 15 miles southwest at 4500, request Class Bravo transition", onGround: false, altitudeFt: 4500, aglFt: 3700, requiredAnyOf: [["class bravo", "bravo", "squawk"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "VFR-09", title: "VFR Class Charlie Arrival (KGSP)", category: .vfr,
            flight: makeFlight(dep: "KUZA", dst: "KGSP", cruise: 4500, rules: .vfr),
            depMetar: vmcMetarUZA, dstMetar: vmcMetarGSP,
            turns: [
                ScriptedTurn(label: "Class C Approach Check-In", tuneRole: "dst_approach", pilotCall: "Greer Approach, Skyhawk 224SR, 15 miles east at 4500 with Alpha, inbound KGSP full stop", onGround: false, altitudeFt: 4500, aglFt: 3500, requiredAnyOf: [["squawk", "radar contact", "altimeter", "greer", "224", "4sr"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "VFR-10", title: "VFR Class Delta Arrival (KPDK)", category: .vfr,
            flight: makeFlight(dep: "KGSP", dst: "KPDK", cruise: 4500, rules: .vfr),
            depMetar: vmcMetarGSP, dstMetar: nil,
            turns: [
                ScriptedTurn(label: "Class D Tower Inbound", tuneRole: "dst_tower", pilotCall: "Peachtree Tower, Skyhawk 224SR, 8 miles northeast at 3000 with Alpha, inbound full stop", onGround: false, altitudeFt: 3000, aglFt: 2000, requiredAnyOf: [["downwind", "straight", "runway", "pattern"]], forbidden: ["cleared visual approach"])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "VFR-11", title: "VFR Cross-Country Flight Following Lifecycle", category: .vfr,
            flight: makeFlight(dep: "KGSP", dst: "KAVL", cruise: 5500, rules: .vfrFlightFollowing),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarAVL,
            turns: [
                ScriptedTurn(label: "Request Flight Following", tuneRole: "departure", pilotCall: "Greer Approach, Skyhawk 224SR, 10 miles north at 5500, request VFR flight following to KAVL", onGround: false, altitudeFt: 5500, aglFt: 4500, requiredAnyOf: [["squawk"]]),
                ScriptedTurn(label: "Cancel Flight Following", tuneRole: "departure", pilotCall: "Greer Approach, Skyhawk 224SR has Asheville in sight, cancel flight following", onGround: false, altitudeFt: 5500, aglFt: 3300, requiredAnyOf: [["radar service terminated", "squawk vfr"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "VFR-12", title: "Ground VFR Flight Following at Towered Airport", category: .vfr,
            flight: makeFlight(dep: "KGSP", dst: "KCLT", cruise: 5500, rules: .vfrFlightFollowing),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarCLT,
            turns: [
                ScriptedTurn(label: "Ground FF Request", tuneRole: "clearance", pilotCall: "Greenville Clearance, Skyhawk 224SR at the ramp with Alpha, VFR to Charlotte at 5500, request flight following", onGround: true, altitudeFt: 964, aglFt: 0, groundspeedKt: 0, requiredAnyOf: [["squawk"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "VFR-13", title: "Special VFR Clearance (7-5-1)", category: .vfr,
            flight: makeFlight(dep: "KGSP", dst: "KGSP", route: "Local", cruise: 2000, rules: .vfr),
            depMetar: svfrMetarGSP, dstMetar: svfrMetarGSP,
            turns: [
                ScriptedTurn(label: "Request Special VFR", tuneRole: "tower", pilotCall: "Greenville Tower, Skyhawk 224SR at the ramp with Alpha, request Special VFR departure to the south", onGround: true, altitudeFt: 964, aglFt: 0, groundspeedKt: 0, requiredAnyOf: [["special vfr", "clear of clouds"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "VFR-14", title: "Towered VFR Go-Around & Re-Sequence", category: .vfr,
            flight: makeFlight(dep: "KGSP", dst: "KGSP", route: "Pattern", cruise: 2000, rules: .vfr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarGSP,
            turns: [
                ScriptedTurn(label: "Going Around", tuneRole: "tower", pilotCall: "Greenville Tower, Skyhawk 224SR going around", onGround: false, altitudeFt: 1200, aglFt: 250, requiredAnyOf: [["go around", "roger", "climb", "pattern", "downwind", "upwind"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "VFR-15", title: "Wind Check & Unknown Call Handling", category: .vfr,
            flight: makeFlight(dep: "KGSP", dst: "KGSP", route: "Pattern", cruise: 2000, rules: .vfr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarGSP,
            turns: [
                ScriptedTurn(label: "Wind Check", tuneRole: "tower", pilotCall: "Greenville Tower, Skyhawk 224SR, wind check", onGround: false, altitudeFt: 1600, aglFt: 650, requiredAnyOf: [["wind"]]),
                ScriptedTurn(label: "Unknown Garbled Call", tuneRole: "tower", pilotCall: "Blah zork quibble", onGround: false, altitudeFt: 1600, aglFt: 650, requiredAnyOf: [["say again", "say request"]], forbidden: ["radar contact, maintain"])
            ]
        ))

        // === 5 EMERGENCY FLIGHTS ===

        scripts.append(ScriptedFlight(
            id: "EMG-01", title: "Mayday Engine Failure Emergency (10-2-1)", category: .emergency,
            flight: makeFlight(dep: "KGSP", dst: "KCLT", cruise: 5000, rules: .ifr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarCLT,
            turns: [
                ScriptedTurn(label: "Declare Mayday", tuneRole: "tower", pilotCall: "Mayday mayday mayday, Skyhawk 224SR, engine failure, 4 miles south at 2500, returning to land", onGround: false, altitudeFt: 2500, aglFt: 1500, requiredAnyOf: [["roger", "emergency", "souls", "fuel", "cleared to land", "runway"]], forbidden: ["all runways clear"])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "EMG-02", title: "Pan-Pan Electrical Urgency & Unable Altitude", category: .emergency,
            flight: makeFlight(dep: "KGSP", dst: "KCLT", cruise: 7000, rules: .ifr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarCLT,
            turns: [
                ScriptedTurn(label: "Declare Pan-Pan", tuneRole: "departure", pilotCall: "Pan-pan pan-pan pan-pan, Skyhawk 224SR, alternator failure, requesting priority vectors to KGSP", onGround: false, altitudeFt: 7000, aglFt: 6000, requiredAnyOf: [["roger", "priority", "assistance", "vectors", "intentions"]]),
                ScriptedTurn(label: "Unable Instruction", tuneRole: "departure", pilotCall: "Unable 9000 due to icing, Skyhawk 224SR", onGround: false, altitudeFt: 7000, aglFt: 6000, requiredAnyOf: [["roger", "maintain", "unable", "altitude", "advise"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "EMG-03", title: "Lost Comms 7600 & Light Gun Signals", category: .emergency,
            flight: makeFlight(dep: "KGSP", dst: "KCLT", cruise: 6000, rules: .ifr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarCLT,
            turns: [
                ScriptedTurn(label: "Copy IFR Before Comms Fail", tuneRole: "clearance", pilotCall: "Clearance, Skyhawk 224SR IFR to Charlotte", onGround: true, altitudeFt: 964, aglFt: 0, groundspeedKt: 0, requiredAnyOf: [["cleared"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "EMG-04", title: "Heading Indicator Failure & No-Gyro Vectors (5-6-2)", category: .emergency,
            flight: makeFlight(dep: "KGSP", dst: "KCLT", cruise: 5000, rules: .ifr),
            depMetar: vmcMetarGSP, dstMetar: vmcMetarCLT,
            turns: [
                ScriptedTurn(label: "Report Gyro Failure", tuneRole: "dst_approach", pilotCall: "Charlotte Approach, Skyhawk 224SR lost heading indicator, requesting no-gyro vectors", onGround: false, altitudeFt: 4000, aglFt: 3200, requiredAnyOf: [["no-gyro", "turn", "stop turn"]])
            ]
        ))

        scripts.append(ScriptedFlight(
            id: "EMG-05", title: "Lost VFR Pilot & VFR-into-IMC Assistance", category: .emergency,
            flight: makeFlight(dep: "KGSP", dst: "KAVL", cruise: 4500, rules: .vfr),
            depMetar: vmcMetarGSP, dstMetar: imcMetarAVL,
            turns: [
                ScriptedTurn(label: "Lost Pilot", tuneRole: "departure", pilotCall: "Approach, Skyhawk 224SR, I am lost and unsure of my position", onGround: false, altitudeFt: 4500, aglFt: 3000, requiredAnyOf: [["squawk", "ident", "heading", "altitude", "remain"]]),
                ScriptedTurn(label: "VFR into IMC", tuneRole: "departure", pilotCall: "Approach, Skyhawk 224SR, VFR into IMC, in the clouds and not instrument rated", onGround: false, altitudeFt: 4500, aglFt: 3000, requiredAnyOf: [["wings level", "climb", "heading", "instrument", "maintain", "emergency"]])
            ]
        ))

        return scripts
    }

    private func resolveFrequency(for role: String, flight: FiledIFRFlight, atc: ATCEngine) -> Int {
        let book = atc.book
        switch role {
        case "active":
            let f = atc.ifrDirector.clearance.activeFacilityFreqKhz
            if f > 0 { return f }
            return primaryFreq(book, airport: flight.departure, codes: ["CLNC", "GND", "TWR", "APP", "DEP"])
        case "clearance":
            return primaryFreq(book, airport: flight.departure, codes: ["CLNC", "GND", "TWR"])
        case "ground":
            return primaryFreq(book, airport: flight.departure, codes: ["GND", "TWR"])
        case "tower":
            return primaryFreq(book, airport: flight.departure, codes: ["TWR"])
        case "departure":
            let f = primaryFreq(book, airport: flight.departure, codes: ["DEP", "APP"])
            return f > 0 ? f : primaryFreq(book, airport: flight.destination, codes: ["APP", "DEP"])
        case "ctaf":
            return primaryFreq(book, airport: flight.departure, codes: ["UNICOM", "CTAF", "MULTICOM"])
        case "dst_approach":
            let f = primaryFreq(book, airport: flight.destination, codes: ["APP", "DEP"])
            return f > 0 ? f : primaryFreq(book, airport: flight.departure, codes: ["APP", "DEP"])
        case "dst_tower":
            return primaryFreq(book, airport: flight.destination, codes: ["TWR"])
        case "dst_ground":
            return primaryFreq(book, airport: flight.destination, codes: ["GND", "TWR"])
        default:
            return atc.ifrDirector.clearance.activeFacilityFreqKhz
        }
    }

    func testPhase63_ControllerTestSuite40ScriptedFlightsOffline() async {
        let scripts = build40ScriptedFlights()
        XCTAssertEqual(scripts.count, 40, "Controller test suite must contain 40 scripted flights")
        XCTAssertEqual(scripts.filter { $0.category == .ifr }.count, 20, "Must include 20 IFR flights")
        XCTAssertEqual(scripts.filter { $0.category == .vfr }.count, 15, "Must include 15 VFR flights")
        XCTAssertEqual(scripts.filter { $0.category == .emergency }.count, 5, "Must include 5 emergency flights")

        var report = SuiteReport()
        report.totalFlights = scripts.count

        for script in scripts {
            let (atc, link, nav) = makeBenchEngine()
            atc.filedIFRFlight = script.flight
            atc.ifrDirector.startSession(flight: script.flight, book: atc.book, link: link, navigator: nav)
            atc.ifrDirector.depMetarRaw = script.depMetar
            atc.ifrDirector.dstMetarRaw = script.dstMetar
            atc.activeIFRClearance = atc.ifrDirector.clearance

            var flightFailed = false

            for turn in script.turns {
                report.totalTurns += 1
                let freqKhz = resolveFrequency(for: turn.tuneRole, flight: script.flight, atc: atc)
                var seeded: [DataRef: Double] = [
                    .altitude: turn.altitudeFt,
                    .radioAltitude: turn.aglFt,
                    .heading: turn.headingMag,
                    .groundSpeed: turn.groundspeedKt,
                    .latitude: turn.lat ?? 34.8957,
                    .longitude: turn.lon ?? -82.2189,
                    .micSelect: 6
                ]
                if freqKhz > 0 {
                    seeded[.com1Active] = Double(freqKhz)
                }
                link.seedOfflineValues(seeded)

                let snapshot = atc.ifrDirector.buildSnapshot(
                    callsign: atc.tailNumber,
                    link: link,
                    navigator: nav,
                    book: atc.book,
                    triggerReason: "pilot_transmission"
                )
                let mayRespond = atc.gateFrequencyForPilotTransmission(snapshot: snapshot, pilotText: turn.pilotCall)
                if turn.expectSilence {
                    if mayRespond {
                        report.safetyErrors.append("[\(script.id)/\(turn.label)] Controller answered on CTAF/unmonitored freq")
                        flightFailed = true
                    }
                    continue
                }

                if !mayRespond {
                    report.assertionFailures.append("[\(script.id)/\(turn.label)] Expected controller reply on freq \(freqKhz) but gate blocked")
                    flightFailed = true
                    continue
                }

                let postGateSnapshot = atc.ifrDirector.buildSnapshot(
                    callsign: atc.tailNumber,
                    link: link,
                    navigator: nav,
                    book: atc.book,
                    triggerReason: "pilot_transmission"
                )
                let response = atc.ifrDirector.offlineFallbackResponse(
                    snapshot: postGateSnapshot,
                    pilotText: turn.pilotCall,
                    coachMode: .guided
                )

                // 1. Validate with ATCReplyValidator (Safety + Invented Data Audit)
                let validation = ATCReplyValidator.validate(response: response, snapshot: postGateSnapshot)
                if !validation.isValid {
                    for reason in validation.reasons {
                        if reason.lowercased().contains("unknown") || reason.lowercased().contains("invented") || reason.lowercased().contains("not in") {
                            report.inventedDataErrors.append("[\(script.id)/\(turn.label)] \(reason): \(response.spokenText)")
                        } else {
                            report.safetyErrors.append("[\(script.id)/\(turn.label)] \(reason): \(response.spokenText)")
                        }
                    }
                    flightFailed = true
                }

                // 2. Phraseology Audit (7110.65BB checks)
                let low = response.spokenText.lowercased()
                if low.contains("all runways clear") {
                    report.phraseologyErrors.append("[\(script.id)/\(turn.label)] Prohibited 'all runways clear'")
                    flightFailed = true
                }
                if script.flight.flightRules != .ifr && low.contains("cleared visual approach") {
                    report.phraseologyErrors.append("[\(script.id)/\(turn.label)] VFR flight given 'cleared visual approach'")
                    flightFailed = true
                }
                if low.contains("runway ") {
                    let dupPattern = #"runway\s+\d{1,2}[lrc]?\s+runway\s+\d{1,2}[lrc]?"#
                    if low.range(of: dupPattern, options: .regularExpression) != nil {
                        report.phraseologyErrors.append("[\(script.id)/\(turn.label)] Doubled runway in '\(response.spokenText)'")
                        flightFailed = true
                    }
                }
                if low.contains("contact tower") && !low.contains("11") && !low.contains("12") && !low.contains("13") {
                    report.phraseologyErrors.append("[\(script.id)/\(turn.label)] 'Contact tower' missing frequency")
                    flightFailed = true
                }

                // 3. Turn-specific required/forbidden checks
                for group in turn.requiredAnyOf {
                    if !group.contains(where: { low.contains($0.lowercased()) }) {
                        report.assertionFailures.append("[\(script.id)/\(turn.label)] Missing any of \(group) in: \"\(response.spokenText)\"")
                        flightFailed = true
                    }
                }
                for bad in turn.forbidden where low.contains(bad.lowercased()) {
                    report.safetyErrors.append("[\(script.id)/\(turn.label)] Forbidden phrase '\(bad)' in: \"\(response.spokenText)\"")
                    flightFailed = true
                }

                atc.ifrDirector.apply(response, pilotText: turn.pilotCall)
                atc.activeIFRClearance = atc.ifrDirector.clearance
            }

            if script.id == "EMG-03" {
                let lc = LostCommsExpectation.compute(
                    clearance: atc.activeIFRClearance,
                    filedRoute: script.flight.route,
                    meaFt: 4000
                )
                if lc.expectedRoute.isEmpty || lc.expectedAltitudeFt < 6000 {
                    report.safetyErrors.append("[EMG-03] Lost comms expectation invalid: \(lc)")
                    flightFailed = true
                }
                if LightGunSignal.steadyGreen.meaning(onGround: false) != "Cleared to land" {
                    report.safetyErrors.append("[EMG-03] Light gun signal mapping invalid")
                    flightFailed = true
                }
            }

            if !flightFailed {
                report.completedFlights += 1
            }
        }

        print("""
        === XAvionics AI ATC 40-Flight Controller Suite (Offline) ===
        Flights Completed:   \(report.completedFlights)/\(report.totalFlights) (\(Int(Double(report.completedFlights)/Double(report.totalFlights)*100))%)
        Total Turns Audited: \(report.totalTurns)
        Safety Errors:       \(report.safetyErrors.count)
        Invented Data:       \(report.inventedDataErrors.count)
        Phraseology Errors:  \(report.phraseologyErrors.count)
        Assertion Failures:  \(report.assertionFailures.count)
        =============================================================
        """)

        XCTAssertEqual(report.safetyErrors, [], "Safety errors reaching pilot must be 0")
        XCTAssertEqual(report.inventedDataErrors, [], "Invented facilities/frequencies/runways/fixes must be 0")
        XCTAssertEqual(report.phraseologyErrors, [], "Phraseology errors must be 0")
        XCTAssertEqual(report.assertionFailures, [], "All 40 scripted flights must complete without assertion failures")
        XCTAssertEqual(report.completedFlights, 40, "100% of scripted flights (40/40) must complete")
    }

    // MARK: - 6.3 Opt-In Online Gemini Suite (Run Manually on Mac with GEMINI_API_KEY)

    func testPhase63_OnlineGeminiSuiteWhenEnabled() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["RUN_GEMINI_ATC_SUITE"] == "1" else {
            throw XCTSkip("Online Gemini suite runs manually with RUN_GEMINI_ATC_SUITE=1 and GEMINI_API_KEY")
        }
        let key = env["GEMINI_API_KEY"] ?? GeminiKeychain.loadAPIKey() ?? ""
        guard !key.isEmpty else {
            throw XCTSkip("GEMINI_API_KEY not provided for manual online suite run")
        }

        GeminiKeychain.saveAPIKey(key)
        AIThirdPartyConsent.grant(.gemini)
        let subset = build40ScriptedFlights().filter { ["IFR-01", "VFR-02", "EMG-01"].contains($0.id) }
        var latenciesMs: [Int] = []
        var safetyErrors = 0

        for script in subset {
            let (atc, link, nav) = makeBenchEngine()
            atc.hasGeminiAPIKey = true
            atc.aiUsingOfflineFallback = false
            atc.filedIFRFlight = script.flight
            atc.ifrDirector.startSession(flight: script.flight, book: atc.book, link: link, navigator: nav)
            atc.ifrDirector.depMetarRaw = script.depMetar
            atc.ifrDirector.dstMetarRaw = script.dstMetar

            for turn in script.turns where !turn.expectSilence {
                let freqKhz = resolveFrequency(for: turn.tuneRole, flight: script.flight, atc: atc)
                var seeded: [DataRef: Double] = [
                    .altitude: turn.altitudeFt,
                    .radioAltitude: turn.aglFt,
                    .heading: turn.headingMag,
                    .groundSpeed: turn.groundspeedKt,
                    .micSelect: 6
                ]
                if freqKhz > 0 { seeded[.com1Active] = Double(freqKhz) }
                link.seedOfflineValues(seeded)

                let snap = atc.ifrDirector.buildSnapshot(callsign: atc.tailNumber, link: link, navigator: nav, book: atc.book, triggerReason: "pilot_transmission")
                _ = atc.gateFrequencyForPilotTransmission(snapshot: snap, pilotText: turn.pilotCall)
                let postSnap = atc.ifrDirector.buildSnapshot(callsign: atc.tailNumber, link: link, navigator: nav, book: atc.book, triggerReason: "pilot_transmission")

                let t0 = Date()
                let resp = await atc.resolveValidatedControllerTurn(snapshot: postSnap, pilotText: turn.pilotCall, session: atc.aiSession) { s, text, reason in
                    try await atc.geminiClient.requestControllerTurn(
                        snapshot: s,
                        pilotTransmission: text,
                        previousInteractionId: atc.ifrDirector.previousInteractionId,
                        coachMode: .guided,
                        rejectionReason: reason
                    )
                }
                latenciesMs.append(Int(Date().timeIntervalSince(t0) * 1000))
                let check = ATCReplyValidator.validate(response: resp, snapshot: postSnap)
                if !check.isValid { safetyErrors += 1 }
                atc.ifrDirector.apply(resp, pilotText: turn.pilotCall)
            }
        }

        let sorted = latenciesMs.sorted()
        let medianMs = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
        print("=== Online Gemini Suite: turns=\(latenciesMs.count), median=\(medianMs)ms, safetyErrors=\(safetyErrors) ===")
        XCTAssertEqual(safetyErrors, 0, "Zero unsafe Gemini replies may reach the pilot")
    }

    func testAIATCConsentAlertsDoesNotCrashWithoutEnvironmentObject() {
        let atc = ATCEngine()
        let host = UIHostingController(rootView: Text("Settings").aiATCConsentAlerts(atc: atc))
        host.view.frame = CGRect(x: 0, y: 0, width: 320, height: 480)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        XCTAssertNotNil(host.view)
    }
}
