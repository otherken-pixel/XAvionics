import Foundation
import UIKit
import SwiftUI

/// Live aviation weather overlay engine (zero API keys):
/// 1. CONUS NEXRAD precipitation radar tiles (Iowa Environmental Mesonet / NOAA N0Q, refreshed every 5 min)
/// 2. Live AviationWeather.gov METAR flight-category dots (VFR / MVFR / IFR / LIFR)
@MainActor
final class WeatherOverlayStore: ObservableObject {
    static let shared = WeatherOverlayStore()

    struct RadarTile {
        let key: String
        let image: UIImage
        let nw: GeoPoint
        let se: GeoPoint
        let fetchedAt: Date
    }

    struct MetarStation: Identifiable, Sendable {
        let id: String       // ICAO ident
        let point: GeoPoint
        let category: String // VFR, MVFR, IFR, LIFR
        let raw: String

        var color: Color {
            switch category.uppercased() {
            case "VFR": return Color(red: 0.16, green: 0.88, blue: 0.36)
            case "MVFR": return Color(red: 0.20, green: 0.56, blue: 1.0)
            case "IFR": return Color(red: 0.96, green: 0.22, blue: 0.22)
            case "LIFR": return Color(red: 1.0, green: 0.24, blue: 0.94)
            default: return .gray
            }
        }
    }

    @Published private(set) var radarRevision = 0
    @Published private(set) var lastRadarUpdate: Date?
    @Published private(set) var metars: [MetarStation] = []
    @Published private(set) var radarError: String?
    @Published private(set) var metarError: String?

    private let radarZoom = 6
    private var radarTiles: [String: RadarTile] = [:]
    private var radarInFlight: Set<String> = []
    private var radarFailures: [String: (count: Int, at: Date)] = [:]
    private var radarLastUsed: [String: Date] = [:]
    private var lastMetarCenter: GeoPoint?
    private var lastMetarFetch: Date = .distantPast
    private var metarInFlight = false

    private init() {}

    // MARK: - NEXRAD Radar Tiles (NOAA / IEM N0Q)

    func radarAgeText() -> String {
        guard let t = lastRadarUpdate else { return "NEXRAD …" }
        let mins = max(0, Int(Date().timeIntervalSince(t) / 60))
        return "NEXRAD \(mins)m"
    }

    func retryWeather(around center: GeoPoint, rangeNM: Double) {
        radarFailures.removeAll()
        lastMetarFetch = .distantPast
        radarError = nil
        metarError = nil
        _ = activeRadarTiles(around: center, rangeNM: rangeNM)
        ensureMetars(around: center, rangeNM: rangeNM)
    }

    func activeRadarTiles(around center: GeoPoint, rangeNM: Double) -> [RadarTile] {
        let spanNM = max(40, min(360, rangeNM * 1.4))
        let dLat = spanNM / 60.0
        let dLon = dLat / max(cos(center.lat.radians), 0.25)
        let nw = TerrainStore.tileXY(lat: center.lat + dLat, lon: center.lon - dLon, z: radarZoom)
        let se = TerrainStore.tileXY(lat: center.lat - dLat, lon: center.lon + dLon, z: radarZoom)
        let minX = min(nw.x, se.x), maxX = max(nw.x, se.x)
        let minY = min(nw.y, se.y), maxY = max(nw.y, se.y)

        var ready: [RadarTile] = []
        let now = Date()
        for x in minX...maxX {
            for y in minY...maxY {
                let key = "\(radarZoom)_\(x)_\(y)"
                if let cached = radarTiles[key] {
                    let age = now.timeIntervalSince(cached.fetchedAt)
                    // Old weather that looks current is worse than none.
                    if age < 1200 { ready.append(cached) }
                    radarLastUsed[key] = now
                    if age > 300 {
                        fetchRadarTile(x: x, y: y, key: key)
                    }
                } else {
                    fetchRadarTile(x: x, y: y, key: key)
                }
            }
        }
        return ready
    }

