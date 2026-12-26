import SwiftUI

private let pCyan = Color(red: 0, green: 0.90, blue: 1)
private let pMagenta = Color(red: 1, green: 0.24, blue: 0.94)
private let pGreen = Color(red: 0.18, green: 0.90, blue: 0.42)
private let pAmber = Color(red: 1.0, green: 0.78, blue: 0.0)

/// Garmin 7"-style Portrait-Native G500 TXi Primary Flight Display (620 x 860 internal canvas).
/// Designed for the left half of iPhone Duo's vertical hinge split (443 x 626 pt, 99% fill)
/// and for 50/50 iOS 27 Split View alongside ForeFlight or a second XAVIONICS window.
struct PortraitPFDView: View {
    @ObservedObject var navigator: Navigator
    var gfc: GFC500Status = GFC500Status()
    var toggleESP: (() -> Void)? = nil
    let apDisconnected: Date?
    let values: [DataRef: Double]
    let isLive: Bool
    var traffic: [Int: Target] = [:]
    let set: (DataRef, Double) -> Void

    @AppStorage(SettingKey.vr) private var vr = 70
    @AppStorage(SettingKey.vx) private var vx = 78
    @AppStorage(SettingKey.vy) private var vy = 101
    @AppStorage(SettingKey.vg) private var vg = 88
    @AppStorage(SettingKey.vref) private var vref = 80
    @AppStorage(SettingKey.minimums) private var minimums = 0
    @AppStorage(SettingKey.minimumsRA) private var minimumsRA = false
    @AppStorage(SettingKey.pfdSkyPointer) private var skyPointer = true
    @AppStorage(SettingKey.pfdTwoCueFD) private var twoCueFD = false
    @AppStorage(SettingKey.pfdHsiArc) private var hsiArc = false
    @AppStorage(SettingKey.pfdBaroHpa) private var baroHpa = false
    @AppStorage(SettingKey.pfdBaroPreset) private var baroPreset = 29.92
    @AppStorage("pfdReversionary") private var reversionary = false
    @AppStorage(SettingKey.displayBrightness) private var brightness = 1.0
    @AppStorage(SettingKey.pfdSvtEnabled) private var svtEnabled = true
    @AppStorage(SettingKey.pfdSvtRunways) private var svtRunways = true
    @AppStorage(SettingKey.pfdSvtTaws) private var svtTaws = true
    @AppStorage(SettingKey.pfdSvtFpm) private var svtFpm = true
    @AppStorage(SettingKey.pfdSvt60Fps) private var svt60Fps = false

    @ObservedObject private var terrain = TerrainStore.shared
    @State private var runways = RunwayDatabase.empty
    @EnvironmentObject private var alerts: AuralAlerts

    private enum PadKind: Equatable { case hdg, crs, alt, baro, min }
    @State private var keypad: PadKind?
    @State private var keypadText = ""
    @State private var showMenu = false

    private static let canvasSize = CGSize(width: 620, height: 772)
    private static let attHeight: Double = 468
    private static let attCenter = CGPoint(x: 310, y: 224)
    private static let pxPerDeg: Double = 8.4

    private var svtCamera: SVTCamera? {
        guard svtEnabled, isLive, (values[.failAhars] ?? 0) < 6,
              let lat = values[.latitude], let lon = values[.longitude],
              let pitch = values[.pitch], let roll = values[.roll] else { return nil }
        let trueHdg = values[.trueHeading]
            ?? (values[.heading].map { normalized($0 + navigator.variation) })
            ?? 0
        let pos = GeoPoint(lat: lat, lon: lon)
        var altM = values[.elevation] ?? ((values[.altitude] ?? 0) * 0.3048)
        let minEyeOffsetM = 2.4
        if let raFt = values[.radioAltitude], raFt < 20.0 {
            altM += max(0, minEyeOffsetM - raFt * 0.3048)
        }
        if let nearRwy = runways.nearby(pos, radiusNM: 2.0).first {
            let rwyEyeM = nearRwy.elevationFt * 0.3048 + minEyeOffsetM
            if altM < rwyEyeM { altM = rwyEyeM }
        }
        if let groundM = terrain.elevationMeters(lat: lat, lon: lon) {
            let minEyeM = Double(groundM) + 2.6
            if altM < minEyeM { altM = minEyeM }
        }
        return SVTCamera(position: pos,
                         altitudeMeters: altM,
                         trueHeading: trueHdg,
                         pitch: pitch,
                         roll: roll,
                         viewportWidth: Self.canvasSize.width,
                         viewportHeight: Self.attHeight,
                         viewportCenter: Self.attCenter,
                         pixelsPerDegree: Self.pxPerDeg)
    }

    private var svtAGLFeet: Double {
        if let ra = values[.radioAltitude] { return ra }
        let altM = values[.elevation] ?? ((values[.altitude] ?? 0) * 0.3048)
        if let lat = values[.latitude], let lon = values[.longitude],
           let groundM = terrain.elevationMeters(lat: lat, lon: lon) {
            return max(0, (altM - Double(groundM)) * 3.28084)
        }
        return 500
    }

    private var sourceIndex: Int { Int(values[.source] ?? 2) }
    private var gpsLOI: Bool { sourceIndex == 2 && (values[.gpsFailure] ?? 0) >= 6 }
    private var sourceColor: Color { sourceIndex == 2 ? pMagenta : pGreen }
    private var sourceName: String { sourceIndex == 2 ? "GPS" : (sourceIndex == 1 ? "NAV2" : "NAV1") }
    private var effectiveMinimums: Int { AuralAlerts.effectiveMinimums(navigator) }
    private var isMinimumsTempComped: Bool {
        minimums > 0 && !minimumsRA && navigator.tempCompEnabled && (navigator.destTempC ?? 15) < 0
    }
    private var localizerTuned: Bool {
        guard let source = values[.source], Int(source) != 2,
              let khz = values[Int(source) == 1 ? .nav2Active : .nav1Active] else { return false }
        return khz < 11200 && (Int(khz) / 10) % 2 == 1
    }

    private var displayedCourse: Double? {
        if sourceIndex == 2 {
            return navigator.obsCourse ?? navigator.guidance?.course ?? values[.course]
        }
        return values[.course]
    }

