import XCTest
@testable import XAvionics

@MainActor
final class TrainingTests: XCTestCase {
    // MARK: Weather

    func testMETARIsReadWithMagneticWind() throws {
        let metar = "KCLT 251852Z 23015G24KT 1 1/2SM -RA BR BKN012 OVC025 08/M01 A2987 RMK AO2 SLP115 T00831011"
        let w = try XCTUnwrap(StationWeather(metar: metar, variation: -8))
        XCTAssertEqual(w.windDirMag, 240)
        XCTAssertEqual(w.windSpeedKt, 15)
        XCTAssertEqual(w.gustKt, 24)
        XCTAssertEqual(w.altimeterInHg, 29.87, accuracy: 0.001)
        XCTAssertEqual(w.visibilitySM, "1 1/2")
        XCTAssertEqual(w.sky, "1200 broken, 2500 overcast")
        XCTAssertEqual(w.tempC, 8)
        XCTAssertEqual(w.dewpointC, -1)
    }

    func testCalmVariableAndMetricReports() throws {
        XCTAssertEqual(try XCTUnwrap(StationWeather(metar: "KUZA 251855Z AUTO 00000KT 10SM CLR 12/03 A3012", variation: 0)).windText, "Wind calm")
        let abroad = try XCTUnwrap(StationWeather(metar: "EGLL 251850Z VRB03KT 9999 FEW020 07/05 Q1013", variation: 0))
        XCTAssertEqual(abroad.windText, "Wind variable at 3")
        XCTAssertEqual(abroad.altimeterInHg, 29.91, accuracy: 0.011)
        XCTAssertNil(StationWeather(metar: "KUZA 251855Z NIL", variation: 0))
        XCTAssertEqual(StationWeather.reports(in: "METAR KUZA 1 A3000\nKCLT 2 A2990").keys.sorted(), ["KCLT", "KUZA"])
    }

    func testATISNeverRepeatsThePilotsOwnAltimeterSetting() {
        let director = makeDirector().director
        director.depMetarRaw = "KUZA 251855Z 20008KT 10SM CLR 12/03 A3012"
        let values: [DataRef: Double] = [.baro: 29.50, .windFrom: 40, .windSpeed: 30]
        XCTAssertEqual(director.weather(at: "KUZA", values: values, variation: 0).altimeterInHg, 30.12, accuracy: 0.001)
        XCTAssertEqual(director.weather(at: "KCLT", values: values, variation: 0).altimeterInHg, 29.92, accuracy: 0.001)
        // X-Plane flying other weather than the real one.
        var custom = values
        custom[.seaLevelPressurePa] = 99_000
        XCTAssertEqual(director.weather(at: "KUZA", values: custom, variation: 0).altimeterInHg, 29.23, accuracy: 0.01)
    }

    // MARK: Missed approach

    private var links: [XPlaneLink] = []

    private func makeDirector() -> (director: IFRControllerDirector, link: XPlaneLink, nav: Navigator) {
        let link = XPlaneLink(), nav = Navigator(), director = IFRControllerDirector()
        links.append(link)
        link.onBenchStateChange = { _ in }
        UserDefaults.standard.set(true, forKey: "bench")
        link.start(host: "")
        UserDefaults.standard.removeObject(forKey: "bench")
        nav.link = link
        let flight = FiledIFRFlight(departure: "KUZA", destination: "KCLT", alternate: "", route: "", cruiseAltitudeFt: 5000)
        director.startSession(flight: flight, book: .init(), link: link, navigator: nav)
        return (director, link, nav)
    }

    private func climb(_ link: XPlaneLink, toga: Double) {
        link.seedOfflineValues([.latitude: 35, .longitude: -81, .altitude: 1600, .radioAltitude: 600, .groundSpeed: 90, .togaStatus: toga])
    }

    func testTakeoffWithTOGAIsNotAMissedApproach() {
        let (director, link, nav) = makeDirector()
        climb(link, toga: 2)
        XCTAssertNil(director.evaluateProactiveTrigger(link: link, navigator: nav, book: .init()))
    }

    func testGoAroundIsReportedOnce() {
        let (director, link, nav) = makeDirector()
        director.clearance.clearedApproach = "ILS 36C"
        climb(link, toga: 2)
        XCTAssertEqual(director.evaluateProactiveTrigger(link: link, navigator: nav, book: .init()), "missed_approach_initiated")
        XCTAssertNil(director.clearance.clearedApproach)
        XCTAssertNotEqual(director.evaluateProactiveTrigger(link: link, navigator: nav, book: .init()), "missed_approach_initiated")
        // Cleared for another approach, and missed again.
        climb(link, toga: 0)
        director.clearance.clearedApproach = "ILS 36C"
        _ = director.evaluateProactiveTrigger(link: link, navigator: nav, book: .init())
        climb(link, toga: 2)
        XCTAssertEqual(director.evaluateProactiveTrigger(link: link, navigator: nav, book: .init()), "missed_approach_initiated")
    }

    // MARK: Approach grading

    private func approach(lat: Double = 0.2, ias: (Int) -> Double = { _ in 95 }, vs: (Double) -> Double = { _ in -500 }) -> ApproachTracker.Report {
        let samples = (0..<40).map { i -> ApproachTracker.Sample in
            let agl = 2000 - Double(i) * 50
            return .init(timeOffset: Double(i), distanceNM: 5, latDots: i == 20 ? lat : 0.1, vertDots: 0.3,
                         ias: ias(i), vs: vs(agl), altitudeFt: agl + 700, aglFt: agl)
        }
        return ApproachTracker.report(title: "T", samples: samples)
    }

    func testGradesUseThreeQuarterScale() {
        XCTAssertEqual(approach().grade, .stable)
        XCTAssertEqual(approach(lat: 1.0).grade, .stable)
        XCTAssertEqual(approach(lat: 1.6).grade, .marginal)
        XCTAssertEqual(approach(lat: -1.9).grade, .unstable)
    }

    func testOnlySinkBelow500FeetCounts() {
        XCTAssertEqual(approach(vs: { $0 > 500 ? -1400 : -600 }).grade, .stable)
        let low = approach(vs: { $0 > 500 ? -600 : -1400 })
        XCTAssertEqual(low.grade, .marginal)
        XCTAssertEqual(low.maxSinkBelow500, 1400)
    }

    func testAirspeedIsGraded() {
        XCTAssertEqual(approach(ias: { $0 < 10 ? 120 : 90 }).grade, .marginal)
    }

    func testReportsSurviveSaving() throws {
        let report = approach()
        XCTAssertEqual(try JSONDecoder().decode(ApproachTracker.Report.self, from: JSONEncoder().encode(report)), report)
    }
}
