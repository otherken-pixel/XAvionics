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
        if let guidance {
            if let message { now.append(message) }
            let speed = values[.groundSpeed] ?? 0
            if speed > 40 && !suspended && !guidance.isFrom && guidance.distance / speed * 3600 < 15 {
                now.append("Arriving at \(guidance.to.ident)")
            }
            if let top = vertical?.toTop, top <= 60 { now.append("Top of descent within 1 minute") }
            if let limit = guidance.to.speed, (values[.airspeed] ?? 0) > Double(limit) + 5 {
                now.append("Speed limit \(limit) kt at \(guidance.to.ident)")
            }
            if leg?.kind == .approach && leg?.missed != true, let localizer = localizerAhead,
               guidance.distance < 15 {
                if values[.nav1Active] != Double(localizer) {
                    now.append(String(format: "Tune NAV 1 to %.2f for the localizer", Double(localizer) / 100))
                } else if leg?.role == .map && values[.source] == 2 {
                    now.append("Localizer approach: CDI is still on GPS")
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

    // MARK: - VNAV coupled to the autopilot

    /// The VNAV key. Arms the mode, or cancels it.
    func toggleVNAV() {
        vnavArmed.toggle()
        if !vnavArmed { vnavCoupled = false }
    }

    /// Flies the advisory path through X-Plane's vertical speed mode.
    func flyVNAV() {
        guard vnavArmed || vnavCoupled else { return }
        let values = liveValues
        guard let altitude = values[.altitude] else { return }
        let inVS = (values[.vsMode] ?? 0) == 2

        if vnavCoupled {
            let settled = Date().timeIntervalSince(coupledAt) > 1.5
            // Altitude capture or another mode key ends VNAV.
            if settled && (!inVS || (values[.altitudeMode] ?? 0) == 2) {
                vnavCoupled = false
                vnavArmed = false
                return
            }
            guard settled else { return }
            var rate = 0.0
            if let path = vertical, path.toTop == nil, let deviation = path.deviation,
               altitude > path.altitude + 30 {
                rate = min(max(path.target - deviation * 4, -2000), 0)
            }
            let wanted = (rate / 100).rounded() * 100
            if values[.selectedVerticalSpeed] != wanted { command(.selectedVerticalSpeed, wanted) }
        } else {
            guard let path = vertical, path.toTop == nil, let deviation = path.deviation, deviation > -50,
                  path.altitude < altitude - 50,
                  // As on the GFC 500, the selected altitude has to be below the aircraft.
                  let selected = values[.selectedAltitude], selected <= altitude - 75,
                  (values[.autopilot] ?? 0) >= 1 || (values[.director] ?? 0) >= 1 else { return }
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