    var body: some View {
        ZStack {
            Color.black
            VStack(spacing: 0) {
                GeometryReader { geo in
                    let scale = min(geo.size.width / Self.canvasSize.width,
                                    geo.size.height / Self.canvasSize.height)
                    let origin = CGPoint(x: (geo.size.width - Self.canvasSize.width * scale) / 2,
                                         y: (geo.size.height - Self.canvasSize.height * scale) / 2)
                    ZStack(alignment: .topLeading) {
                        if let cam = svtCamera {
                            SVTMetalView(camera: cam, tawsEnabled: svtTaws, aglFeet: svtAGLFeet,
                                         terrainRevision: terrain.revision,
                                         preferredFPS: svt60Fps ? 60 : 30)
                                .frame(width: Self.canvasSize.width * scale,
                                       height: Self.attHeight * scale)
                                .offset(x: origin.x, y: origin.y)
                                .allowsHitTesting(false)
                        }
                        TimelineView(.periodic(from: .now, by: 0.2)) { timeline in
                            Canvas { ctx, _ in
                                ctx.translateBy(x: origin.x, y: origin.y)
                                ctx.scaleBy(x: scale, y: scale)
                                ctx.clip(to: Path(CGRect(origin: .zero, size: Self.canvasSize)))
                                drawCanvas(ctx, now: timeline.date)
                            }
                            .accessibilityElement()
                            .accessibilityLabel("Primary flight display")
                            .accessibilityValue(PanelDescription.flight(values, isLive: isLive))
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { loc in
                        let pt = CGPoint(x: (loc.x - origin.x) / scale, y: (loc.y - origin.y) / scale)
                        handleCanvasTap(pt)
                    }
                }

                softkeyDock
            }

            if reversionary {
                reversionaryStrip
            }

            if showMenu {
                pfdMenuOverlay
            }

            if let activePad = keypad {
                keypadOverlay(activePad)
            }
        }
        .overlay { Color.black.opacity(max(0, 1.0 - brightness) * 0.7).allowsHitTesting(false) }
        .defersSystemGestures(on: .bottom)
        .onAppear { alerts.visiblePFDs += 1 }
        .onDisappear { alerts.visiblePFDs -= 1 }
        .task {
            if runways.byAirport.isEmpty {
                runways = await NavLibrary.runways()
            }
        }
    }

    // MARK: - Touch-First Garmin Softkey Dock

    private var softkeyDock: some View {
        HStack(spacing: 4) {
            dockKey("HDG", values[.headingBug].map(degStr) ?? "---", accent: pCyan) {
                openPad(.hdg)
            } onLongPress: {
                if let h = values[.heading] { set(.headingBug, h.rounded()); CockpitHaptics.modeEngage() }
            }
            dockKey("CRS", displayedCourse.map(degStr) ?? "---", accent: sourceColor) {
                openPad(.crs)
            }
            dockKey("ALT", values[.selectedAltitude].map { "\(Int($0))" } ?? "----", accent: pCyan) {
                openPad(.alt)
            } onLongPress: {
                if let a = values[.altitude] {
                    set(.selectedAltitude, (a / 100).rounded() * 100)
                    CockpitHaptics.modeEngage()
                }
            }
            dockKey("BARO", baroLabel, accent: pCyan) {
                openPad(.baro)
            } onLongPress: {
                toggleStdBaro()
                CockpitHaptics.modeEngage()
            }
            dockKey("CDI", sourceName, accent: sourceColor) {
                guard let s = values[.source] else { return }
                set(.source, Double((Int(s) + 1) % 3))
                CockpitHaptics.modeEngage()
            }
            dockKey(navigator.suspended ? "SUSP" : "OBS",
                    navigator.suspended ? "UNSP" : (navigator.obsCourse != nil ? "ON" : "OFF"),
                    accent: navigator.obsCourse != nil || navigator.suspended ? pGreen : .white) {
                if navigator.suspended { navigator.unsuspend() } else { navigator.toggleOBS() }
                CockpitHaptics.softkeyTap()
            }
            dockKey("HSI", hsiArc ? "ARC" : "360°", accent: pCyan) {
                hsiArc.toggle()
                CockpitHaptics.softkeyTap()
            }
            dockKey("PFD", "MENU", accent: showMenu ? pCyan : .white) {
                showMenu.toggle()
                CockpitHaptics.softkeyTap()
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 5)
        .background(Color(white: 0.09))
    }

    private func dockKey(_ title: String, _ value: String, accent: Color,
                         action: @escaping () -> Void,
                         onLongPress: (() -> Void)? = nil) -> some View {
        VStack(spacing: 1) {
            Text(title).font(.system(size: 9, weight: .bold)).foregroundStyle(.gray)
            Text(value).font(.system(size: 12, weight: .bold).monospacedDigit())
                .foregroundStyle(accent).lineLimit(1).minimumScaleFactor(0.55)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.32), lineWidth: 1) }
        .contentShape(Rectangle())
        .onTapGesture {
            CockpitHaptics.softkeyTap()
            action()
        }
        .onLongPressGesture(minimumDuration: 0.45) {
            onLongPress?()
        }
    }

    private var baroLabel: String {
        guard let b = values[.baro] else { return "--.--" }
        return baroHpa ? String(format: "%.0f", b * 33.8639) : String(format: "%.2f", b)
    }

    private func toggleStdBaro() {
        let cur = values[.baro] ?? 29.92
        if abs(cur - 29.92) < 0.005 {
            set(.baro, baroPreset)
        } else {
            baroPreset = cur
            set(.baro, 29.92)
        }
    }

    private func openPad(_ kind: PadKind) {
        keypad = kind
        keypadText = ""
    }

    private func handleCanvasTap(_ pt: CGPoint) {
        if CGRect(x: 492, y: 46, width: 122, height: 42).contains(pt) {
            openPad(.alt); CockpitHaptics.softkeyTap()
        } else if CGRect(x: 492, y: 400, width: 122, height: 40).contains(pt) {
            openPad(.baro); CockpitHaptics.softkeyTap()
        } else if CGRect(x: 8, y: 426, width: 92, height: 36).contains(pt) {
            openPad(.min); CockpitHaptics.softkeyTap()
        } else if CGRect(x: 16, y: 482, width: 112, height: 48).contains(pt) {
            openPad(.hdg); CockpitHaptics.softkeyTap()
        } else if CGRect(x: 492, y: 482, width: 112, height: 48).contains(pt) {
            openPad(.crs); CockpitHaptics.softkeyTap()
        } else if CGRect(x: 200, y: 500, width: 220, height: 220).contains(pt) {
            hsiArc.toggle(); CockpitHaptics.softkeyTap()
        }
    }

    // MARK: - Portrait PFD Drawing

    private func drawCanvas(_ ctx: GraphicsContext, now: Date) {
        let cam = svtCamera
        if cam == nil {
            fill(ctx, CGRect(origin: .zero, size: Self.canvasSize), .black)
        } else {
            fill(ctx, CGRect(x: 0, y: Self.attHeight, width: Self.canvasSize.width,
                             height: Self.canvasSize.height - Self.attHeight), .black)
        }

        guard isLive else {
            fill(ctx, CGRect(origin: .zero, size: Self.canvasSize), .black)
            line(ctx, CGPoint(x: 40, y: 40), CGPoint(x: 580, y: 730), width: 5, color: .red)
            line(ctx, CGPoint(x: 40, y: 730), CGPoint(x: 580, y: 40), width: 5, color: .red)
            badge(ctx, "NO DATA FROM X-PLANE", at: CGPoint(x: 310, y: 386), bg: .red, fg: .white, size: 20)
            return
        }

        var attCtx = ctx
        attCtx.clip(to: Path(CGRect(x: 0, y: 0, width: Self.canvasSize.width, height: Self.attHeight)))
        drawAttitude(attCtx, svt: cam)
        drawFMA(attCtx, now: now)
        drawAirspeedTape(attCtx)
        drawAltitudeTape(attCtx)
        drawMinimums(attCtx)
        drawActiveLegBanner(attCtx)

        // Divider line between attitude and HSI
        line(ctx, CGPoint(x: 0, y: Self.attHeight), CGPoint(x: Self.canvasSize.width, y: Self.attHeight),
             width: 2, color: Color(white: 0.25))
        drawHSI(ctx)
    }

    private func drawAttitude(_ ctx: GraphicsContext, svt cam: SVTCamera?) {
        let center = Self.attCenter
        let aharsFailed = (values[.failAhars] ?? 0) >= 6
        guard !aharsFailed, let pitch = values[.pitch], let roll = values[.roll] else {
            fill(ctx, CGRect(x: 0, y: 0, width: Self.canvasSize.width, height: Self.attHeight), Color(white: 0.1))
            line(ctx, CGPoint(x: 120, y: 80), CGPoint(x: 500, y: 380), width: 4, color: .red)
            line(ctx, CGPoint(x: 120, y: 380), CGPoint(x: 500, y: 80), width: 4, color: .red)
            badge(ctx, "ATTITUDE FAIL", at: center, bg: .red, fg: .white, size: 18)
            return
        }

        var world = ctx
        world.translateBy(x: center.x, y: center.y)
        world.rotate(by: .degrees(-roll))

        var ladder = world
        ladder.translateBy(x: 0, y: pitch * Self.pxPerDeg)

        if let cam {
            if svtRunways {
                let destApt = UserDefaults.standard.string(forKey: SettingKey.destination) ?? navigator.planAirports.last ?? ""
                SVTRunwayRenderer.draw(
                    ctx,
                    cam: cam,
                    runways: runways,
                    activeAirports: Set(navigator.planAirports),
                    destAirport: destApt,
                    aglFeet: svtAGLFeet,
                    clipRect: CGRect(x: 0, y: 0, width: Self.canvasSize.width, height: Self.attHeight)
                )
            }
            var zeroLine = Path()
            zeroLine.move(to: CGPoint(x: -800, y: 0))
            zeroLine.addLine(to: CGPoint(x: 800, y: 0))
            ladder.stroke(zeroLine, with: .color(.white.opacity(0.85)),
                          style: StrokeStyle(lineWidth: 1.5, dash: [12, 8]))
        } else {
            fill(ladder, CGRect(x: -1200, y: -1200, width: 2400, height: 1200),
                 Color(red: 0.11, green: 0.27, blue: 0.72))
            fill(ladder, CGRect(x: -1200, y: 0, width: 2400, height: 1200),
                 Color(red: 0.45, green: 0.28, blue: 0.12))
            line(ladder, CGPoint(x: -1200, y: 0), CGPoint(x: 1200, y: 0), width: 2)
        }

        // Pitch ladder ticks
        var marks = ladder
        marks.clip(to: Path(CGRect(x: -115, y: -pitch * Self.pxPerDeg - 110, width: 230, height: 220)))
        for tenth in -24...24 where tenth != 0 {
            let deg = Double(tenth) * 2.5
            let y = -deg * Self.pxPerDeg
            let half: Double = tenth % 4 == 0 ? 52 : (tenth % 2 == 0 ? 28 : 14)
            line(marks, CGPoint(x: -half, y: y), CGPoint(x: half, y: y), width: 2)
            if tenth % 2 == 0 {
                let num = "\(Int(abs(deg)))"
                drawText(marks, num, at: CGPoint(x: -half - 16, y: y), size: 15)
                drawText(marks, num, at: CGPoint(x: half + 16, y: y), size: 15)
            }
        }

        // Bank scale arc + sky/ground pointer
        var fixed = ctx
        fixed.translateBy(x: center.x, y: center.y)
        let scaleCtx = skyPointer ? fixed : world
        let ptrCtx = skyPointer ? world : fixed

        var arc = Path()
        arc.addArc(center: .zero, radius: 126, startAngle: .degrees(-150), endAngle: .degrees(-30), clockwise: false)
        scaleCtx.stroke(arc, with: .color(.white), lineWidth: 1.5)
        for angle in [-60.0, -45, -30, -20, -10, 0, 10, 20, 30, 45, 60] {
            var tick = scaleCtx
            tick.rotate(by: .degrees(angle))
            if angle == 0 {
                tri(tick, CGPoint(x: 0, y: -126), CGPoint(x: -7, y: -138), CGPoint(x: 7, y: -138), .white)
            } else {
                let len: Double = angle.truncatingRemainder(dividingBy: 30) == 0 ? 15 : 8
                line(tick, CGPoint(x: 0, y: -126), CGPoint(x: 0, y: -126 - len), width: 2)
            }
        }
        tri(ptrCtx, CGPoint(x: 0, y: -124), CGPoint(x: -8, y: -112), CGPoint(x: 8, y: -112), .white)
        if let slip = values[.slip] {
            let offset = max(-18, min(18, -slip * 2.5))
            fill(ptrCtx, CGRect(x: offset - 8, y: -109, width: 16, height: 5), .white)
        }

        // Conformal Flight Path Marker (FPM)
        if svtFpm, let cam, (values[.groundSpeed] ?? 0) > 35,
           let trk = values[.groundTrack], let vs = values[.verticalSpeed], let gs = values[.groundSpeed] {
            let fpaDeg = atan2(vs, max(gs * 101.2686, 1.0)) * 180.0 / .pi
            if let pt = cam.projectDirection(trueBearing: normalized(trk + navigator.variation),
                                             elevationDeg: fpaDeg),
               pt.x > 120, pt.x < 500, pt.y > 70, pt.y < Self.attHeight - 40 {
                let r: CGFloat = 10
                ctx.stroke(Path(ellipseIn: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)),
                           with: .color(pGreen), lineWidth: 2.2)
                line(ctx, CGPoint(x: pt.x - r - 12, y: pt.y), CGPoint(x: pt.x - r, y: pt.y), width: 2.2, color: pGreen)
                line(ctx, CGPoint(x: pt.x + r, y: pt.y), CGPoint(x: pt.x + r + 12, y: pt.y), width: 2.2, color: pGreen)
                line(ctx, CGPoint(x: pt.x, y: pt.y - r), CGPoint(x: pt.x, y: pt.y - r - 8), width: 2.2, color: pGreen)
            }
        }

        // Flight Director (1-cue V-bar or 2-cue cross)
        if (values[.director] ?? 0) >= 1, let fdPitch = values[.directorPitch], let fdRoll = values[.directorRoll] {
            let dy = -(fdPitch - pitch) * Self.pxPerDeg
            if twoCueFD {
                let dx = max(-80, min(80, (fdRoll - roll) * 2.2))
                line(fixed, CGPoint(x: -55, y: dy), CGPoint(x: 55, y: dy), width: 3.5, color: pMagenta)
                line(fixed, CGPoint(x: dx, y: -55), CGPoint(x: dx, y: 55), width: 3.5, color: pMagenta)
            } else {
                var fd = fixed
                fd.translateBy(x: 0, y: dy)
                fd.rotate(by: .degrees(fdRoll - roll))
                var vbar = Path()
                vbar.addLines([CGPoint(x: -74, y: 24), CGPoint(x: 0, y: 0), CGPoint(x: 74, y: 24),
                               CGPoint(x: 62, y: 31), CGPoint(x: 0, y: 10), CGPoint(x: -62, y: 31)])
                vbar.closeSubpath()
                fd.fill(vbar, with: .color(pMagenta))
                fd.stroke(vbar, with: .color(.black), lineWidth: 1)
            }
        }

        // Aircraft Reference Symbol (yellow delta)
        tri(fixed, CGPoint(x: 0, y: 0), CGPoint(x: -56, y: 20), CGPoint(x: -36, y: 20), .yellow)
        tri(fixed, CGPoint(x: 0, y: 0), CGPoint(x: 56, y: 20), CGPoint(x: 36, y: 20), .yellow)
        fill(fixed, CGRect(x: -88, y: -3, width: 30, height: 6), .yellow)
        fill(fixed, CGRect(x: 58, y: -3, width: 30, height: 6), .yellow)
    }

