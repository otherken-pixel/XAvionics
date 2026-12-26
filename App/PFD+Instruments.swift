import SwiftUI

extension PFDView {
    // MARK: - FMA (Autopilot Scoreboard), Tapes & VSI

    var localizerTuned: Bool {
        guard let source = values[.source], Int(source) != 2,
              let khz = values[Int(source) == 1 ? .nav2Active : .nav1Active] else { return false }
        return khz < 11200 && (Int(khz) / 10) % 2 == 1
    }

    var currentLateralActive: String? {
        if gfc.lvlActive { return "LVL" }
        if Int(values[.togaStatus] ?? 0) == 2 {
            return (values[.groundSpeed] ?? 0) < 35 ? "TO" : "GA"
        }
        if gfc.trackMode && Int(values[.headingMode] ?? 0) == 2 { return "TRK" }
        let gps = Int(values[.source] ?? 2) == 2
        let radio = localizerTuned ? "LOC" : "VOR"
        let choices: [(DataRef, String)] = [
            (.backCourseMode, "BC"),
            (.approachMode, gps ? "GPS" : localizerTuned ? "LOC" : "VAPP"),
            (.gpsMode, "GPS"),
            (.navMode, gps ? "GPS" : radio),
            (.headingMode, "HDG"),
            (.rollMode, "ROL"),
        ]
        return choices.first { Int(values[$0.0] ?? 0) == 2 }?.1
    }

    var currentVerticalActive: String? {
        if gfc.lvlActive { return "LVL" }
        if Int(values[.togaStatus] ?? 0) == 2 {
            return (values[.groundSpeed] ?? 0) < 35 ? "TO" : "GA"
        }
        if navigator.vnavAltCaptured != nil { return "ALTV" }
        if navigator.vnavCoupled { return "VNAV" }
        let gps = Int(values[.source] ?? 2) == 2
        let choices: [(DataRef, String)] = [
            (.glideslopeMode, gps ? "GP" : "GS"),
            (.altitudeMode, "ALT"),
            (.vsMode, "VS"),
            (.speedMode, "IAS"),
            (.pitchMode, "PIT"),
        ]
        return choices.first { Int(values[$0.0] ?? 0) == 2 }?.1
    }

