import Foundation

extension Navigator {
    /// Rebuilds the message list from what is true now.
    func refreshAdvisories() {
        var now: [String] = []
        let values = liveValues
        let leg = target?.leg

        if (values[.gpsFailure] ?? 0) >= 6 {
            now.append("GPS position lost. Do not use GPS for navigation.")
            if leg?.kind == .approach { now.append("Abort approach: GPS position lost.") }
        }
        if (values[.failAhars] ?? 0) >= 6 { now.append("AHRS failure: cross-check GI 275 standby.") }
        if (values[.failPitot] ?? 0) >= 6 || (values[.failStatic] ?? 0) >= 6 {
            now.append("Air data failure: verify pitot/static instruments.")
        }
        if !pendingImports.isEmpty {
            let latest = pendingImports[0]
            now.append("Flight Stream: \(latest.name) imported — preview in Flight Plan or Catalog.")
        }
        if let leftKg = values[.fuelLeft], let rightKg = values[.fuelRight],
           (values[.autopilot] ?? 0) >= 1 {
            let imbalanceGal = EngineComputer.tankGallons(abs(leftKg - rightKg))
            if imbalanceGal > 15.0 {
                now.append(String(format: "GFC 500 Limit: Fuel imbalance %.1f gal (> 15 gal)", imbalanceGal))
            }
        }
        if (values[.autopilot] ?? 0) >= 1, leg?.kind == .approach,
           let agl = values[.radioAltitude], agl < 200, (values[.groundSpeed] ?? 0) > 40 {
            now.append("GFC 500 Limit: Disengage AP below 200 ft AGL on approach")
        }
        if tempCompEnabled, let t = destTempC {
            now.append(String(format: "Cold Temp Comp active (%.0f°C · Elev %.0f ft)", t, destinationElevationFt))
        }
        let sg = SmartGlide.shared
        if sg.isActive {
            if let sel = sg.activeAirport {
                now.append("Smart Glide Active → \(sel.airport.ident) (Est. \(Int(sel.marginFt)) ft AGL · Vg \(sg.vgKtInt) kt)")
                if sel.distanceNM <= 2.0 {
                    now.append("Smart Glide: Approaching Airport \(sel.airport.ident)")
                }
                if sel.marginFt < 500 {
                    now.append("Smart Glide: \(sel.airport.ident) below 500 ft minimum arrival AGL")
                }
            } else {
                now.append("Smart Glide Active — No reachable airport within glide range")
            }
            now.append("Smart Glide: Check fuel selector / switch fuel tanks & emergency checklist")
        }
        if let guidance {
            if let message { now.append(message) }
            let speed = values[.groundSpeed] ?? 0
            if speed > 40 && !suspended && !guidance.isFrom && guidance.distance / speed * 3600 < 15 {
                now.append("Arriving at \(guidance.to.ident)")
            }
            if let top = vertical?.toTop, top <= 60 {
                now.append("Top of descent within 1 minute")
            }
            if vnavArmed && !vnavCoupled, let path = vertical, let selected = values[.selectedAltitude],
               let alt = values[.altitude], path.altitude < alt - 50, selected >= alt - 75 {
                now.append("VNAV: Lower Selected Altitude to capture path")
            }
            if let limit = guidance.to.speed, (values[.airspeed] ?? 0) > Double(limit) + 5 {
                now.append("Speed limit \(limit) kt at \(guidance.to.ident)")
            }
            if leg?.kind == .approach && leg?.missed != true, let localizer = localizerAhead,
               guidance.distance < 15 {
                if values[.nav1Active] != Double(localizer) {
                    now.append(String(format: "Tune NAV 1 to %.2f for the localizer", Double(localizer) / 100))
                } else if leg?.role == .map && values[.source] == 2 {
                    now.append("Localizer approach: switch CDI to VLOC")
                }
            }
        }
        if timerFrom > 0 {
            let running = timerStart.map { Date().timeIntervalSince($0) } ?? 0
            if timerBanked + running >= timerFrom { now.append("Timer expired") }
        }

        guard now != advisories else { return }
        // Lit again only for something new; a changing number is not new.
        func kind(_ text: String) -> String { String(text.filter { !$0.isNumber }) }
        let before = Set(advisories.map(kind))
        if now.contains(where: { !before.contains(kind($0)) }) { unread = true }
        if now.isEmpty { unread = false }
        advisories = now
    }

    private var localizerAhead: Int? {
        plan.compactMap { $0.leg?.localizer }.first
    }

    // MARK: - VNAV coupled to the autopilot (GFC 500 VNAV + ALTV)

    /// The VNAV key. Arms the mode, or cancels it.
    func toggleVNAV() {
        vnavArmed.toggle()
        if !vnavArmed {
            vnavCoupled = false
            vnavAltCaptured = nil
        }
    }

    /// Rolling the GFC 500 pitch wheel while VNAV is coupled hands control smoothly to VS mode.
    func cancelVNAVForPitchWheel() {
        if vnavCoupled || vnavAltCaptured != nil {
            vnavCoupled = false
            vnavArmed = false
            vnavAltCaptured = nil
        }
    }

