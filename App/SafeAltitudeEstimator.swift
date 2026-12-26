import Foundation

/// Estimated Minimum Vectoring Altitude (MVA) derived from terrain DEM tiles and FAA DOF obstacles.
/// Always labeled as an estimate; when terrain tiles are missing, `estimatedMvaFt` is `nil` so
/// ATC never vectors below published altitudes (Spec 2.4, FAA JO 7110.65BB 5-6-1, 14 CFR Part 95).
struct SafeAltitudeEstimate: Codable, Equatable, Sendable {
    let estimatedMvaFt: Int?
    let isMountainous: Bool
    let requiredClearanceFt: Int
    let maxTerrainFt: Int?
    let maxObstacleFt: Int?
    let label: String
    let terrainDataAvailable: Bool
}

enum SafeAltitudeEstimator {
    /// Estimates a Minimum Vectoring Altitude around `position` and along `headingTrue` (up to `lookaheadNm`)
    /// with 1,000 ft clearance in non-mountainous areas and 2,000 ft in 14 CFR Part 95 Subpart B
    /// Designated Mountainous Areas, rounded up to the next 100 ft.
    ///
    /// Returns `estimatedMvaFt = nil` if ANY sampled terrain point has missing elevation data,
    /// ensuring partial tile caches can never under-report terrain height.
    static func estimate(
        at position: GeoPoint,
        headingTrue: Double,
        radiusNm: Double = 3.5,
        lookaheadNm: Double = 6.0,
        obstacles: ObstacleDatabase = .empty,
        elevationFtProvider: ((GeoPoint) -> Double?)? = nil
    ) -> SafeAltitudeEstimate {
        let provider: (GeoPoint) -> Double? = elevationFtProvider ?? { pt in
            TerrainStore.shared.elevationMeters(lat: pt.lat, lon: pt.lon).map { Double($0) * 3.28084 }
        }
        let obsDB = obstacles

        let samplePoints = corridorSamplePoints(at: position, headingTrue: headingTrue, radiusNm: radiusNm, lookaheadNm: lookaheadNm)
        let mountainous = samplePoints.contains { isDesignatedMountainous($0) }
        let clearanceFt = mountainous ? 2000 : 1000

        var maxTerrain: Double = -.infinity
        var missingAnyTile = false
        for pt in samplePoints {
            if let elev = provider(pt) {
                if elev > maxTerrain { maxTerrain = elev }
            } else {
                missingAnyTile = true
                break
            }
        }

        // Check FAA Digital Obstacle File (DOF) around aircraft and mid-corridor
        let aheadMid = position.moved(lookaheadNm * 0.5, course: headingTrue)
        let searchRadius = max(radiusNm + 1.0, lookaheadNm * 0.65)
        let nearbyObs = obsDB.nearby(position, radiusNM: radiusNm + 1.5, minAGL: 100)
            + obsDB.nearby(aheadMid, radiusNM: searchRadius, minAGL: 100)
        let maxObsMsl = nearbyObs.map(\.mslFt).max()

        guard !missingAnyTile, maxTerrain.isFinite else {
            return SafeAltitudeEstimate(
                estimatedMvaFt: nil,
                isMountainous: mountainous,
                requiredClearanceFt: clearanceFt,
                maxTerrainFt: nil,
                maxObstacleFt: maxObsMsl.map { Int($0.rounded()) },
                label: "Estimated MVA (terrain unavailable)",
                terrainDataAvailable: false
            )
        }

        let highestObstruction = max(maxTerrain, maxObsMsl ?? maxTerrain)
        let rawMva = highestObstruction + Double(clearanceFt)
        let roundedMva = Int(ceil(rawMva / 100.0)) * 100

        return SafeAltitudeEstimate(
            estimatedMvaFt: roundedMva,
            isMountainous: mountainous,
            requiredClearanceFt: clearanceFt,
            maxTerrainFt: Int(maxTerrain.rounded()),
            maxObstacleFt: maxObsMsl.map { Int($0.rounded()) },
            label: "Estimated MVA (\(mountainous ? "Mountainous +2000 ft" : "+1000 ft"))",
            terrainDataAvailable: true
        )
    }