    func drawAnnunciators(_ context: GraphicsContext, now: Date) {
        for (x, width) in [(322.0, 128.0), (454, 292), (750, 152)] {
            fill(context, CGRect(x: x, y: 0, width: width, height: 48), .black.opacity(0.68))
        }
        let gps = Int(values[.source] ?? 2) == 2
        let radio = localizerTuned ? "LOC" : "VOR"
        let latChoices: [(DataRef, String)] = [
            (.togaStatus, (values[.groundSpeed] ?? 0) < 35 ? "TO" : "GA"),
            (.backCourseMode, "BC"),
            (.approachMode, gps ? "GPS" : localizerTuned ? "LOC" : "VAPP"),
            (.gpsMode, "GPS"), (.navMode, gps ? "GPS" : radio),
            (.headingMode, gfc.trackMode ? "TRK" : "HDG"), (.rollMode, "ROL"),
        ]

        // Lateral active: AFMS §4 (p. 4-2) 10s inverse-video green flash on normal capture,
        // or 10s flashing amber on abnormal mode reversion.
        let flashPhase = Int(now.timeIntervalSinceReferenceDate * 4) % 2 == 0
        if let active = currentLateralActive {
            let abnormal = gfc.abnormalLatRevertAt.map { now.timeIntervalSince($0) < 10 } ?? false
            let normalFlash = now.timeIntervalSince(latCaptureAt) < 10 && flashPhase
            if abnormal {
                if flashPhase {
                    fill(context, CGRect(x: 332, y: 4, width: 108, height: 22), amber)
                    text(context, active, at: CGPoint(x: 386, y: 15), size: 19, color: .black)
                } else {
                    text(context, active, at: CGPoint(x: 386, y: 15), size: 19, color: amber)
                }
            } else if normalFlash {
                fill(context, CGRect(x: 332, y: 4, width: 108, height: 22), green)
                text(context, active, at: CGPoint(x: 386, y: 15), size: 19, color: .black)
            } else {
                text(context, active, at: CGPoint(x: 386, y: 15), size: 19, color: green)
            }
        }
        if let armed = latChoices.first(where: { Int(values[$0.0] ?? 0) == 1 })?.1 {
            text(context, armed, at: CGPoint(x: 386, y: 37), size: 13)
        }

        // Vertical active: ALT uses captured `altitudeHoldFt`, NOT dialed `selectedAltitude`!
        let activeVert = currentVerticalActive
        var label = activeVert ?? ""
        switch activeVert {
        case "ALT":
            let held = values[.altitudeHoldFt] ?? values[.altitude] ?? values[.selectedAltitude] ?? 0
            label = "ALT \(Int((held / 10).rounded() * 10))"
        case "ALTV":
            let cap = navigator.vnavAltCaptured ?? 0
            label = "ALTV \(Int(cap))"
        case "VS":
            label = String(format: "VS %+.0f", values[.selectedVerticalSpeed] ?? 0)
        case "IAS":
            label = "IAS \(Int(values[.selectedAirspeed] ?? 0))KT"
        case "VNAV":
            label = String(format: "VNAV %+.0f", values[.selectedVerticalSpeed] ?? 0)
        default: break
        }
        if activeVert != nil {
            let abnormal = gfc.abnormalVertRevertAt.map { now.timeIntervalSince($0) < 10 } ?? false
            let normalFlash = now.timeIntervalSince(vertCaptureAt) < 10 && flashPhase
            if abnormal {
                if flashPhase {
                    fill(context, CGRect(x: 754, y: 4, width: 144, height: 22), amber)
                    text(context, label, at: CGPoint(x: 826, y: 15), size: 14, color: .black)
                } else {
                    text(context, label, at: CGPoint(x: 826, y: 15), size: 14, color: amber)
                }
            } else if normalFlash {
                fill(context, CGRect(x: 754, y: 4, width: 144, height: 22), green)
                text(context, label, at: CGPoint(x: 826, y: 15), size: 14, color: .black)
            } else {
                text(context, label, at: CGPoint(x: 826, y: 15), size: 14, color: green)
            }
        }

        // Vertical armed modes (ALTS, ALTV, VNAV, GS/GP).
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
        text(context, armedVert.joined(separator: " "), at: CGPoint(x: 826, y: 37), size: 12)

        // Center AP / YD / FD / PFT / PTRIM / AFCS scoreboard (GFC 500 AFMS §7 p. 7-7)
        let servoFail = (values[.failServo] ?? 0) >= 6
        if servoFail {
            if (values[.director] ?? 0) >= 1 {
                // AP failed, FD remains operational: Amber AP with Red X
                let apRect = CGRect(x: 535, y: 10, width: 44, height: 28)
                fill(context, apRect, amber)
                text(context, "AP", at: CGPoint(x: apRect.midX, y: apRect.midY), size: 20, color: .black)
                line(context, CGPoint(x: apRect.minX, y: apRect.minY), CGPoint(x: apRect.maxX, y: apRect.maxY), width: 2.5, color: .red)
                line(context, CGPoint(x: apRect.minX, y: apRect.maxY), CGPoint(x: apRect.maxX, y: apRect.minY), width: 2.5, color: .red)
            } else {
                let afcsRect = CGRect(x: 540, y: 10, width: 72, height: 28)
                fill(context, afcsRect, .red)
                text(context, "AFCS", at: CGPoint(x: afcsRect.midX, y: afcsRect.midY), size: 18, color: .white)
            }
        } else if gfc.pftActive {
            // Preflight Test (PFT): white-boxed white text
            let pftRect = CGRect(x: 562, y: 10, width: 64, height: 28)
            fill(context, pftRect, .black)
            context.stroke(Path(pftRect), with: .color(.white), lineWidth: 1.5)
            text(context, "PFT", at: CGPoint(x: pftRect.midX, y: pftRect.midY), size: 18, color: .white)
        } else if gfc.pftFailed {
            // AFMS §7: failed PFT shows yellow AP with a red X
            let apRect = CGRect(x: 535, y: 10, width: 44, height: 28)
            fill(context, apRect, amber)
            text(context, "AP", at: CGPoint(x: apRect.midX, y: apRect.midY), size: 20, color: .black)
            line(context, CGPoint(x: apRect.minX, y: apRect.minY), CGPoint(x: apRect.maxX, y: apRect.maxY), width: 2.5, color: .red)
            line(context, CGPoint(x: apRect.minX, y: apRect.maxY), CGPoint(x: apRect.maxX, y: apRect.minY), width: 2.5, color: .red)
        } else {
            let apDisc = gfc.apDisconnected ?? apDisconnected
            if let off = apDisc, now.timeIntervalSince(off) < 5 {
                if flashPhase {
                    let r = CGRect(x: 535, y: 10, width: 44, height: 28)
                    fill(context, r, gfc.apAbnormalDisconnect ? .red : .yellow)
                    text(context, "AP", at: CGPoint(x: r.midX, y: r.midY), size: 21,
                         color: gfc.apAbnormalDisconnect ? .white : .black)
                }
            } else if (values[.autopilot] ?? 0) >= 1 {
                text(context, "AP", at: CGPoint(x: 557, y: 24), size: 21, color: green)
            } else if (values[.director] ?? 0) >= 1 {
                text(context, "FD", at: CGPoint(x: 557, y: 24), size: 21, color: green)
            }

            // Yaw Damper status: green active, flashing yellow normal disc, flashing red abnormal disc
            if let ydOff = gfc.ydDisconnected, now.timeIntervalSince(ydOff) < 5 {
                if flashPhase {
                    let r = CGRect(x: 616, y: 10, width: 44, height: 28)
                    fill(context, r, gfc.ydAbnormalDisconnect ? .red : .yellow)
                    text(context, "YD", at: CGPoint(x: r.midX, y: r.midY), size: 20,
                         color: gfc.ydAbnormalDisconnect ? .white : .black)
                }
            } else if (values[.yawDamper] ?? 0) >= 1 {
                text(context, "YD", at: CGPoint(x: 638, y: 24), size: 21, color: green)
            }
        }

        // Red PTRIM failure annunciation on airspeed/pitot loss (AFMS §7 p. 7-7)
        if (values[.failPitot] ?? 0) >= 6 {
            let r = CGRect(x: 676, y: 10, width: 64, height: 28)
            fill(context, r, .red)
            text(context, "PTRIM", at: CGPoint(x: r.midX, y: r.midY), size: 15, color: .white)
        }

        // GFC 500 TRIM UP / TRIM DN & Underspeed/Overspeed Protection (MINSPD / MAXSPD — yellow w/ black text per AFMS §7 p. 7-7)
        if (values[.autopilot] ?? 0) >= 1 {
            let trimDir = values[.elevatorTrimDir] ?? 0
            let trimVal = values[.elevatorTrim] ?? 0
            let trimWarn: String? = trimDir > 0.5 || trimVal > 0.75 ? "TRIM UP"
                : (trimDir < -0.5 || trimVal < -0.75 ? "TRIM DN" : nil)
            if let trimWarn {
                let r = CGRect(x: 906, y: 4, width: 88, height: 22)
                fill(context, r, .yellow)
                text(context, trimWarn, at: CGPoint(x: r.midX, y: r.midY), size: 13, color: .black)
            }
            if gfc.minSpdActive {
                let r = CGRect(x: 906, y: 28, width: 88, height: 20)
                fill(context, r, .yellow)
                text(context, "MINSPD", at: CGPoint(x: r.midX, y: r.midY), size: 13, color: .black)
            } else if gfc.maxSpdActive {
                let r = CGRect(x: 906, y: 28, width: 88, height: 20)
                fill(context, r, .yellow)
                text(context, "MAXSPD", at: CGPoint(x: r.midX, y: r.midY), size: 13, color: .black)
            }
        }
    }

