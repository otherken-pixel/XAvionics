import Foundation

/// Flight phase for the standalone offline flight simulator.
enum SimFlightPhase: String, CaseIterable, Codable {
    case ramp = "Ramp"
    case taxi = "Taxi"
    case holdShort = "Hold Short"
    case takeoffRoll = "Takeoff Roll"
    case climb = "Climb"
    case cruise = "Cruise"
    case descent = "Descent"
    case approach = "Approach"
    case landingRoll = "Landing Roll"
    case goAround = "Go-Around"

    var isOnGround: Bool {
        switch self {
        case .ramp, .taxi, .holdShort, .takeoffRoll, .landingRoll: return true
        default: return false
        }
    }
}

/// Quick-start / reposition points for any training scenario or custom route.
enum SimStartPoint: String, CaseIterable, Identifiable {
    case ramp = "Ramp (Full Flight)"
    case holdShort = "Runway Hold Short"
    case enroute = "Enroute Cruise"
    case approach = "Approach / IAF"
    case finalApproach = "Final (7 NM)"

    var id: String { rawValue }
}

/// Simulated atmospheric & ATIS weather conditions for a training flight.
struct SimWeather: Equatable, Codable {
    var atisLetter: String = "Bravo"
    var windDirectionMag: Double = 220
    var windSpeedKt: Double = 8
    var windGustKt: Double? = nil
    var visibilitySM: Double = 10
    var ceilingFtAGL: Int? = nil      // nil = clear / few
    var skyCondition: String = "few clouds at 4,500"
    var tempC: Int = 18
    var dewpointC: Int = 10
    var altimeterInHg: Double = 30.12

    var windAloftDirMag: Double { normalized(windDirectionMag + 25) }
    var windAloftSpeedKt: Double { min(45, windSpeedKt + 12) }

    var metarSummary: String {
        let wDir = String(format: "%03.0f", windDirectionMag == 0 ? 360 : windDirectionMag)
        let gust = windGustKt.map { "G\(Int($0))" } ?? ""
        let ceil = ceilingFtAGL.map { "BKN\(String(format: "%03d", $0 / 100))" } ?? "FEW045"
        let vis = visibilitySM >= 10 ? "10SM" : String(format: "%.0fSM", visibilitySM)
        return "\(wDir)\(String(format: "%02.0f", windSpeedKt))\(gust)KT \(vis) \(ceil) \(tempC)/\(dewpointC) A\(String(format: "%04.0f", altimeterInHg * 100))"
    }

    var flightCategory: String {
        let c = ceilingFtAGL ?? 12000
        if c < 500 || visibilitySM < 1 { return "LIFR" }
        if c < 1000 || visibilitySM < 3 { return "IFR" }
        if c <= 3000 || visibilitySM <= 5 { return "MVFR" }
        return "VFR"
    }
}

/// Standalone 20 Hz flight & avionics simulator powering Offline Training Mode (no X-Plane needed).
/// Drives all DataRefs (attitude, airdata, GFC 500 mode capture, VLOC/ILS/VOR/DME/markers,
/// 6-cylinder IO-550-N Lean Assist curves, fuel burn, and TCAS traffic).
@MainActor
final class FlightSimulator: ObservableObject {
    @Published var phase: SimFlightPhase = .ramp
    @Published var isPaused: Bool = false
    @Published var simRate: Double = 1.0
    @Published var throttle: Double = 0.08       // 0...1
    @Published var mixture: Double = 1.0         // 0...1 (1.0 = full rich; ~0.68 = peak EGT)
    @Published var flaps: Int = 0                // 0 = UP, 1 = 50%, 2 = 100%
    @Published var handFlyPitchDeg: Double = 0   // Manual pitch target when AP off
    @Published var handFlyRollDeg: Double = 0    // Manual bank target when AP off
    @Published var weather: SimWeather = SimWeather()
    @Published var engineFailureActive: Bool = false
    @Published var departureIdent: String = "KUZA"
    @Published var destinationIdent: String = "KUZA"
    @Published var activeRunwayName: String = "02"
    @Published var destRunwayName: String = "02"
    @Published var cruiseAltitudeFt: Double = 5000
    @Published var assistedTouchdown: Bool = {
        UserDefaults.standard.object(forKey: "simAssistedTouchdown") == nil
            ? true : UserDefaults.standard.bool(forKey: "simAssistedTouchdown")
    }() {
        didSet { UserDefaults.standard.set(assistedTouchdown, forKey: "simAssistedTouchdown") }
    }
    @Published private(set) var isInIMC: Bool = false
    @Published private(set) var visibilityBanner: String = "VMC"
    @Published private(set) var distanceToDestinationNM: Double = 0
    @Published private(set) var distanceFromDepartureNM: Double = 0

    /// True geometric altitude MSL in feet (internal physics); `.altitude` reflects baro setting offset!
    private var trueAltitudeFt: Double = 666
    private var wasAPOn: Bool = false
    private var dbLoadTask: Task<Void, Never>?
    private(set) var runways: RunwayDatabase = .empty
    private(set) var book: AirportBook = AirportBook()

    private var depAirportPoint = GeoPoint(lat: 34.9878, lon: -81.0572)
    private var depFieldElevFt: Double = 666
    private var depRunwayThreshold = GeoPoint(lat: 34.9805, lon: -81.0604)
    private var depRunwayHeadingTrue: Double = 12
    private var destAirportPoint = GeoPoint(lat: 34.9878, lon: -81.0572)
    private var destFieldElevFt: Double = 666
    private var destRunwayThreshold: GeoPoint? = nil
    private var destRunwayHeadingTrue: Double? = nil
    /// After landing at the destination, the next takeoff is from there and not from the departure.
    private var nextRunway: Runway?
    private var takeoffRunway: Runway {
        nextRunway ?? Runway(threshold: depRunwayThreshold, headingTrue: depRunwayHeadingTrue, elevationFt: depFieldElevFt)
    }

    struct Runway: Equatable {
        var threshold: GeoPoint
        var headingTrue: Double
        var elevationFt: Double
    }

    /// The planned runway at the airport where the aircraft stopped. Anywhere else, it takes off again
    /// from where it stands.
    nonisolated static func runway(afterLandingAt here: Runway, departure: Runway, destination: Runway?) -> Runway {
        [destination, departure].compactMap { $0 }
            .filter { here.threshold.distance(to: $0.threshold) < 4 }
            .min { here.threshold.distance(to: $0.threshold) < here.threshold.distance(to: $1.threshold) } ?? here
    }

    private var timer: Timer?
    private weak var link: XPlaneLink?
    private weak var navigator: Navigator?
    private var databasesLoaded = false

    private struct SimTarget {
        var slot: Int
        var point: GeoPoint
        var altFt: Double
        var vsFpm: Double
        var trackTrue: Double
        var speedKt: Double
    }
    private var simTargets: [SimTarget] = []

    /// Staggered mixture ratio offsets per cylinder so ROP/LOP Lean Assist peaks sequentially (like a real IO-550).
    private static let cylPeakMixture: [Double] = [0.695, 0.680, 0.708, 0.672, 0.688, 0.662]

    func attach(link: XPlaneLink, navigator: Navigator) {
        self.link = link
        self.navigator = navigator
        if !databasesLoaded {
            databasesLoaded = true
            dbLoadTask = Task {
                async let r = NavLibrary.runways()
                async let b = NavLibrary.airports()
                self.runways = await r
                self.book = await b
            }
        }
    }

    /// Awaits initial background loading of RunwayDatabase & AirportBook so cold-boot scenarios never see empty data.
    func ensureDatabasesLoaded() async {
        if let task = dbLoadTask {
            await task.value
        } else if runways.byAirport.isEmpty {
            async let r = NavLibrary.runways()
            async let b = NavLibrary.airports()
            self.runways = await r
            self.book = await b
        }
    }

    /// Converts true geometric altitude MSL to indicated barometric altitude based on PFD baro vs local altimeter.
    nonisolated static func indicatedAltitude(trueAltFt: Double, baroInHg: Double, localAltimeterInHg: Double) -> Double {
        trueAltFt + (baroInHg - localAltimeterInHg) * 1000.0
    }

    /// Rough CONUS/North-America magnetic variation in degrees east (true = mag + variation).
    nonisolated static func magneticVariation(lat: Double, lon: Double) -> Double {
        // Approximate US agonic line near ~90°W, ~0.48° per degree longitude.
        let est = -(lon + 91.5) * 0.48
        return max(-22.0, min(22.0, est))
    }

