import SwiftUI

private let cyan = Color(red: 0, green: 0.90, blue: 1)
private let magenta = Color(red: 1, green: 0.24, blue: 0.94)
private let green = Color(red: 0.18, green: 0.90, blue: 0.42)
private let amber = Color(red: 1.0, green: 0.78, blue: 0.0)

extension PFDView {
    // MARK: - Reversionary EIS Strip (G500 TXi single-screen emergency backup)

    var reversionaryStrip: some View {
        let tankMax = max(10.0, AircraftProfile.current.fuelFullGal / 2.0)
        return HStack {
            VStack(spacing: 6) {
                Text("DISPLAY BACKUP").font(.system(size: 10, weight: .heavy)).foregroundStyle(.white)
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
            .padding(8)
            .frame(width: 120)
            .background(Color.black.opacity(0.9))
            .overlay(Rectangle().stroke(Color.gray, lineWidth: 1))
            Spacer()
        }
        .padding(.vertical, 60)
    }

    // MARK: - G500 TXi Direct-Touch Keypad & PFD Menu

    func keypadOverlay(_ kind: KeypadKind) -> some View {
        let title: String
        switch kind {
        case .hdg: title = "Selected Heading"
        case .crs: title = "Selected Course / OBS"
        case .alt: title = "Selected Altitude (ft)"
        case .baro: title = baroHpa ? "Baro Setting (hPa)" : "Baro Setting (inHg)"
        case .min: title = minimumsRA ? "RA Minimums (ft)" : "BARO Minimums (ft)"
        }
        return ZStack {
            Color.black.opacity(0.55).ignoresSafeArea().onTapGesture { keypad = nil }
            ScrollView {
                VStack(spacing: 8) {
                    Text(title).font(.headline).foregroundStyle(.white)
                    if kind == .crs && Int(values[.source] ?? 2) == 2 && navigator.obsCourse == nil {
                        Text("GPS auto-slews DTK · Enable OBS to set manual course")
                            .font(.caption).foregroundStyle(.yellow).multilineTextAlignment(.center)
                    }
                    Text(keypadText.isEmpty ? "____" : keypadText)
                        .font(.title.bold().monospacedDigit()).foregroundStyle(cyan)
                    ForEach(["123", "456", "789", ".0⌫"], id: \.self) { row in
                        HStack(spacing: 6) {
                            ForEach(row.map { String($0) }, id: \.self) { ch in
                                Button {
                                    if ch == "⌫" {
                                        if !keypadText.isEmpty { keypadText.removeLast() }
                                    } else if ch == "." {
                                        if kind == .baro && !baroHpa && !keypadText.contains(".") { keypadText += "." }
                                    } else if keypadText.count < 6 {
                                        keypadText += ch
                                    }
                                } label: {
                                    Text(ch).font(.title3.bold())
                                        .frame(maxWidth: .infinity, minHeight: 38)
                                        .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    HStack(spacing: 6) {
                        if kind == .hdg {
                            padAction("Sync HDG") {
                                if let h = values[.heading] { set(.headingBug, h.rounded()) }
                                keypad = nil
                            }
                        } else if kind == .crs {
                            padAction("Center CDI") {
                                centerCourseToStation()
                                keypad = nil
                            }
                        } else if kind == .alt {
                            padAction("Sync ALT") {
                                if let a = values[.altitude] { set(.selectedAltitude, (a / 100).rounded() * 100) }
                                keypad = nil
                            }
                            if effectiveMinimums > 0 && !minimumsRA {
                                padAction("MINS Sync") {
                                    set(.selectedAltitude, Double(effectiveMinimums))
                                    keypad = nil
                                }
                            }
                        } else if kind == .baro {
                            padAction("STD / Pre") {
                                toggleStdBaro()
                                keypad = nil
                            }
                        } else if kind == .min {
                            padAction(minimumsRA ? "Switch BARO" : "Switch RA") { minimumsRA.toggle() }
                            padAction("MIN Off") { minimums = 0; keypad = nil }
                        }
                    }
                    HStack(spacing: 6) {
                        padAction("Cancel") { keypad = nil }
                        padAction("Enter", accent: cyan) { commitKeypad(kind) }
                    }
                }
                .padding(14)
            }
            .frame(maxWidth: 310, maxHeight: 380)
            .foregroundStyle(.white)
            .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(cyan.opacity(0.6), lineWidth: 1.5))
        }
    }

    func padAction(_ title: String, accent: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.headline).foregroundStyle(accent)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    func commitKeypad(_ kind: KeypadKind) {
        defer { keypad = nil }
        guard let val = Double(keypadText) else { return }
        switch kind {
        case .hdg: set(.headingBug, wrapped(val))
        case .crs:
            let w = wrapped(val)
            if Int(values[.source] ?? 2) == 2 {
                if navigator.obsCourse == nil { navigator.toggleOBS() }
                navigator.setOBSCourse(w)
            }
            set(.course, w)
        case .alt: set(.selectedAltitude, max(0, min(50000, val)))
        case .baro:
            if baroHpa {
                let inHg = val / 33.8639
                if inHg >= 27.5 && inHg <= 31.5 { set(.baro, inHg) }
            } else {
                let normalizedBaro = val > 100 ? val / 100.0 : val
                if normalizedBaro >= 27.5 && normalizedBaro <= 31.5 { set(.baro, normalizedBaro) }
            }
        case .min: minimums = max(0, Int(val))
        }
    }

    var pfdMenuOverlay: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea().onTapGesture { showMenu = false }
            HStack {
                Spacer()
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("G500 TXi PFD Menu").font(.headline).foregroundStyle(cyan)
                            Spacer()
                            Button("Done") { showMenu = false }.foregroundStyle(.white)
                        }
                        menuToggle("HSI Mode: \(hsiArc ? "120° Arc" : "360° Rose")", lit: hsiArc) { hsiArc.toggle() }
                        menuToggle("HSI Map Overlay", lit: hsiMap) { hsiMap.toggle() }
                        if hsiMap {
                            menuToggle("HSI Map Range: \(Int(hsiRange)) NM", lit: true) {
                                let opts: [Double] = [5, 10, 15, 25, 40]
                                let idx = opts.firstIndex(of: hsiRange) ?? 2
                                hsiRange = opts[(idx + 1) % opts.count]
                            }
                        }
                        menuToggle("PFD Inset Mini-Map", lit: insetMap) { insetMap.toggle() }
                        menuToggle("Cockpit Audio & Voice", lit: audio.enabled) { audio.enabled.toggle() }
                        menuToggle("Bank Pointer: \(skyPointer ? "Sky (Garmin)" : "Ground")", lit: skyPointer) { skyPointer.toggle() }
                        menuToggle("Flight Director: \(twoCueFD ? "2-Cue Cross" : "1-Cue V-Bar")", lit: twoCueFD) { twoCueFD.toggle() }
                        menuToggle("Baro Units: \(baroHpa ? "hPa" : "inHg")", lit: baroHpa) { baroHpa.toggle() }
                        menuToggle("Air Data: \(tempMode == 0 ? "OAT" : tempMode == 1 ? "ISA Δ" : "DALT")", lit: true) {
                            tempMode = (tempMode + 1) % 3
                        }
                        menuToggle("Clock: \(showUTC ? "UTC" : "Timer")", lit: showUTC) { showUTC.toggle() }
                        menuToggle("Wind: \(windStyle == 1 ? "Arrow/Spd" : windStyle == 2 ? "Head/Xwind" : "Off")", lit: windStyle != 3) {
                            windStyle = windStyle % 3 + 1
                        }
                        menuToggle("Reversionary EIS Strip", lit: reversionary) { reversionary.toggle() }
                        menuToggle("GFC 500 ESP: \(gfc.espEnabled ? "Enabled" : "Disabled")", lit: gfc.espEnabled) {
                            toggleESP?()
                        }
                        Divider()
                        Text("Synthetic Vision (SVT)").font(.subheadline).foregroundStyle(cyan)
                        menuToggle("SVT Terrain", lit: svtEnabled) { svtEnabled.toggle() }
                        if svtEnabled {
                            menuToggle("Pathways (HITS)", lit: svtPathways) { svtPathways.toggle() }
                            menuToggle("3D Runways & Ext CL", lit: svtRunways) { svtRunways.toggle() }
                            menuToggle("Airport Signposts", lit: svtSigns) { svtSigns.toggle() }
                            menuToggle("3D Traffic Targets", lit: svtTraffic) { svtTraffic.toggle() }
                            menuToggle("TAWS Terrain Shading", lit: svtTaws) { svtTaws.toggle() }
                            menuToggle("Flight Path Marker", lit: svtFpm) { svtFpm.toggle() }
                            menuToggle("Horizon Heading", lit: svtHorizonHdg) { svtHorizonHdg.toggle() }
                            menuToggle("ProMotion 60 FPS SVT", lit: svt60Fps) { svt60Fps.toggle() }
                        }
                        Divider()
                        Text("SR22 G1 V-Speed Bugs (kt)").font(.subheadline).foregroundStyle(.gray)
                        vspeedRow("Vr", $vr)
                        vspeedRow("Vx", $vx)
                        vspeedRow("Vy", $vy)
                        vspeedRow("Vg", $vg)
                        vspeedRow("Vref", $vref)
                        Divider()
                        Text("Display Backlight: \(Int(brightness * 100))%").font(.subheadline).foregroundStyle(.gray)
                        Slider(value: $brightness, in: 0.25...1.0)
                    }
                    .padding(14)
                }
                .frame(width: 300)
                .background(Color(white: 0.11))
                .overlay(Rectangle().stroke(Color.gray.opacity(0.5), lineWidth: 1))
            }
        }
        .foregroundStyle(.white)
    }

    func menuToggle(_ title: String, lit: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).font(.subheadline.bold())
                Spacer()
                Capsule().fill(lit ? green : Color(white: 0.3)).frame(width: 24, height: 6)
            }
            .padding(10)
            .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    func vspeedRow(_ name: String, _ binding: Binding<Int>) -> some View {
        HStack {
            Text(name).font(.subheadline).frame(width: 46, alignment: .leading)
            Button("−") { binding.wrappedValue = max(0, binding.wrappedValue - 1) }
                .frame(width: 36, height: 30).background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 6))
            Text("\(binding.wrappedValue)").monospacedDigit().foregroundStyle(cyan).frame(maxWidth: .infinity)
            Button("+") { binding.wrappedValue = min(220, binding.wrappedValue + 1) }
                .frame(width: 36, height: 30).background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

}