    /// Generates sample points covering a ring around the aircraft plus a corridor ahead along track.
    static func corridorSamplePoints(
        at position: GeoPoint,
        headingTrue: Double,
        radiusNm: Double,
        lookaheadNm: Double
    ) -> [GeoPoint] {
        var pts: [GeoPoint] = [position]
        // 8-point ring at radiusNm and half-radius around aircraft
        for deg in stride(from: 0.0, to: 360.0, by: 45.0) {
            pts.append(position.moved(radiusNm, course: deg))
            pts.append(position.moved(radiusNm * 0.5, course: deg))
        }
        // Corridor ahead along headingTrue (centerline + left/right flanks)
        let leftPerp = normalized(headingTrue - 90.0)
        let rightPerp = normalized(headingTrue + 90.0)
        for dist in stride(from: 2.0, through: lookaheadNm, by: 2.0) {
            let center = position.moved(dist, course: headingTrue)
            pts.append(center)
            pts.append(center.moved(radiusNm * 0.75, course: leftPerp))
            pts.append(center.moved(radiusNm * 0.75, course: rightPerp))
        }
        return pts
    }

    // MARK: - 14 CFR Part 95 Subpart B Designated Mountainous Areas (§ 95.13)

    /// Returns true if `point` lies inside a US Designated Mountainous Area per 14 CFR Part 95 Subpart B
    /// (requiring 2,000 ft IFR obstacle clearance instead of 1,000 ft).
    static func isDesignatedMountainous(_ point: GeoPoint) -> Bool {
        // Hawaii & Puerto Rico designated mountainous regions
        if (18.8...22.5).contains(point.lat) && (-160.5 ... -154.5).contains(point.lon) { return true }
        if (17.9...18.6).contains(point.lat) && (-67.3 ... -65.5).contains(point.lon) { return true }
        // Alaska (majority of mainland & Aleutians per 14 CFR 95.15)
        if point.lat >= 54.0 && (-172.0 ... -130.0).contains(point.lon) { return true }
        // Western US & Eastern US (Appalachian) designated mountainous areas (14 CFR 95.13)
        return contains(point: point, polygon: westernUSMountainous)
            || contains(point: point, polygon: easternUSMountainous)
    }

    /// 14 CFR § 95.13 Western United States Designated Mountainous Area (Rockies, Sierra, Cascades, Basin/Range).
    private static let westernUSMountainous: [(Double, Double)] = [
        (49.0, -124.8), (49.0, -110.0), (45.0, -104.5), (43.0, -103.5),
        (41.0, -104.5), (37.0, -104.0), (35.0, -105.0), (32.0, -104.5),
        (31.3, -108.5), (31.3, -111.0), (32.5, -114.8), (32.5, -117.2),
        (34.5, -120.7), (38.0, -123.0), (42.0, -124.5), (46.2, -124.1)
    ]

    /// 14 CFR § 95.13 Eastern United States Designated Mountainous Area (Appalachians / Blue Ridge / Adirondacks / White Mtns).
    private static let easternUSMountainous: [(Double, Double)] = [
        (47.3, -69.5), (45.2, -67.8), (44.0, -70.5), (42.8, -72.5),
        (41.4, -74.0), (40.5, -75.8), (39.5, -77.3), (38.0, -78.5),
        (36.0, -80.8), (34.4, -83.8), (34.4, -85.5), (35.8, -84.5),
        (37.2, -83.2), (38.5, -82.0), (40.5, -80.2), (42.3, -78.8),
        (44.2, -75.5), (45.0, -73.5)
    ]

    private static func contains(point: GeoPoint, polygon: [(Double, Double)]) -> Bool {
        guard polygon.count >= 3 else { return false }
        var inside = false
        let x = point.lon
        let y = point.lat
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let yi = polygon[i].0, xi = polygon[i].1
            let yj = polygon[j].0, xj = polygon[j].1
            let intersect = ((yi > y) != (yj > y)) &&
                (x < (xj - xi) * (y - yi) / ((yj - yi) == 0 ? 1e-9 : (yj - yi)) + xi)
            if intersect { inside.toggle() }
            j = i
        }
        return inside
    }
}