    private func drawFMA(_ ctx: GraphicsContext, now: Date) {
        fill(ctx, CGRect(x: 0, y: 0, width: Self.canvasSize.width, height: 46), .black.opacity(0.9))
        line(ctx, CGPoint(x: 0, y: 46), CGPoint(x: Self.canvasSize.width, y: 46), width: 1, color: Color(white: 0.3))

        let flashPhase = Int(now.timeIntervalSinceReferenceDate * 4) % 2 == 0
        let gps = sourceIndex == 2
        let radio = localizerTuned ? "LOC" : "VOR"
        let togaLabel = (values[.groundSpeed] ?? 0) < 35 ? "TO" : "GA"
        let latChoices: [(DataRef, String)] = [
            (.togaStatus, togaLabel),
            (.backCourseMode, "BC"),
            (.approachMode, gps ? "GPS" : localizerTuned ? "LOC" : "VAPP"),
            (.gpsMode, "GPS"),
            (.navMode, gps ? "GPS" : radio),
            (.headingMode, gfc.trackMode ? "TRK" : "HDG"),
            (.rollMode, "ROL"),
        ]

        // Lateral active
        let lat: String? = {
            if gfc.lvlActive { return "LVL" }
            if Int(values[.togaStatus] ?? 0) == 2 { return togaLabel }
            if gfc.trackMode && Int(values[.headingMode] ?? 0) == 2 { return "TRK" }
            return latChoices.first { Int(values[$0.0] ?? 0) == 2 }?.1
        }()
        if let lat {
            drawText(ctx, lat, at: CGPoint(x: 82, y: 15), size: 19, color: pGreen)
        }
        if let armedLat = latChoices.first(where: { Int(values[$0.0] ?? 0) == 1 })?.1 {
            drawText(ctx, armedLat, at: CGPoint(x: 82, y: 35), size: 12, color: .white)
        }

        // Center AP / YD / FD / PFT / PFT FAIL scoreboard
        let apOn = (values[.autopilot] ?? 0) >= 1
        let ydOn = (values[.yawDamper] ?? 0) >= 1
        let servoFail = (values[.failServo] ?? 0) >= 6
        if servoFail {
            if (values[.director] ?? 0) >= 1 {
                let apRect = CGRect(x: 218, y: 8, width: 42, height: 28)
                fill(ctx, apRect, pAmber)
                drawText(ctx, "AP", at: CGPoint(x: apRect.midX, y: apRect.midY), size: 18, color: .black)
                line(ctx, CGPoint(x: apRect.minX, y: apRect.minY), CGPoint(x: apRect.maxX, y: apRect.maxY), width: 2.5, color: .red)
                line(ctx, CGPoint(x: apRect.minX, y: apRect.maxY), CGPoint(x: apRect.maxX, y: apRect.minY), width: 2.5, color: .red)
            } else {
                badge(ctx, "AFCS", at: CGPoint(x: 254, y: 22), bg: .red, fg: .white, size: 16)
            }
        } else if gfc.pftActive {
            let pftRect = CGRect(x: 224, y: 8, width: 60, height: 28)
            fill(ctx, pftRect, .black)
            ctx.stroke(Path(pftRect), with: .color(.white), lineWidth: 1.5)
            drawText(ctx, "PFT", at: CGPoint(x: pftRect.midX, y: pftRect.midY), size: 17, color: .white)
        } else if gfc.pftFailed {
            let apRect = CGRect(x: 218, y: 8, width: 42, height: 28)
            fill(ctx, apRect, pAmber)
            drawText(ctx, "AP", at: CGPoint(x: apRect.midX, y: apRect.midY), size: 18, color: .black)
            line(ctx, CGPoint(x: apRect.minX, y: apRect.minY), CGPoint(x: apRect.maxX, y: apRect.maxY), width: 2.5, color: .red)
            line(ctx, CGPoint(x: apRect.minX, y: apRect.maxY), CGPoint(x: apRect.maxX, y: apRect.minY), width: 2.5, color: .red)
        } else {
            let apDisc = gfc.apDisconnected ?? apDisconnected
            if let off = apDisc, now.timeIntervalSince(off) < 5 {
                if flashPhase {
                    badge(ctx, "AP", at: CGPoint(x: 238, y: 22),
                          bg: gfc.apAbnormalDisconnect ? .red : .yellow,
                          fg: gfc.apAbnormalDisconnect ? .white : .black, size: 18)
                }
            } else if apOn {
                drawText(ctx, "AP", at: CGPoint(x: 238, y: 22), size: 19, color: pGreen)
            } else if (values[.director] ?? 0) >= 1 {
                drawText(ctx, "FD", at: CGPoint(x: 238, y: 22), size: 19, color: pGreen)
            }

            if let ydOff = gfc.ydDisconnected, now.timeIntervalSince(ydOff) < 5 {
                if flashPhase {
                    badge(ctx, "YD", at: CGPoint(x: 288, y: 22),
                          bg: gfc.ydAbnormalDisconnect ? .red : .yellow,
                          fg: gfc.ydAbnormalDisconnect ? .white : .black, size: 17)
                }
            } else if ydOn {
                drawText(ctx, "YD", at: CGPoint(x: 288, y: 22), size: 18, color: pGreen)
            }
        }

        if apOn && gfc.minSpdActive {
            badge(ctx, "MINSPD", at: CGPoint(x: 356, y: 22), bg: .yellow, fg: .black, size: 12)
        } else if apOn && gfc.maxSpdActive {
            badge(ctx, "MAXSPD", at: CGPoint(x: 356, y: 22), bg: .yellow, fg: .black, size: 12)
        } else if gfc.espActiveReason != nil {
            badge(ctx, "ESP", at: CGPoint(x: 352, y: 22), bg: pAmber, fg: .black, size: 14)
        }

        // Vertical active
        let activeVert: String? = {
            if gfc.lvlActive { return "LVL" }
            if Int(values[.togaStatus] ?? 0) == 2 { return togaLabel }
            if navigator.vnavAltCaptured != nil { return "ALTV" }
            if navigator.vnavCoupled { return "VNAV" }
            if Int(values[.glideslopeMode] ?? 0) == 2 { return gps ? "GP" : "GS" }
            if Int(values[.altitudeMode] ?? 0) == 2 { return "ALT" }
            if Int(values[.vsMode] ?? 0) == 2 { return "VS" }
            if Int(values[.speedMode] ?? 0) == 2 { return "IAS" }
            if Int(values[.pitchMode] ?? 0) == 2 { return "PIT" }
            return nil
        }()
        if let activeVert {
            let vertLabel: String = {
                switch activeVert {
                case "ALT":
                    let held = values[.altitudeHoldFt] ?? values[.altitude] ?? values[.selectedAltitude] ?? 0
                    return "ALT \(Int((held / 10).rounded() * 10))"
                case "ALTV":
                    return "ALTV \(Int(navigator.vnavAltCaptured ?? 0))"
                case "VS":
                    return String(format: "VS %+.0f", values[.selectedVerticalSpeed] ?? 0)
                case "IAS":
                    return "IAS \(Int(values[.selectedAirspeed] ?? 0))KT"
                case "VNAV":
                    return String(format: "VNAV %+.0f", values[.selectedVerticalSpeed] ?? 0)
                default:
                    return activeVert
                }
            }()
            drawText(ctx, vertLabel, at: CGPoint(x: 506, y: 15), size: 16, color: pGreen)
        }

        // Vertical armed modes (ALTS, ALTV, VNAV, GS/GP)
        var armedVert: [String] = []
        let onGlide = activeVert == "GP" || activeVert == "GS"
        if !onGlide {
            let climbing = ["VS", "IAS", "TO", "GA", "TO/GA", "PIT", "VNAV"].contains(activeVert ?? "")
            if Int(values[.altitudeMode] ?? 0) == 1 || climbing { armedVert.append("ALTS") }
            if navigator.vnavCoupled, let path = navigator.vertical,
               let sel = values[.selectedAltitude], path.altitude > sel + 50 {
                armedVert.append("ALTV")
            }
            if navigator.vnavArmed && !navigator.vnavCoupled { armedVert.append("VNAV") }
        }
        if Int(values[.glideslopeMode] ?? 0) == 1 { armedVert.append(gps ? "GP" : "GS") }
        if !armedVert.isEmpty {
            drawText(ctx, armedVert.joined(separator: " "), at: CGPoint(x: 506, y: 35), size: 11, color: .white)
        }
    }

