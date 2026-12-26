import Foundation
import UIKit
import CoreGraphics
import simd

/// Shared, disk-cached elevation DEM tile store powered by free AWS Open Data Mapzen Terrarium tiles.
/// Feeds both the PFD Metal Synthetic Vision (SVT) 3D mesh and the MFD Relative Terrain / TAWS display.
final class TerrainStore: ObservableObject, @unchecked Sendable {
    static let shared = TerrainStore()

    struct TileKey: Hashable, Sendable {
        let z: Int
        let x: Int
        let y: Int
    }

    /// Bumped on the main actor whenever newly fetched/decoded tiles become available.
    @MainActor @Published private(set) var revision = 0
    @MainActor @Published private(set) var cachedTileCount = 0
    @MainActor @Published private(set) var isDownloading = false
    @MainActor @Published private(set) var lastError: String?

    private let zoom = 10 // ~150m/px, ~21 NM per tile, ~40 KB PNG
    private let lock = NSLock()
    private var tiles: [TileKey: [Float]] = [:]       // 256*256 meters MSL
    /// When each tile was last asked for, as a running number.
    private var lastUsed: [TileKey: UInt64] = [:]
    private var useCount: UInt64 = 0
    private var inFlight: Set<TileKey> = []
    /// Tiles being fetched that a display is waiting for, unlike those only saved for later.
    private var wanted: Set<TileKey> = []
    private static let memoryLimit = 80
    private var failedAt: [TileKey: Date] = [:]
    private let cacheDir: URL
    private let session: URLSession

    private init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        cacheDir = base.appendingPathComponent("Terrain", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: config)