    /// Where the GPS is taking you (or active Smart Glide target + arrival AGL).
    func drawNextWaypoint(_ context: GraphicsContext) {
        let xOrigin: Double = reversionary ? 130 : 16
        let width: Double = reversionary ? 186 : 292
        if glide.isActive {
            let area = CGRect(x: xOrigin, y: 16, width: width, height: 74)
            fill(context, area, .black.opacity(0.86))
            context.stroke(Path(area), with: .color(.yellow), lineWidth: 2)
            fill(context, CGRect(x: xOrigin, y: 16, width: width, height: 22), .yellow)
            text(context, glide.alertBanner ?? "SMART GLIDE · Vg \(glide.vgKtInt) KT",
                 at: CGPoint(x: area.midX, y: 27), size: 12, color: .black)
            if let target = glide.activeAirport {
                text(context, "GLIDE → \(target.airport.ident)", at: CGPoint(x: area.midX, y: 52), size: 19, color: magenta)
                text(context, String(format: "%.1f NM  %03.0f°  ARR %+.0f FT",
                                     target.distanceNM, target.bearingMag, target.marginFt),
                     at: CGPoint(x: area.midX, y: 76), size: 13, color: target.meetsMinAGL ? cyan : .yellow)
            } else {
                text(context, "NO REACHABLE AIRPORT", at: CGPoint(x: area.midX, y: 62), size: 14, color: .yellow)
            }
            return
        }
        guard let guidance = navigator.guidance else { return }
        let area = CGRect(x: xOrigin, y: 14, width: width, height: 78)
        fill(context, area, .black.opacity(0.78))
        var from = ""
        if navigator.offPlan == nil, let active = navigator.active, active > 0,
           navigator.plan.indices.contains(active - 1) {
            from = navigator.plan[active - 1].ident + " "
        }
        let gs = values[.groundSpeed]
        let eteStr = Navigator.formatETE(navigator.activeETESeconds(gsKt: gs))
        let useUTC = UserDefaults.standard.object(forKey: SettingKey.navTimeUTC) == nil
            ? true : UserDefaults.standard.bool(forKey: SettingKey.navTimeUTC)
        let etaStr = Navigator.formatETA(navigator.activeETESeconds(gsKt: gs), useUTC: useUTC)
        text(context, "\(from)→ \(guidance.to.ident)", at: CGPoint(x: area.midX, y: 31), size: 19, color: magenta)
        text(context, "DTK \(degrees(guidance.course))  " + String(format: "%.1f NM", guidance.distance),
             at: CGPoint(x: area.midX, y: 55), size: 15)
        text(context, "ETE \(eteStr)   ETA \(etaStr)",
             at: CGPoint(x: area.midX, y: 76), size: 13, color: cyan)
        if navigator.offsetMiles != 0 {
            text(context, String(format: "OFFSET %@ %.0f NM", navigator.offsetMiles > 0 ? "R" : "L",
                                 abs(navigator.offsetMiles)),
                 at: CGPoint(x: area.midX, y: 104), size: 15, color: .yellow)
        }
    }