    private func drawAirspeedTape(_ ctx: GraphicsContext) {
        let tape = CGRect(x: 8, y: 74, width: 92, height: 316)
        fill(ctx, tape, .black.opacity(0.62))
        ctx.stroke(Path(tape), with: .color(Color(white: 0.45)), lineWidth: 1)

        if (values[.failPitot] ?? 0) >= 6 {
            line(ctx, CGPoint(x: tape.minX, y: tape.minY), CGPoint(x: tape.maxX, y: tape.maxY), width: 3, color: .red)
            line(ctx, CGPoint(x: tape.minX, y: tape.maxY), CGPoint(x: tape.maxX, y: tape.minY), width: 3, color: .red)
            return
        }
        guard let ias = values[.airspeed] else { return }
        let pxPerKt = 4.2
        let midY = tape.midY

        var clip = ctx
        clip.clip(to: Path(tape))

        // Aircraft profile speed color strip
        func band(_ lo: Double, _ hi: Double, _ col: Color, width: Double = 6) {
            guard hi > lo else { return }
            let yTop = midY - (hi - ias) * pxPerKt
            let yBot = midY - (lo - ias) * pxPerKt
            fill(clip, CGRect(x: tape.maxX - width, y: yTop, width: width, height: max(0, yBot - yTop)), col)
        }
        let profile = AircraftProfile.current
        band(profile.vso, profile.vfe, .white, width: 4)
        band(profile.vs1, profile.vno, pGreen, width: 6)
        band(profile.vno, profile.vne, .yellow, width: 6)
        band(profile.vne, profile.vne + 60, .red, width: 7)

        let base = Int(ias / 10) * 10
        for spd in stride(from: max(20, base - 50), through: base + 50, by: 5) {
            let y = midY - (Double(spd) - ias) * pxPerKt
            let major = spd % 10 == 0
            line(clip, CGPoint(x: tape.maxX - (major ? 18 : 11), y: y), CGPoint(x: tape.maxX - 7, y: y), width: 1.5)
            if major {
                drawText(clip, "\(spd)", at: CGPoint(x: tape.maxX - 44, y: y), size: 17)
            }
        }

        // V-speed bugs
        for (tag, spd) in [("R", vr), ("X", vx), ("Y", vy), ("G", vg), ("F", vref)] where spd > 0 {
            let y = midY - (Double(spd) - ias) * pxPerKt
            if y > tape.minY + 10 && y < tape.maxY - 10 {
                fill(clip, CGRect(x: tape.maxX - 24, y: y - 9, width: 22, height: 18), pCyan)
                drawText(clip, tag, at: CGPoint(x: tape.maxX - 13, y: y), size: 12, color: .black)
            }
        }

        // Current IAS pointer box
        let box = CGRect(x: tape.minX + 4, y: midY - 22, width: 74, height: 44)
        fill(ctx, box, .black)
        ctx.stroke(Path(box), with: .color(.white), lineWidth: 2)
        drawText(ctx, "\(Int(ias.rounded()))", at: CGPoint(x: box.midX, y: box.midY), size: 28, color: .white)

        // GS / TAS below tape
        let gs = values[.groundSpeed].map { String(format: "GS %3.0f", $0) } ?? "GS ---"
        fill(ctx, CGRect(x: 8, y: 394, width: 92, height: 28), .black.opacity(0.85))
        drawText(ctx, gs, at: CGPoint(x: 54, y: 408), size: 14, color: pMagenta)
    }