        let existing = (try? FileManager.default.contentsOfDirectory(atPath: cacheDir.path).count) ?? 0
        Task { @MainActor in self.cachedTileCount = existing }
    }

    // MARK: - Tile Coordinates & Sampling

    nonisolated static func tileXY(lat: Double, lon: Double, z: Int) -> (x: Int, y: Int, fx: Double, fy: Double) {
        let clampedLat = max(-85.0511, min(85.0511, lat))
        let n = Double(1 << z)
        let xFloat = (lon + 180.0) / 360.0 * n
        let latRad = clampedLat * .pi / 180.0
        let yFloat = (1.0 - log(tan(latRad) + 1.0 / cos(latRad)) / .pi) * 0.5 * n
        let tx = max(0, min((1 << z) - 1, Int(floor(xFloat))))
        let ty = max(0, min((1 << z) - 1, Int(floor(yFloat))))
        return (tx, ty, xFloat - Double(tx), yFloat - Double(ty))
    }

    /// Ensures tiles within `radiusNM` of `center` are loaded from disk or fetched asynchronously.
    func ensureRegion(around center: GeoPoint, radiusNM: Double = 32) {
        // More than fits in memory would push out tiles that are on screen, and load them again for ever.
        let middle = Self.tileXY(lat: center.lat, lon: center.lon, z: zoom)
        let keys = region(around: center, radiusNM: radiusNM).sorted {
            abs($0.x - middle.x) + abs($0.y - middle.y) < abs($1.x - middle.x) + abs($1.y - middle.y)
        }
        for key in keys.prefix(Self.memoryLimit - 16) { requestTile(key, keep: true) }
    }

    private func region(around center: GeoPoint, radiusNM: Double) -> [TileKey] {
        let dLat = radiusNM / 60.0
        let dLon = dLat / max(cos(center.lat.radians), 0.25)
        let nw = Self.tileXY(lat: center.lat + dLat, lon: center.lon - dLon, z: zoom)
        let se = Self.tileXY(lat: center.lat - dLat, lon: center.lon + dLon, z: zoom)
        let minX = min(nw.x, se.x), maxX = max(nw.x, se.x)
        let minY = min(nw.y, se.y), maxY = max(nw.y, se.y)

        return (minX...maxX).flatMap { x in (minY...maxY).map { TileKey(z: zoom, x: x, y: $0) } }
    }

    /// Saves the terrain along a route on disk. Memory only holds what is near the aircraft.
    func precache(waypoints: [Waypoint]) {
        guard !waypoints.isEmpty else { return }
        var keys: Set<TileKey> = []
        for wp in waypoints {
            keys.formUnion(region(around: wp.point, radiusNM: 22))
        }
        if waypoints.count >= 2 {
            for i in 1..<waypoints.count {
                let a = waypoints[i - 1].point, b = waypoints[i].point
                let dist = a.distance(to: b)
                let steps = max(1, min(20, Int(dist / 25)))
                for s in 1..<steps {
                    let t = Double(s) / Double(steps)
                    let mid = GeoPoint(lat: a.lat + (b.lat - a.lat) * t,
                                       lon: a.lon + (b.lon - a.lon) * t)
                    keys.formUnion(region(around: mid, radiusNM: 20))
                }
            }
        }
        for key in keys { requestTile(key, keep: false) }
    }

    /// Acquires `lock` once to return a copy-on-write snapshot of all currently loaded elevation tiles.
    func snapshotTiles() -> [TileKey: [Float]] {
        lock.withLock { tiles }
    }

    /// Bilinearly interpolated elevation in meters MSL from a pre-snapshotted tile map (lock-free).
    nonisolated private static func sample(lat: Double, lon: Double, zoom: Int, tiles: [TileKey: [Float]]) -> Double? {
        let coord = tileXY(lat: lat, lon: lon, z: zoom)
        let key = TileKey(z: zoom, x: coord.x, y: coord.y)
        guard let grid = tiles[key], grid.count == 65536 else { return nil }

        let px = max(0.0, min(255.0, coord.fx * 255.0))
        let py = max(0.0, min(255.0, coord.fy * 255.0))
        let x0 = Int(px), y0 = Int(py)
        let x1 = min(255, x0 + 1), y1 = min(255, y0 + 1)
        let tx = Double(px - Double(x0)), ty = Double(py - Double(y0))

        let e00 = Double(grid[y0 * 256 + x0])
        let e10 = Double(grid[y0 * 256 + x1])
        let e01 = Double(grid[y1 * 256 + x0])
        let e11 = Double(grid[y1 * 256 + x1])
        let top = e00 + (e10 - e00) * tx
        let bot = e01 + (e11 - e01) * tx
        return top + (bot - top) * ty
    }

    /// Lock-free elevation lookup against a snapshot returned by `snapshotTiles()`.
    func elevationMeters(lat: Double, lon: Double, in snapshot: [TileKey: [Float]]) -> Float? {
        Self.sample(lat: lat, lon: lon, zoom: zoom, tiles: snapshot).map(Float.init)
    }

    /// Bilinearly interpolated elevation in meters MSL, or nil if the tile isn't loaded yet.
    func elevationMeters(lat: Double, lon: Double) -> Float? {
        let coord = Self.tileXY(lat: lat, lon: lon, z: zoom)
        let key = TileKey(z: zoom, x: coord.x, y: coord.y)
        let grid = lock.withLock { tiles[key] }
        guard let grid, grid.count == 65536 else { return nil }

        let px = max(0.0, min(255.0, coord.fx * 255.0))
        let py = max(0.0, min(255.0, coord.fy * 255.0))
        let x0 = Int(px), y0 = Int(py)
        let x1 = min(255, x0 + 1), y1 = min(255, y0 + 1)
        let tx = Float(px - Double(x0)), ty = Float(py - Double(y0))

        let e00 = grid[y0 * 256 + x0]
        let e10 = grid[y0 * 256 + x1]
        let e01 = grid[y1 * 256 + x0]
        let e11 = grid[y1 * 256 + x1]
        let top = e00 + (e10 - e00) * tx
        let bot = e01 + (e11 - e01) * tx
        return top + (bot - top) * ty
    }

    /// Clears backoff for previously failed tiles and retries downloading them immediately.
    func retryFailedTiles() {
        let keys: [TileKey] = lock.withLock {
            let failed = Array(failedAt.keys)
            failedAt.removeAll()
            return failed
        }
        Task { @MainActor in self.lastError = nil }
        for key in keys {
            requestTile(key, keep: true)
        }
    }

    // MARK: - Async Fetch & Decode

    private func requestTile(_ key: TileKey, keep: Bool) {
        lock.lock()
        if keep {
            useCount += 1
            lastUsed[key] = useCount
            if tiles[key] == nil { wanted.insert(key) }
        }
        if tiles[key] != nil || inFlight.contains(key) {
            lock.unlock()
            return
        }
        if let failed = failedAt[key], Date().timeIntervalSince(failed) < 30 {
            lock.unlock()
            return
        }
        inFlight.insert(key)
        lock.unlock()

        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            let fileURL = self.cacheDir.appendingPathComponent("\(key.z)_\(key.x)_\(key.y).png")
            var pngData = try? Data(contentsOf: fileURL)
            var downloaded = false
            var fetchError: String?

            if pngData == nil {
                await MainActor.run { self.isDownloading = true }
                if let url = URL(string: "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/\(key.z)/\(key.x)/\(key.y).png") {
                    do {
                        let (data, resp) = try await self.session.data(from: url)
                        if let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                            pngData = data
                            downloaded = true
                            try? data.write(to: fileURL, options: .atomic)
                        } else if let http = resp as? HTTPURLResponse {
                            fetchError = "DEM HTTP \(http.statusCode)"
                        } else {
                            fetchError = "DEM download failed"
                        }
                    } catch {
                        fetchError = "DEM offline"
                    }
                }
            }

            let wasDownloaded = downloaded
            if pngData != nil, !self.lock.withLock({ self.wanted.contains(key) }) {
                // On disk now, which is all a precache needs.
                let stillBusy = self.lock.withLock { () -> Bool in
                    self.inFlight.remove(key)
                    return !self.inFlight.isEmpty
                }
                await MainActor.run {
                    if wasDownloaded { self.cachedTileCount += 1 }
                    self.isDownloading = stillBusy
                }
                return
            }
            if let pngData, let grid = Self.decodeTerrariumPNG(pngData) {
                let (stillBusy, hasFailures) = self.lock.withLock { () -> (Bool, Bool) in
                    self.tiles[key] = grid
                    self.inFlight.remove(key)
                    self.wanted.remove(key)
                    self.failedAt.removeValue(forKey: key)
                    // Keep memory bounded (~64 tiles ≈ 16 MB): drop those not asked for the longest.
                    if self.tiles.count > Self.memoryLimit {
                        let oldest = self.tiles.keys.sorted { self.lastUsed[$0, default: 0] < self.lastUsed[$1, default: 0] }
                        for old in oldest.prefix(self.tiles.count - (Self.memoryLimit - 16)) {
                            self.tiles[old] = nil
                            self.lastUsed[old] = nil
                        }
                    }
                    return (!self.inFlight.isEmpty, !self.failedAt.isEmpty)
                }
                await MainActor.run {
                    self.revision &+= 1
                    if wasDownloaded { self.cachedTileCount += 1 }
                    if !hasFailures { self.lastError = nil }
                    self.isDownloading = stillBusy
                }
            } else {
                let errMsg = fetchError ?? "DEM decode failed"
                let stillBusy = self.lock.withLock { () -> Bool in
                    self.inFlight.remove(key)
                    self.wanted.remove(key)
                    self.failedAt[key] = Date()
                    return !self.inFlight.isEmpty
                }
                await MainActor.run {
                    self.lastError = errMsg
                    self.isDownloading = stillBusy
                }
            }
        }
    }

    /// Bit-exact Mapzen Terrarium PNG decoder: elev_m = (R * 256 + G + B / 256) - 32768.
    nonisolated private static func decodeTerrariumPNG(_ data: Data) -> [Float]? {
        guard let provider = CGDataProvider(data: data as CFData),
              let cg = CGImage(pngDataProviderSource: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              cg.width == 256, cg.height == 256 else { return nil }

        // Fast exact path: only read raw pixels directly when guaranteed RGB/RGBA byte order.
        let byteOrderOK = cg.byteOrderInfo == .orderDefault || cg.byteOrderInfo == .order32Big
        let alphaOrderOK = cg.alphaInfo == .none || cg.alphaInfo == .noneSkipLast
            || cg.alphaInfo == .last || cg.alphaInfo == .premultipliedLast
        if byteOrderOK, alphaOrderOK,
           cg.bitsPerComponent == 8, (cg.bitsPerPixel == 24 || cg.bitsPerPixel == 32),
           let rawCF = cg.dataProvider?.data,
           let ptr = CFDataGetBytePtr(rawCF) {
            let bpp = cg.bitsPerPixel / 8
            let rowBytes = cg.bytesPerRow
            let totalBytes = CFDataGetLength(rawCF)
            if totalBytes >= rowBytes * 256 {
                var out = [Float](repeating: 0, count: 65536)
                for y in 0..<256 {
                    let row = y * rowBytes
                    let dst = y * 256
                    for x in 0..<256 {
                        let off = row + x * bpp
                        let r = Float(ptr[off])
                        let g = Float(ptr[off + 1])
                        let b = Float(ptr[off + 2])
                        out[dst + x] = (r * 256.0 + g + b / 256.0) - 32768.0
                    }
                }
                return out
            }
        }

        // Fallback: render into unpremultiplied RGBA using the image's own color space.
        var rgba = [UInt8](repeating: 0, count: 256 * 256 * 4)
        let cs = cg.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &rgba, width: 256, height: 256,
                                  bitsPerComponent: 8, bytesPerRow: 256 * 4,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 256, height: 256))
        var out = [Float](repeating: 0, count: 65536)
        for i in 0..<65536 {
            let off = i * 4
            out[i] = (Float(rgba[off]) * 256.0 + Float(rgba[off + 1]) + Float(rgba[off + 2]) / 256.0) - 32768.0
        }
        return out
    }

    // MARK: - 3D SVT Mesh Generation (Off-Main-Thread)

    struct SVTVertex {
        var position: SIMD3<Float> // East (m), Up (m MSL), North (m) relative to mesh anchor
        var normal: SIMD3<Float>
    }

    struct SVTMeshData: Sendable {
        let anchor: GeoPoint
        let vertices: [SVTVertex]
        let indices: [UInt32]
        let hasRealTerrain: Bool
    }

    /// Builds a nonlinear ENU terrain grid centered at `anchor` (dense near the aircraft/runway,
    /// stretching smoothly out to ~28 NM horizon with ~10,000 vertices).
    func buildSVTMesh(anchor: GeoPoint, gridCount: Int = 104, radiusNM: Double = 28.0) -> SVTMeshData {
        let maxMeters = radiusNM * 1852.0
        let metersPerDegLat = 111_320.0
        let metersPerDegLon = max(1000.0, 111_320.0 * cos(anchor.lat.radians))

        // Nonlinear coordinate distribution: ~145 m triangles near runway/aircraft, smoothly stretching to 28 NM.
        var coords = [Double](repeating: 0, count: gridCount)
        let half = Double(gridCount - 1) * 0.5
        for i in 0..<gridCount {
            let u = (Double(i) - half) / half // -1 ... +1
            let shaped = u * (0.14 + 0.86 * u * u)
            coords[i] = shaped * maxMeters
        }

        let tileSnapshot = snapshotTiles()
        var heights = [Float](repeating: .nan, count: gridCount * gridCount)
        var anyReal = false
        var sumReal: Double = 0
        var countReal = 0

        for row in 0..<gridCount {
            let northM = coords[row]
            let lat = anchor.lat + northM / metersPerDegLat
            let base = row * gridCount
            for col in 0..<gridCount {
                let eastM = coords[col]
                let lon = anchor.lon + eastM / metersPerDegLon
                if let h = Self.sample(lat: lat, lon: lon, zoom: zoom, tiles: tileSnapshot) {
                    heights[base + col] = Float(h)
                    anyReal = true
                    sumReal += h
                    countReal += 1
                }
            }
        }

        // Fill missing/still-downloading tiles with local anchor or mean ground elevation
        // (never 0 m sea level) so unloaded tiles don't render as a vertical blue water wall.
        let fallbackElev: Float = {
            if let anchorElev = Self.sample(lat: anchor.lat, lon: anchor.lon, zoom: zoom, tiles: tileSnapshot) {
                return max(5.0, Float(anchorElev))
            }
            if countReal > 0 {
                return max(5.0, Float(sumReal / Double(countReal)))
            }
            return 0
        }()
        for i in heights.indices where heights[i].isNaN {
            heights[i] = fallbackElev
        }

        // Compute smooth surface normals for crisp directional hill-shading.
        var vertices = [SVTVertex]()
        vertices.reserveCapacity(gridCount * gridCount)
        for row in 0..<gridCount {
            let northM = Float(coords[row])
            let rPrev = max(0, row - 1)
            let rNext = min(gridCount - 1, row + 1)
            let dNorth = max(1.0, Float(coords[rNext] - coords[rPrev]))
            for col in 0..<gridCount {
                let eastM = Float(coords[col])
                let cPrev = max(0, col - 1)
                let cNext = min(gridCount - 1, col + 1)
                let dEast = max(1.0, Float(coords[cNext] - coords[cPrev]))

                let h = heights[row * gridCount + col]
                let dhEast = (heights[row * gridCount + cNext] - heights[row * gridCount + cPrev]) / dEast
                let dhNorth = (heights[rNext * gridCount + col] - heights[rPrev * gridCount + col]) / dNorth
                let n = simd_normalize(SIMD3<Float>(-dhEast, 1.0, -dhNorth))
                vertices.append(SVTVertex(position: SIMD3<Float>(eastM, h, northM), normal: n))
            }
        }

        var indices = [UInt32]()
        indices.reserveCapacity((gridCount - 1) * (gridCount - 1) * 6)
        for row in 0..<(gridCount - 1) {
            for col in 0..<(gridCount - 1) {
                let a = UInt32(row * gridCount + col)
                let b = a + 1
                let c = a + UInt32(gridCount)
                let d = c + 1
                indices.append(a); indices.append(c); indices.append(b)
                indices.append(b); indices.append(c); indices.append(d)
            }
        }

        return SVTMeshData(anchor: anchor, vertices: vertices, indices: indices, hasRealTerrain: anyReal)
    }

    // MARK: - 2D Garmin TAWS Relative Terrain Raster (for MFD Terrain Page & Map Overlay)

    enum TAWSAlert: String, Sendable {
        case none = ""
        case caution = "TERRAIN"
        case warning = "PULL UP"
    }

    struct TAWSRenderResult: Sendable {
        let image: UIImage?
        let maxElevationFt: Int
        let alert: TAWSAlert
        let hasData: Bool
    }

    /// Renders a Garmin-style relative-altitude terrain raster around `center` for the MFD.
    /// - `overlayMode`: when true, >2000 ft below aircraft is transparent so it layers over MFDMap.
    func renderTAWSRaster(center: GeoPoint, aircraftAltFt: Double, rangeNM: Double,
                          rotationDegTrue: Double, anchorYFraction: Double,
                          pixelSize: Int = 180, overlayMode: Bool = false) -> TAWSRenderResult {
        var rgba = [UInt8](repeating: 0, count: pixelSize * pixelSize * 4)
        let halfW = Double(pixelSize) * 0.5
        let anchorY = Double(pixelSize) * anchorYFraction
        let pxPerNM = Double(pixelSize) * 0.5 / max(rangeNM, 1.0)
        let rotRad = rotationDegTrue.radians
        let cosR = cos(rotRad), sinR = sin(rotRad)
        let cosLat = max(cos(center.lat.radians), 0.2)

        let tileSnapshot = snapshotTiles()
        var maxElevFt = -1000.0
        var hasData = false
        var alert = TAWSAlert.none

        for py in 0..<pixelSize {
            let yNM = (anchorY - Double(py)) / pxPerNM
            for px in 0..<pixelSize {
                let xNM = (Double(px) - halfW) / pxPerNM
                let eastNM = xNM * cosR + yNM * sinR
                let northNM = yNM * cosR - xNM * sinR
                let lat = center.lat + northNM / 60.0
                let lon = center.lon + eastNM / (60.0 * cosLat)

                guard let elevM = Self.sample(lat: lat, lon: lon, zoom: zoom, tiles: tileSnapshot) else { continue }
                hasData = true
                let elevFt = elevM * 3.28084
                if elevFt > maxElevFt { maxElevFt = elevFt }

                let relFt = elevFt - aircraftAltFt // positive = above aircraft
                // Check forward-cone TAWS alert (ahead of nose within 3 NM)
                if yNM > 0 && yNM < 3.5 && abs(xNM) < 1.2 {
                    if relFt >= -100 { alert = .warning }
                    else if relFt >= -500 && alert == .none { alert = .caution }
                }

                let idx = (py * pixelSize + px) * 4
                let isWater = elevM <= 0.4
                let checker = ((px + py) & 1) == 0

                if relFt >= -100 {
                    // RED: within 100 ft below or above aircraft (Garmin TAWS warning)
                    rgba[idx] = 225; rgba[idx + 1] = 28; rgba[idx + 2] = 28
                    rgba[idx + 3] = overlayMode ? 175 : 235
                } else if relFt >= -1000 {
                    // AMBER / YELLOW: 100 to 1,000 ft below aircraft (Garmin TAWS caution)
                    let bright: UInt8 = checker ? 235 : 190
                    rgba[idx] = bright; rgba[idx + 1] = UInt8(Double(bright) * 0.78); rgba[idx + 2] = 10
                    rgba[idx + 3] = overlayMode ? 155 : 225
                } else if relFt >= -2000 {
                    // GREEN: 1,000 to 2,000 ft below aircraft
                    rgba[idx] = 28; rgba[idx + 1] = checker ? 135 : 105; rgba[idx + 2] = 42
                    rgba[idx + 3] = overlayMode ? 105 : 195
                } else if !overlayMode {
                    if isWater {
                        rgba[idx] = 8; rgba[idx + 1] = 24; rgba[idx + 2] = 52; rgba[idx + 3] = 255
                    } else {
                        // >2,000 ft below: Garmin black with subtle contour hint
                        let shade = UInt8(max(8, min(36, Int(elevFt / 350))))
                        rgba[idx] = shade / 2; rgba[idx + 1] = shade; rgba[idx + 2] = shade / 2; rgba[idx + 3] = 255
                    }
                }
            }
        }

        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &rgba, width: pixelSize, height: pixelSize,
                                  bitsPerComponent: 8, bytesPerRow: pixelSize * 4,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let cg = ctx.makeImage() else {
            return TAWSRenderResult(image: nil, maxElevationFt: Int(max(0, maxElevFt)), alert: alert, hasData: hasData)
        }
        return TAWSRenderResult(image: UIImage(cgImage: cg), maxElevationFt: Int(max(0, maxElevFt)),
                                alert: alert, hasData: hasData)
    }
}