    func startLoop() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step(dt: 0.05) }
        }
    }

    func stopLoop() {
        timer?.invalidate()
        timer = nil
    }

    /// Configures departure, destination, weather, initial radios, and spawns aircraft at `startPoint`.
    func configureFlight(
        departure: String,
        destination: String,
        depRunway: String,
        destRunway: String,
        cruiseAltFt: Double,
        weather: SimWeather,
        startPoint: SimStartPoint = .ramp,
        initialCom1Khz: Int? = nil,
        standbyCom1Khz: Int? = nil,
        initialNav1Khz: Int? = nil,
        standbyNav1Khz: Int? = nil,
        squawk: Int = 1200,
        database: NavDatabase? = nil,
        runwayDB: RunwayDatabase? = nil,
        airportBook: AirportBook? = nil
    ) {
        if let r = runwayDB { self.runways = r }
        if let b = airportBook { self.book = b }
        let navDB = database ?? navigator?.database ?? .none

        self.departureIdent = departure.uppercased()
        self.destinationIdent = destination.uppercased()
        self.activeRunwayName = depRunway
        self.destRunwayName = destRunway
        self.cruiseAltitudeFt = cruiseAltFt
        self.weather = weather
        self.engineFailureActive = false
        self.isPaused = false
        self.simRate = 1.0
        self.handFlyPitchDeg = 0
        self.handFlyRollDeg = 0

        // Resolve departure airport & runway geometry
        if let apt = navDB.find(departureIdent, near: nil).first(where: { $0.type == "A" }) {
            depAirportPoint = apt.point
        }
        depFieldElevFt = runways.elevations[departureIdent] ?? 666
        if let rwy = resolveRunwayEnd(airport: departureIdent, runwayName: depRunway) {
            depRunwayThreshold = rwy.threshold
            depRunwayHeadingTrue = rwy.headingTrue
            depFieldElevFt = rwy.elevationFt
        } else {
            depRunwayThreshold = depAirportPoint
            let num = Double(depRunway.filter(\.isNumber)) ?? 2
            depRunwayHeadingTrue = normalized(num * 10 + Self.magneticVariation(lat: depAirportPoint.lat, lon: depAirportPoint.lon))
        }

        // Resolve destination airport & runway geometry
        if let apt = navDB.find(destinationIdent, near: depAirportPoint).first(where: { $0.type == "A" }) {
            destAirportPoint = apt.point
        } else {
            destAirportPoint = depAirportPoint
        }
        destFieldElevFt = runways.elevations[destinationIdent] ?? depFieldElevFt
        if let rwy = resolveRunwayEnd(airport: destinationIdent, runwayName: destRunway) {
            destRunwayThreshold = rwy.threshold
            destRunwayHeadingTrue = rwy.headingTrue
            destFieldElevFt = rwy.elevationFt
        } else {
            destRunwayThreshold = destAirportPoint
            let num = Double(destRunway.filter(\.isNumber)) ?? 2
            destRunwayHeadingTrue = normalized(num * 10 + Self.magneticVariation(lat: destAirportPoint.lat, lon: destAirportPoint.lon))
        }

        // Seed realistic aircraft baseline on link
        let profile = AircraftProfile.current
        let initCom1 = Double(initialCom1Khz ?? defaultComFreq(for: departureIdent, prefer: ["ATIS", "UNICOM", "CLNC", "GND"]) ?? 123050)
        let stbyCom1 = Double(standbyCom1Khz ?? defaultComFreq(for: departureIdent, prefer: ["CLNC", "GND", "TWR", "APP", "UNICOM"], excluding: Int(initCom1)) ?? 121900)
        let initCom2 = Double(defaultComFreq(for: departureIdent, prefer: ["ATIS", "APP", "UNICOM"]) ?? 121500)
        let stbyCom2 = Double(defaultComFreq(for: destinationIdent, prefer: ["ATIS", "TWR", "UNICOM"]) ?? 122800)

        let tankKg = (profile.fuelFullGal / 2.0) * 2.72
        var base: [DataRef: Double] = [
            .baro: 29.92, // Intentionally starts at 29.92 so pilot must set ATIS altimeter!
            .airTemp: Double(weather.tempC),
            .windFrom: weather.windDirectionMag,
            .windSpeed: weather.windSpeedKt,
            .selectedAltitude: min(cruiseAltFt, max(3000, ((depFieldElevFt + 2500) / 500).rounded() * 500)),
            .selectedVerticalSpeed: 0,
            .selectedAirspeed: Double(profile.vy),
            .vso: profile.vso,
            .vs1: profile.vs1,
            .vfe: profile.vfe,
            .vno: profile.vno,
            .vne: profile.vne,
            .com1Active: initCom1,
            .com1Standby: stbyCom1,
            .com2Active: initCom2,
            .com2Standby: stbyCom2,
            .nav1Active: Double(initialNav1Khz ?? 11090),
            .nav1Standby: Double(standbyNav1Khz ?? 11180),
            .nav2Active: 11080,
            .nav2Standby: 11330,
            .squawk: Double(squawk),
            .transponderMode: startPoint == .ramp ? 1 : 3,
            .source: 2,
            .fuelLeft: tankKg,
            .fuelRight: tankKg,
            .volts: 28.0,
            .amps1: 22,
            .amps2: 6,
            .batteryAmps: 0,
            .oilTemp: 82,
            .oilPressure: 55,
            .maxPower: 231167,
            .hobbs: 1422 * 3600,
            .micSelect: 6,
            .listenCom1: 1,
            .listenCom2: 0,
            .listenMarker: 1,
            .failPitot: 0, .failStatic: 0, .failAhars: 0, .failHeading: 0,
            .failNav1: 0, .failNav2: 0, .failCom1: 0, .failCom2: 0,
            .failXpndr: 0, .failBus1: 0, .failServo: 0, .gpsFailure: 0,
        ]
        // Clear AP modes initially
        for r: DataRef in [.autopilot, .director, .yawDamper, .rollMode, .headingMode, .navMode, .gpsMode,
                           .approachMode, .backCourseMode, .pitchMode, .altitudeMode, .vsMode, .speedMode,
                           .glideslopeMode, .togaStatus] {
            base[r] = 0
        }
        link?.seedOfflineValues(base)

        spawnRouteTraffic()
        reposition(to: startPoint)
        startLoop()
    }

    // MARK: - Flight Controls & Quick Phase Actions

    func togglePause() {
        isPaused.toggle()
    }

    func cycleSimRate() {
        let rates: [Double] = [1, 2, 4, 8]
        if let idx = rates.firstIndex(of: simRate) {
            simRate = rates[(idx + 1) % rates.count]
        } else {
            simRate = 1
        }
    }

    func setSimRate(_ rate: Double) {
        simRate = max(1, min(8, rate))
    }

    /// Starts taxiing from ramp to the active runway hold-short line.
    func startTaxi() {
        guard phase == .ramp || phase == .landingRoll else { return }
        phase = .taxi
        throttle = 0.22
        isPaused = false
        link?.setOfflineValue(.transponderMode, 5) // GND mode hint (user can also set manually)
    }

    /// Lines up on the departure runway threshold ready for takeoff clearance.
    func lineUpOnRunway() {
        let runway = takeoffRunway
        let magVar = Self.magneticVariation(lat: runway.threshold.lat, lon: runway.threshold.lon)
        let magHdg = normalized(runway.headingTrue - magVar)
        phase = .holdShort
        throttle = 0.12
        flaps = 1
        isPaused = false
        applyPosition(runway.threshold, altFt: runway.elevationFt, fieldElevFt: runway.elevationFt,
                      magHeading: magHdg, ias: 0, vs: 0, pitch: 0, roll: 0)
        link?.setOfflineValue(.headingBug, magHdg.rounded())
        link?.syncOfflineNow()
    }

    /// Commences takeoff roll down the active departure runway.
    func beginTakeoffRoll() {
        if phase == .ramp || phase == .taxi {
            lineUpOnRunway()
        }
        phase = .takeoffRoll
        throttle = 1.0
        mixture = 1.0
        flaps = 1
        isPaused = false
    }

    /// Triggers simulated engine power loss (for Smart Glide / emergency practice).
    func setEngineFailure(_ failed: Bool) {
        engineFailureActive = failed
        if failed {
            throttle = 0.0
        }
    }

    /// Nudges manual pitch/roll when autopilot is disconnected.
    func nudgeHandFly(pitchDelta: Double = 0, rollDelta: Double = 0) {
        handFlyPitchDeg = max(-15, min(20, handFlyPitchDeg + pitchDelta))
        handFlyRollDeg = max(-45, min(45, handFlyRollDeg + rollDelta))
    }

    func centerHandFly() {
        handFlyPitchDeg = 0
        handFlyRollDeg = 0
    }

    /// Repositions the aircraft cleanly to any phase of the active flight plan.
    func reposition(to start: SimStartPoint) {
        guard let link else { return }
        let profile = AircraftProfile.current
        isPaused = false
        nextRunway = nil
        handFlyPitchDeg = 0
        handFlyRollDeg = 0

        switch start {
        case .ramp:
            phase = .ramp
            throttle = 0.08
            mixture = 1.0
            flaps = 0
            // Realistic FBO ramp vantage slightly behind and abeam threshold, angled gently toward the runway
            // so the departure runway is immediately visible in SVT out the front windshield!
            let rampPos = depRunwayThreshold
                .moved(0.05, course: normalized(depRunwayHeadingTrue + 180))
                .moved(0.09, course: normalized(depRunwayHeadingTrue + 90))
            let magVar = Self.magneticVariation(lat: rampPos.lat, lon: rampPos.lon)
            let magHdg = normalized(depRunwayHeadingTrue - 10.0 - magVar)
            let rwyMag = normalized(depRunwayHeadingTrue - magVar)
            applyPosition(rampPos, altFt: depFieldElevFt, fieldElevFt: depFieldElevFt,
                          magHeading: magHdg, ias: 0, vs: 0, pitch: 0, roll: 0)
            link.setOfflineValue(.headingBug, rwyMag.rounded())
            link.setOfflineValue(.autopilot, 0)
            link.setOfflineValue(.director, 0)
            link.setOfflineValue(.yawDamper, 0)
            clearAutopilotModes()

        case .holdShort:
            lineUpOnRunway()
            link.setOfflineValue(.baro, weather.altimeterInHg)
            link.setOfflineValue(.autopilot, 0)
            link.setOfflineValue(.director, 0)
            clearAutopilotModes()

        case .enroute:
            phase = .cruise
            throttle = 0.78
            mixture = 0.80
            flaps = 0
            let plan = navigator?.plan ?? []
            let spawnPt: GeoPoint
            let hdgTrue: Double
            if plan.count >= 2 {
                let midIdx = max(1, min(plan.count - 1, plan.count / 3))
                let from = plan[midIdx - 1].point
                let to = plan[midIdx].point
                let dist = from.distance(to: to)
                hdgTrue = from.bearing(to: to)
                spawnPt = from.moved(min(dist * 0.35, 12), course: hdgTrue)
            } else {
                hdgTrue = depAirportPoint.distance(to: destAirportPoint) > 1
                    ? depAirportPoint.bearing(to: destAirportPoint) : depRunwayHeadingTrue
                spawnPt = depAirportPoint.moved(12, course: hdgTrue)
            }
            let magVar = Self.magneticVariation(lat: spawnPt.lat, lon: spawnPt.lon)
            let magHdg = normalized(hdgTrue - magVar)
            let alt = max(cruiseAltitudeFt, depFieldElevFt + 2500)
            applyPosition(spawnPt, altFt: alt, fieldElevFt: depFieldElevFt,
                          magHeading: magHdg, ias: profile.cruiseIAS, vs: 0, pitch: 1.5, roll: 0)
            link.setOfflineValue(.baro, weather.altimeterInHg)
            link.setOfflineValue(.transponderMode, 3)
            link.setOfflineValue(.selectedAltitude, alt)
            link.setOfflineValue(.altitudeHoldFt, alt)
            link.setOfflineValue(.headingBug, magHdg.rounded())
            engageCruiseAP(navMode: plan.count >= 2)

        case .approach:
            phase = .descent
            throttle = 0.62
            mixture = 0.90
            flaps = 0
            let plan = navigator?.plan ?? []
            let targetPt: GeoPoint
            let inboundTrue: Double
            let targetAlt: Double
            if let iafIdx = plan.firstIndex(where: { $0.leg?.kind == .approach && $0.leg?.missed != true }) {
                let iaf = plan[iafIdx]
                let nextPt = plan.indices.contains(iafIdx + 1) ? plan[iafIdx + 1].point : destAirportPoint
                inboundTrue = iaf.point.distance(to: nextPt) > 0.2 ? iaf.point.bearing(to: nextPt) : (destRunwayHeadingTrue ?? depRunwayHeadingTrue)
                targetPt = iaf.point.moved(10.0, course: normalized(inboundTrue + 180))
                targetAlt = max((iaf.leg?.altitude ?? (destFieldElevFt + 3000)) + 500, destFieldElevFt + 2500)
                navigator?.activateLeg(iafIdx)
            } else {
                let rwy = destRunwayThreshold ?? destAirportPoint
                inboundTrue = destRunwayHeadingTrue ?? depRunwayHeadingTrue
                targetPt = rwy.moved(16.0, course: normalized(inboundTrue + 180))
                targetAlt = destFieldElevFt + 3000
            }
            let magVar = Self.magneticVariation(lat: targetPt.lat, lon: targetPt.lon)
            let magHdg = normalized(inboundTrue - magVar)
            applyPosition(targetPt, altFt: targetAlt, fieldElevFt: destFieldElevFt,
                          magHeading: magHdg, ias: min(125, profile.cruiseIAS), vs: 0, pitch: 1.0, roll: 0)
            link.setOfflineValue(.baro, weather.altimeterInHg)
            link.setOfflineValue(.transponderMode, 3)
            link.setOfflineValue(.selectedAltitude, ((targetAlt - 500) / 100).rounded() * 100)
            link.setOfflineValue(.altitudeHoldFt, targetAlt)
            link.setOfflineValue(.headingBug, magHdg.rounded())
            engageCruiseAP(navMode: !plan.isEmpty)

        case .finalApproach:
            phase = .approach
            throttle = 0.45
            mixture = 1.0
            flaps = 1
            let rwy = destRunwayThreshold ?? destAirportPoint
            let inboundTrue = destRunwayHeadingTrue ?? depRunwayHeadingTrue
            let spawnPt = rwy.moved(7.0, course: normalized(inboundTrue + 180))
            // 3° glideslope at 7 NM ≈ 2,230 ft above threshold
            let alt = ((destFieldElevFt + 2200) / 100).rounded() * 100
            let magVar = Self.magneticVariation(lat: spawnPt.lat, lon: spawnPt.lon)
            let magHdg = normalized(inboundTrue - magVar)
            applyPosition(spawnPt, altFt: alt, fieldElevFt: destFieldElevFt,
                          magHeading: magHdg, ias: Double(profile.vref + 15), vs: 0, pitch: 0, roll: 0)
            link.setOfflineValue(.baro, weather.altimeterInHg)
            link.setOfflineValue(.transponderMode, 3)
            link.setOfflineValue(.selectedAltitude, alt)
            link.setOfflineValue(.altitudeHoldFt, alt)
            link.setOfflineValue(.headingBug, magHdg.rounded())
            if let fafIdx = navigator?.plan.firstIndex(where: { $0.leg?.role == .faf }) {
                navigator?.activateLeg(fafIdx)
            }
            engageCruiseAP(navMode: false)
            link.setOfflineValue(.headingMode, 0)
            link.setOfflineValue(.approachMode, 1)
            link.setOfflineValue(.glideslopeMode, 1)
        }

        // Update engine temps, IMC status & radio nav immediately
        let curPos = GeoPoint(lat: link.values[.latitude] ?? depAirportPoint.lat, lon: link.values[.longitude] ?? depAirportPoint.lon)
        updateWeatherAndDistances(pos: curPos, trueAltFt: trueAltitudeFt, groundFt: groundElevationFt(at: curPos))
        updateEngineTelemetry(dt: 0.05, ias: link.values[.airspeed] ?? 0, alt: trueAltitudeFt)
        updateSimulatedNavRadios(
            pos: curPos,
            alt: trueAltitudeFt,
            magVar: Self.magneticVariation(lat: curPos.lat, lon: curPos.lon)
        )
        link.syncOfflineNow()
    }

    // MARK: - 20 Hz Simulation Tick

    func step(dt: Double) {
        guard let link, link.isBench else { return }
        link.publishOnce { advance(dt: dt, link: link) }
    }

    private func advance(dt rawDt: Double, link: XPlaneLink) {

        // Even while paused, keep indicated altitude responsive when the pilot turns the PFD Baro knob!
        if isPaused {
            let baro = link.values[.baro] ?? weather.altimeterInHg
            let ind = Self.indicatedAltitude(trueAltFt: trueAltitudeFt, baroInHg: baro, localAltimeterInHg: weather.altimeterInHg)
            if abs((link.values[.altitude] ?? ind) - ind) > 0.5 {
                link.setOfflineValue(.altitude, ind)
                link.syncOfflineNow()
            }
            return
        }

        // Auto step-down simRate to 1x during takeoff, landing, or final approach below 3,000 ft AGL
        let currentAgl = link.values[.radioAltitude] ?? 0
        if simRate > 1 && (phase.isOnGround || phase == .approach || phase == .goAround || (currentAgl < 2500 && phase == .descent)) {
            simRate = 1.0
        }

        let dt = rawDt * simRate
        let profile = AircraftProfile.current
        var lat = link.values[.latitude] ?? depAirportPoint.lat
        var lon = link.values[.longitude] ?? depAirportPoint.lon
        let magVar = Self.magneticVariation(lat: lat, lon: lon)
        let pos = GeoPoint(lat: lat, lon: lon)

        // Determine current ground elevation (blend departure/destination or DEM)
        let localGroundFt = groundElevationFt(at: pos)
        let baro = link.values[.baro] ?? weather.altimeterInHg

        var alt = trueAltitudeFt
        var indicatedAlt = Self.indicatedAltitude(trueAltFt: alt, baroInHg: baro, localAltimeterInHg: weather.altimeterInHg)
        var hdg = link.values[.heading] ?? normalized(depRunwayHeadingTrue - magVar)
        var ias = link.values[.airspeed] ?? 0
        var roll = link.values[.roll] ?? 0
        var pitch = link.values[.pitch] ?? 0
        var vs = link.values[.verticalSpeed] ?? 0
        var turnRateDegSec = 0.0
        var targetPitch = 0.0
        var targetBank = 0.0

        // Refresh simulated NAV1/NAV2/ILS/VOR/DME/Markers before AP reads deflections
        updateSimulatedNavRadios(pos: pos, alt: alt, magVar: magVar)

        // Determine wind (interpolates from surface to aloft)
        let agl = max(0, alt - localGroundFt)
        let aloftFrac = min(1.0, agl / 4000.0)
        let windFromMag = normalized(weather.windDirectionMag + aloftFrac * 25.0)
        let windSpd = weather.windSpeedKt + aloftFrac * (weather.windAloftSpeedKt - weather.windSpeedKt)
        link.setOfflineValue(.windFrom, windFromMag)
        link.setOfflineValue(.windSpeed, windSpd)
        link.setOfflineValue(.airTemp, Double(weather.tempC) - (agl / 1000.0) * 2.0)

        let apOn = (link.values[.autopilot] ?? 0) >= 1 && (link.values[.failServo] ?? 0) < 6
        // Smooth attitude trim-sync on AP disconnect so the airplane never jolts level at minimums!
        if wasAPOn && !apOn && !phase.isOnGround {
            handFlyPitchDeg = max(-10, min(15, pitch))
            handFlyRollDeg = max(-30, min(30, roll))
        }
        wasAPOn = apOn

        switch phase {
        case .ramp:
            ias = 0; vs = 0; pitch = 0; roll = 0
            alt = localGroundFt
            // Auto-start taxi if pilot pushes throttle above 25%
            if throttle > 0.25 && phase != .taxi { phase = .taxi }

        case .taxi:
            let distToThresh = pos.distance(to: takeoffRunway.threshold)
            let targetTaxiKt = max(8.0, min(18.0, throttle * 45.0))
            ias += (targetTaxiKt - ias) * min(1, dt * 2.0)
            let brgTrue = pos.bearing(to: takeoffRunway.threshold)
            let brgMag = normalized(brgTrue - magVar)
            let err = normalized(brgMag - hdg + 180) - 180
            hdg = normalized(hdg + max(-25, min(25, err * 2.0)) * dt)
            alt = localGroundFt
            vs = 0; pitch = 0; roll = 0
            if distToThresh < 0.03 {
                lineUpOnRunway()
                return
            }

        case .holdShort:
            ias = 0; vs = 0; pitch = 0; roll = 0
            alt = localGroundFt
            // Auto-start takeoff roll if pilot pushes throttle above 70%
            if throttle > 0.70 && phase != .takeoffRoll { phase = .takeoffRoll }

        case .takeoffRoll:
            let rwyHdgMag = normalized(takeoffRunway.headingTrue - magVar)
            hdg = rwyHdgMag
            roll = 0
            let accel = engineFailureActive ? -6.0 : max(0, throttle * 7.8 - 0.5)
            ias = max(0, ias + accel * dt)
            let vr = Double(profile.vr)
            if ias >= vr {
                pitch = min(10.0, pitch + 6.0 * dt)
                vs = max(0, (ias - vr + 4) * 55.0)
                alt = max(localGroundFt, alt + (vs / 60.0) * dt)
                if alt > localGroundFt + 35 {
                    if phase != .climb { phase = .climb }
                    flaps = 0
                }
            } else {
                pitch = 0; vs = 0; alt = localGroundFt
            }
            targetPitch = pitch

        case .landingRoll:
            roll = 0
            pitch += (0 - pitch) * min(1, dt * 4.0)
            vs = 0
            alt = localGroundFt
            ias = max(0, ias - 9.5 * dt)
            if ias < 1.0 {
                ias = 0
                throttle = 0.08
                if phase != .ramp { phase = .ramp }
                let departure = Runway(threshold: depRunwayThreshold, headingTrue: depRunwayHeadingTrue, elevationFt: depFieldElevFt)
                let destination = destRunwayThreshold.map {
                    Runway(threshold: $0, headingTrue: destRunwayHeadingTrue ?? 0, elevationFt: destFieldElevFt)
                }
                let here = Runway(threshold: pos, headingTrue: normalized(hdg + magVar), elevationFt: localGroundFt)
                nextRunway = Self.runway(afterLandingAt: here, departure: departure, destination: destination)
            }

        case .climb, .cruise, .descent, .approach, .goAround:
            // Detect TO/GA go-around
            if (link.values[.togaStatus] ?? 0) >= 1 && phase != .goAround {
                phase = .goAround
                throttle = 1.0
                mixture = 1.0
                flaps = min(flaps, 1)
            }

            // Evaluate GFC 500 armed -> captured transitions
            evaluateAPCaptures(link: link, alt: alt)

            // Lateral guidance target
            let desiredNavHeading = computeDesiredNavHeading(link: link, currentHdg: hdg)
            if apOn {
                if link.lvlActive || (link.values[.togaStatus] ?? 0) >= 1 {
                    targetBank = 0
                } else if link.trackMode {
                    let bug = link.values[.headingBug] ?? hdg
                    let curTrk = link.values[.groundTrack] ?? hdg
                    let err = normalized(bug - curTrk + 180) - 180
                    targetBank = max(-30, min(30, err * 1.4))
                } else if ((link.values[.navMode] ?? 0) >= 2 || (link.values[.approachMode] ?? 0) >= 2),
                          let navHdg = desiredNavHeading {
                    let err = normalized(navHdg - hdg + 180) - 180
                    targetBank = max(-30, min(30, err * 1.4))
                } else if (link.values[.headingMode] ?? 0) >= 2 {
                    let bug = link.values[.headingBug] ?? hdg
                    let err = normalized(bug - hdg + 180) - 180
                    targetBank = max(-30, min(30, err * 1.4))
                } else {
                    targetBank = 0
                }
            } else {
                // Hand-fly mode (or AP disconnected): obey manual bank input
                targetBank = handFlyRollDeg
            }

            roll += (targetBank - roll) * min(1, dt * 3.5)
            turnRateDegSec = tan(roll.radians) * 1091.0 / max(ias, 60)
            hdg = normalized(hdg + turnRateDegSec * dt)

            // Vertical guidance target
            let altSel = link.values[.selectedAltitude] ?? cruiseAltitudeFt
            var targetVS = 0.0
            var targetIAS = computeTargetIAS(profile: profile)
            var overridePitch: Double? = nil

            if engineFailureActive {
                // Realistic power-off glide at best glide ratio (L/D)
                targetIAS = Double(profile.vg)
                let sinkKt = targetIAS / max(5.0, profile.glideRatio)
                targetVS = -sinkKt * 101.2686 // knots to fpm
            } else if apOn {
                if link.lvlActive {
                    targetVS = 0
                } else if (link.values[.togaStatus] ?? 0) >= 1 {
                    overridePitch = 7.5
                    targetVS = 850
                    targetIAS = Double(profile.vy)
                    if altSel > indicatedAlt + 100 {
                        link.setOfflineValue(.altitudeMode, 1) // ALTS armed
                    }
                    if abs(altSel - indicatedAlt) < 80 && altSel >= indicatedAlt - 20 {
                        link.setOfflineValue(.togaStatus, 0)
                        link.setOfflineValue(.altitudeMode, 2)
                        link.setOfflineValue(.altitudeHoldFt, altSel)
                        if phase != .climb { phase = .climb }
                    }
                } else if (link.values[.glideslopeMode] ?? 0) >= 2 {
                    let vDots = link.values[.verticalDots] ?? 0
                    // Positive verticalDots = path is below us (need steeper descent)
                    let nomFpm = -max(ias, 85) * 5.2
                    targetVS = max(-1200, min(200, nomFpm - vDots * 260.0))
                    targetIAS = Double(profile.vref + (flaps >= 2 ? 0 : flaps == 1 ? 10 : 18))
                    if phase != .approach { phase = .approach }
                } else if (link.values[.vsMode] ?? 0) >= 2 {
                    targetVS = link.values[.selectedVerticalSpeed] ?? 0
                    let towardAltSel = (altSel - indicatedAlt) * targetVS > 0
                    let nearFromVnav = abs(altSel - indicatedAlt) < 80 && abs(targetVS) < 50
                    if towardAltSel || nearFromVnav {
                        link.setOfflineValue(.altitudeMode, 1) // Arm white ALTS on PFD FMA!
                    }
                    if abs(altSel - indicatedAlt) < 75 && (towardAltSel || nearFromVnav) {
                        link.setOfflineValue(.vsMode, 0)
                        link.setOfflineValue(.altitudeMode, 2)
                        link.setOfflineValue(.altitudeHoldFt, altSel)
                        link.altHoldBaseFt = altSel
                        targetVS = 0
                    }
                } else if (link.values[.speedMode] ?? 0) >= 2 {
                    targetIAS = link.values[.selectedAirspeed] ?? Double(profile.vy)
                    if altSel > indicatedAlt + 50 {
                        targetVS = max(250, 950 * throttle)
                        link.setOfflineValue(.altitudeMode, 1)
                    } else if altSel < indicatedAlt - 50 {
                        targetVS = -650
                        link.setOfflineValue(.altitudeMode, 1)
                    } else {
                        targetVS = 0
                    }
                    if abs(altSel - indicatedAlt) < 75 {
                        link.setOfflineValue(.speedMode, 0)
                        link.setOfflineValue(.altitudeMode, 2)
                        link.setOfflineValue(.altitudeHoldFt, altSel)
                        link.altHoldBaseFt = altSel
                        targetVS = 0
                    }
                } else if (link.values[.altitudeMode] ?? 0) >= 2 {
                    let held = link.values[.altitudeHoldFt] ?? altSel
                    targetVS = max(-500, min(500, (held - indicatedAlt) * 2.5))
                } else {
                    targetVS = handFlyPitchDeg * 160.0
                }
            } else {
                // Hand-fly (AP off)
                if (link.values[.togaStatus] ?? 0) >= 1 {
                    overridePitch = 7.5
                    targetVS = 850
                    targetIAS = Double(profile.vy)
                } else if phase == .climb && handFlyPitchDeg == 0 && throttle > 0.75 && indicatedAlt < altSel {
                    targetVS = 750
                    targetIAS = Double(profile.vy)
                } else if assistedTouchdown && phase == .approach && agl < 700 && handFlyPitchDeg <= 1.5 {
                    // Assisted stabilized final descent to touchdown when AP disconnected at minimums without a yoke
                    let nomFpm = -max(ias, 80) * 5.0
                    let vDots = (link.values[.hasVertical] ?? 0) >= 1 ? (link.values[.verticalDots] ?? 0) : 0
                    targetVS = max(-900, min(-220, nomFpm - vDots * 220.0))
                    targetIAS = Double(profile.vref)
                } else {
                    overridePitch = handFlyPitchDeg
                    targetVS = handFlyPitchDeg * 180.0
                }
            }

            // Auto-update flight phase smoothly based on vertical profile & proximity
            if !engineFailureActive && phase != .goAround {
                let distDest = pos.distance(to: destAirportPoint)
                let distDep = pos.distance(to: depAirportPoint)
                let gsCaptured = (link.values[.glideslopeMode] ?? 0) >= 2
                let descendingNearDest = (vs < -120 || phase == .descent) && distDest < 10 && agl < 3500
                    && (departureIdent == destinationIdent ? agl > 300 : distDep > 3.0)
                let newPhase: SimFlightPhase
                if gsCaptured || descendingNearDest {
                    newPhase = .approach
                } else if vs > 250 {
                    newPhase = .climb
                } else if vs < -250 {
                    newPhase = .descent
                } else if agl > 1200 {
                    newPhase = .cruise
                } else {
                    newPhase = phase
                }
                if phase != newPhase { phase = newPhase }
            }

            // Smooth flare & touchdown when descending to runway elevation
            if agl < 50 && vs < 0 {
                targetVS = max(-250, targetVS)
                overridePitch = 4.0
            }

            vs += (targetVS - vs) * min(1, dt * 2.5)
            ias += (targetIAS - ias) * min(1, dt * 0.7)
            alt += (vs / 60.0) * dt

            if alt <= localGroundFt {
                alt = localGroundFt
                vs = 0
                if phase != .landingRoll { phase = .landingRoll }
                link.setOfflineValue(.autopilot, 0)
                link.setOfflineValue(.glideslopeMode, 0)
                link.setOfflineValue(.approachMode, 0)
            }

            targetPitch = overridePitch ?? max(-15, min(20, vs / 180.0))
            pitch += (targetPitch - pitch) * min(1, dt * 3.0)
        }

        // Advance ground position
        let tas = ias * (1.0 + max(0, alt) * 0.00002)
        let trueHdg = normalized(hdg + magVar)
        let windFromTrue = normalized(windFromMag + magVar)
        let gs: Double
        let trackTrue: Double
        if phase.isOnGround {
            gs = ias
            trackTrue = trueHdg
        } else {
            let vx = tas * sin(trueHdg.radians) - windSpd * sin(windFromTrue.radians)
            let vy = tas * cos(trueHdg.radians) - windSpd * cos(windFromTrue.radians)
            gs = hypot(vx, vy)
            trackTrue = gs > 1 ? normalized(atan2(vx, vy).degrees) : trueHdg
        }

        if gs > 0.2 {
            let distNm = (gs / 3600.0) * dt
            let nextPos = pos.moved(distNm, course: trackTrue)
            lat = nextPos.lat
            lon = nextPos.lon
        }

        trueAltitudeFt = alt
        indicatedAlt = Self.indicatedAltitude(trueAltFt: alt, baroInHg: baro, localAltimeterInHg: weather.altimeterInHg)
        let trackMag = normalized(trackTrue - magVar)
        link.setOfflineValue(.latitude, lat)
        link.setOfflineValue(.longitude, lon)
        link.setOfflineValue(.altitude, indicatedAlt)
        link.setOfflineValue(.elevation, alt * 0.3048)
        link.setOfflineValue(.radioAltitude, max(0, alt - localGroundFt))
        link.setOfflineValue(.heading, hdg)
        link.setOfflineValue(.magHeading, hdg)
        link.setOfflineValue(.trueHeading, trueHdg)
        link.setOfflineValue(.groundTrack, trackMag)
        link.setOfflineValue(.airspeed, ias)
        link.setOfflineValue(.trueAirspeed, tas)
        link.setOfflineValue(.groundSpeed, gs)
        link.setOfflineValue(.verticalSpeed, vs)
        link.setOfflineValue(.pitch, pitch)
        link.setOfflineValue(.roll, roll)
        link.setOfflineValue(.directorPitch, targetPitch)
        link.setOfflineValue(.directorRoll, targetBank)
        link.setOfflineValue(.turnRate, turnRateDegSec)

        updateWeatherAndDistances(pos: GeoPoint(lat: lat, lon: lon), trueAltFt: alt, groundFt: localGroundFt)
        updateEngineTelemetry(dt: dt, ias: ias, alt: alt)
        stepTraffic(dt: dt)
        link.evaluateOfflineProtections()
        link.syncOfflineThrottled()
    }

    private func updateWeatherAndDistances(pos: GeoPoint, trueAltFt: Double, groundFt: Double) {
        let dDest = pos.distance(to: destAirportPoint)
        let dDep = pos.distance(to: depAirportPoint)
        if abs(dDest - distanceToDestinationNM) > 0.2 { distanceToDestinationNM = dDest }
        if abs(dDep - distanceFromDepartureNM) > 0.2 { distanceFromDepartureNM = dDep }

        let agl = max(0, trueAltFt - groundFt)
        if let ceil = weather.ceilingFtAGL {
            let inCloud = agl >= Double(ceil)
            let banner: String
            if inCloud {
                banner = String(format: "IMC · OVC %d · %.1f SM", ceil, weather.visibilitySM)
            } else if weather.visibilitySM < 1.0 {
                banner = String(format: "FOG · VIS %.1f SM (NO RUNWAY)", weather.visibilitySM)
            } else {
                banner = "BREAKOUT · RUNWAY IN SIGHT"
            }
            if isInIMC != (inCloud || weather.visibilitySM < 1.0) { isInIMC = inCloud || weather.visibilitySM < 1.0 }
            if visibilityBanner != banner { visibilityBanner = banner }
        } else {
            if isInIMC { isInIMC = false }
            if visibilityBanner != "VMC" { visibilityBanner = "VMC" }
        }
    }

    // MARK: - GFC 500 Armed -> Captured Logic

    private func evaluateAPCaptures(link: XPlaneLink, alt: Double) {
        let hasLat = (link.values[.hasLateral] ?? 0) >= 1
        let latDots = abs(link.values[.lateralDots] ?? 99)
        let hasVert = (link.values[.hasVertical] ?? 0) >= 1
        let vertDots = link.values[.verticalDots] ?? 99

        if (link.values[.navMode] ?? 0) == 1 && hasLat && latDots < 1.3 {
            link.setOfflineValue(.navMode, 2)
            link.setOfflineValue(.headingMode, 0)
            link.setOfflineValue(.rollMode, 0)
        }
        if (link.values[.approachMode] ?? 0) == 1 && hasLat && latDots < 1.3 {
            link.setOfflineValue(.approachMode, 2)
            link.setOfflineValue(.headingMode, 0)
            link.setOfflineValue(.rollMode, 0)
        }
        if (link.values[.glideslopeMode] ?? 0) == 1 && hasVert && abs(vertDots) <= 0.35 {
            link.setOfflineValue(.glideslopeMode, 2)
            link.setOfflineValue(.altitudeMode, 0)
            link.setOfflineValue(.vsMode, 0)
            link.setOfflineValue(.speedMode, 0)
            link.setOfflineValue(.pitchMode, 0)
        }
    }

    private func computeDesiredNavHeading(link: XPlaneLink, currentHdg: Double) -> Double? {
        let src = Int(link.values[.source] ?? 2)
        if src == 2 {
            // GPS guidance from Navigator
            guard let g = navigator?.guidance else { return nil }
            let intercept = max(-45.0, min(45.0, -g.cross * 30.0))
            return normalized(g.course + intercept)
        } else {
            // VLOC1 or VLOC2 (ILS / LOC / VOR)
            guard (link.values[.hasLateral] ?? 0) >= 1,
                  let crs = link.values[.course],
                  let dots = link.values[.lateralDots] else { return nil }
            // Positive dots = course is to the right -> steer right of course
            let intercept = max(-40.0, min(40.0, dots * 18.0))
            return normalized(crs + intercept)
        }
    }

    private func computeTargetIAS(profile: AircraftProfile) -> Double {
        if phase == .approach {
            return Double(profile.vref + (flaps >= 2 ? 0 : flaps == 1 ? 10 : 20))
        }
        if phase == .climb {
            return Double(profile.vy)
        }
        let maxSpd = profile.cruiseIAS * 1.06
        let minSpd = Double(profile.vr + 10)
        let flapPenalty = Double(flaps) * 14.0
        return max(minSpd, minSpd + (maxSpd - minSpd) * throttle - flapPenalty)
    }

    // MARK: - Simulated VLOC / ILS / VOR / DME / Markers

    struct RadioNavSignal {
        let received: Bool
        let hdefDots: Double
        let vdefDots: Double
        let hasGs: Bool
        let hasDme: Bool
        let dmeDist: Double
        let bearingMag: Double
        let fromTo: Double // 0 = off, 1 = TO, 2 = FROM
        let courseMag: Double?
        let isLocalizer: Bool
        let distToThresholdNM: Double?
    }

    func updateSimulatedNavRadios(pos: GeoPoint, alt: Double, magVar: Double) {
        guard let link else { return }
        let nav1Freq = Int((link.values[.nav1Active] ?? 0).rounded())
        let nav2Freq = Int((link.values[.nav2Active] ?? 0).rounded())
        let obs1 = link.values[.nav1Obs] ?? link.values[.course] ?? 0
        let obs2 = link.values[.nav2Obs] ?? link.values[.course] ?? 0

        let sig1 = (link.values[.failNav1] ?? 0) >= 6
            ? nil : evaluateNavReceiver(freq: nav1Freq, obsMag: obs1, pos: pos, alt: alt, magVar: magVar)
        let sig2 = (link.values[.failNav2] ?? 0) >= 6
            ? nil : evaluateNavReceiver(freq: nav2Freq, obsMag: obs2, pos: pos, alt: alt, magVar: magVar)

        link.setOfflineValue(.nav1Received, sig1?.received == true ? 1 : 0)
        link.setOfflineValue(.nav1Hdef, sig1?.hdefDots ?? 0)
        link.setOfflineValue(.nav1Vdef, sig1?.vdefDots ?? 0)
        link.setOfflineValue(.nav1HasGs, sig1?.hasGs == true ? 1 : 0)
        link.setOfflineValue(.nav1HasDme, sig1?.hasDme == true ? 1 : 0)
        link.setOfflineValue(.nav1DmeDist, sig1?.dmeDist ?? 0)
        link.setOfflineValue(.nav1Bearing, sig1?.bearingMag ?? 0)

        link.setOfflineValue(.nav2Received, sig2?.received == true ? 1 : 0)
        link.setOfflineValue(.nav2HasDme, sig2?.hasDme == true ? 1 : 0)
        link.setOfflineValue(.nav2DmeDist, sig2?.dmeDist ?? 0)
        link.setOfflineValue(.nav2Bearing, sig2?.bearingMag ?? 0)

        // Marker Beacons along ILS final (OM ~4.5 NM, MM ~0.65 NM, IM ~0.2 NM)
        if let s1 = sig1, s1.isLocalizer, abs(s1.hdefDots) < 1.2, let d = s1.distToThresholdNM {
            link.setOfflineValue(.outerMarker, (d >= 4.2 && d <= 4.8) ? 1 : 0)
            link.setOfflineValue(.middleMarker, (d >= 0.50 && d <= 0.80) ? 1 : 0)
            link.setOfflineValue(.innerMarker, (d >= 0.12 && d <= 0.25) ? 1 : 0)
        } else {
            link.setOfflineValue(.outerMarker, 0)
            link.setOfflineValue(.middleMarker, 0)
            link.setOfflineValue(.innerMarker, 0)
        }

        // Route VLOC1 / VLOC2 to primary HSI needles when source != 2 (GPS)
        let src = Int(link.values[.source] ?? 2)
        if src == 0 {
            applyHSISignal(sig1, link: link)
        } else if src == 1 {
            applyHSISignal(sig2, link: link)
        }
    }

    private func applyHSISignal(_ sig: RadioNavSignal?, link: XPlaneLink) {
        guard let sig, sig.received else {
            link.setOfflineValue(.hasLateral, 0)
            link.setOfflineValue(.hasVertical, 0)
            link.setOfflineValue(.lateralDots, 0)
            link.setOfflineValue(.verticalDots, 0)
            link.setOfflineValue(.fromTo, 0)
            link.setOfflineValue(.hasDistance, 0)
            return
        }
        link.setOfflineValue(.hasLateral, 1)
        link.setOfflineValue(.lateralDots, sig.hdefDots)
        link.setOfflineValue(.hasVertical, sig.hasGs ? 1 : 0)
        link.setOfflineValue(.verticalDots, sig.vdefDots)
        link.setOfflineValue(.fromTo, sig.fromTo)
        link.setOfflineValue(.hasDistance, sig.hasDme ? 1 : 0)
        link.setOfflineValue(.distance, sig.dmeDist)
        let gs = max(link.values[.groundSpeed] ?? 0, 1)
        link.setOfflineValue(.minutes, gs > 30 ? (sig.dmeDist / gs * 60.0) : 0)
    }

    private func evaluateNavReceiver(freq: Int, obsMag: Double, pos: GeoPoint, alt: Double, magVar: Double) -> RadioNavSignal? {
        guard freq >= 10800 && freq <= 11795 else { return nil }
        let isLocFreq = freq < 11200 && (freq / 10) % 2 == 1

        // 1. Check loaded approach localizer OR any nearby US localizer in NavDatabase (works without pre-loaded GTN approach!)
        if isLocFreq {
            let loadedLoc = navigator?.loadedLocalizer
            let matchLoaded = loadedLoc?.frequency == freq
            var resolved: (threshold: GeoPoint, finalMag: Double, fieldElev: Double)? = nil

            if matchLoaded,
               let mapLeg = navigator?.plan.first(where: { $0.leg?.role == .map }),
               let fafLeg = navigator?.plan.first(where: { $0.leg?.role == .faf }) {
                let crs = loadedLoc?.course ?? normalized(fafLeg.point.bearing(to: mapLeg.point) - magVar)
                let elev = (mapLeg.leg?.altitude ?? (destFieldElevFt + 50)) - 50
                resolved = (mapLeg.point, crs, elev)
            } else if matchLoaded, let thresh = destRunwayThreshold, let rwyHdgTrue = destRunwayHeadingTrue {
                let crs = loadedLoc?.course ?? normalized(rwyHdgTrue - magVar)
                resolved = (thresh, crs, destFieldElevFt)
            } else if let locWp = navigator?.database.nearestLocalizer(frequency: freq, near: pos, radius: 28.0) {
                // Match localizer antenna to its runway in RunwayDatabase (antenna sits beyond the departure end)
                let nearbyRwys = runways.nearby(locWp.point, radiusNM: 4.0)
                if let bestRwy = nearbyRwys.min(by: {
                    min($0.p1.distance(to: locWp.point), $0.p2.distance(to: locWp.point))
                    < min($1.p1.distance(to: locWp.point), $1.p2.distance(to: locWp.point))
                }) {
                    let d1 = bestRwy.p1.distance(to: locWp.point)
                    let d2 = bestRwy.p2.distance(to: locWp.point)
                    let threshold = d1 > d2 ? bestRwy.p1 : bestRwy.p2
                    let farEnd = d1 > d2 ? bestRwy.p2 : bestRwy.p1
                    let crsTrue = threshold.bearing(to: farEnd)
                    resolved = (threshold, normalized(crsTrue - magVar), bestRwy.elevationFt)
                } else {
                    resolved = (locWp.point, obsMag, destFieldElevFt)
                }
            }

            if let r = resolved {
                let dist = pos.distance(to: r.threshold)
                guard dist <= 28.0 else { return nil }
                let finalTrue = normalized(r.finalMag + magVar)
                let trk = pos.track(to: r.threshold, inbound: finalTrue)
                let antDist = max(0.3, trk.remaining + 1.0)
                let angDeg = atan2(-trk.cross, antDist).degrees
                let hdef = max(-2.5, min(2.5, angDeg / 1.0))
                let distFt = max(300.0, trk.remaining * 6076.12)
                let gsPathFt = r.fieldElev + 50.0 + distFt * tan(3.0.radians)
                let gsAngErr = atan2(alt - gsPathFt, distFt).degrees
                let vdef = max(-2.5, min(2.5, (gsAngErr / 0.7) * 2.5))
                let hasGs = trk.remaining > 0 && trk.remaining < 18.0 && abs(angDeg) < 12.0
                let brgMag = normalized(pos.bearing(to: r.threshold) - magVar)
                return RadioNavSignal(
                    received: true,
                    hdefDots: hdef,
                    vdefDots: hasGs ? vdef : 0,
                    hasGs: hasGs,
                    hasDme: true,
                    dmeDist: dist,
                    bearingMag: brgMag,
                    fromTo: trk.remaining >= 0 ? 1 : 2,
                    courseMag: r.finalMag,
                    isLocalizer: true,
                    distToThresholdNM: trk.remaining
                )
            }
        }

        // 2. Check nearest VOR matching frequency in NavDatabase
        if let db = navigator?.database,
           let vor = db.nearestVOR(frequency: freq, near: pos, radius: 130) {
            let dist = pos.distance(to: vor.point)
            guard dist <= 130.0 else { return nil }
            let bearingToMag = normalized(pos.bearing(to: vor.point) - magVar)
            let diff = normalized(bearingToMag - obsMag + 180) - 180
            let isFrom = abs(diff) > 90
            let errDeg: Double
            if isFrom {
                let fromRadial = normalized(bearingToMag + 180)
                errDeg = normalized(obsMag - fromRadial + 180) - 180
            } else {
                errDeg = diff
            }
            // VOR full scale = ±10° = 2.5 dots (4°/dot)
            let hdef = max(-2.5, min(2.5, errDeg / 4.0))
            return RadioNavSignal(
                received: true,
                hdefDots: hdef,
                vdefDots: 0,
                hasGs: false,
                hasDme: true,
                dmeDist: dist,
                bearingMag: bearingToMag,
                fromTo: isFrom ? 2 : 1,
                courseMag: obsMag,
                isLocalizer: false,
                distToThresholdNM: nil
            )
        }
        return nil
    }

    // MARK: - Engine & Lean Assist Thermal Model (IO-550-N)

    private func updateEngineTelemetry(dt: Double, ias: Double, alt: Double) {
        guard let link else { return }
        let effThrottle = engineFailureActive ? 0.0 : throttle
        let rpm: Double
        let mp: Double
        let gph: Double

        if engineFailureActive {
            rpm = max(0, ias * 9.5) // Windmilling prop
            mp = max(10.0, 29.92 - alt * 0.001)
            gph = 0.0
        } else if phase == .ramp || phase == .holdShort {
            rpm = 950 + effThrottle * 800
            mp = 13.5 + effThrottle * 14.0
            gph = 2.4 + effThrottle * 8.0
        } else {
            rpm = 2150 + effThrottle * 550
            let altFactor = max(0.55, 1.0 - (alt / 29000.0))
            mp = min(29.6, (14.0 + effThrottle * 15.6) * altFactor)
            // Fuel flow scales with throttle, altitude, and mixture
            gph = max(2.2, (5.0 + effThrottle * 15.5) * altFactor * max(0.35, mixture))
        }

        let ffKgSec = gph * 2.72 / 3600.0
        link.setOfflineValue(.rpm, rpm)
        link.setOfflineValue(.manifold, mp)
        link.setOfflineValue(.fuelFlow, ffKgSec)
        link.setOfflineValue(.power, engineFailureActive ? 0 : effThrottle * 231167.0)
        link.setOfflineValue(.oilPressure, engineFailureActive ? 8 : (48 + effThrottle * 18))
        link.setOfflineValue(.oilTemp, engineFailureActive ? 55 : (78 + effThrottle * 24))

        // Electrical (respect Bus 1 failure drill)
        let bus1Fail = (link.values[.failBus1] ?? 0) >= 6
        link.setOfflineValue(.amps1, bus1Fail ? 0 : 22)
        link.setOfflineValue(.amps2, bus1Fail ? 16 : 6)
        link.setOfflineValue(.volts, bus1Fail ? 24.2 : 28.0)
        link.setOfflineValue(.batteryAmps, bus1Fail ? -14 : 0)

        // 6-Cylinder EGT & CHT (°C — EngineComputer converts to °F!)
        // Bell curve around each cylinder's individual peak mixture ratio so ROP & LOP Lean Assist peaks sequentially!
        let chtRefs: [DataRef] = [.cht1, .cht2, .cht3, .cht4, .cht5, .cht6]
        let egtRefs: [DataRef] = [.egt1, .egt2, .egt3, .egt4, .egt5, .egt6]
        for i in 0..<6 {
            let peakMix = Self.cylPeakMixture[i]
            let delta = mixture - peakMix
            let baseEgtF: Double
            let baseChtF: Double
            if engineFailureActive {
                baseEgtF = 420 + Double(i) * 5
                baseChtF = 210 + Double(i) * 4
            } else if phase == .ramp || phase == .holdShort {
                baseEgtF = 1120 + Double(i) * 14
                baseChtF = 290 + Double(i) * 6
            } else {
                // Peak ~1525–1560°F, dropping on both rich and lean sides of peak
                let peakF = 1525.0 + Double(i % 3) * 16.0
                let dropF = min(380.0, (delta * delta) * 4200.0)
                baseEgtF = max(1080.0, peakF - dropF - (1.0 - effThrottle) * 140.0)
                // CHT peaks ~50°F ROP (slightly rich of EGT peak) and cools sharply LOP
                let chtPeakDelta = mixture - (peakMix + 0.055)
                let chtBase = 355.0 + effThrottle * 45.0 + Double(i % 2) * 12.0 - min(95.0, (chtPeakDelta * chtPeakDelta) * 2600.0)
                baseChtF = max(240.0, min(435.0, chtBase))
            }
            let egtC = (baseEgtF - 32.0) * 5.0 / 9.0
            let chtC = (baseChtF - 32.0) * 5.0 / 9.0
            let prevEgt = link.values[egtRefs[i]] ?? egtC
            let prevCht = link.values[chtRefs[i]] ?? chtC
            link.setOfflineValue(egtRefs[i], prevEgt + (egtC - prevEgt) * min(1, dt * 1.6))
            link.setOfflineValue(chtRefs[i], prevCht + (chtC - prevCht) * min(1, dt * 0.45))
        }

        // Fuel burn
        let burnKg = ffKgSec * dt
        if burnKg > 0 {
            link.setOfflineValue(.fuelLeft, max(0, (link.values[.fuelLeft] ?? 110) - burnKg * 0.5))
            link.setOfflineValue(.fuelRight, max(0, (link.values[.fuelRight] ?? 110) - burnKg * 0.5))
        }
        link.setOfflineValue(.hobbs, (link.values[.hobbs] ?? 1422 * 3600) + dt)
    }

    // MARK: - Traffic & Helpers

    private func spawnRouteTraffic() {
        let base = depAirportPoint
        let dest = destAirportPoint
        let brg = base.distance(to: dest) > 1 ? base.bearing(to: dest) : 90.0
        simTargets = [
            SimTarget(slot: 1, point: base.moved(4.2, course: normalized(brg + 35)),
                      altFt: depFieldElevFt + 1500, vsFpm: -350, trackTrue: normalized(brg + 185), speedKt: 115),
            SimTarget(slot: 2, point: base.moved(9.5, course: normalized(brg - 25)),
                      altFt: min(cruiseAltitudeFt, depFieldElevFt + 3500), vsFpm: 500, trackTrue: normalized(brg + 20), speedKt: 135),
            SimTarget(slot: 3, point: dest.moved(5.5, course: normalized(brg + 150)),
                      altFt: destFieldElevFt + 2200, vsFpm: -400, trackTrue: normalized(brg + 10), speedKt: 110),
        ]
        pushTraffic()
    }

    private func stepTraffic(dt: Double) {
        guard !simTargets.isEmpty else { return }
        for i in simTargets.indices {
            let nm = (simTargets[i].speedKt / 3600.0) * dt
            simTargets[i].point = simTargets[i].point.moved(nm, course: simTargets[i].trackTrue)
            simTargets[i].altFt = max(1500, min(14000, simTargets[i].altFt + (simTargets[i].vsFpm / 60.0) * dt))
        }
        pushTraffic()
    }

    private func pushTraffic() {
        var dict: [Int: Target] = [:]
        for t in simTargets {
            dict[t.slot] = Target(lat: t.point.lat, lon: t.point.lon,
                                  elevation: t.altFt * 0.3048, verticalSpeed: t.vsFpm, track: t.trackTrue)
        }
        link?.setOfflineTraffic(dict)
    }

    private func groundElevationFt(at pos: GeoPoint) -> Double {
        let dDep = pos.distance(to: depAirportPoint)
        let dDest = pos.distance(to: destAirportPoint)
        if dDep < 4 { return depFieldElevFt }
        if dDest < 4 { return destFieldElevFt }
        if let demMeters = TerrainStore.shared.elevationMeters(lat: pos.lat, lon: pos.lon) {
            return max(0, Double(demMeters) * 3.28084)
        }
        return dDep < dDest ? depFieldElevFt : destFieldElevFt
    }

    private func resolveRunwayEnd(airport: String, runwayName: String) -> (threshold: GeoPoint, headingTrue: Double, elevationFt: Double)? {
        guard let list = runways.byAirport[airport], !list.isEmpty else { return nil }
        let want = normalizeRunwayToken(runwayName)
        for r in list {
            if normalizeRunwayToken(r.end1) == want {
                return (r.p1, r.p1.bearing(to: r.p2), r.elevationFt)
            }
            if normalizeRunwayToken(r.end2) == want {
                return (r.p2, r.p2.bearing(to: r.p1), r.elevationFt)
            }
        }
        let first = list[0]
        return (first.p1, first.p1.bearing(to: first.p2), first.elevationFt)
    }

    private func normalizeRunwayToken(_ raw: String) -> String {
        let cleaned = raw.uppercased().replacingOccurrences(of: "RW", with: "").trimmingCharacters(in: .whitespaces)
        if let first = cleaned.first, first == "0", cleaned.count >= 2 {
            return String(cleaned.dropFirst())
        }
        return cleaned
    }

    private func defaultComFreq(for airport: String, prefer codes: [String], excluding: Int? = nil) -> Int? {
        guard let radios = book.entries[airport]?.radios else { return nil }
        for code in codes {
            if let r = radios.first(where: { $0.code == code && $0.isVhfCom && $0.khz != excluding }) {
                return r.khz
            }
        }
        return radios.first(where: { $0.isVhfCom && $0.khz != excluding })?.khz
    }

    private func applyPosition(_ point: GeoPoint, altFt: Double, fieldElevFt: Double,
                               magHeading: Double, ias: Double, vs: Double, pitch: Double, roll: Double) {
        guard let link else { return }
        trueAltitudeFt = altFt
        let baro = link.values[.baro] ?? weather.altimeterInHg
        let indicated = Self.indicatedAltitude(trueAltFt: altFt, baroInHg: baro, localAltimeterInHg: weather.altimeterInHg)
        let magVar = Self.magneticVariation(lat: point.lat, lon: point.lon)
        let trueHdg = normalized(magHeading + magVar)
        let tas = ias * (1.0 + max(0, altFt) * 0.00002)
        link.setOfflineValue(.latitude, point.lat)
        link.setOfflineValue(.longitude, point.lon)
        link.setOfflineValue(.altitude, indicated)
        link.setOfflineValue(.elevation, altFt * 0.3048)
        link.setOfflineValue(.radioAltitude, max(0, altFt - fieldElevFt))
        link.setOfflineValue(.heading, magHeading)
        link.setOfflineValue(.magHeading, magHeading)
        link.setOfflineValue(.trueHeading, trueHdg)
        link.setOfflineValue(.groundTrack, magHeading)
        link.setOfflineValue(.airspeed, ias)
        link.setOfflineValue(.trueAirspeed, tas)
        link.setOfflineValue(.groundSpeed, tas)
        link.setOfflineValue(.verticalSpeed, vs)
        link.setOfflineValue(.pitch, pitch)
        link.setOfflineValue(.roll, roll)
        link.setOfflineValue(.turnRate, 0)
    }

    private func clearAutopilotModes() {
        guard let link else { return }
        for r: DataRef in [.rollMode, .headingMode, .navMode, .gpsMode, .approachMode, .backCourseMode,
                           .pitchMode, .altitudeMode, .vsMode, .speedMode, .glideslopeMode, .togaStatus] {
            link.setOfflineValue(r, 0)
        }
    }

    private func engageCruiseAP(navMode: Bool) {
        guard let link else { return }
        clearAutopilotModes()
        link.setOfflineValue(.autopilot, 1)
        link.setOfflineValue(.yawDamper, 1)
        link.setOfflineValue(.director, 2)
        link.setOfflineValue(navMode ? .navMode : .headingMode, 2)
        link.setOfflineValue(.altitudeMode, 2)
    }
}