    private func drawAltitudeTape(_ ctx: GraphicsContext) {
        let tape = CGRect(x: 492, y: 88, width: 102, height: 306)
        fill(ctx, tape, .black.opacity(0.62))
        ctx.stroke(Path(tape), with: .color(Color(white: 0.45)), lineWidth: 1)

        // Selected altitude box above tape
        let selRect = CGRect(x: 492, y: 48, width: 120, height: 36)
        fill(ctx, selRect, .black.opacity(0.9))
        ctx.stroke(Path(selRect), with: .color(pCyan), lineWidth: 1.5)
        let selStr = values[.selectedAltitude].map { "\(Int($0.rounded()))" } ?? "----"
        drawText(ctx, selStr, at: CGPoint(x: selRect.midX, y: selRect.midY), size: 20, color: pCyan)

        // Baro box below tape
        let baroRect = CGRect(x: 492, y: 400, width: 120, height: 34)
        fill(ctx, baroRect, .black.opacity(0.9))
        ctx.stroke(Path(baroRect), with: .color(pCyan.opacity(0.8)), lineWidth: 1)
        drawText(ctx, baroLabel + (baroHpa ? " hPa" : " IN"), at: CGPoint(x: baroRect.midX, y: baroRect.midY),
                 size: 16, color: pCyan)

        if (values[.failStatic] ?? 0) >= 6 {
            line(ctx, CGPoint(x: tape.minX, y: tape.minY), CGPoint(x: tape.maxX, y: tape.maxY), width: 3, color: .red)
            line(ctx, CGPoint(x: tape.minX, y: tape.maxY), CGPoint(x: tape.maxX, y: tape.minY), width: 3, color: .red)
            return
        }
        guard let alt = values[.altitude] else { return }
        let pxPerFt = 0.28
        let midY = tape.midY

        var clip = ctx
        clip.clip(to: Path(tape))
        let base = Int(alt / 100) * 100
        for level in stride(from: base - 600, through: base + 600, by: 100) {
            let y = midY - (Double(level) - alt) * pxPerFt
            let major = level % 200 == 0
            line(clip, CGPoint(x: tape.minX, y: y), CGPoint(x: tape.minX + (major ? 14 : 8), y: y), width: 1.5)
            if major {
                drawText(clip, "\(level)", at: CGPoint(x: tape.minX + 54, y: y), size: 16)
            }
        }

        // Selected altitude bug on tape
        if let sel = values[.selectedAltitude] {
            let y = max(tape.minY + 10, min(tape.maxY - 10, midY - (sel - alt) * pxPerFt))
            fill(clip, CGRect(x: tape.minX, y: y - 10, width: 10, height: 20), pCyan)
        }

        // Minimums bug on altitude tape
        let effMin = effectiveMinimums
        if effMin > 0 && !minimumsRA {
            let minAlt = Double(effMin)
            let my = midY - (minAlt - alt) * pxPerFt
            if my >= tape.minY - 12 && my <= tape.maxY + 12 {
                let bugColor: Color = alt <= minAlt + 5 ? pAmber : (alt <= minAlt + 100 ? .white : (isMinimumsTempComped ? pMagenta : pCyan))
                line(clip, CGPoint(x: tape.minX, y: my), CGPoint(x: tape.minX + 18, y: my), width: 2.5, color: bugColor)
            }
        }

        // Altitude readout box
        let box = CGRect(x: tape.minX + 8, y: midY - 22, width: 92, height: 44)
        fill(ctx, box, .black)
        ctx.stroke(Path(box), with: .color(.white), lineWidth: 2)
        drawText(ctx, "\(Int((alt / 10).rounded() * 10))", at: CGPoint(x: box.midX, y: box.midY),
                 size: 24, color: .white)

        // Slim VSI bar on far right edge
        let vsi = CGRect(x: 598, y: 112, width: 16, height: 256)
        fill(ctx, vsi, .black.opacity(0.7))
        if let vs = values[.verticalSpeed] {
            let clamped = max(-2000, min(2000, vs))
            let barH = abs(clamped) / 2000.0 * (vsi.height / 2)
            let barY = clamped >= 0 ? vsi.midY - barH : vsi.midY
            fill(ctx, CGRect(x: vsi.minX + 3, y: barY, width: vsi.width - 6, height: barH), pMagenta)
        }
        line(ctx, CGPoint(x: vsi.minX, y: vsi.midY), CGPoint(x: vsi.maxX, y: vsi.midY), width: 1.5, color: .white)

        // Vertical deviation (GS / GP) column on inner left of altitude tape
        if gpsLOI {
            let loiRect = CGRect(x: 452, y: 112, width: 38, height: 22)
            fill(ctx, loiRect, .black.opacity(0.9))
            ctx.stroke(Path(loiRect), with: .color(pAmber), lineWidth: 1.5)
            drawText(ctx, "LOI", at: CGPoint(x: loiRect.midX, y: loiRect.midY), size: 12, color: pAmber)
        } else if let vdev = activeVerticalDeviation {
            let col = CGRect(x: 472, y: 136, width: 18, height: 208)
            fill(ctx, col, .black.opacity(0.75))
            ctx.stroke(Path(col), with: .color(Color(white: 0.4)), lineWidth: 1)
            for step in -2...2 where step != 0 {
                let cy = col.midY + Double(step) * 38
                ctx.stroke(Path(ellipseIn: CGRect(x: col.midX - 3, y: cy - 3, width: 6, height: 6)),
                           with: .color(.white), lineWidth: 1.2)
            }
            let clamped = max(-2.5, min(2.5, vdev))
            let dy = col.midY + clamped * 38
            var dia = Path()
            dia.addLines([CGPoint(x: col.midX, y: dy - 8), CGPoint(x: col.midX + 7, y: dy),
                          CGPoint(x: col.midX, y: dy + 8), CGPoint(x: col.midX - 7, y: dy)])
            dia.closeSubpath()
            ctx.fill(dia, with: .color(sourceColor))
        }
    }

