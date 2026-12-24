import SwiftUI

/// Garmin G500 TXi / GTN Xi Relative Terrain & TAWS page,
/// backed by the shared Mapzen Terrarium elevation cache (`TerrainStore`).
struct TerrainView: View {
    @ObservedObject var navigator: Navigator
    let values: [DataRef: Double]
    let isLive: Bool

    @ObservedObject private var terrain = TerrainStore.shared
    @AppStorage("terrainRange") private var range = 20.0
    @AppStorage("terrainArc") private var arcMode = true

    @State private var raster: TerrainStore.TAWSRenderResult?
    @State private var lastRenderKey = ""

    private static let ranges: [Double] = [2, 5, 10, 20, 40, 80]
    private let magenta = Color(red: 1, green: 0.2, blue: 1)

    private var position: GeoPoint? { navigator.position }
    private var headingTrue: Double { values[.trueHeading] ?? 0 }
    private var headingMag: Double { values[.heading] ?? values[.magHeading] ?? 0 }
    private var aircraftAltFt: Double {
        values[.elevation].map { $0 * 3.28084 } ?? (values[.altitude] ?? 0)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black

                if let ship = position {
                    let anchorYFrac = arcMode ? 0.80 : 0.52
                    let size = geo.size
                    let anchor = CGPoint(x: size.width * 0.5, y: size.height * anchorYFrac)
                    let scale = min(size.width, size.height) * (arcMode ? 0.68 : 0.44) / range

                    // Off-main-thread TAWS relative elevation raster
                    if let uiImage = raster?.image {
                        let rasterSide = min(size.width, size.height) * (arcMode ? 1.36 : 0.88)
                        Image(uiImage: uiImage)
                            .interpolation(.medium)
                            .resizable()
                            .frame(width: rasterSide, height: rasterSide)
                            .position(x: anchor.x,
                                      y: anchor.y - rasterSide * (anchorYFrac - 0.5))
                            .clipped()
                    }

                    // Range rings, heading ticks, active flight plan, ownship
                    Canvas { ctx, sz in
                        let proj = Projection(middle: ship, anchor: anchor, scale: scale, rotation: headingTrue)
                        let outerR = scale * range
                        let innerR = outerR * 0.5

                        // Range arcs/circles
                        for r in [innerR, outerR] {
                            var ring = Path()
                            if arcMode {
                                ring.addArc(center: anchor, radius: r,
                                            startAngle: .degrees(-150), endAngle: .degrees(-30), clockwise: false)
                            } else {
                                ring.addEllipse(in: CGRect(x: anchor.x - r, y: anchor.y - r, width: r * 2, height: r * 2))
                            }
                            ctx.stroke(ring, with: .color(.white.opacity(0.65)),
                                       style: StrokeStyle(lineWidth: 1.2, dash: r == innerR ? [5, 5] : []))
                        }

                        // Range labels
                        ctx.draw(Text("\(Int(range)) NM").font(.system(size: 13, weight: .bold).monospacedDigit()).foregroundColor(.cyan),
                                 at: CGPoint(x: anchor.x - outerR * 0.52, y: anchor.y - outerR * 0.84))
                        ctx.draw(Text("\(Int(range / 2)) NM").font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundColor(.cyan),
                                 at: CGPoint(x: anchor.x - innerR * 0.52, y: anchor.y - innerR * 0.84))

                        // Heading label at top of ring
                        let hdgInt = Int(normalized(headingMag).rounded()) % 360
                        let hdgLabel = String(format: "%03d°", hdgInt == 0 ? 360 : hdgInt)
                        let hdgRect = CGRect(x: anchor.x - 32, y: anchor.y - outerR - 14, width: 64, height: 24)
                        ctx.fill(Path(hdgRect), with: .color(.black))
                        ctx.stroke(Path(hdgRect), with: .color(.white), lineWidth: 1)
                        ctx.draw(Text(hdgLabel).font(.system(size: 14, weight: .bold, design: .monospaced)).foregroundColor(.white),
                                 at: CGPoint(x: hdgRect.midX, y: hdgRect.midY))

                        // Flight plan overlay
                        if navigator.plan.count >= 2 {
                            for i in 1..<navigator.plan.count {
                                let a = proj.screen(navigator.plan[i - 1].point)
                                let b = proj.screen(navigator.plan[i].point)
                                var seg = Path()
                                seg.move(to: a); seg.addLine(to: b)
                                let isActive = navigator.active == i && navigator.offPlan == nil
                                ctx.stroke(seg, with: .color(isActive ? magenta : .white.opacity(0.75)),
                                           lineWidth: isActive ? 2.5 : 1.5)
                            }
                        }

                        // FAA Obstacle triangles (amber within 1000 ft, red within 100 ft / above)
                        for obs in ObstacleDatabase.Store.shared.database.nearby(ship, radiusNM: min(range, 20), minAGL: 300).prefix(30) {
                            let op = proj.screen(obs.point)
                            let relFt = obs.mslFt - aircraftAltFt
                            let col: Color = relFt >= -100 ? .red : relFt >= -1000 ? .yellow : .gray
                            var tri = Path()
                            tri.move(to: CGPoint(x: op.x, y: op.y - 6))
                            tri.addLine(to: CGPoint(x: op.x + 4, y: op.y + 4))
                            tri.addLine(to: CGPoint(x: op.x - 4, y: op.y + 4))
                            tri.closeSubpath()
                            ctx.stroke(tri, with: .color(col), lineWidth: 1.4)
                        }

                        // Ownship symbol
                        var own = Path()
                        own.move(to: CGPoint(x: anchor.x, y: anchor.y - 12))
                        own.addLine(to: CGPoint(x: anchor.x + 9, y: anchor.y + 8))
                        own.addLine(to: CGPoint(x: anchor.x, y: anchor.y + 3))
                        own.addLine(to: CGPoint(x: anchor.x - 9, y: anchor.y + 8))
                        own.closeSubpath()
                        ctx.fill(own, with: .color(.white))
                        ctx.stroke(own, with: .color(.black), lineWidth: 1)
                        _ = sz
                    }
                    .allowsHitTesting(false)

                    // Top-left status, TAWS legend, & alert banner
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text("TERRAIN · TAWS").font(.caption.bold()).foregroundStyle(.cyan)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Color.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 6))
                            if let r = raster, r.alert != .none {
                                Text(r.alert.rawValue)
                                    .font(.caption.bold())
                                    .foregroundStyle(r.alert == .warning ? .white : .black)
                                    .padding(.horizontal, 10).padding(.vertical, 4)
                                    .background(r.alert == .warning ? Color.red : Color.yellow, in: RoundedRectangle(cornerRadius: 6))
                            }
                            if terrain.isDownloading {
                                Text("Loading DEM…").font(.caption).foregroundStyle(.yellow)
                                    .padding(.horizontal, 6).padding(.vertical, 3)
                                    .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4))
                            }
                        }

                        // Garmin relative terrain altitude key
                        VStack(alignment: .leading, spacing: 3) {
                            legendRow(.red, "< 100 ft below / above")
                            legendRow(.yellow, "100 – 1,000 ft below")
                            legendRow(.green, "1,000 – 2,000 ft below")
                            if let maxFt = raster?.maxElevationFt, raster?.hasData == true {
                                Text("MAX IN VIEW: \(maxFt) FT").font(.system(size: 11, weight: .bold).monospacedDigit())
                                    .foregroundStyle(.white).padding(.top, 2)
                            }
                            Text("Cached DEM tiles: \(terrain.cachedTileCount)")
                                .font(.system(size: 10)).foregroundStyle(.gray)
                        }
                        .padding(6)
                        .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 6))

                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(10)

                    // Right-side controls (Arc/360, Pre-Cache FPL, Range Out/In)
                    VStack(alignment: .trailing, spacing: 6) {
                        controlKey(arcMode ? "120° ARC" : "360° VIEW") { arcMode.toggle() }
                        if !navigator.plan.isEmpty {
                            controlKey("Cache FPL") { terrain.precache(waypoints: navigator.plan) }
                        }
                        Spacer()
                        HStack(spacing: 6) {
                            controlKey("Out") { stepRange(1) }.frame(width: 68)
                            controlKey("In") { stepRange(-1) }.frame(width: 68)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .padding(10)
                } else {
                    Text("Waiting for aircraft GPS position…").foregroundStyle(.gray)
                }
            }
        }
        .onAppear { scheduleRender() }
        .onChange(of: terrain.revision) { _, _ in scheduleRender(force: true) }
        .onChange(of: range) { _, _ in scheduleRender(force: true) }
        .onChange(of: arcMode) { _, _ in scheduleRender(force: true) }
        .onChange(of: Int((values[.altitude] ?? 0) / 100)) { _, _ in scheduleRender() }
        .onChange(of: Int((values[.trueHeading] ?? 0) / 5)) { _, _ in scheduleRender() }
        .onChange(of: Int((values[.latitude] ?? 0) * 100)) { _, _ in scheduleRender() }
        .onChange(of: Int((values[.longitude] ?? 0) * 100)) { _, _ in scheduleRender() }
    }

    private func legendRow(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 12, height: 10)
            Text(label).font(.system(size: 11)).foregroundStyle(.white)
        }
    }

    private func controlKey(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                .padding(.horizontal, 10).frame(minWidth: 64, minHeight: 34)
                .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.gray.opacity(0.7), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func stepRange(_ dir: Int) {
        let idx = Self.ranges.firstIndex(of: range) ?? 3
        range = Self.ranges[min(max(idx + dir, 0), Self.ranges.count - 1)]
    }

    private func scheduleRender(force: Bool = false) {
        guard let ship = position else { return }
        terrain.ensureRegion(around: ship, radiusNM: max(30, range * 1.15))

        let key = "\(Int(ship.lat * 200))_\(Int(ship.lon * 200))_\(Int(aircraftAltFt / 50))_\(Int(headingTrue / 4))_\(Int(range))_\(arcMode)_\(terrain.revision)"
        guard force || key != lastRenderKey else { return }
        lastRenderKey = key

        let alt = aircraftAltFt
        let rng = range
        let rot = headingTrue
        let anchorY = arcMode ? 0.80 : 0.52
        Task.detached(priority: .userInitiated) {
            let res = TerrainStore.shared.renderTAWSRaster(
                center: ship, aircraftAltFt: alt, rangeNM: rng,
                rotationDegTrue: rot, anchorYFraction: anchorY,
                pixelSize: 180, overlayMode: false
            )
            await MainActor.run {
                self.raster = res
                if (self.values[.groundSpeed] ?? 0) > 40 {
                    if res.alert == .warning { CockpitAudio.shared.callTerrain(pullUp: true) }
                    else if res.alert == .caution { CockpitAudio.shared.callTerrain(pullUp: false) }
                }
            }
        }
    }
}
