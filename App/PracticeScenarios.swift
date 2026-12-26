import Foundation

enum ScenarioCategory: String, CaseIterable, Identifiable, Codable {
    case vfrFoundations = "VFR & Comms"
    case ifrCore = "IFR Core"
    case holdsMissed = "Holds & Missed"
    case busyTerminal = "Busy Terminal"
    case mountainWeather = "Mountain & Wx"
    case emergencies = "Emergencies"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .vfrFoundations: return "sun.max.fill"
        case .ifrCore: return "cloud.fill"
        case .holdsMissed: return "arrow.triangle.2.circlepath"
        case .busyTerminal: return "building.2.fill"
        case .mountainWeather: return "mountain.2.fill"
        case .emergencies: return "exclamationmark.triangle.fill"
        }
    }
}

enum ScenarioDifficulty: String, CaseIterable, Identifiable, Codable {
    case student = "Student"
    case instrument = "Instrument"
    case checkride = "Checkride"

    var id: String { rawValue }
}

enum ScenarioEvent: Equatable, Codable {
    case none
    case enrouteHold(fix: String, radial: Int, rightTurns: Bool, efcMinutes: Int)
    case missedApproach(divertTo: String)
    case com1Failure
    case ahrsFailure
    case engineFailure
    case coldTempComp(tempC: Int)
}

/// One complete offline practice mission backed by real US FAA NavData, runways, procedures, and frequencies.
struct FlightScenario: Identifiable, Equatable, Codable {
    let id: String
    let number: Int
    let title: String
    let subtitle: String
    let category: ScenarioCategory
    let difficulty: ScenarioDifficulty
    let isIFR: Bool
    let departure: String
    let destination: String
    let depRunway: String
    let destRunway: String
    let routeString: String
    let approachCode: String?
    let approachTransition: String?
    let approachName: String
    let cruiseAltitudeFt: Double
    let initialAltitudeFt: Double
    let departureHeadingMag: Int?
    let assignedSquawk: Int
    let minimumsFt: Int?
    let weather: SimWeather
    let skills: [String]
    let briefing: String
    let event: ScenarioEvent
    let distanceNM: Int
    let estimatedMinutes: Int

    var routeBadge: String {
        departure == destination ? "\(departure) Local" : "\(departure) → \(destination)"
    }

    /// Resolves the scenario's enroute waypoints + optional published CIFP approach against `NavDatabase`.
    func buildWaypoints(database: NavDatabase, includeApproach: Bool = true) -> (waypoints: [Waypoint], localizerKhz: Int?) {
        let depPt = database.find(departure, near: nil).first(where: { $0.type == "A" })?.point
        let magVar = depPt.map { FlightSimulator.magneticVariation(lat: $0.lat, lon: $0.lon) } ?? -8.0

        var waypoints: [Waypoint] = []
        if departure == destination, let apt = database.find(departure, near: nil).first(where: { $0.type == "A" }) {
            waypoints = [apt]
        } else if let parsed = FlightPlanImport.parseRouteString(routeString, source: "Scenario",
                                                                 database: database, near: depPt, variation: magVar) {
            waypoints = parsed.waypoints
        } else {
            if let dep = database.find(departure, near: nil).first(where: { $0.type == "A" }) { waypoints.append(dep) }
            if let dst = database.find(destination, near: depPt).first(where: { $0.type == "A" }) { waypoints.append(dst) }
        }

        var localizerKhz: Int? = nil
        if includeApproach, let code = approachCode,
           let destApt = database.find(destination, near: depPt).first(where: { $0.type == "A" }),
           let procs = database.procedures(for: destApt) {
            let transitions = procs.transitions(.approach, code)
            let chosenTrans: String?
            if let want = approachTransition, transitions.contains(want) {
                chosenTrans = want
            } else {
                chosenTrans = transitions.first
            }
            let legs = procs.legs(.approach, code, transition: chosenTrans, runway: nil,
                                  database: database, variation: FlightSimulator.magneticVariation(lat: destApt.lat, lon: destApt.lon))
            if !legs.isEmpty {
                localizerKhz = legs.first(where: { $0.leg?.localizer != nil })?.leg?.localizer
                waypoints.append(contentsOf: legs)
            }
        }
        return (waypoints, localizerKhz)
    }

    // MARK: - Custom / Free Flight Builder