    private func drawMinimums(_ ctx: GraphicsContext) {
        let rect = CGRect(x: 8, y: 428, width: 92, height: 32)
        let effMin = effectiveMinimums
        guard effMin > 0, let altitude = values[.altitude] else {
            fill(ctx, rect, .black.opacity(0.75))
            ctx.stroke(Path(rect), with: .color(Color(white: 0.35)), lineWidth: 1)
            drawText(ctx, "MIN OFF", at: CGPoint(x: rect.midX, y: rect.midY), size: 12, color: .gray)
            return
        }
        let refAlt = minimumsRA ? (values[.radioAltitude] ?? altitude) : altitude
        let above = refAlt - Double(effMin)
        let color: Color = above <= 0 ? .yellow : (above <= 100 ? .white : (isMinimumsTempComped ? pMagenta : pCyan))
        fill(ctx, rect, .black.opacity(0.85))
        ctx.stroke(Path(rect), with: .color(color), lineWidth: 1)
        let prefix = isMinimumsTempComped ? "❄" : (minimumsRA ? "RA" : "BARO")
        drawText(ctx, "\(prefix) \(effMin)", at: CGPoint(x: rect.midX, y: rect.midY), size: 12, color: color)
        if above <= 0 && (values[.groundSpeed] ?? 0) > 30 {
            badge(ctx, "MINIMUMS", at: CGPoint(x: Self.attCenter.x, y: 74), bg: .yellow, fg: .black, size: 17)
        }
    }

    private var activeVerticalDeviation: Double? {
        if gpsLOI { return nil }
        if sourceIndex == 2 { return navigator.guidance?.glide }
        guard (values[.hasVertical] ?? 0) >= 1 else { return nil }
        return values[.verticalDots]
    }

    private func drawActiveLegBanner(_ ctx: GraphicsContext) {
        guard let g = navigator.guidance else { return }
        let bar = CGRect(x: 106, y: 428, width: 382, height: 32)
        fill(ctx, bar, .black.opacity(0.84))
        ctx.stroke(Path(bar), with: .color(pMagenta.opacity(0.65)), lineWidth: 1)
        let gs = values[.groundSpeed]
        let ete = Navigator.formatETE(navigator.activeETESeconds(gsKt: gs))
        let useUTC = UserDefaults.standard.object(forKey: SettingKey.navTimeUTC) == nil
            ? true : UserDefaults.standard.bool(forKey: SettingKey.navTimeUTC)
        let eta = Navigator.formatETA(navigator.activeETESeconds(gsKt: gs), useUTC: useUTC)
        let txt = String(format: "%@  %03.0f°  %.1fNM  %@  %@", g.to.ident, g.course, g.distance, ete, eta)
        drawText(ctx, txt, at: CGPoint(x: bar.midX, y: bar.midY), size: 13, color: pMagenta)
    }

