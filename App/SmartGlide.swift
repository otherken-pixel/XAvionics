import Foundation
import SwiftUI

/// Full Garmin GTN Xi Smart Glide computer (Pilot's Guide §6).
/// Uses the active AircraftProfile's best-glide speed (Vg) and glide ratio to compute a
/// wind-compensated glide range ring, rank reachable airports (preference for margin,
/// runway length, hard surface, tower/weather), auto-tune CTAF/Tower, compute runway
/// headwind/crosswind components, support Alternate Airport selection & Squawk 7700,
/// and generate Pilot's Guide voice & banner alerts.
@MainActor
final class SmartGlide: ObservableObject {
    static let shared = SmartGlide()

    struct RunwayWind: Equatable {
        let favoredEnd: String
        let headwindKt: Int       // positive = headwind, negative = tailwind
        let crosswindKt: Int
        let crosswindFromRight: Bool
    }

    struct Candidate: Identifiable, Equatable {
        let id: String
        let airport: Waypoint
        let airportName: String
        let distanceNM: Double
        let bearingMag: Double
        let fieldElevFt: Double
        let marginFt: Double      // estimated arrival altitude AGL above airport
        let runwayFt: Int
        let runwayWidthFt: Int
        let runwayEnds: String
        let surface: String
        let isHardSurface: Bool
        let lighted: Bool
        let wind: RunwayWind?
        let radio: AirportBook.Radio?
        let isTowered: Bool

        var isReachable: Bool { marginFt >= 0 }
        var meetsMinAGL: Bool { marginFt >= 500 }

        static func == (lhs: Candidate, rhs: Candidate) -> Bool {
            lhs.id == rhs.id && Int(lhs.marginFt) == Int(rhs.marginFt)
                && Int(lhs.distanceNM * 10) == Int(rhs.distanceNM * 10)
        }
    }

    @Published var isActive = false
    @Published private(set) var activatedAt: Date?
    @Published private(set) var bestAirport: Candidate?
    @Published var selectedAirportID: String?
    @Published private(set) var candidates: [Candidate] = []
    @Published private(set) var ringPoints: [GeoPoint] = []
    @Published private(set) var ownshipAGL: Double = 0
    @Published private(set) var alertBanner: String?
    @Published var squawked7700 = false

    private var approachedAlerted = false
    private var belowMinAlerted = false

    /// Active aircraft profile best-glide constants (defaults to SR22 G1: 88 kt, 9.6:1).
    var vgKt: Double { Double(AircraftProfile.current.vg) }
    var vgKtInt: Int { AircraftProfile.current.vg }
    var glideRatio: Double { AircraftProfile.current.glideRatio }

    /// The currently targeted glide airport (pilot-selected alternate if valid, otherwise automatic best).
    var activeAirport: Candidate? {
        if let selectedAirportID,
           let match = candidates.first(where: { $0.id == selectedAirportID }) {
            return match
        }
        return bestAirport
    }

    private init() {}

    func toggle(navigator: Navigator, book: AirportBook, runways: RunwayDatabase,
                values: [DataRef: Double], set: (DataRef, Double) -> Void) {
        if isActive {
            deactivate()
        } else {
            activate(navigator: navigator, book: book, runways: runways, values: values, set: set)
        }
    }

    func activate(navigator: Navigator, book: AirportBook, runways: RunwayDatabase,
                  values: [DataRef: Double], set: (DataRef, Double) -> Void) {
        isActive = true
        activatedAt = Date()
        selectedAirportID = nil
        squawked7700 = false
        approachedAlerted = false
        belowMinAlerted = false

        update(navigator: navigator, book: book, runways: runways, values: values)

        if let best = bestAirport, best.isReachable {
            selectedAirportID = best.id
            navigator.directTo(best.airport)
            if let radio = best.radio {
                set(.com1Standby, Double(radio.khz))
            }
            CockpitAudio.shared.callSmartGlideActive(vgKt: vgKtInt, hasAirport: true)
        } else {
            CockpitAudio.shared.callSmartGlideActive(vgKt: vgKtInt, hasAirport: false)
        }
        navigator.refreshAdvisories()
    }

    func deactivate(navigator: Navigator? = nil) {
        let wasActive = isActive
        isActive = false
        activatedAt = nil
        bestAirport = nil
        selectedAirportID = nil
        candidates = []
        ringPoints = []
        alertBanner = nil
        squawked7700 = false
        approachedAlerted = false
        belowMinAlerted = false
        if wasActive {
            CockpitAudio.shared.callSmartGlideDeactivated()
        }
        navigator?.refreshAdvisories()
    }

    /// Pilot selects an alternate airport from the Emergency -> Alternate Airport list.
    func selectAlternate(_ candidate: Candidate, navigator: Navigator, set: (DataRef, Double) -> Void) {
        selectedAirportID = candidate.id
        approachedAlerted = false
        belowMinAlerted = false
        navigator.directTo(candidate.airport)
        if let radio = candidate.radio {
            set(.com1Standby, Double(radio.khz))
        }
        updateAlerts()
        navigator.refreshAdvisories()
    }