    static func custom(
        departure: String,
        destination: String,
        isIFR: Bool,
        cruiseAltitudeFt: Double,
        weather: SimWeather,
        database: NavDatabase,
        runways: RunwayDatabase
    ) -> FlightScenario {
        let dep = departure.uppercased().trimmingCharacters(in: .whitespaces)
        let dst = destination.uppercased().trimmingCharacters(in: .whitespaces)
        let depRwy = runways.byAirport[dep]?.first?.end1 ?? "02"
        let dstRwy = runways.byAirport[dst]?.first?.end1 ?? "02"
        let depPt = database.find(dep, near: nil).first(where: { $0.type == "A" })?.point
        let dstPt = database.find(dst, near: depPt).first(where: { $0.type == "A" })?.point
        let dist = (depPt != nil && dstPt != nil) ? Int(depPt!.distance(to: dstPt!).rounded()) : 45
        let estMin = max(12, Int(Double(dist) / 2.2) + 8)

        // Pick first available ILS or RNAV approach at destination when IFR
        var appCode: String? = nil
        var appName = "Visual / Direct"
        if isIFR, let dstApt = database.find(dst, near: depPt).first(where: { $0.type == "A" }),
           let procs = database.procedures(for: dstApt) {
            let list = procs.names(.approach)
            if let chosen = list.first(where: { $0.hasPrefix("I") }) ?? list.first(where: { $0.hasPrefix("R") }) ?? list.first {
                appCode = chosen
                appName = AirportProcedures.title(chosen)
            }
        }

        let depElev = runways.elevations[dep] ?? 700
        let dstElev = runways.elevations[dst] ?? 700
        let initAlt = min(cruiseAltitudeFt, ((depElev + 2500) / 500).rounded() * 500)
        return FlightScenario(
            id: "custom-\(dep)-\(dst)",
            number: 0,
            title: "Free Flight: \(dep) → \(dst)",
            subtitle: isIFR ? "Custom IFR route with auto-generated ATIS & ATC" : "Custom VFR flight with flight following & ATIS",
            category: isIFR ? .ifrCore : .vfrFoundations,
            difficulty: isIFR ? .instrument : .student,
            isIFR: isIFR,
            departure: dep,
            destination: dst,
            depRunway: depRwy,
            destRunway: dstRwy,
            routeString: dep == dst ? dep : "\(dep) \(dst)",
            approachCode: appCode,
            approachTransition: nil,
            approachName: appName,
            cruiseAltitudeFt: cruiseAltitudeFt,
            initialAltitudeFt: initAlt,
            departureHeadingMag: nil,
            assignedSquawk: isIFR ? 4321 : 1200,
            minimumsFt: isIFR ? Int(dstElev + 250) : nil,
            weather: weather,
            skills: isIFR ? ["Custom IFR", "ATIS & Baro", "ATC Handoffs", appName] : ["Custom VFR", "ATIS", "Flight Following"],
            briefing: "Custom standalone training flight from \(dep) (RWY \(depRwy)) to \(dst) (RWY \(dstRwy)) at \(Int(cruiseAltitudeFt)) ft using real FAA frequencies from your NavData.",
            event: .none,
            distanceNM: dist,
            estimatedMinutes: estMin
        )
    }

    // MARK: - 22 Curated Practice Scenarios