    /// The VNAV path, where a glidepath would sit when there is none.
    func drawVNAV(_ context: GraphicsContext) {
        guard !gpsLOI, navigator.vnavOn, (values[.hasVertical] ?? 0) < 1, let path = navigator.vertical else { return }
        if let top = path.toTop, top <= 60 {
            text(context, "TOD \(Int(top))s", at: CGPoint(x: 735, y: 100), size: 14, color: magenta)
        }
        guard let deviation = path.deviation else { return }
        fill(context, CGRect(x: 760, y: 112, width: 20, height: 174), .black.opacity(0.55))
        for offset in [-60.0, -30, 30, 60] {
            circle(context, CGPoint(x: 770, y: 199 + offset), radius: 4)
        }
        line(context, CGPoint(x: 762, y: 199), CGPoint(x: 778, y: 199), width: 2)
        // Full scale is 500 feet. Above the path puts the pointer below.
        let y = 199 + max(-75, min(75, deviation * 0.15))
        line(context, CGPoint(x: 762, y: y - 9), CGPoint(x: 776, y: y), width: 4, color: magenta)
        line(context, CGPoint(x: 776, y: y), CGPoint(x: 762, y: y + 9), width: 4, color: magenta)
        fill(context, CGRect(x: 760, y: 90, width: 20, height: 20), .black.opacity(0.8))
        text(context, "V", at: CGPoint(x: 770, y: 100), size: 15, color: magenta)
    }