    /// Pilot taps an airport directly on the Moving Map and selects "Glide To".
    func selectAirportOnMap(_ airport: Waypoint, navigator: Navigator, book: AirportBook,
                            runways: RunwayDatabase, values: [DataRef: Double],
                            set: (DataRef, Double) -> Void) {
        if !isActive {
            activate(navigator: navigator, book: book, runways: runways, values: values, set: set)
        }
        if let existing = candidates.first(where: { $0.id == airport.ident }) {
            selectAlternate(existing, navigator: navigator, set: set)
        } else if let ship = navigator.position {
            let built = buildCandidate(airport: airport, ship: ship, navigator: navigator,
                                       book: book, runways: runways, values: values)
            candidates.insert(built, at: 0)
            selectAlternate(built, navigator: navigator, set: set)
        }
    }

    /// Pilot confirms "Squawk 7700" on the Smart Glide Emergency page (Pilot's Guide p. 6-13).
    func setEmergencySquawk(set: (DataRef, Double) -> Void) {
        set(.squawk, 7700)
        set(.transponderMode, 3) // ALT mode
        squawked7700 = true
    }

    func update(navigator: Navigator, book: AirportBook, runways: RunwayDatabase, values: [DataRef: Double]) {
        guard isActive, let ship = navigator.position else { return }
        let altFt = values[.elevation].map { $0 * 3.28084 } ?? (values[.altitude] ?? 0)
        let windFromMag = values[.windFrom]
        let windFromTrue = normalized((windFromMag ?? 0) + navigator.variation)
        let windKt = values[.windSpeed] ?? 0
        let localGroundFt = TerrainStore.shared.elevationMeters(lat: ship.lat, lon: ship.lon).map { Double($0) * 3.28084 }
            ?? (altFt - (values[.radioAltitude] ?? 1000))
        let aglFt = max(0, altFt - localGroundFt)
        ownshipAGL = aglFt

        // Build 36-point wind-compensated glide range ring around ownship.
        var ring: [GeoPoint] = []
        for deg in stride(from: 0.0, to: 360.0, by: 10.0) {
            let maxNM = Self.glideDistanceNM(aglFt: aglFt, glideRatio: glideRatio, vgKt: vgKt,
                                             courseTrue: deg, windFromTrue: windFromTrue, windKt: windKt)
            ring.append(ship.moved(max(0.2, maxNM), course: deg))
        }
        ringPoints = ring

        // Rank nearby airports within 50 NM (min 2000 ft runway per Garmin Smart Glide criteria).
        let nearby = navigator.database.nearby(ship, radius: 50)
            .filter { $0.type == "A" && ($0.runway ?? 0) >= 2000 }
        var ranked: [Candidate] = []
        for apt in nearby {
            let candidate = buildCandidate(airport: apt, ship: ship, navigator: navigator,
                                           book: book, runways: runways, values: values)
            if candidate.marginFt >= -500 || candidate.id == selectedAirportID {
                ranked.append(candidate)
            }
        }
        // Garmin Smart Glide scoring:
        // Prefer reachable airports with >= 500 ft AGL margin, hard-surface runways, longer runways, and towered fields.
        ranked.sort { lhs, rhs in
            score(lhs) > score(rhs)
        }
        candidates = Array(ranked.prefix(10))
        bestAirport = candidates.first(where: { $0.isReachable }) ?? candidates.first

        // Preserve pilot-selected alternate if it exists in candidates; otherwise fall back to best.
        if let sel = selectedAirportID, !candidates.contains(where: { $0.id == sel }) {
            selectedAirportID = bestAirport?.id
        }
        updateAlerts()
    }