    static let all: [FlightScenario] = [
        // MARK: Category A — VFR Foundations & Towered/Untowered Comms (1–4)
        FlightScenario(
            id: "vfr-01-kuza-pattern",
            number: 1,
            title: "Untowered Pattern & CTAF Calls",
            subtitle: "Self-announce taxi, takeoff, pattern legs & traffic scan at Rock Hill",
            category: .vfrFoundations,
            difficulty: .student,
            isIFR: false,
            departure: "KUZA", destination: "KUZA",
            depRunway: "02", destRunway: "02",
            routeString: "KUZA",
            approachCode: nil, approachTransition: nil, approachName: "VFR Traffic Pattern",
            cruiseAltitudeFt: 1700, initialAltitudeFt: 1700, departureHeadingMag: 20,
            assignedSquawk: 1200, minimumsFt: nil,
            weather: SimWeather(atisLetter: "Alpha", windDirectionMag: 30, windSpeedKt: 7, visibilitySM: 10,
                                ceilingFtAGL: nil, skyCondition: "clear below 12,000", tempC: 21, dewpointC: 11, altimeterInHg: 30.14),
            skills: ["AWOS & Baro", "CTAF Calls", "Pattern Entry", "Traffic Scan"],
            briefing: "Practice clean untowered radio discipline at Rock Hill (KUZA): listen to AWOS on 120.775, set baro 30.14, switch to CTAF 123.050, and make crisp taxi, departure, downwind, base, final, and clear-of-runway calls.",
            event: .none, distanceNM: 12, estimatedMinutes: 15
        ),
        FlightScenario(
            id: "vfr-02-kuza-kgmu",
            number: 2,
            title: "Untowered to Class D Flight Following",
            subtitle: "CTAF departure, Charlotte/Greer Approach flight following & Class D arrival",
            category: .vfrFoundations,
            difficulty: .student,
            isIFR: false,
            departure: "KUZA", destination: "KGMU",
            depRunway: "20", destRunway: "19",
            routeString: "KUZA SPA KGMU",
            approachCode: nil, approachTransition: nil, approachName: "Visual RWY 19 (Class D)",
            cruiseAltitudeFt: 4500, initialAltitudeFt: 4500, departureHeadingMag: 260,
            assignedSquawk: 0421, minimumsFt: nil,
            weather: SimWeather(atisLetter: "Bravo", windDirectionMag: 210, windSpeedKt: 9, visibilitySM: 10,
                                ceilingFtAGL: 6500, skyCondition: "scattered clouds at 6,500", tempC: 22, dewpointC: 12, altimeterInHg: 30.08),
            skills: ["CTAF to TRACON", "Flight Following", "Class D Entry", "Ground Taxi"],
            briefing: "Depart untowered KUZA, pick up VFR Flight Following with Charlotte Approach (120.050), handle a handoff to Greer Approach (118.800), copy Greenville Downtown ATIS (127.075), and enter Class D with Tower (119.900).",
            event: .none, distanceNM: 64, estimatedMinutes: 30
        ),
        FlightScenario(
            id: "vfr-03-kgmu-kgsp",
            number: 3,
            title: "Class D to Class C Airspace Hop",
            subtitle: "Short towered hop with Class C two-way comms, Mode C & runway crossing readbacks",
            category: .vfrFoundations,
            difficulty: .student,
            isIFR: false,
            departure: "KGMU", destination: "KGSP",
            depRunway: "01", destRunway: "04",
            routeString: "KGMU KGSP",
            approachCode: nil, approachTransition: nil, approachName: "Visual RWY 04 (Class C)",
            cruiseAltitudeFt: 3500, initialAltitudeFt: 3000, departureHeadingMag: 40,
            assignedSquawk: 0314, minimumsFt: nil,
            weather: SimWeather(atisLetter: "Charlie", windDirectionMag: 50, windSpeedKt: 10, visibilitySM: 10,
                                ceilingFtAGL: 5500, skyCondition: "few clouds at 5,500", tempC: 19, dewpointC: 9, altimeterInHg: 30.22),
            skills: ["Class C Entry", "Mode C Squawk", "Tower Handoff", "Runway Readbacks"],
            briefing: "Practice rapid-fire terminal comms on a 12 NM hop from Class D Greenville Downtown (KGMU) into Class C Greenville-Spartanburg (KGSP). Keep standby frequencies loaded ahead of each handoff.",
            event: .none, distanceNM: 12, estimatedMinutes: 15
        ),
        FlightScenario(
            id: "vfr-04-kjqf-kclt",
            number: 4,
            title: "Class B Bravo Arrival & Parallel Runways",
            subtitle: "Obtain explicit Class Bravo clearance, radar vectors & busy TRACON cadence",
            category: .vfrFoundations,
            difficulty: .instrument,
            isIFR: false,
            departure: "KJQF", destination: "KCLT",
            depRunway: "20", destRunway: "18L",
            routeString: "KJQF CLT KCLT",
            approachCode: nil, approachTransition: nil, approachName: "Visual RWY 18L (Class B)",
            cruiseAltitudeFt: 3500, initialAltitudeFt: 3000, departureHeadingMag: 200,
            assignedSquawk: 0527, minimumsFt: nil,
            weather: SimWeather(atisLetter: "Delta", windDirectionMag: 190, windSpeedKt: 11, visibilitySM: 10,
                                ceilingFtAGL: 4800, skyCondition: "scattered clouds at 4,800", tempC: 23, dewpointC: 13, altimeterInHg: 30.04),
            skills: ["Class B Clearance", "Radar Vectors", "Parallel Runways", "Busy Comms"],
            briefing: "Depart Concord-Padgett (KJQF) and fly into Charlotte Class Bravo (KCLT). Listen carefully for explicit 'Cleared into the Charlotte Class Bravo airspace', assigned headings/altitudes, and parallel runway hold-short readbacks.",
            event: .none, distanceNM: 19, estimatedMinutes: 18
        ),

        // MARK: Category B — Core IFR Cross-Country & Precision Approaches (5–8)
        FlightScenario(
            id: "ifr-05-kuza-kgsp",
            number: 5,
            title: "Short IFR Checkride Classic",
            subtitle: "Untowered IFR release/void time, climb heading & vectors to ILS RWY 04",
            category: .ifrCore,
            difficulty: .instrument,
            isIFR: true,
            departure: "KUZA", destination: "KGSP",
            depRunway: "20", destRunway: "04",
            routeString: "KUZA SPA KGSP",
            approachCode: "I04", approachTransition: nil, approachName: "ILS RWY 04",
            cruiseAltitudeFt: 6000, initialAltitudeFt: 3000, departureHeadingMag: 270,
            assignedSquawk: 4512, minimumsFt: 1164,
            weather: SimWeather(atisLetter: "Echo", windDirectionMag: 60, windSpeedKt: 10, visibilitySM: 3,
                                ceilingFtAGL: 900, skyCondition: "overcast at 900", tempC: 14, dewpointC: 12, altimeterInHg: 29.88),
            skills: ["IFR Release/Void", "CRAFT Clearance", "Vectors to ILS", "ACS Debrief"],
            briefing: "Classic Carolina IFR checkride leg: get IFR clearance & release void time from Charlotte Approach on the ground at KUZA, fly assigned heading 270 climbing to 3,000 then 6,000, and shoot the ILS RWY 04 into KGSP.",
            event: .none, distanceNM: 58, estimatedMinutes: 30
        ),
        FlightScenario(
            id: "ifr-06-kpdk-kavl",
            number: 6,
            title: "Full Towered-to-Towered Mountain IFR",
            subtitle: "Peachtree DeKalb CRAFT clearance, VOR airway & mountain ILS into Asheville",
            category: .ifrCore,
            difficulty: .instrument,
            isIFR: true,
            departure: "KPDK", destination: "KAVL",
            depRunway: "03R", destRunway: "35",
            routeString: "KPDK AHN ODF SUG KAVL",
            approachCode: "I35", approachTransition: "SUG", approachName: "ILS RWY 35",
            cruiseAltitudeFt: 9000, initialAltitudeFt: 4000, departureHeadingMag: 30,
            assignedSquawk: 3426, minimumsFt: 2365,
            weather: SimWeather(atisLetter: "Foxtrot", windDirectionMag: 340, windSpeedKt: 12, visibilitySM: 4,
                                ceilingFtAGL: 1200, skyCondition: "broken clouds at 1,200", tempC: 11, dewpointC: 8, altimeterInHg: 30.16),
            skills: ["CRAFT Clearance", "Mountain SVT/TAWS", "Center Handoffs", "ILS 35"],
            briefing: "Depart busy Peachtree DeKalb (KPDK) IFR northbound across the Blue Ridge foothills via Athens (AHN), Foothills (ODF), and Sugarloaf (SUG) into Asheville (KAVL). Monitor SVT terrain and TAWS during descent.",
            event: .none, distanceNM: 142, estimatedMinutes: 55
        ),
        FlightScenario(
            id: "ifr-07-kclt-kchs",
            number: 7,
            title: "RNAV (GPS) LPV with VNAV Descent",
            subtitle: "SID climbout, VNAV TOD & ALTV stepdowns into Charleston SBAS LPV",
            category: .ifrCore,
            difficulty: .instrument,
            isIFR: true,
            departure: "KCLT", destination: "KCHS",
            depRunway: "18C", destRunway: "03",
            routeString: "KCLT CAE CHS KCHS",
            approachCode: "R03-Y", approachTransition: nil, approachName: "RNAV (GPS) Y RWY 03 (LPV)",
            cruiseAltitudeFt: 7000, initialAltitudeFt: 4000, departureHeadingMag: 180,
            assignedSquawk: 5214, minimumsFt: 250,
            weather: SimWeather(atisLetter: "Golf", windDirectionMag: 40, windSpeedKt: 11, visibilitySM: 3,
                                ceilingFtAGL: 800, skyCondition: "overcast at 800", tempC: 18, dewpointC: 16, altimeterInHg: 29.96),
            skills: ["VNAV / TOD", "ALTV Constraints", "SBAS LPV Glidepath", "GTN Procedures"],
            briefing: "Fly IFR from Charlotte to Charleston via Columbia (CAE). Practice arming GFC 500 VNAV before TOD, stepping ALT SEL down for approach constraints, and flying a stabilized angular SBAS LPV glidepath.",
            event: .none, distanceNM: 146, estimatedMinutes: 55
        ),
        FlightScenario(
            id: "ifr-08-krdu-kint",
            number: 8,
            title: "ILS Cyan Preview & Auto-VLOC Switch",
            subtitle: "Pre-tune NAV1 localizer, monitor ghost CDI/GS, auto-switch & marker beacons",
            category: .ifrCore,
            difficulty: .instrument,
            isIFR: true,
            departure: "KRDU", destination: "KINT",
            depRunway: "23L", destRunway: "33",
            routeString: "KRDU LIB GSO KINT",
            approachCode: "I33", approachTransition: nil, approachName: "ILS RWY 33",
            cruiseAltitudeFt: 6000, initialAltitudeFt: 3000, departureHeadingMag: 240,
            assignedSquawk: 2631, minimumsFt: 1169,
            weather: SimWeather(atisLetter: "Hotel", windDirectionMag: 320, windSpeedKt: 9, visibilitySM: 2,
                                ceilingFtAGL: 700, skyCondition: "overcast at 700", tempC: 12, dewpointC: 11, altimeterInHg: 30.18),
            skills: ["NAV1 Pre-Tune", "Cyan Ghost CDI", "Auto GPS→VLOC", "Marker Beacons"],
            briefing: "Depart Raleigh-Durham (KRDU) westbound to Smith Reynolds (KINT). Pre-tune the ILS RWY 33 localizer on NAV1, watch the PFD Cyan Preview ghost localizer/GS come alive, verify GTN auto-switch to VLOC, and monitor O/M/I marker lamps.",
            event: .none, distanceNM: 65, estimatedMinutes: 32
        ),

        // MARK: Category C — Holds, HILPT, Procedure Turns & Missed Approaches (9–12)
        FlightScenario(
            id: "hm-09-keqy-kuza-hilpt",
            number: 9,
            title: "Published HILPT & Course Reversal",
            subtitle: "Full RNAV RWY 02 via CONEL HILPT — teardrop/parallel entry & GTN prompt",
            category: .holdsMissed,
            difficulty: .instrument,
            isIFR: true,
            departure: "KEQY", destination: "KUZA",
            depRunway: "23", destRunway: "02",
            routeString: "KEQY CONEL KUZA",
            approachCode: "R02", approachTransition: "CONEL", approachName: "RNAV (GPS) RWY 02 via CONEL",
            cruiseAltitudeFt: 4000, initialAltitudeFt: 3000, departureHeadingMag: 230,
            assignedSquawk: 4105, minimumsFt: 920,
            weather: SimWeather(atisLetter: "India", windDirectionMag: 280, windSpeedKt: 14, visibilitySM: 3,
                                ceilingFtAGL: 1100, skyCondition: "broken clouds at 1,100", tempC: 15, dewpointC: 12, altimeterInHg: 29.94),
            skills: ["HILPT Prompt", "Hold Entry", "Wind Correction", "Untowered IFR Cancel"],
            briefing: "Short IFR flight from Monroe (KEQY) to Rock Hill (KUZA) cleared for the full RNAV RWY 02 via CONEL. Accept the GTN HILPT prompt 3 NM prior to CONEL, fly the wind-compensated course reversal, and cancel IFR on CTAF/Approach.",
            event: .none, distanceNM: 24, estimatedMinutes: 22
        ),
        FlightScenario(
            id: "hm-10-kgmu-kclt-hold",
            number: 10,
            title: "Unpublished ATC Enroute Holding",
            subtitle: "Copy holding clearance (radial, turns, EFC), program GTN Hold & depart on UNSUSP",
            category: .holdsMissed,
            difficulty: .checkride,
            isIFR: true,
            departure: "KGMU", destination: "KCLT",
            depRunway: "01", destRunway: "36C",
            routeString: "KGMU SPA CLT KCLT",
            approachCode: "I36C", approachTransition: nil, approachName: "ILS RWY 36C",
            cruiseAltitudeFt: 7000, initialAltitudeFt: 4000, departureHeadingMag: 50,
            assignedSquawk: 5142, minimumsFt: 948,
            weather: SimWeather(atisLetter: "Juliet", windDirectionMag: 350, windSpeedKt: 15, visibilitySM: 2,
                                ceilingFtAGL: 800, skyCondition: "overcast at 800", tempC: 13, dewpointC: 11, altimeterInHg: 30.02),
            skills: ["ATC Hold Clearance", "GTN Custom Hold", "UNSUSP Exit", "ILS 36C"],
            briefing: "Enroute to Charlotte, ATC will issue an unexpected holding clearance at Spartanburg VOR (SPA): Hold southwest on the 240 radial, right turns, 1-minute legs, EFC +10 min. Program it in the GTN, fly a turn, then tap UNSUSP when cleared onward.",
            event: .enrouteHold(fix: "SPA", radial: 240, rightTurns: true, efcMinutes: 10),
            distanceNM: 72, estimatedMinutes: 42
        ),
        FlightScenario(
            id: "hm-11-kmyr-kchs-missed",
            number: 11,
            title: "Missed Approach & Alternate Diversion",
            subtitle: "LIFR below minimums at DA — hit TO/GA, fly missed, call ATC & divert",
            category: .holdsMissed,
            difficulty: .checkride,
            isIFR: true,
            departure: "KMYR", destination: "KCHS",
            depRunway: "18", destRunway: "15",
            routeString: "KMYR CHS KCHS",
            approachCode: "I15", approachTransition: nil, approachName: "ILS RWY 15 → Missed",
            cruiseAltitudeFt: 6000, initialAltitudeFt: 3000, departureHeadingMag: 210,
            assignedSquawk: 4723, minimumsFt: 250,
            weather: SimWeather(atisLetter: "Kilo", windDirectionMag: 140, windSpeedKt: 12, visibilitySM: 0.5,
                                ceilingFtAGL: 100, skyCondition: "indefinite ceiling 100, fog", tempC: 16, dewpointC: 16, altimeterInHg: 29.84),
            skills: ["TO/GA Missed", "Auto VLOC→GPS", "Missed Radio Call", "Diversion"],
            briefing: "Charleston issocked in with coastal fog below ILS minimums (100 ft overcast, 1/2 SM). Fly ILS RWY 15 down to 250 ft DA, press TO/GA at Minimums, verify auto-switch back to GPS missed approach, report 'Going Missed', and request diversion to KMYR/KCAE.",
            event: .missedApproach(divertTo: "KCAE"),
            distanceNM: 75, estimatedMinutes: 40
        ),
        FlightScenario(
            id: "hm-12-ktiw-kors-island",
            number: 12,
            title: "Puget Sound IFR to Untowered Island",
            subtitle: "Seattle TRACON descent & RNAV/visual arrival into Orcas Island",
            category: .holdsMissed,
            difficulty: .instrument,
            isIFR: true,
            departure: "KTIW", destination: "KORS",
            depRunway: "35", destRunway: "34",
            routeString: "KTIW SEA PAE CVV KORS",
            approachCode: "R34", approachTransition: nil, approachName: "RNAV (GPS) RWY 34",
            cruiseAltitudeFt: 6000, initialAltitudeFt: 3000, departureHeadingMag: 350,
            assignedSquawk: 5311, minimumsFt: 620,
            weather: SimWeather(atisLetter: "Lima", windDirectionMag: 320, windSpeedKt: 11, visibilitySM: 5,
                                ceilingFtAGL: 1600, skyCondition: "broken clouds at 1,600", tempC: 11, dewpointC: 9, altimeterInHg: 29.98),
            skills: ["Seattle TRACON", "Cancel IFR", "CTAF Switch", "Short Island Runway"],
            briefing: "Fly north from Tacoma Narrows (KTIW) over Puget Sound through Seattle Class B corridor to untowered Orcas Island (KORS, 2,902 ft runway). Practice switching to CTAF (128.250) on approach and cancelling IFR once down.",
            event: .none, distanceNM: 88, estimatedMinutes: 40
        ),

        // MARK: Category D — Busy Terminal Areas, SIDs, STARs & Complex Comms (13–16)
        FlightScenario(
            id: "term-13-ksmo-ksna-socal",
            number: 13,
            title: "SoCal TEC Route IFR Sprint",
            subtitle: "Rapid-fire SoCal Approach handoffs, altitude stepdowns & tight ILS 20R vectors",
            category: .busyTerminal,
            difficulty: .instrument,
            isIFR: true,
            departure: "KSMO", destination: "KSNA",
            depRunway: "21", destRunway: "20R",
            routeString: "KSMO LAX SLI KSNA",
            approachCode: "I20R", approachTransition: nil, approachName: "ILS RWY 20R",
            cruiseAltitudeFt: 5000, initialAltitudeFt: 3000, departureHeadingMag: 210,
            assignedSquawk: 4617, minimumsFt: 254,
            weather: SimWeather(atisLetter: "Mike", windDirectionMag: 220, windSpeedKt: 9, visibilitySM: 4,
                                ceilingFtAGL: 1100, skyCondition: "overcast at 1,100 marine layer", tempC: 17, dewpointC: 14, altimeterInHg: 29.95),
            skills: ["SoCal TEC Route", "Fast Handoffs", "Stepdown Altitudes", "ILS 20R"],
            briefing: "Experience the classic Los Angeles basin IFR workload from Santa Monica (KSMO) to John Wayne (KSNA). Short 38 NM leg with multiple SoCal Approach frequency changes, busy vectoring, and a tight intercept onto ILS RWY 20R.",
            event: .none, distanceNM: 38, estimatedMinutes: 24
        ),
        FlightScenario(
            id: "term-14-ksna-ksba-coastal",
            number: 14,
            title: "SoCal Marine Layer Coastal IFR",
            subtitle: "Ocean & coastal mountain IFR into Santa Barbara with crosswind ILS RWY 07",
            category: .busyTerminal,
            difficulty: .instrument,
            isIFR: true,
            departure: "KSNA", destination: "KSBA",
            depRunway: "20R", destRunway: "07",
            routeString: "KSNA VNY FIM SBA KSBA",
            approachCode: "I07", approachTransition: nil, approachName: "ILS RWY 07",
            cruiseAltitudeFt: 8000, initialAltitudeFt: 3000, departureHeadingMag: 210,
            assignedSquawk: 3341, minimumsFt: 213,
            weather: SimWeather(atisLetter: "November", windDirectionMag: 140, windSpeedKt: 14, windGustKt: 20, visibilitySM: 1.5,
                                ceilingFtAGL: 500, skyCondition: "overcast at 500", tempC: 15, dewpointC: 14, altimeterInHg: 29.90),
            skills: ["Coastal LIFR", "Crosswind ILS", "TRACON Handoffs", "SVT Terrain"],
            briefing: "Climb out of Orange County via Van Nuys (VNY) and Fillmore (FIM) along the Santa Ynez mountains into Santa Barbara (KSBA). Handle a gusty crosswind on the ILS RWY 07 with coastal terrain immediately north.",
            event: .none, distanceNM: 112, estimatedMinutes: 48
        ),
        FlightScenario(
            id: "term-15-ksql-kmry-norcal",
            number: 15,
            title: "Bay Area IFR Under SFO Bravo",
            subtitle: "San Carlos IFR release under SFO shelf, NorCal vectors & Monterey coastal fog",
            category: .busyTerminal,
            difficulty: .instrument,
            isIFR: true,
            departure: "KSQL", destination: "KMRY",
            depRunway: "30", destRunway: "10R",
            routeString: "KSQL SJC SNS KMRY",
            approachCode: "I10R", approachTransition: nil, approachName: "ILS RWY 10R",
            cruiseAltitudeFt: 7000, initialAltitudeFt: 2500, departureHeadingMag: 130,
            assignedSquawk: 6214, minimumsFt: 454,
            weather: SimWeather(atisLetter: "Oscar", windDirectionMag: 280, windSpeedKt: 10, visibilitySM: 1,
                                ceilingFtAGL: 600, skyCondition: "overcast at 600, coastal mist", tempC: 13, dewpointC: 12, altimeterInHg: 30.05),
            skills: ["NorCal Approach", "Bravo Shelf Alt", "Tailwind/Fog ILS", "Pre-Tune Comms"],
            briefing: "Depart San Carlos (KSQL) staying strictly at initial cleared altitude beneath SFO Class Bravo traffic, track southbound via San Jose (SJC) and Salinas (SNS), and fly Monterey's famous ILS RWY 10R.",
            event: .none, distanceNM: 69, estimatedMinutes: 34
        ),
        FlightScenario(
            id: "term-16-kbed-kack-nantucket",
            number: 16,
            title: "Northeast Corridor to Nantucket",
            subtitle: "Hanscom Field IFR, Boston/Cape Approach handoffs & Atlantic island fog LPV/ILS",
            category: .busyTerminal,
            difficulty: .instrument,
            isIFR: true,
            departure: "KBED", destination: "KACK",
            depRunway: "11", destRunway: "24",
            routeString: "KBED BOS PVD MVY KACK",
            approachCode: "I24", approachTransition: nil, approachName: "ILS RWY 24",
            cruiseAltitudeFt: 7000, initialAltitudeFt: 3000, departureHeadingMag: 140,
            assignedSquawk: 4125, minimumsFt: 247,
            weather: SimWeather(atisLetter: "Papa", windDirectionMag: 220, windSpeedKt: 15, windGustKt: 22, visibilitySM: 1.5,
                                ceilingFtAGL: 500, skyCondition: "overcast at 500, sea fog", tempC: 14, dewpointC: 13, altimeterInHg: 29.82),
            skills: ["Boston/Cape APP", "Overwater IFR", "Gusty ILS 24", "Island Weather"],
            briefing: "Classic New England IFR mission from Hanscom Field (KBED) past Boston and Providence across Nantucket Sound to Nantucket Memorial (KACK) in low Atlantic sea fog.",
            event: .none, distanceNM: 91, estimatedMinutes: 42
        ),

        // MARK: Category E — High Altitude, Mountain & Weather Challenges (17–19)
        FlightScenario(
            id: "mtn-17-kapa-kege-rockies",
            number: 17,
            title: "High-Elevation Rockies IFR Crossing",
            subtitle: "Centennial (5,885 ft) climbout, 14,000 ft cruise & Eagle Valley SVT/TAWS arrival",
            category: .mountainWeather,
            difficulty: .checkride,
            isIFR: true,
            departure: "KAPA", destination: "KEGE",
            depRunway: "35R", destRunway: "25",
            routeString: "KAPA FQF RLG DBL KEGE",
            approachCode: "I25", approachTransition: nil, approachName: "ILS RWY 25",
            cruiseAltitudeFt: 14000, initialAltitudeFt: 9000, departureHeadingMag: 290,
            assignedSquawk: 7134, minimumsFt: 7240,
            weather: SimWeather(atisLetter: "Quebec", windDirectionMag: 260, windSpeedKt: 16, windGustKt: 24, visibilitySM: 6,
                                ceilingFtAGL: 2500, skyCondition: "broken clouds at 2,500", tempC: 4, dewpointC: -2, altimeterInHg: 30.28),
            skills: ["High Density Alt", "SVT/TAWS Terrain", "Denver Center", "Mountain ILS"],
            briefing: "Depart Centennial (KAPA, elev 5,885 ft), climb over the Continental Divide via Kremmling (RLG) and Red Table (DBL) at 14,000 ft, and descend through the Eagle River valley onto ILS RWY 25 with SVT & TAWS active.",
            event: .none, distanceNM: 109, estimatedMinutes: 50
        ),
        FlightScenario(
            id: "mtn-18-kege-kase-aspen",
            number: 18,
            title: "Aspen Winter Cold Temp Comp",
            subtitle: "Sub-zero OAT (-15°C) Cold Temp Comp on GTN, steep valley approach & high DA",
            category: .mountainWeather,
            difficulty: .checkride,
            isIFR: true,
            departure: "KEGE", destination: "KASE",
            depRunway: "25", destRunway: "15",
            routeString: "KEGE DBL KASE",
            approachCode: "R15-Z", approachTransition: nil, approachName: "RNAV (GPS) Z RWY 15",
            cruiseAltitudeFt: 13000, initialAltitudeFt: 11000, departureHeadingMag: 240,
            assignedSquawk: 6412, minimumsFt: 10220,
            weather: SimWeather(atisLetter: "Romeo", windDirectionMag: 330, windSpeedKt: 12, visibilitySM: 4,
                                ceilingFtAGL: 3000, skyCondition: "broken clouds at 3,000, light snow", tempC: -15, dewpointC: -18, altimeterInHg: 30.36),
            skills: ["Cold Temp Comp", "Mountain Approach", "High Minimums", "SVT Canyon"],
            briefing: "Winter IFR hop from Eagle (KEGE) into Aspen (KASE, elev 7,837 ft) at -15°C. Enable Cold Temperature Compensation on the GTN Flight Plan menu so stepdown altitudes and PFD minimums auto-correct for cold air.",
            event: .coldTempComp(tempC: -15), distanceNM: 28, estimatedMinutes: 25
        ),
        FlightScenario(
            id: "mtn-19-ksdl-ksez-sedona",
            number: 19,
            title: "Red Rock Mesa & Lean Assist Drill",
            subtitle: "Scottsdale Class D departure, 8,500 ft ROP/LOP EIS leaning & Sedona mesa SVT",
            category: .mountainWeather,
            difficulty: .student,
            isIFR: false,
            departure: "KSDL", destination: "KSEZ",
            depRunway: "03", destRunway: "03",
            routeString: "KSDL DRK HUKIN KSEZ",
            approachCode: "R03", approachTransition: "HUKIN", approachName: "Visual / RNAV RWY 03",
            cruiseAltitudeFt: 8500, initialAltitudeFt: 6500, departureHeadingMag: 350,
            assignedSquawk: 0452, minimumsFt: 5400,
            weather: SimWeather(atisLetter: "Sierra", windDirectionMag: 210, windSpeedKt: 11, visibilitySM: 10,
                                ceilingFtAGL: nil, skyCondition: "clear below 12,000", tempC: 24, dewpointC: 3, altimeterInHg: 30.10),
            skills: ["EIS Lean Assist", "ROP/LOP Peaks", "Flight Following", "Mesa Landing"],
            briefing: "Climb out of Scottsdale (KSDL) to 8,500 ft with Phoenix Approach flight following. In cruise, open MFD Engine → Lean → ROP or LOP LEAN and slowly pull Mixture in Sim Controls to watch all 6 IO-550 cylinders peak sequentially before descending into Sedona's mesa!",
            event: .none, distanceNM: 78, estimatedMinutes: 36
        ),

        // MARK: Category F — Emergencies, Partial Panel & Non-Normal IFR (20–22)
        FlightScenario(
            id: "emg-20-kfxe-ksrq-lostcom",
            number: 20,
            title: "Lost Comms IFR (Squawk 7600)",
            subtitle: "COM1 transceiver fails enroute — troubleshoot PMA1000BT MIC 2 or fly AVEF/MEA",
            category: .emergencies,
            difficulty: .checkride,
            isIFR: true,
            departure: "KFXE", destination: "KSRQ",
            depRunway: "27", destRunway: "32",
            routeString: "KFXE PBI LBV SRQ KSRQ",
            approachCode: "I32", approachTransition: nil, approachName: "ILS RWY 32",
            cruiseAltitudeFt: 8000, initialAltitudeFt: 3000, departureHeadingMag: 270,
            assignedSquawk: 3154, minimumsFt: 230,
            weather: SimWeather(atisLetter: "Tango", windDirectionMag: 300, windSpeedKt: 12, visibilitySM: 3,
                                ceilingFtAGL: 1000, skyCondition: "overcast at 1,000", tempC: 25, dewpointC: 22, altimeterInHg: 29.99),
            skills: ["COM1 Failure", "Squawk 7600", "PMA1000BT MIC 2", "FAR 91.185"],
            briefing: "Fly IFR across Florida from Fort Lauderdale Executive (KFXE) to Sarasota (KSRQ). Enroute, COM1 will fail — squawk 7600, switch your PMA1000BT audio panel to MIC 2 / COM 2 to re-establish contact with Tampa Approach, or execute lost-comms procedures to ILS 32.",
            event: .com1Failure, distanceNM: 150, estimatedMinutes: 55
        ),
        FlightScenario(
            id: "emg-21-khou-kaus-ahrs",
            number: 21,
            title: "Partial Panel AHRS Fail (GI 275)",
            subtitle: "Primary PFD AHRS Red-X enroute — scan GI 275 Standby & request no-gyro/vectors",
            category: .emergencies,
            difficulty: .checkride,
            isIFR: true,
            departure: "KHOU", destination: "KAUS",
            depRunway: "31L", destRunway: "36L",
            routeString: "KHOU IDU CWK KAUS",
            approachCode: "I36L", approachTransition: nil, approachName: "ILS RWY 36L (Partial Panel)",
            cruiseAltitudeFt: 8000, initialAltitudeFt: 4000, departureHeadingMag: 300,
            assignedSquawk: 5521, minimumsFt: 742,
            weather: SimWeather(atisLetter: "Uniform", windDirectionMag: 350, windSpeedKt: 13, visibilitySM: 2,
                                ceilingFtAGL: 900, skyCondition: "overcast at 900", tempC: 19, dewpointC: 17, altimeterInHg: 30.06),
            skills: ["AHRS Red-X", "GI 275 Standby", "Abnormal Call", "Partial Panel ILS"],
            briefing: "Depart Houston Hobby (KHOU) IFR to Austin-Bergstrom (KAUS). Approaching Industry VOR (IDU), primary AHRS fails with Red-X on the PFD. Declare abnormal to Austin Approach, transition to your GI 275 Standby, and fly ILS RWY 36L.",
            event: .ahrsFailure, distanceNM: 129, estimatedMinutes: 52
        ),
        FlightScenario(
            id: "emg-22-kuza-kjqf-smartglide",
            number: 22,
            title: "Engine Failure & Garmin Smart Glide",
            subtitle: "Power loss enroute — activate Smart Glide, squawk 7700, Mayday call & glide in",
            category: .emergencies,
            difficulty: .checkride,
            isIFR: false,
            departure: "KUZA", destination: "KJQF",
            depRunway: "02", destRunway: "20",
            routeString: "KUZA CLT KJQF",
            approachCode: "I20", approachTransition: nil, approachName: "Smart Glide Diversion",
            cruiseAltitudeFt: 5500, initialAltitudeFt: 4500, departureHeadingMag: 20,
            assignedSquawk: 0411, minimumsFt: nil,
            weather: SimWeather(atisLetter: "Victor", windDirectionMag: 240, windSpeedKt: 10, visibilitySM: 10,
                                ceilingFtAGL: 5000, skyCondition: "scattered clouds at 5,000", tempC: 20, dewpointC: 10, altimeterInHg: 30.15),
            skills: ["Engine Out", "Smart Glide", "Squawk 7700", "Mayday Radio Call"],
            briefing: "Cruising north from KUZA toward Concord-Padgett (KJQF) at 5,500 ft, the IO-550 loses power. Pitch for Vg (88 kt), activate Garmin Smart Glide on GTN/MFD, squawk 7700, transmit a Mayday call to Charlotte Approach (120.050), and glide to the best runway in range.",
            event: .engineFailure, distanceNM: 35, estimatedMinutes: 22
        ),
    ]
}
