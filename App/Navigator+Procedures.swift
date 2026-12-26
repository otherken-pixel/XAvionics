import Foundation

extension Navigator {
    // MARK: - Procedures

    /// Puts a procedure into the flight plan, replacing one of the same kind.
    /// Returns the index of its first waypoint.
    /// Per GTN Xi Pilot's Guide (p. 3-144):
    /// - Loading (without activating) an approach keeps the destination airport in the en route flight plan.
    /// - Loading a new approach while flying a missed approach preserves active missed legs as En Route.
    @discardableResult
    func load(_ legs: [Waypoint], kind: ProcedureKind, airport: Waypoint) -> Int {
        let target = self.target
        if kind == .approach && target?.leg?.missed == true, let cur = active, plan.indices.contains(cur) {
            // Move active & remaining missed approach legs into En Route so guidance stays active.
            for idx in cur..<plan.count where plan[idx].leg?.kind == .approach && plan[idx].leg?.missed == true {
                plan[idx].leg = nil
            }
        }
        plan.removeAll { $0.leg?.kind == kind }
        var start: Int
        switch kind {
        case .departure:
            if plan.first?.ident != airport.ident { plan.insert(airport, at: 0) }
            start = 1
        case .arrival:
            start = plan.firstIndex { $0.leg?.kind == .approach }
                ?? plan.lastIndex { $0.ident == airport.ident && $0.type == "A" } ?? plan.count
        case .approach:
            start = plan.count
        }
        plan.insert(contentsOf: legs, at: start)
        if let target, let index = plan.firstIndex(of: target) {
            active = index
            offPlan = nil
        } else if active != nil {
            stop()
        }
        save()
        if kind == .approach {
            autoLoadLocalizerStandby()
        } else {
            activatePlan()
        }
        return start
    }

    /// Per Garmin GTN 650Xi Pilot's Guide: loading or activating an ILS/LOC approach
    /// automatically populates the published localizer frequency into NAV1 Standby
    /// (without overwriting NAV1 Active — the pilot flip-flops when ready).
    func autoLoadLocalizerStandby() {
        guard !isCompanionSlave, let loc = loadedLocalizer else { return }
        let activeFreq = Int((liveValues[.nav1Active] ?? 0).rounded())
        let standbyFreq = Int((liveValues[.nav1Standby] ?? 0).rounded())
        guard activeFreq != loc.frequency && standbyFreq != loc.frequency else { return }
        command(.nav1Standby, Double(loc.frequency))
    }

    func activateProcedure(at start: Int) {
        guard plan.indices.contains(start) else { return }
        switchedToVLOC = false
        missedArmed = false
        hilptDeclinedIndex = nil
        autoLoadLocalizerStandby()
        directTo(plan[start])
    }

    func removeProcedure(_ kind: ProcedureKind) {
        if target?.leg?.kind == kind { stop() }
        let target = self.target
        plan.removeAll { $0.leg?.kind == kind }
        if let target, active != nil { active = plan.firstIndex(of: target) }
        save()
    }

    var hasApproach: Bool { plan.contains { $0.leg?.kind == .approach } }
    var approachStart: Int? { plan.firstIndex { $0.leg?.kind == .approach } }

    /// Pilot confirmed flying the Hold-in-Lieu of Procedure Turn.
    func acceptHILPT() {
        hilptPrompt = false
    }

    /// Pilot chose "NoPT / Continue" on the HILPT prompt: skip the course reversal and sequence inbound.
    func skipHILPT() {
        hilptPrompt = false
        if let active { hilptDeclinedIndex = active }
    }

    /// GTN pilot guide: activated early, guidance stays on the final approach
    /// course to the missed approach point and then sequences on by itself.
    /// Automatically switches CDI from VLOC back to GPS!
    func activateMissed() {
        guard let index = plan.firstIndex(where: { $0.leg?.missed == true }) else { return }
        missedPrompt = false
        // Garmin GTN Xi automatically switches CDI back to GPS on Missed Approach activation.
        if Int(liveValues[.source] ?? 2) != 2 {
            command(.source, 2)
        }
        if let current = active, current < index, plan[current].leg?.kind == .approach, !suspended {
            missedArmed = true
        } else if suspended && target?.leg?.role == .map {
            unsuspend()
        } else {
            offPlan = nil
            obsCourse = nil
            suspended = false
            sequence(to: index)
            update()
        }
    }

    /// Called when the pilot presses TO/GA on the GFC 500 / yoke.
    /// On a real GTN Xi + GFC 500, pressing TO/GA during an approach activates/unsuspends
    /// the missed approach and switches CDI back to GPS.
    func handleGoAround() {
        guard hasApproach else { return }
        if target?.leg?.kind == .approach || suspended || missedPrompt {
            activateMissed()
        }
    }

    /// Join the final approach course outside the final approach fix.
    func vectorsToFinal(from start: Int) {
        guard let faf = plan.indices.first(where: { $0 >= start && plan[$0].leg?.role == .faf }) else { return }
        offPlan = nil
        obsCourse = nil
        origin = nil
        suspended = false
        switchedToVLOC = false
        missedArmed = false
        hilptPrompt = false
        pattern = nil
        isVectored = true
        active = faf
        autoLoadLocalizerStandby()
        update()
    }

    /// The UNSUSP key: let sequencing carry on.
    func unsuspend() {
        missedPrompt = false
        suspended = false
        // In a hold, sequencing carries on at the next crossing of the fix.
        if pattern != nil { return update() }
        if let index = active, index + 1 < plan.count { sequence(to: index + 1) }
        update()
    }

    func sequence(to index: Int) {
        pattern = nil
        isVectored = false
        origin = plan[index].leg?.direct == true ? position : nil
        active = index
        if let directIdx = vnavDirectTargetIndex, index > directIdx {
            vnavDirectTargetIndex = nil
            vnavDirectAngle = nil
        }
    }

    /// Hands the GPS needles back to X-Plane.
    func release() {
        guard overriding else { return }
        link?.write("sim/operation/override/override_gps", 0)
        overriding = false
        // X-Plane writes its own values now: next time, all of ours have to be sent again.
        lastDrivenRadios.removeAll()
    }

    func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(plan), forKey: "plan")
    }

}