    private func fetchRadarTile(x: Int, y: Int, key: String) {
        guard !radarInFlight.contains(key) else { return }
        // The map asks again on every redraw: wait 15 s after a failure, then twice as long, up to 5 min.
        if let failure = radarFailures[key],
           Date().timeIntervalSince(failure.at) < min(300, 15 * pow(2, Double(failure.count - 1))) { return }
        radarInFlight.insert(key)
        let z = radarZoom
        let urlStr = "https://mesonet.agron.iastate.edu/cache/tile.py/1.0.0/nexrad-n0q-900913/\(z)/\(x)/\(y).png"
        guard let url = URL(string: urlStr) else { radarInFlight.remove(key); return }

        Task.detached(priority: .utility) { [weak self] in
            var decoded: UIImage?
            var failureReason: String?
            do {
                let (data, resp) = try await URLSession.shared.data(from: url)
                let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
                if status == 200 {
                    if let img = UIImage(data: data) {
                        decoded = img
                    } else {
                        failureReason = "NEXRAD image decode failed"
                    }
                } else {
                    failureReason = "NEXRAD HTTP \(status)"
                }
            } catch {
                failureReason = "NEXRAD network error"
            }
            let finalImage = decoded
            let finalError = failureReason
            let bounds = Self.tileBounds(x: x, y: y, z: z)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.radarInFlight.remove(key)
                if let img = finalImage {
                    self.radarFailures[key] = nil
                    self.radarError = nil
                    self.radarLastUsed[key] = Date()
                    self.radarTiles[key] = RadarTile(key: key, image: img, nw: bounds.nw, se: bounds.se, fetchedAt: Date())
                    self.lastRadarUpdate = Date()
                    self.radarRevision &+= 1
                    self.trimRadarTiles()
                } else {
                    let count = (self.radarFailures[key]?.count ?? 0) + 1
                    self.radarFailures[key] = (count, Date())
                    self.radarError = finalError ?? "NEXRAD unavailable"
                    if count == 1 { Log.data.notice("Radar tile \(key, privacy: .public) failed") }
                }
            }
        }
    }

    /// Keeps the 48 tiles shown last.
    private func trimRadarTiles() {
        guard radarTiles.count > 48 else { return }
        let old = radarTiles.keys.sorted { (radarLastUsed[$0] ?? .distantPast) < (radarLastUsed[$1] ?? .distantPast) }
        for key in old.prefix(radarTiles.count - 48) {
            radarTiles[key] = nil
            radarLastUsed[key] = nil
        }
    }

    nonisolated private static func tileBounds(x: Int, y: Int, z: Int) -> (nw: GeoPoint, se: GeoPoint) {
        let n = Double(1 << z)
        func latFromY(_ ty: Int) -> Double {
            let rad = atan(sinh(.pi * (1.0 - 2.0 * Double(ty) / n)))
            return rad * 180.0 / .pi
        }
        let lonW = Double(x) / n * 360.0 - 180.0
        let lonE = Double(x + 1) / n * 360.0 - 180.0
        return (GeoPoint(lat: latFromY(y), lon: lonW), GeoPoint(lat: latFromY(y + 1), lon: lonE))
    }

    // MARK: - Live AviationWeather.gov METAR Flight Category Dots

    func ensureMetars(around center: GeoPoint, rangeNM: Double) {
        guard !metarInFlight else { return }
        let movedFar = lastMetarCenter.map { $0.distance(to: center) > 35 } ?? true
        let stale = Date().timeIntervalSince(lastMetarFetch) > 240
        guard movedFar || stale else { return }

        metarInFlight = true
        lastMetarCenter = center
        lastMetarFetch = Date()

        let span = max(1.2, min(4.5, rangeNM / 45.0))
        let minLat = center.lat - span, maxLat = center.lat + span
        let minLon = center.lon - span * 1.25, maxLon = center.lon + span * 1.25
        let urlStr = String(format: "https://aviationweather.gov/api/data/metar?bbox=%.2f,%.2f,%.2f,%.2f&format=json",
                            minLat, minLon, maxLat, maxLon)
        guard let url = URL(string: urlStr) else { metarInFlight = false; return }

        Task.detached(priority: .utility) { [weak self] in
            var parsed: [MetarStation] = []
            var failureReason: String?
            do {
                let (data, resp) = try await URLSession.shared.data(from: url)
                let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
                if status == 200 {
                    if let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                        for item in arr {
                            guard let id = item["icaoId"] as? String,
                                  let lat = item["lat"] as? Double,
                                  let lon = item["lon"] as? Double else { continue }
                            let cat = (item["fltCat"] as? String) ?? Self.inferCategory(item: item)
                            let raw = (item["rawOb"] as? String) ?? ""
                            parsed.append(MetarStation(id: id, point: GeoPoint(lat: lat, lon: lon), category: cat, raw: raw))
                        }
                    } else {
                        failureReason = "METAR parse error"
                    }
                } else {
                    failureReason = "METAR HTTP \(status)"
                }
            } catch {
                failureReason = "METAR network error"
            }
            let result = parsed
            let finalError = failureReason
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.metarInFlight = false
                if let finalError {
                    self.metarError = finalError
                } else {
                    self.metarError = nil
                    if !result.isEmpty { self.metars = result }
                }
            }
        }
    }

    nonisolated private static func inferCategory(item: [String: Any]) -> String {
        let vis: Double = {
            if let v = item["visib"] as? Double { return v }
            if let s = item["visib"] as? String {
                return Double(s.replacingOccurrences(of: "+", with: "")) ?? 10
            }
            return 10
        }()
        var ceilFt = 99999
        if let clouds = item["clouds"] as? [[String: Any]] {
            for c in clouds {
                let cover = (c["cover"] as? String) ?? ""
                if cover == "BKN" || cover == "OVC" || cover == "OVX", let base = c["base"] as? Int {
                    ceilFt = min(ceilFt, base)
                }
            }
        }
        if vis < 1 || ceilFt < 500 { return "LIFR" }
        if vis < 3 || ceilFt < 1000 { return "IFR" }
        if vis <= 5 || ceilFt <= 3000 { return "MVFR" }
        return "VFR"
    }
}