    func drawAirspeed(_ context: GraphicsContext) {
        let box = CGRect(x: 322, y: 84, width: 100, height: 220)
        fill(context, box, .black.opacity(0.55))
        let middle = 199.0

        // Cyan Selected Airspeed box above airspeed tape when IAS mode is active.
        if Int(values[.speedMode] ?? 0) == 2, let selected = values[.selectedAirspeed] {
            let iasBox = CGRect(x: 322, y: 52, width: 100, height: 30)
            fill(context, iasBox, .black.opacity(0.85))
            context.stroke(Path(iasBox), with: .color(cyan), lineWidth: 1)
            text(context, "\(Int(selected.rounded())) KT", at: CGPoint(x: iasBox.midX, y: iasBox.midY), size: 17, color: cyan)
        }

        let pitotFailed = (values[.failPitot] ?? 0) >= 6
        guard !pitotFailed, let speed = values[.airspeed] else {
            line(context, CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), width: 3, color: .red)
            line(context, CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.maxX, y: box.minY), width: 3, color: .red)
            flag(context, "IAS", at: CGPoint(x: box.midX, y: middle))
            return
        }
        let pixelsPerKnot = 3.9
        func y(_ knots: Double) -> Double { middle - (knots - speed) * pixelsPerKnot }

        var scale = context
        scale.clip(to: Path(box))

        func band(_ from: DataRef, _ to: DataRef, _ color: Color, x: Double, width: Double) {
            guard let low = values[from], let high = values[to], high > low, low > 0 else { return }
            fill(scale, CGRect(x: x, y: y(high), width: width, height: y(low) - y(high)), color)
        }
        // Low-Speed Awareness red/amber bands below Vs1/Vs0 (Pilot's Guide §2.6 p. 2-17).
        if let vso = values[.vso], vso > 0 {
            fill(scale, CGRect(x: 415, y: y(vso), width: 7, height: max(0, box.maxY - y(vso))), .red)
            if let vs1 = values[.vs1], vs1 > vso {
                fill(scale, CGRect(x: 415, y: y(vs1), width: 7, height: max(0, y(vso) - y(vs1))), amber)
            }
        }
        band(.vs1, .vno, .green, x: 415, width: 7)
        band(.vno, .vne, .yellow, x: 415, width: 7)
        band(.vso, .vfe, .white, x: 411, width: 4)
        // Pilot's Guide §2.6 (p. 2-17): Red/white striped barber pole above Vne.
        if let limit = values[.vne], limit > 0 {
            let poleH = max(0, y(limit) - box.minY)
            if poleH > 0 {
                fill(scale, CGRect(x: 415, y: box.minY, width: 7, height: poleH), .red)
                var sy = box.minY
                while sy < y(limit) {
                    fill(scale, CGRect(x: 415, y: sy, width: 7, height: min(7, y(limit) - sy)), .white)
                    sy += 14
                }
            }
        }

        let first = Int((speed / 10).rounded()) * 10
        for mark in stride(from: first - 40, through: first + 40, by: 5) where mark >= 0 {
            let major = mark % 10 == 0
            line(scale, CGPoint(x: major ? 401 : 406, y: y(Double(mark))),
                 CGPoint(x: 411, y: y(Double(mark))), width: 2)
            if major {
                text(scale, "\(mark)", at: CGPoint(x: 374, y: y(Double(mark))), size: 20)
            }
        }

        // 6-second Airspeed Trend Vector (magenta bar on right edge of tape).
        if abs(speedTrend) > 1.0 && speed > 25 {
            let targetY = max(box.minY, min(box.maxY, middle - speedTrend * pixelsPerKnot))
            line(scale, CGPoint(x: 419, y: middle), CGPoint(x: 419, y: targetY), width: 4, color: magenta)
        }

        // V-speed reference flags (highlight Vg when Smart Glide is active!)
        let activeVg = glide.isActive ? glide.vgKtInt : vg
        for (name, knots) in [("R", vr), ("X", vx), ("Y", vy), ("G", activeVg), ("REF", vref)] where knots > 0 {
            let at = y(Double(knots))
            if at >= box.minY && at <= box.maxY {
                let isGlideBug = name == "G" && glide.isActive
                let w: Double = isGlideBug ? 44 : (name.count > 1 ? 34 : 20)
                fill(context, CGRect(x: 424, y: at - 9, width: w, height: 18), isGlideBug ? .yellow : .black)
                context.stroke(Path(CGRect(x: 424, y: at - 9, width: w, height: 18)),
                               with: .color(isGlideBug ? .yellow : cyan), lineWidth: isGlideBug ? 1.5 : 1)
                text(context, isGlideBug ? "Vg" : name, at: CGPoint(x: 424 + w / 2, y: at),
                     size: 12, color: isGlideBug ? .black : cyan)
            }
        }

        // Cyan IAS bug on tape
        if Int(values[.speedMode] ?? 0) == 2, let selected = values[.selectedAirspeed] {
            let by = max(box.minY + 10, min(box.maxY - 10, y(selected)))
            var bug = Path()
            bug.addLines([CGPoint(x: 422, y: by - 11), CGPoint(x: 413, y: by - 11),
                          CGPoint(x: 413, y: by - 4), CGPoint(x: 419, y: by),
                          CGPoint(x: 413, y: by + 4), CGPoint(x: 413, y: by + 11),
                          CGPoint(x: 422, y: by + 11)])
            bug.closeSubpath()
            scale.fill(bug, with: .color(cyan))
        }

        // Pilot's Guide §2.6: Dash airspeed below 20 kt.
        let over = (values[.vne] ?? 0) > 0 && speed > (values[.vne] ?? 0)
        let shownSpeed = speed < 20 ? "---" : "\(Int(speed.rounded()))"
        readout(context, shownSpeed, tip: CGPoint(x: 422, y: middle), width: 100,
                pointsRight: true, background: over ? .red : .black)
    }

    func drawAirData(_ context: GraphicsContext) {
        fill(context, CGRect(x: 322, y: 308, width: 100, height: 48), .black.opacity(0.85))
        for (label, ref, y) in [("TAS", DataRef.trueAirspeed, 320.0), ("GS", .groundSpeed, 343)] {
            text(context, label, at: CGPoint(x: 342, y: y), size: 15, color: .gray)
            text(context, whole(values[ref]), at: CGPoint(x: 398, y: y), size: 17)
        }
        // Pilot's Guide §2.17 (p. 2-53): Tap to toggle OAT / ISA Δ / DALT (Density Altitude).
        fill(context, CGRect(x: 322, y: 360, width: 100, height: 26), .black.opacity(0.85))
        let oat = values[.airTemp]
        let alt = values[.altitude] ?? 0
        if tempMode == 1, let oat {
            let isaDev = oat - (15.0 - 0.00198 * alt)
            text(context, "ISA", at: CGPoint(x: 340, y: 373), size: 14, color: .gray)
            text(context, String(format: "%+.0f°C", isaDev), at: CGPoint(x: 392, y: 373), size: 15)
        } else if tempMode == 2, let oat {
            let dalt = alt + 120.0 * (oat - (15.0 - 0.00198 * alt))
            text(context, "DALT", at: CGPoint(x: 342, y: 373), size: 13, color: .gray)
            text(context, "\(Int(dalt.rounded()))", at: CGPoint(x: 394, y: 373), size: 15)
        } else {
            text(context, "OAT", at: CGPoint(x: 342, y: 373), size: 15, color: .gray)
            text(context, whole(oat) + "°C", at: CGPoint(x: 394, y: 373), size: 17)
        }

        guard windStyle != 3 else { return }
        fill(context, CGRect(x: 322, y: 390, width: 100, height: 58), .black.opacity(0.85))
        // Pilot's Guide §2.16 (p. 2-52): Hide wind ("NO WIND") below 30 kt GS; show "CALM" at <= 2.5 kt.
        guard (values[.groundSpeed] ?? 0) >= 30,
              let from = values[.windFrom], let speed = values[.windSpeed],
              let heading = values[.heading] else {
            text(context, "NO WIND", at: CGPoint(x: 372, y: 419), size: 13, color: .gray)
            return
        }
        if speed <= 2.5 {
            text(context, "CALM", at: CGPoint(x: 372, y: 419), size: 16, color: .white)
            return
        }
        if windStyle == 1 {
            var arrow = context
            arrow.translateBy(x: 345, y: 414)
            arrow.rotate(by: .degrees(from + 180 - heading))
            line(arrow, CGPoint(x: 0, y: 17), CGPoint(x: 0, y: -12), width: 4)
            triangle(arrow, CGPoint(x: 0, y: -19), CGPoint(x: -8, y: -6), CGPoint(x: 8, y: -6), .white)
            text(context, "\(Int(speed.rounded())) KT", at: CGPoint(x: 392, y: 405), size: 15)
            text(context, degrees(from), at: CGPoint(x: 388, y: 434), size: 14)
        } else {
            // Garmin Option 2: Headwind/Tailwind + Crosswind components
            let rel = (from - heading).radians
            let hw = speed * cos(rel)
            let xw = speed * sin(rel)
            text(context, "\(hw >= 0 ? "↓" : "↑") \(Int(abs(hw).rounded())) KT", at: CGPoint(x: 372, y: 406), size: 15)
            text(context, "\(xw >= 0 ? "←" : "→") \(Int(abs(xw).rounded())) KT", at: CGPoint(x: 372, y: 432), size: 15)
        }
    }

    func drawAltitude(_ context: GraphicsContext, now: Date, declutter: Bool) {
        let box = CGRect(x: 784, y: 86, width: 96, height: 218)
        fill(context, box, .black.opacity(0.55))
        let middle = 199.0

        // Selected Altitude box with authentic G500 TXi Altitude Alerter colors (Pilot's Guide §2.7 p. 2-25):
        // - Within 1000 ft : flashing black on WHITE
        // - Within 200 ft : flashing CYAN on black
        // - Deviation > 200 ft : flashing YELLOW on BLUE
        if !declutter {
            let selBox = CGRect(x: 784, y: 52, width: 96, height: 32)
            let flashOn = now < alerts.altitudeFlashUntil && Int(now.timeIntervalSinceReferenceDate * 4) % 2 == 0
            let bgColor: Color
            let fgColor: Color
            let strokeColor: Color
            switch alerts.altitudeState {
            case .within1000 where flashOn:
                bgColor = .white; fgColor = .black; strokeColor = .white
            case .deviated where flashOn:
                bgColor = Color(red: 0.08, green: 0.25, blue: 0.72); fgColor = .yellow; strokeColor = .yellow
            case .deviated:
                bgColor = .black.opacity(0.85); fgColor = amber; strokeColor = amber
            case .within200 where flashOn:
                bgColor = cyan.opacity(0.28); fgColor = cyan; strokeColor = cyan
            default:
                bgColor = .black.opacity(0.85); fgColor = cyan; strokeColor = cyan
            }
            fill(context, selBox, bgColor)
            context.stroke(Path(selBox), with: .color(strokeColor), lineWidth: 1.5)
            if let selected = values[.selectedAltitude] {
                text(context, "\(Int(selected.rounded()))", at: CGPoint(x: selBox.midX, y: selBox.midY),
                     size: 21, color: fgColor)
            }

            // Magenta VNAV target altitude box beside Selected Altitude
            if navigator.vnavOn, let vpath = navigator.vertical {
                let vBox = CGRect(x: 884, y: 52, width: 82, height: 22)
                fill(context, vBox, .black.opacity(0.85))
                context.stroke(Path(vBox), with: .color(magenta), lineWidth: 1)
                text(context, "\(Int(vpath.altitude))", at: CGPoint(x: vBox.midX, y: vBox.midY), size: 15, color: magenta)
            }

            // Barometer box (inHg or hPa, STD BARO + Preset recall per Pilot's Guide §2.7 p. 2-24)
            if let baro = values[.baro] {
                let baroRect = CGRect(x: 784, y: 306, width: 96, height: 32)
                fill(context, baroRect, .black.opacity(0.85))
                context.stroke(Path(baroRect), with: .color(cyan.opacity(0.7)), lineWidth: 1)
                let isStd = abs(baro - 29.92) < 0.005
                let label = baroHpa
                    ? String(format: "%.0f hPa", baro * 33.8639)
                    : (isStd && (values[.altitude] ?? 0) >= 17500 ? "STD BARO" : String(format: "%.2f IN", baro))
                text(context, label, at: CGPoint(x: baroRect.midX, y: baroRect.midY), size: 15, color: cyan)
                if isStd && abs(baroPreset - 29.92) >= 0.005 {
                    let preRect = CGRect(x: 784, y: 339, width: 96, height: 18)
                    fill(context, preRect, .black.opacity(0.8))
                    text(context, String(format: "PRE %.2f", baroPreset),
                         at: CGPoint(x: preRect.midX, y: preRect.midY), size: 11, color: .gray)
                }
            }
        }

        // Glidepath (GPS GP, magenta) or Glideslope (ILS GS, green) with >107° back-course GS suppression!
        let isGPS = Int(values[.source] ?? 2) == 2
        let backCourseGSCutoff: Bool = {
            guard !isGPS, localizerTuned, let hdg = values[.heading], let crs = values[.course] else { return false }
            let diff = abs(normalized(hdg - crs + 180) - 180)
            return diff > 107.0
        }()
        let showPreviewGS = isGPS && (values[.hasVertical] ?? 0) < 1
            && navigator.loadedLocalizer != nil && (values[.nav1HasGs] ?? 0) >= 1
            && values[.nav1Active] == navigator.loadedLocalizer.map({ Double($0.frequency) })
        if !declutter && gpsLOI {
            let loiRect = CGRect(x: 742, y: 90, width: 38, height: 22)
            fill(context, loiRect, .black.opacity(0.9))
            context.stroke(Path(loiRect), with: .color(amber), lineWidth: 1.5)
            text(context, "LOI", at: CGPoint(x: loiRect.midX, y: loiRect.midY), size: 13, color: amber)
        } else if !declutter && !backCourseGSCutoff && (values[.hasVertical] ?? 0) >= 1, let dots = values[.verticalDots] {
            fill(context, CGRect(x: 760, y: 112, width: 20, height: 174), .black.opacity(0.55))
            fill(context, CGRect(x: 760, y: 90, width: 20, height: 20), .black.opacity(0.85))
            text(context, "G", at: CGPoint(x: 770, y: 100), size: 15, color: sourceColor)
            for offset in [-60.0, -30, 30, 60] {
                circle(context, CGPoint(x: 770, y: middle + offset), radius: 4)
            }
            line(context, CGPoint(x: 762, y: middle), CGPoint(x: 778, y: middle), width: 2)
            let y = middle + max(-2.5, min(2.5, dots)) * 30
            triangle(context, CGPoint(x: 770, y: y - 11), CGPoint(x: 778, y: y), CGPoint(x: 762, y: y), sourceColor)
            triangle(context, CGPoint(x: 770, y: y + 11), CGPoint(x: 778, y: y), CGPoint(x: 762, y: y), sourceColor)
        } else if !declutter && showPreviewGS, let dots = values[.nav1Vdef] {
            // Pilot's Guide §2.13 (p. 2-46): All preview indications are GRAY (not cyan)!
            let previewGray = Color(white: 0.72)
            fill(context, CGRect(x: 760, y: 112, width: 20, height: 174), .black.opacity(0.45))
            fill(context, CGRect(x: 760, y: 90, width: 20, height: 20), .black.opacity(0.85))
            text(context, "G", at: CGPoint(x: 770, y: 100), size: 15, color: previewGray)
            let y = middle + max(-2.5, min(2.5, dots)) * 30
            var diamond = Path()
            diamond.addLines([CGPoint(x: 770, y: y - 10), CGPoint(x: 778, y: y),
                              CGPoint(x: 770, y: y + 10), CGPoint(x: 762, y: y)])
            diamond.closeSubpath()
            context.stroke(diamond, with: .color(previewGray), lineWidth: 2)
        }

        let staticFailed = (values[.failStatic] ?? 0) >= 6
        guard !staticFailed, let altitude = values[.altitude] else {
            line(context, CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), width: 3, color: .red)
            line(context, CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.maxX, y: box.minY), width: 3, color: .red)
            flag(context, "ALT", at: CGPoint(x: box.midX, y: middle))
            return
        }
        var scale = context
        scale.clip(to: Path(box))
        let pixelsPerFoot = 0.39

        // Pilot's Guide §2.7 & §2.20 (p. 2-22, 2-55): Ground Awareness Brown/White Hash Band on Altimeter <= 2500 ft AGL.
        if let agl = values[.radioAltitude], agl <= 2500 {
            let groundY = middle + max(0, agl) * pixelsPerFoot
            if groundY < box.maxY {
                let groundRect = CGRect(x: box.minX, y: max(box.minY, groundY),
                                        width: box.width, height: box.maxY - max(box.minY, groundY))
                fill(scale, groundRect, Color(red: 0.42, green: 0.25, blue: 0.10).opacity(0.85))
                var hx = box.minX - 60
                while hx < box.maxX + 60 {
                    line(scale, CGPoint(x: hx, y: groundRect.minY),
                         CGPoint(x: hx + 48, y: groundRect.maxY + 48), width: 1.2, color: .white.opacity(0.45))
                    hx += 16
                }
                line(scale, CGPoint(x: box.minX, y: groundY), CGPoint(x: box.maxX, y: groundY), width: 2, color: amber)
            }
        }

        // 6-second Altitude Trend Vector (magenta bar on left edge of altitude tape).
        if let vs = values[.verticalSpeed], abs(vs) > 50 {
            let deltaFt = vs / 10.0  // 6 seconds = 1/10th of a minute
            let targetY = max(box.minY, min(box.maxY, middle - deltaFt * pixelsPerFoot))
            line(scale, CGPoint(x: 786, y: middle), CGPoint(x: 786, y: targetY), width: 4, color: magenta)
        }

        // Selected altitude notched cyan bug
        if let selected = values[.selectedAltitude] {
            let y = max(box.minY + 12, min(box.maxY - 12, middle - (selected - altitude) * pixelsPerFoot))
            var bug = Path()
            bug.addLines([CGPoint(x: 784, y: y - 13), CGPoint(x: 794, y: y - 13),
                          CGPoint(x: 794, y: y - 5), CGPoint(x: 787, y: y),
                          CGPoint(x: 794, y: y + 5), CGPoint(x: 794, y: y + 13),
                          CGPoint(x: 784, y: y + 13)])
            bug.closeSubpath()
            scale.fill(bug, with: .color(cyan))
        }

        // Garmin Minimums Bug on the altitude tape (magenta when Temp Comped, cyan normal, white <=100 ft, amber <=0 ft).
        let effMin = effectiveMinimums
        if effMin > 0 && !minimumsRA {
            let minAlt = Double(effMin)
            let my = middle - (minAlt - altitude) * pixelsPerFoot
            if my >= box.minY - 14 && my <= box.maxY + 14 {
                let atOrBelow = altitude <= minAlt + 5
                let approaching = altitude <= minAlt + 100
                let bugColor: Color = atOrBelow ? amber : approaching ? .white : (isMinimumsTempComped ? magenta : cyan)
                var mBug = Path()
                mBug.addLines([
                    CGPoint(x: 784, y: my),
                    CGPoint(x: 796, y: my - 6),
                    CGPoint(x: 806, y: my - 6),
                    CGPoint(x: 806, y: my - 2),
                    CGPoint(x: 798, y: my),
                    CGPoint(x: 806, y: my + 2),
                    CGPoint(x: 806, y: my + 6),
                    CGPoint(x: 796, y: my + 6),
                ])
                mBug.closeSubpath()
                scale.fill(mBug, with: .color(bugColor))
                line(scale, CGPoint(x: 784, y: my), CGPoint(x: 808, y: my), width: 2, color: bugColor)
            }
        }

        let first = Int((altitude / 100).rounded()) * 100
        for mark in stride(from: first - 400, through: first + 400, by: 20) {
            let y = middle - (Double(mark) - altitude) * pixelsPerFoot
            let major = mark % 100 == 0
            line(scale, CGPoint(x: 784, y: y), CGPoint(x: major ? 796 : 791, y: y), width: major ? 2 : 1)
            if major {
                text(scale, "\(mark)", at: CGPoint(x: 840, y: y), size: 19)
            }
        }
        readout(context, "\(Int(altitude.rounded()))", tip: CGPoint(x: 784, y: middle), width: 98,
                pointsRight: false, background: .black)

        // Pilot's Guide §2.20 (p. 2-55): Boxed Radar Altitude (RA) readout <= 2500 ft AGL.
        if !declutter, let agl = values[.radioAltitude], agl <= 2500 {
            let step = agl < 200 ? 5.0 : 10.0
            let shownRA = max(0, Int((agl / step).rounded() * step))
            let raRect = CGRect(x: 684, y: 280, width: 72, height: 24)
            fill(context, raRect, .black.opacity(0.88))
            context.stroke(Path(raRect), with: .color(.white.opacity(0.7)), lineWidth: 1)
            text(context, "RA \(shownRA)", at: CGPoint(x: raRect.midX, y: raRect.midY), size: 13, color: .white)
        }
    }

    func drawVerticalSpeed(_ context: GraphicsContext) {
        let tape = CGRect(x: 884, y: 100, width: 34, height: 198)
        fill(context, tape, .black.opacity(0.45))

        // Cyan Selected VS box directly above the VSI tape (cleanly below vBox, zero overlap!)
        if Int(values[.vsMode] ?? 0) == 2 || navigator.vnavCoupled, let selected = values[.selectedVerticalSpeed] {
            let vsBox = CGRect(x: 884, y: 77, width: 72, height: 21)
            fill(context, vsBox, .black.opacity(0.85))
            context.stroke(Path(vsBox), with: .color(cyan), lineWidth: 1)
            text(context, String(format: "%+.0f", selected), at: CGPoint(x: vsBox.midX, y: vsBox.midY), size: 13, color: cyan)
        }

        guard (values[.failStatic] ?? 0) < 6, let rate = values[.verticalSpeed] else {
            if (values[.failStatic] ?? 0) >= 6 {
                flag(context, "VS", at: CGPoint(x: tape.midX, y: tape.midY))
            }
            return
        }
        for thousand in [-2, -1, 1, 2] {
            let y = 199 - Double(thousand) * 45
            line(context, CGPoint(x: 884, y: y), CGPoint(x: 892, y: y), width: 1.5)
            text(context, "\(abs(thousand))", at: CGPoint(x: 904, y: y), size: 14)
        }
        for half in [-1.5, -0.5, 0.5, 1.5] {
            let y = 199 - half * 45
            line(context, CGPoint(x: 884, y: y), CGPoint(x: 889, y: y), width: 1)
        }

        // Magenta VSR (Required Vertical Speed) chevron during VNAV descent!
        if navigator.vnavOn, let vpath = navigator.vertical, vpath.required < -50 {
            let vsrY = 199 - max(-2000, min(2000, vpath.required)) * 0.045
            line(context, CGPoint(x: 885, y: vsrY - 6), CGPoint(x: 896, y: vsrY), width: 3, color: magenta)
            line(context, CGPoint(x: 896, y: vsrY), CGPoint(x: 885, y: vsrY + 6), width: 3, color: magenta)
        }

        // Cyan Selected VS bug
        if Int(values[.vsMode] ?? 0) == 2 || navigator.vnavCoupled, let selected = values[.selectedVerticalSpeed] {
            let bug = 199 - max(-2000, min(2000, selected)) * 0.045
            fill(context, CGRect(x: 884, y: bug - 5, width: 8, height: 10), cyan)
        }

        // Moving white VS pointer with live digits inside (authentic G500 TXi!)
        let y = 199 - max(-2000, min(2000, rate)) * 0.045
        let rounded = Int((rate / 50).rounded()) * 50
        var ptr = Path()
        ptr.move(to: CGPoint(x: 884, y: y))
        ptr.addLine(to: CGPoint(x: 896, y: y - 11))
        ptr.addLine(to: CGPoint(x: 944, y: y - 11))
        ptr.addLine(to: CGPoint(x: 944, y: y + 11))
        ptr.addLine(to: CGPoint(x: 896, y: y + 11))
        ptr.closeSubpath()
        context.fill(ptr, with: .color(.black))
        context.stroke(ptr, with: .color(.white), lineWidth: 1.5)
        if abs(rounded) >= 100 {
            text(context, "\(rounded)", at: CGPoint(x: 920, y: y), size: 12, color: .white)
        }
    }
}