    /// Flies the Garmin VNAV path through X-Plane's VS mode, honoring ALT SEL (ALTS),
    /// intermediate constraints (ALTV), and all GFC 500 AFMS §4 (p. 4-4) inhibit conditions.
    func flyVNAV() {
        guard vnavArmed || vnavCoupled || vnavAltCaptured != nil else { return }
        let values = liveValues
        guard let altitude = values[.altitude], let selected = values[.selectedAltitude] else { return }
        let inVS = (values[.vsMode] ?? 0) == 2
        let inAlt = (values[.altitudeMode] ?? 0) == 2
        let apOrFd = (values[.autopilot] ?? 0) >= 1 || (values[.director] ?? 0) >= 1

        // AFMS §4 (p. 4-4): VNAV inhibited if non-GPS, VNAV off, OBS, Parallel Track, LOI/DR, or on ground.
        let isGPS = Int(values[.source] ?? 2) == 2
        let onGround = (values[.groundSpeed] ?? 0) < 35
        let gpsLost = (values[.gpsFailure] ?? 0) >= 6
        if !apOrFd || !vnavOn || !isGPS || obsCourse != nil || offsetMiles != 0 || gpsLost || onGround {
            vnavCoupled = false
            vnavAltCaptured = nil
            if !isGPS || obsCourse != nil || offsetMiles != 0 || gpsLost { vnavArmed = false }
            return
        }

        // If GP or GS captures, VNAV automatically hands off to approach vertical guidance.
        if (values[.glideslopeMode] ?? 0) == 2 {
            vnavCoupled = false
            vnavArmed = false
            vnavAltCaptured = nil
            return
        }

        if let captured = vnavAltCaptured {
            // Holding an intermediate VNAV constraint (ALTV) above ALT SEL.
            // Wait until the next lower constraint reaches TOD, or cancel if pilot changes mode.
            if let path = vertical, path.toTop == nil, let dev = path.deviation,
               dev > -50, path.altitude < captured - 50, selected <= altitude - 75 {
                vnavAltCaptured = nil
                if !inVS { keypress(.verticalSpeed) }
                vnavCoupled = true
                coupledAt = Date()
            } else if !inAlt && !inVS {
                vnavAltCaptured = nil
                vnavArmed = false
            }
            return
        }

        if vnavCoupled {
            let settled = Date().timeIntervalSince(coupledAt) > 1.5
            // Altitude capture (ALTS) or switching to IAS/PIT ends VNAV.
            if settled && (!inVS || inAlt) {
                vnavCoupled = false
                vnavArmed = false
                return
            }
            guard settled else { return }
            guard let path = vertical else {
                vnavCoupled = false
                return
            }
            // Disengage if pilot dialed ALT SEL at or above current altitude.
            if selected >= altitude + 20 {
                vnavCoupled = false
                return
            }
            // Garmin rule: never descend below the higher of ALT SEL and the VNAV constraint floor.
            let floorAlt = max(selected, path.altitude)
            if altitude <= floorAlt + 60 {
                if path.altitude > selected + 50 {
                    // Intermediate step-down constraint above ALT SEL -> capture ALTV!
                    vnavCoupled = false
                    vnavAltCaptured = path.altitude
                    command(.selectedVerticalSpeed, 0)
                    if !inAlt { keypress(.altitude) }
                } else {
                    // Reaching ALT SEL -> maintain gentle closing descent so X-Plane ALTS captures naturally.
                    let remainingFt = altitude - selected
                    let closing: Double = remainingFt > 30 ? -200 : -100
                    if values[.selectedVerticalSpeed] != closing { command(.selectedVerticalSpeed, closing) }
                }
                return
            }
            var rate = 0.0
            if path.toTop == nil, let deviation = path.deviation {
                rate = min(max(path.target - deviation * 4, -2000), -100)
            }
            let wanted = (rate / 100).rounded() * 100
            if values[.selectedVerticalSpeed] != wanted { command(.selectedVerticalSpeed, wanted) }
        } else {
            // Armed (white VNAV): capture when reaching TOD and ALT SEL is set below aircraft.
            guard let path = vertical, path.toTop == nil, let deviation = path.deviation,
                  deviation > -60, path.altitude < altitude - 50,
                  selected <= altitude - 75 else { return }
            if !inVS { keypress(.verticalSpeed) }
            vnavCoupled = true
            coupledAt = Date()
        }
    }

    // MARK: - Along track

    /// Adds a waypoint a distance before or after one in the plan, on the leg.
    func insertAlongTrack(_ index: Int, miles: Double, before: Bool) {
        guard plan.indices.contains(index) else { return }
        let other = before ? index - 1 : index + 1
        guard plan.indices.contains(other) else { return }
        let base = plan[index]
        let length = base.point.distance(to: plan[other].point)
        guard miles > 0, miles < length else { return }
        let point = base.point.moved(miles, course: base.point.bearing(to: plan[other].point))
        let amount = miles == miles.rounded() ? String(Int(miles)) : String(format: "%.1f", miles)
        let waypoint = Waypoint(ident: base.ident + (before ? "-" : "+") + amount, type: "F",
                                lat: point.lat, lon: point.lon, region: base.region)
        var added = waypoint
        // Stays part of the procedure it sits inside.
        if let leg = base.leg {
            added.leg = LegInfo(kind: leg.kind, name: leg.name)
            added.leg?.missed = leg.missed
        }
        insert(added, at: before ? index : index + 1)
    }
}