    private func buildCandidate(airport apt: Waypoint, ship: GeoPoint, navigator: Navigator,
                                book: AirportBook, runways: RunwayDatabase,
                                values: [DataRef: Double]) -> Candidate {
        let altFt = values[.elevation].map { $0 * 3.28084 } ?? (values[.altitude] ?? 0)
        let windFromMag = values[.windFrom]
        let windFromTrue = normalized((windFromMag ?? 0) + navigator.variation)
        let windKt = values[.windSpeed] ?? 0
        let localGroundFt = TerrainStore.shared.elevationMeters(lat: ship.lat, lon: ship.lon).map { Double($0) * 3.28084 }
            ?? (altFt - (values[.radioAltitude] ?? 1000))

        let dist = ship.distance(to: apt.point)
        let brgTrue = ship.bearing(to: apt.point)
        let fieldElev = runways.elevations[apt.ident]
            ?? TerrainStore.shared.elevationMeters(lat: apt.lat, lon: apt.lon).map { Double($0) * 3.28084 }
            ?? localGroundFt
        let availFt = altFt - fieldElev
        let maxRange = Self.glideDistanceNM(aglFt: max(0, availFt), glideRatio: glideRatio, vgKt: vgKt,
                                            courseTrue: brgTrue, windFromTrue: windFromTrue, windKt: windKt)
        let marginFt: Double
        if availFt <= 0 || maxRange <= 0.1 {
            marginFt = availFt - (dist * 6076.12 / glideRatio)
        } else {
            marginFt = availFt * (1.0 - dist / maxRange)
        }

        let entry = book.entries[apt.ident]
        let radios = entry?.radios ?? []
        let towerRadio = radios.first { $0.code == "TWR" }
        let radio = towerRadio ?? radios.first { $0.code == "UNICOM" } ?? radios.first { $0.isVhfCom }
        let longest = entry?.runways.max(by: { $0.lengthFt < $1.lengthFt })
        let rwyLen = longest?.lengthFt ?? apt.runway ?? 0
        let rwyWid = longest?.widthFt ?? 75
        let rwyEnds = longest?.ends ?? ""
        let surface = longest?.surface ?? "Hard"
        let hard = !["turf", "grass", "dirt", "gravel", "water"].contains { surface.lowercased().contains($0) }
        let wind = Self.bestRunwayWind(ends: rwyEnds, windFromMag: windFromMag, windKt: windKt)

        return Candidate(
            id: apt.ident,
            airport: apt,
            airportName: entry?.name ?? apt.ident,
            distanceNM: dist,
            bearingMag: normalized(brgTrue - navigator.variation),
            fieldElevFt: fieldElev,
            marginFt: marginFt,
            runwayFt: rwyLen,
            runwayWidthFt: rwyWid,
            runwayEnds: rwyEnds,
            surface: surface,
            isHardSurface: hard,
            lighted: longest?.lighted ?? false,
            wind: wind,
            radio: radio,
            isTowered: towerRadio != nil
        )
    }

    private func score(_ c: Candidate) -> Double {
        var s = c.marginFt
        if c.isReachable { s += 2000 }
        if c.meetsMinAGL { s += 1500 }
        if c.isHardSurface { s += 400 }
        if c.isTowered { s += 250 }
        s += Double(min(c.runwayFt, 7000)) * 0.25
        if let w = c.wind, w.headwindKt > 0 { s += Double(w.headwindKt) * 15 }
        return s
    }

    private func updateAlerts() {
        guard isActive else { alertBanner = nil; return }
        guard let target = activeAirport, target.isReachable else {
            alertBanner = "NO REACHABLE AIRPORT"
            return
        }
        if target.distanceNM <= 2.0 {
            alertBanner = "APPROACHING AIRPORT"
            if !approachedAlerted {
                approachedAlerted = true
                CockpitAudio.shared.callSmartGlideApproachingAirport()
            }
        } else if !target.meetsMinAGL {
            alertBanner = "AIRPORT BELOW MIN AGL"
            if !belowMinAlerted {
                belowMinAlerted = true
                CockpitAudio.shared.callSmartGlideBelowMinAGL()
            }
        } else {
            alertBanner = nil
        }
    }

    /// Wind-compensated still-air glide range in nautical miles along `courseTrue`.
    nonisolated static func glideDistanceNM(aglFt: Double, glideRatio: Double, vgKt: Double,
                                            courseTrue: Double, windFromTrue: Double, windKt: Double) -> Double {
        guard aglFt > 0, glideRatio > 0, vgKt > 0 else { return 0 }
        let stillAirNM = (aglFt * glideRatio) / 6076.12
        let headwind = windKt * cos((windFromTrue - courseTrue).radians)
        let gs = max(25.0, vgKt - headwind)
        return stillAirNM * (gs / vgKt)
    }

    /// Evaluates both ends of a runway (e.g. "02/20") and returns the wind components for the headwind-favored end.
    nonisolated static func bestRunwayWind(ends: String, windFromMag: Double?, windKt: Double) -> RunwayWind? {
        let parts = ends.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { return nil }
        guard let windFromMag, windKt >= 1 else {
            return RunwayWind(favoredEnd: parts[0], headwindKt: 0, crosswindKt: 0, crosswindFromRight: false)
        }
        var best: RunwayWind?
        for end in parts {
            let digits = end.prefix { $0.isNumber }
            guard let num = Double(digits), num > 0 else { continue }
            let rwyHdg = num * 10.0
            let rel = (windFromMag - rwyHdg).radians
            let hw = Int((windKt * cos(rel)).rounded())
            let xwSigned = windKt * sin(rel)
            let candidate = RunwayWind(
                favoredEnd: end,
                headwindKt: hw,
                crosswindKt: Int(abs(xwSigned).rounded()),
                crosswindFromRight: xwSigned > 0
            )
            if best == nil || candidate.headwindKt > best!.headwindKt {
                best = candidate
            }
        }
        return best
    }
}