    private func drawHSI(_ ctx: GraphicsContext) {
        let center = hsiArc ? CGPoint(x: 310, y: 742) : CGPoint(x: 310, y: 626)
        let radius: Double = hsiArc ? 204 : 118

        var hsi = ctx
        hsi.clip(to: Path(CGRect(x: 0, y: Self.attHeight, width: Self.canvasSize.width,
                                 height: Self.canvasSize.height - Self.attHeight)))

        // Compass rose circle
        hsi.stroke(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                          width: radius * 2, height: radius * 2)),
                   with: .color(Color(white: 0.45)), lineWidth: 1.5)

        let hdgFailed = (values[.failHeading] ?? 0) >= 6
        guard !hdgFailed, let heading = values[.heading] else {
            let xR = radius * 0.72
            line(hsi, CGPoint(x: center.x - xR, y: center.y - xR), CGPoint(x: center.x + xR, y: center.y + xR), width: 3.5, color: .red)
            line(hsi, CGPoint(x: center.x - xR, y: center.y + xR), CGPoint(x: center.x + xR, y: center.y - xR), width: 3.5, color: .red)
            badge(ctx, "HDG FAIL", at: CGPoint(x: 310, y: 620), bg: .red, fg: .white, size: 18)
            let hdgBox = CGRect(x: 268, y: 478, width: 84, height: 30)
            fill(ctx, hdgBox, .black)
            ctx.stroke(Path(hdgBox), with: .color(.yellow), lineWidth: 1.5)
            line(ctx, CGPoint(x: hdgBox.minX, y: hdgBox.minY), CGPoint(x: hdgBox.maxX, y: hdgBox.maxY), width: 2, color: .yellow)
            line(ctx, CGPoint(x: hdgBox.minX, y: hdgBox.maxY), CGPoint(x: hdgBox.maxX, y: hdgBox.minY), width: 2, color: .yellow)
            return
        }

        for deg in stride(from: 0, to: 360, by: 5) {
            let rel = Double(deg) - heading
            let rad = (rel - 90).radians
            let major = deg % 30 == 0
            let med = deg % 10 == 0
            let len: Double = major ? 14 : (med ? 10 : 6)
            let p1 = CGPoint(x: center.x + cos(rad) * radius, y: center.y + sin(rad) * radius)
            let p2 = CGPoint(x: center.x + cos(rad) * (radius - len), y: center.y + sin(rad) * (radius - len))
            line(hsi, p1, p2, width: major ? 2 : 1.2)
            if major {
                let lbl: String = {
                    switch deg {
                    case 0: return "N"; case 90: return "E"; case 180: return "S"; case 270: return "W"
                    default: return "\(deg / 10)"
                    }
                }()
                let tp = CGPoint(x: center.x + cos(rad) * (radius - 26), y: center.y + sin(rad) * (radius - 26))
                drawText(hsi, lbl, at: tp, size: 16, color: .white)
            }
        }

        // Heading bug
        if let bug = values[.headingBug] {
            var b = hsi
            b.translateBy(x: center.x, y: center.y)
            b.rotate(by: .degrees(bug - heading))
            fill(b, CGRect(x: -10, y: -radius - 3, width: 20, height: 10), pCyan)
        }

        // Course needle + CDI bar (suppressed on GPS LOI)
        if gpsLOI {
            let loiRect = CGRect(x: center.x - 28, y: center.y + 32, width: 56, height: 24)
            fill(hsi, loiRect, .black.opacity(0.9))
            hsi.stroke(Path(loiRect), with: .color(pAmber), lineWidth: 1.5)
            drawText(hsi, "LOI", at: CGPoint(x: loiRect.midX, y: loiRect.midY), size: 15, color: pAmber)
        } else if let crs = displayedCourse {
            var c = hsi
            c.translateBy(x: center.x, y: center.y)
            c.rotate(by: .degrees(crs - heading))
            let r = radius - 14
            line(c, CGPoint(x: 0, y: -r), CGPoint(x: 0, y: -38), width: 3.5, color: sourceColor)
            line(c, CGPoint(x: 0, y: 38), CGPoint(x: 0, y: r), width: 3.5, color: sourceColor)
            tri(c, CGPoint(x: 0, y: -r - 2), CGPoint(x: -8, y: -r + 14), CGPoint(x: 8, y: -r + 14), sourceColor)

            // CDI scale dots
            for dot in [-2, -1, 1, 2] {
                let x = Double(dot) * 20
                c.stroke(Path(ellipseIn: CGRect(x: x - 3, y: -3, width: 6, height: 6)),
                         with: .color(.white.opacity(0.8)), lineWidth: 1.5)
            }
            // Deflection needle
            let defl = activeLateralDeviation
            let dx = max(-2.5, min(2.5, defl)) * 20.0
            line(c, CGPoint(x: dx, y: -36), CGPoint(x: dx, y: 36), width: 4, color: sourceColor)
        }

        // Ownship airplane icon
        line(hsi, CGPoint(x: center.x, y: center.y - 18), CGPoint(x: center.x, y: center.y + 20), width: 3.5)
        line(hsi, CGPoint(x: center.x - 16, y: center.y - 4), CGPoint(x: center.x + 16, y: center.y - 4), width: 3.5)
        line(hsi, CGPoint(x: center.x - 8, y: center.y + 16), CGPoint(x: center.x + 8, y: center.y + 16), width: 3.5)

        // Heading readout box top-center of HSI
        let hdgBox = CGRect(x: 268, y: 478, width: 84, height: 30)
        fill(ctx, hdgBox, .black)
        ctx.stroke(Path(hdgBox), with: .color(.white), lineWidth: 1.5)
        drawText(ctx, degStr(heading), at: CGPoint(x: hdgBox.midX, y: hdgBox.midY), size: 21)

        // Corner HDG & CRS boxes
        drawCornerBox(ctx, label: "HDG", value: values[.headingBug].map(degStr) ?? "---",
                      rect: CGRect(x: 16, y: 482, width: 96, height: 44), color: pCyan)
        drawCornerBox(ctx, label: "CRS", value: displayedCourse.map(degStr) ?? "---",
                      rect: CGRect(x: 508, y: 482, width: 96, height: 44), color: sourceColor)

        // Bottom-left wind & bottom-right CDI source info
        if let wSpd = values[.windSpeed], let wDir = values[.windFrom] {
            drawCornerBox(ctx, label: "WIND", value: String(format: "%03.0f/%02.0f", normalized(wDir), wSpd),
                          rect: CGRect(x: 16, y: 714, width: 112, height: 44), color: .white)
        }
        let navModeStr = gpsLOI ? "LOI" : (sourceIndex == 2 ? (navigator.guidance?.phase ?? "ENR") : sourceName)
        drawCornerBox(ctx, label: "NAV", value: navModeStr,
                      rect: CGRect(x: 492, y: 714, width: 112, height: 44), color: gpsLOI ? pAmber : sourceColor)
    }

    private var activeLateralDeviation: Double {
        if sourceIndex == 2 {
            guard !gpsLOI, let g = navigator.guidance, g.fullScale > 0 else { return 0 }
            let perDot = g.fullScale / 2.5
            return min(max(-g.cross / perDot, -2.5), 2.5)
        }
        return values[.lateralDots] ?? 0
    }

    // MARK: - Reversionary EIS Strip & PFD Menu

    private var reversionaryStrip: some View {
        let tankMax = max(10.0, AircraftProfile.current.fuelFullGal / 2.0)
        return HStack {
            VStack(spacing: 5) {
                Text("DISPLAY BACKUP").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white)
                    .padding(.horizontal, 4).padding(.vertical, 2)
                    .background(Color.red, in: RoundedRectangle(cornerRadius: 3))
                GaugeBar(name: "RPM", value: isLive ? values[.rpm] : nil, range: 0...2700, limit: 2710)
                GaugeBar(name: "MAN", value: isLive ? values[.manifold] : nil, format: "%.1f", range: 10...31)
                GaugeBar(name: "GPH", value: isLive ? EngineComputer.gph(values) : nil, format: "%.1f", range: 0...30)
                GaugeBar(name: "OIL °F", value: isLive ? EngineComputer.oilTempF(values) : nil, range: 0...250, limit: 240)
                GaugeBar(name: "OIL PSI", value: isLive ? values[.oilPressure] : nil, range: 0...100)
                GaugeBar(name: "CHT", value: isLive ? EngineComputer.cht(values).compactMap { $0 }.max() : nil,
                         range: 0...500, caution: 420, limit: 460)
                GaugeBar(name: "FUEL L", value: isLive ? values[.fuelLeft].map(EngineComputer.tankGallons) : nil, format: "%.1f", range: 0...tankMax)
                GaugeBar(name: "FUEL R", value: isLive ? values[.fuelRight].map(EngineComputer.tankGallons) : nil, format: "%.1f", range: 0...tankMax)
                GaugeBar(name: "VOLTS", value: isLive ? values[.volts] : nil, format: "%.1f", range: 0...32, limit: 30)
            }
            .padding(6)
            .frame(width: 108)
            .background(Color.black.opacity(0.92))
            .overlay { Rectangle().stroke(Color.gray, lineWidth: 1) }
            Spacer()
        }
        .padding(.vertical, 52)
    }

    private var pfdMenuOverlay: some View {
        ZStack {
            Color.black.opacity(0.5).ignoresSafeArea().onTapGesture { showMenu = false }
            HStack {
                Spacer()
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("PFD Menu").font(.headline).foregroundStyle(pCyan)
                            Spacer()
                            Button("Done") { showMenu = false }.foregroundStyle(.white)
                        }
                        menuToggle("Baro Units: \(baroHpa ? "hPa" : "inHg")", lit: baroHpa) { baroHpa.toggle() }
                        menuToggle("Minimums: \(minimums > 0 ? "\(minimumsRA ? "RA" : "BARO") \(minimums) ft" : "OFF")",
                                   lit: minimums > 0) {
                            showMenu = false
                            openPad(.min)
                        }
                        menuToggle("Minimums Ref: \(minimumsRA ? "Radio (RA)" : "Baro")", lit: minimumsRA) {
                            minimumsRA.toggle()
                        }
                        menuToggle("Reversionary EIS Strip", lit: reversionary) { reversionary.toggle() }
                        menuToggle("GFC 500 ESP: \(gfc.espEnabled ? "Enabled" : "Disabled")", lit: gfc.espEnabled) {
                            toggleESP?()
                        }
                        menuToggle("Bank Pointer: \(skyPointer ? "Sky" : "Ground")", lit: skyPointer) { skyPointer.toggle() }
                        menuToggle("Flight Director: \(twoCueFD ? "2-Cue" : "1-Cue")", lit: twoCueFD) { twoCueFD.toggle() }
                        Divider()
                        Text("Synthetic Vision (SVT)").font(.subheadline).foregroundStyle(pCyan)
                        menuToggle("SVT Terrain", lit: svtEnabled) { svtEnabled.toggle() }
                        if svtEnabled {
                            menuToggle("3D Runways", lit: svtRunways) { svtRunways.toggle() }
                            menuToggle("TAWS Terrain Shading", lit: svtTaws) { svtTaws.toggle() }
                            menuToggle("Flight Path Marker", lit: svtFpm) { svtFpm.toggle() }
                            menuToggle("ProMotion 60 FPS SVT", lit: svt60Fps) { svt60Fps.toggle() }
                        }
                        Divider()
                        Text("Display Backlight: \(Int(brightness * 100))%").font(.subheadline).foregroundStyle(.gray)
                        Slider(value: $brightness, in: 0.25...1.0)
                    }
                    .padding(14)
                }
                .frame(width: 270)
                .background(Color(white: 0.11))
                .overlay { Rectangle().stroke(Color.gray.opacity(0.5), lineWidth: 1) }
            }
        }
        .foregroundStyle(.white)
    }

    private func menuToggle(_ title: String, lit: Bool, action: @escaping () -> Void) -> some View {
        Button {
            CockpitHaptics.softkeyTap()
            action()
        } label: {
            HStack {
                Text(title).font(.subheadline.bold())
                Spacer()
                Capsule().fill(lit ? pGreen : Color(white: 0.3)).frame(width: 22, height: 6)
            }
            .padding(9)
            .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Inline Numeric Keypad Overlay

    private func keypadOverlay(_ kind: PadKind) -> some View {
        let title: String = {
            switch kind {
            case .hdg: return "Selected Heading"
            case .crs: return "Selected Course / OBS"
            case .alt: return "Selected Altitude (ft)"
            case .baro: return baroHpa ? "Baro (hPa)" : "Baro (inHg)"
            case .min: return minimumsRA ? "RA Minimums (ft)" : "BARO Minimums (ft)"
            }
        }()
        return ZStack {
            Color.black.opacity(0.6).ignoresSafeArea().onTapGesture { keypad = nil }
            VStack(spacing: 8) {
                Text(title).font(.headline).foregroundStyle(.white)
                Text(keypadText.isEmpty ? "____" : keypadText)
                    .font(.title2.bold().monospacedDigit()).foregroundStyle(pCyan)
                ForEach(["123", "456", "789", ".0⌫"], id: \.self) { row in
                    HStack(spacing: 6) {
                        ForEach(row.map { String($0) }, id: \.self) { ch in
                            Button {
                                CockpitHaptics.softkeyTap()
                                if ch == "⌫" {
                                    if !keypadText.isEmpty { keypadText.removeLast() }
                                } else if ch == "." {
                                    if kind == .baro && !baroHpa && !keypadText.contains(".") { keypadText += "." }
                                } else if keypadText.count < 6 {
                                    keypadText += ch
                                }
                            } label: {
                                Text(ch).font(.title3.bold())
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if kind == .min {
                    HStack(spacing: 6) {
                        padBtn(minimumsRA ? "Switch BARO" : "Switch RA") { minimumsRA.toggle() }
                        padBtn("MIN Off") { minimums = 0; keypad = nil }
                    }
                }
                HStack(spacing: 6) {
                    if kind == .hdg {
                        padBtn("Sync HDG") {
                            if let h = values[.heading] { set(.headingBug, h.rounded()) }
                            keypad = nil
                        }
                    } else if kind == .alt {
                        padBtn("Sync ALT") {
                            if let a = values[.altitude] { set(.selectedAltitude, (a / 100).rounded() * 100) }
                            keypad = nil
                        }
                    } else if kind == .baro {
                        padBtn("STD / Pre") { toggleStdBaro(); keypad = nil }
                    }
                    padBtn("Cancel") { keypad = nil }
                    padBtn("Enter", accent: pCyan) { commitPad(kind) }
                }
            }
            .padding(14)
            .frame(maxWidth: 290)
            .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).stroke(pCyan.opacity(0.6), lineWidth: 1.5) }
            .foregroundStyle(.white)
        }
    }

    private func padBtn(_ title: String, accent: Color = .white, action: @escaping () -> Void) -> some View {
        Button {
            CockpitHaptics.modeEngage()
            action()
        } label: {
            Text(title).font(.subheadline.bold()).foregroundStyle(accent)
                .frame(maxWidth: .infinity, minHeight: 42)
                .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    private func commitPad(_ kind: PadKind) {
        defer { keypad = nil }
        guard let val = Double(keypadText) else { return }
        switch kind {
        case .hdg:
            let w = normalized(val)
            set(.headingBug, w == 0 ? 360 : w)
        case .crs:
            let w = normalized(val)
            if sourceIndex == 2 {
                if navigator.obsCourse == nil { navigator.toggleOBS() }
                navigator.setOBSCourse(w)
            }
            set(.course, w)
        case .alt:
            set(.selectedAltitude, max(0, min(50000, val)))
        case .baro:
            if baroHpa {
                let inHg = val / 33.8639
                if inHg >= 27.5 && inHg <= 31.5 { set(.baro, inHg) }
            } else {
                let norm = val > 100 ? val / 100.0 : val
                if norm >= 27.5 && norm <= 31.5 { set(.baro, norm) }
            }
        case .min:
            minimums = max(0, Int(val))
        }
    }

    // MARK: - Canvas Helpers

    private func degStr(_ d: Double) -> String {
        PFDCanvas.degrees(d)
    }

    private func fill(_ ctx: GraphicsContext, _ rect: CGRect, _ color: Color) {
        PFDCanvas.fill(ctx, rect, color)
    }

    private func line(_ ctx: GraphicsContext, _ a: CGPoint, _ b: CGPoint, width: CGFloat = 1.5, color: Color = .white) {
        PFDCanvas.line(ctx, a, b, width: Double(width), color: color)
    }

    private func tri(_ ctx: GraphicsContext, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ color: Color) {
        PFDCanvas.triangle(ctx, a, b, c, color)
    }

    private func drawText(_ ctx: GraphicsContext, _ str: String, at pt: CGPoint, size: CGFloat, color: Color = .white) {
        PFDCanvas.text(ctx, str, at: pt, size: Double(size), weight: .bold, color: color)
    }

    private func badge(_ ctx: GraphicsContext, _ str: String, at pt: CGPoint, bg: Color, fg: Color, size: CGFloat) {
        let w = CGFloat(str.count) * size * 0.68 + 16
        let r = CGRect(x: pt.x - w / 2, y: pt.y - size * 0.72, width: w, height: size * 1.44)
        fill(ctx, r, bg)
        drawText(ctx, str, at: pt, size: size, color: fg)
    }

    private func drawCornerBox(_ ctx: GraphicsContext, label: String, value: String, rect: CGRect, color: Color) {
        PFDCanvas.box(ctx, label: label, value: value, in: rect, color: color,
                      fillColor: .black.opacity(0.85), borderColor: Color(white: 0.4),
                      labelColor: .gray, labelSize: 11, valueSize: 17, weight: .bold)
    }
}
