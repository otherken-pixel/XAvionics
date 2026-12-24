import Foundation
import SwiftUI

/// Garmin Smart Glide computer for the Cirrus SR22 G1 (Vg = 88 kt, ~9.6:1 best glide ratio).
/// Computes wind-adjusted glide range ring and ranks reachable airports by excess arrival margin.
@MainActor
final class SmartGlide: ObservableObject {
    static let shared = SmartGlide()

    struct Candidate: Identifiable {
        let id: String
        let airport: Waypoint
        let distanceNM: Double
        let bearingMag: Double
        let fieldElevFt: Double
        let marginFt: Double      // estimated arrival altitude AGL above airport
        let runwayFt: Int
        let radio: AirportBook.Radio?
    }

    @Published var isActive = false
    @Published private(set) var bestAirport: Candidate?
    @Published private(set) var candidates: [Candidate] = []
    @Published private(set) var ringPoints: [GeoPoint] = []

    /// Active aircraft profile best-glide constants (defaults to SR22 G1: 88 kt, 9.6:1).
    private var vgKt: Double { Double(AircraftProfile.current.vg) }
    private var glideRatio: Double { AircraftProfile.current.glideRatio }

    private init() {}

    func toggle(navigator: Navigator, book: AirportBook, runways: RunwayDatabase,
                values: [DataRef: Double], set: (DataRef, Double) -> Void) {
        isActive.toggle()
        if isActive {
            update(navigator: navigator, book: book, runways: runways, values: values)
            if let best = bestAirport {
                navigator.directTo(best.airport)
                if let radio = best.radio {
                    set(.com1Standby, Double(radio.khz))
                }
            }
        } else {
            bestAirport = nil
            candidates = []
            ringPoints = []
        }
    }

    func update(navigator: Navigator, book: AirportBook, runways: RunwayDatabase, values: [DataRef: Double]) {
        guard isActive, let ship = navigator.position else { return }
        let altFt = values[.elevation].map { $0 * 3.28084 } ?? (values[.altitude] ?? 0)
        let windFromTrue = normalized((values[.windFrom] ?? 0) + navigator.variation)
        let windKt = values[.windSpeed] ?? 0
        let localGroundFt = TerrainStore.shared.elevationMeters(lat: ship.lat, lon: ship.lon).map { Double($0) * 3.28084 }
            ?? (altFt - (values[.radioAltitude] ?? 1000))
        let aglFt = max(0, altFt - localGroundFt)

        // Build 36-point wind-compensated glide range ring around ownship
        var ring: [GeoPoint] = []
        for deg in stride(from: 0.0, to: 360.0, by: 10.0) {
            let maxNM = glideDistanceNM(aglFt: aglFt, courseTrue: deg, windFromTrue: windFromTrue, windKt: windKt)
            ring.append(ship.moved(max(0.2, maxNM), course: deg))
        }
        ringPoints = ring

        // Rank nearby airports within 40 NM
        let nearby = navigator.database.nearby(ship, radius: 40)
            .filter { $0.type == "A" && ($0.runway ?? 0) >= 2000 }
        var ranked: [Candidate] = []
        for apt in nearby {
            let dist = ship.distance(to: apt.point)
            let brgTrue = ship.bearing(to: apt.point)
            let fieldElev = runways.elevations[apt.ident]
                ?? TerrainStore.shared.elevationMeters(lat: apt.lat, lon: apt.lon).map { Double($0) * 3.28084 }
                ?? localGroundFt
            let availFt = altFt - fieldElev
            guard availFt > 200 else { continue }
            let maxRange = glideDistanceNM(aglFt: availFt, courseTrue: brgTrue, windFromTrue: windFromTrue, windKt: windKt)
            guard maxRange > 0.1 else { continue }
            let marginFt = availFt * (1.0 - dist / maxRange)
            if marginFt >= -300 {
                let radios = book.entries[apt.ident]?.radios ?? []
                let radio = radios.first { $0.code == "TWR" } ?? radios.first { $0.code == "UNICOM" } ?? radios.first
                ranked.append(Candidate(
                    id: apt.ident,
                    airport: apt,
                    distanceNM: dist,
                    bearingMag: normalized(brgTrue - navigator.variation),
                    fieldElevFt: fieldElev,
                    marginFt: marginFt,
                    runwayFt: apt.runway ?? 0,
                    radio: radio
                ))
            }
        }
        // Prefer reachable airports with >= 500 ft pattern margin and longer runways
        ranked.sort { lhs, rhs in
            let lScore = lhs.marginFt + Double(min(lhs.runwayFt, 6000)) * 0.25
            let rScore = rhs.marginFt + Double(min(rhs.runwayFt, 6000)) * 0.25
            return lScore > rScore
        }
        candidates = Array(ranked.prefix(5))
        bestAirport = candidates.first
    }

    private func glideDistanceNM(aglFt: Double, courseTrue: Double, windFromTrue: Double, windKt: Double) -> Double {
        guard aglFt > 0 else { return 0 }
        let stillAirNM = (aglFt * glideRatio) / 6076.12
        let headwind = windKt * cos((windFromTrue - courseTrue).radians)
        let gs = max(25.0, vgKt - headwind)
        return stillAirNM * (gs / vgKt)
    }
}
