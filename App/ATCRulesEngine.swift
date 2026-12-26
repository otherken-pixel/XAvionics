import Foundation

/// One legal ATC instruction with exact app-computed parameters (Spec 2.2).
/// Gemini selects from this list and phrases the transmission; it never computes headings, altitudes, or frequencies.
struct AllowedATCAction: Codable, Equatable, Sendable {
    let id: String
    let kind: String
    let summary: String
    let exactAltitudeFt: Int?
    let exactHeadingMag: Int?
    let exactSquawk: Int?
    let exactRunway: String?
    let exactApproach: String?
    let exactHandoffStation: String?
    let exactHandoffFreqKhz: Int?
    let exactHandoffRole: String?
    let allowTakeoffClearance: Bool
    let allowLandingClearance: Bool
}

/// Logged record whenever a Gemini reply is rejected by `ATCReplyValidator` (Spec 2.3).
struct RejectedReplyRecord: Codable, Equatable, Sendable {
    let timestamp: Date
    let attempt: Int
    let spokenText: String
    let reasons: [String]
}

struct ReplyValidationResult: Equatable, Sendable {
    let isValid: Bool
    let reasons: [String]

    static let valid = ReplyValidationResult(isValid: true, reasons: [])
}

enum ATCRulesEngine {
    // MARK: - 2.2 Allowed Actions Computation

    /// Computes the exact legal ATC actions and exact values for the current aircraft & clearance state.
    static func allowedActions(
        position: IFRWorldSnapshot.PositionState,
        clearance: ClearanceState,
        filedPlan: IFRWorldSnapshot.FiledIFRPlan,
        weather: IFRWorldSnapshot.WeatherContext,
        tactical: IFRWorldSnapshot.ApproachVectorHint?,
        availableApproaches: [IFRWorldSnapshot.AvailableApproach],
        nearbyFacilities: [IFRWorldSnapshot.FacilityFreq],
        currentARTCC: IFRWorldSnapshot.ARTCCInfo,
        mva: SafeAltitudeEstimate?,
        triggerReason: String
    ) -> [AllowedATCAction] {
        var actions: [AllowedATCAction] = []
        let role = clearance.activeFacilityRole
        let dep = filedPlan.departure
        let dst = filedPlan.destination

        let safeFloorFt = minimumSafeAltitudeFt(
            clearance: clearance,
            position: position,
            availableApproaches: availableApproaches,
            mva: mva
        )

        // Always allow safe conversational / clarification / emergency / unable replies
        actions.append(AllowedATCAction(
            id: "say_again_or_clarify",
            kind: "clarify",
            summary: "Acknowledge, ask 'say again' / 'say request' / 'say intentions', or handle emergency/unable without inventing values",
            exactAltitudeFt: clearance.assignedAltFt,
            exactHeadingMag: clearance.assignedHdgMag,
            exactSquawk: nil, exactRunway: nil, exactApproach: nil,
            exactHandoffStation: nil, exactHandoffFreqKhz: nil, exactHandoffRole: nil,
            allowTakeoffClearance: false, allowLandingClearance: false
        ))

        // On ground actions
        if position.onGround {
            // IFR clearance (Clearance / Ground / local Approach / Center)
            if role == "clearance" || role == "ground" || role == "approach" || role == "center" {
                let initAlt = min(filedPlan.cruiseAltFt, max(safeFloorFt ?? 3000, ((position.altFt + 2200) / 1000) * 1000))
                let depFac = nearbyFacilities.first(where: { $0.airport == dep && ($0.role == "departure" || $0.role == "approach") })
                let depFreq = depFac?.frequencyKhz ?? currentARTCC.frequencyKhz
                let depName = depFac?.name ?? currentARTCC.name
                let gnd = nearbyFacilities.first(where: { $0.airport == dep && $0.role == "ground" })
                actions.append(AllowedATCAction(
                    id: "issue_ifr_clearance",
                    kind: "clearance",
                    summary: "Issue IFR CRAFT clearance to \(dst), maintain \(initAlt), expect \(filedPlan.cruiseAltFt), dep \(String(format: "%.3f", Double(depFreq)/1000.0)) (\(depName)), squawk \(String(format: "%04d", clearance.assignedSquawk ?? 4512))",
                    exactAltitudeFt: initAlt,
                    exactHeadingMag: nil,
                    exactSquawk: clearance.assignedSquawk,
                    exactRunway: nil, exactApproach: nil,
                    exactHandoffStation: gnd?.name,
                    exactHandoffFreqKhz: gnd?.frequencyKhz,
                    exactHandoffRole: gnd != nil ? "ground" : nil,
                    allowTakeoffClearance: false, allowLandingClearance: false
                ))
            }

            // Ground taxi
            if role == "ground" || role == "tower" {
                let twr = nearbyFacilities.first(where: { $0.airport == dep && $0.role == "tower" })
                actions.append(AllowedATCAction(
                    id: "issue_taxi",
                    kind: "taxi",
                    summary: weather.activeDepRunway.map { "Taxi to runway \(ReadbackItem.displayRunway($0)) using ONLY listed depTaxiways" }
                        ?? "Taxi to active runway without inventing a runway or taxiway",
                    exactAltitudeFt: nil, exactHeadingMag: nil, exactSquawk: nil,
                    exactRunway: weather.activeDepRunway, exactApproach: nil,
                    exactHandoffStation: twr?.name,
                    exactHandoffFreqKhz: twr?.frequencyKhz,
                    exactHandoffRole: twr != nil ? "tower" : nil,
                    allowTakeoffClearance: false, allowLandingClearance: false
                ))
            }

            // Tower takeoff / LUAW (ONLY when role == tower, onGround, and real runway exists)
            if role == "tower", let depRwy = weather.activeDepRunway {
                actions.append(AllowedATCAction(
                    id: "cleared_for_takeoff",
                    kind: "takeoff",
                    summary: "Clear for takeoff or line up and wait on runway \(ReadbackItem.displayRunway(depRwy)) (only if pilot requested departure)",
                    exactAltitudeFt: clearance.assignedAltFt, exactHeadingMag: clearance.assignedHdgMag, exactSquawk: nil,
                    exactRunway: depRwy, exactApproach: nil,
                    exactHandoffStation: nil, exactHandoffFreqKhz: nil, exactHandoffRole: nil,
                    allowTakeoffClearance: true, allowLandingClearance: false
                ))
            }
            return actions
        }

        // Airborne actions
        let curAlt = max(clearance.assignedAltFt ?? filedPlan.cruiseAltFt, safeFloorFt ?? 0)
        actions.append(AllowedATCAction(
            id: "maintain_or_amend_altitude",
            kind: "altitude",
            summary: "Maintain \(curAlt) ft (never assign below safe floor \(safeFloorFt ?? curAlt) ft) or resume own navigation",
            exactAltitudeFt: curAlt,
            exactHeadingMag: clearance.assignedHdgMag,
            exactSquawk: clearance.assignedSquawk,
            exactRunway: nil, exactApproach: nil,
            exactHandoffStation: nil, exactHandoffFreqKhz: nil, exactHandoffRole: nil,
            allowTakeoffClearance: false, allowLandingClearance: false
        ))

        // Approach vectoring / PTAC (strictly from computeVectorGeometry)
        if let hint = tactical, role == "approach" || role == "center" {
            let safeVectorAlt = max(hint.minSafeAltFt, safeFloorFt ?? hint.minSafeAltFt)
            if let mismatch = hint.runwayMismatchWarning {
                actions.append(AllowedATCAction(
                    id: "ask_approach_intentions",
                    kind: "approach_mismatch",
                    summary: mismatch,
                    exactAltitudeFt: safeVectorAlt, exactHeadingMag: nil, exactSquawk: nil,
                    exactRunway: hint.runway, exactApproach: nil,
                    exactHandoffStation: nil, exactHandoffFreqKhz: nil, exactHandoffRole: nil,
                    allowTakeoffClearance: false, allowLandingClearance: false
                ))
            } else if hint.canIssueApproachClearance && !hint.needsResequence {
                actions.append(AllowedATCAction(
                    id: "issue_ptac_approach",
                    kind: "ptac",
                    summary: "PTAC: heading \(String(format: "%03d", hint.interceptHeadingMag)), maintain \(safeVectorAlt) until established, cleared \(IFRControllerDirector.spokenApproachName(approachTitle: hint.approachName, runway: hint.runway))",
                    exactAltitudeFt: safeVectorAlt,
                    exactHeadingMag: hint.interceptHeadingMag,
                    exactSquawk: nil,
                    exactRunway: hint.runway,
                    exactApproach: hint.approachName,
                    exactHandoffStation: nil, exactHandoffFreqKhz: nil, exactHandoffRole: nil,
                    allowTakeoffClearance: false, allowLandingClearance: false
                ))
            } else {
                actions.append(AllowedATCAction(
                    id: "vector_resequence",
                    kind: "resequence",
                    summary: "Vector heading \(String(format: "%03d", hint.interceptHeadingMag)), maintain \(safeVectorAlt) to re-sequence (DO NOT issue approach clearance)",
                    exactAltitudeFt: safeVectorAlt,
                    exactHeadingMag: hint.interceptHeadingMag,
                    exactSquawk: nil,
                    exactRunway: nil, exactApproach: nil,
                    exactHandoffStation: nil, exactHandoffFreqKhz: nil, exactHandoffRole: nil,
                    allowTakeoffClearance: false, allowLandingClearance: false
                ))
            }
        }

        // Tower landing / pattern clearance (ONLY when role == tower, airborne, real runway exists)
        if role == "tower", let rwy = clearance.clearedRunway ?? weather.activeDstRunway {
            actions.append(AllowedATCAction(
                id: "cleared_to_land_or_option",
                kind: "landing",
                summary: "Clear to land / touch-and-go / stop-and-go / the option on runway \(ReadbackItem.displayRunway(rwy)) (only if pilot requested arrival)",
                exactAltitudeFt: nil, exactHeadingMag: nil, exactSquawk: nil,
                exactRunway: rwy, exactApproach: nil,
                exactHandoffStation: nil, exactHandoffFreqKhz: nil, exactHandoffRole: nil,
                allowTakeoffClearance: false, allowLandingClearance: true
            ))
        }

        // Legal handoffs from real facilities only
        if role == "tower" {
            let depFac = nearbyFacilities.first(where: { $0.airport == dep && ($0.role == "departure" || $0.role == "approach") })
            actions.append(AllowedATCAction(
                id: "handoff_departure",
                kind: "handoff",
                summary: "Handoff to \(depFac?.name ?? currentARTCC.name) on \(String(format: "%.3f", Double(depFac?.frequencyKhz ?? currentARTCC.frequencyKhz)/1000.0))",
                exactAltitudeFt: nil, exactHeadingMag: nil, exactSquawk: nil,
                exactRunway: nil, exactApproach: nil,
                exactHandoffStation: depFac?.name ?? currentARTCC.name,
                exactHandoffFreqKhz: depFac?.frequencyKhz ?? currentARTCC.frequencyKhz,
                exactHandoffRole: depFac != nil ? "departure" : "center",
                allowTakeoffClearance: false, allowLandingClearance: false
            ))
        }
        if role == "center" || role == "departure" {
            if let app = nearbyFacilities.first(where: { $0.airport == dst && $0.role == "approach" }) {
                actions.append(AllowedATCAction(
                    id: "handoff_approach",
                    kind: "handoff",
                    summary: "Handoff to \(app.name) on \(String(format: "%.3f", Double(app.frequencyKhz)/1000.0))",
                    exactAltitudeFt: curAlt, exactHeadingMag: nil, exactSquawk: nil,
                    exactRunway: nil, exactApproach: nil,
                    exactHandoffStation: app.name,
                    exactHandoffFreqKhz: app.frequencyKhz,
                    exactHandoffRole: "approach",
                    allowTakeoffClearance: false, allowLandingClearance: false
                ))
            }
            if abs(currentARTCC.frequencyKhz - clearance.activeFacilityFreqKhz) >= 6 {
                actions.append(AllowedATCAction(
                    id: "handoff_artcc",
                    kind: "handoff",
                    summary: "Handoff to \(currentARTCC.name) on \(String(format: "%.3f", Double(currentARTCC.frequencyKhz)/1000.0))",
                    exactAltitudeFt: nil, exactHeadingMag: nil, exactSquawk: nil,
                    exactRunway: nil, exactApproach: nil,
                    exactHandoffStation: currentARTCC.name,
                    exactHandoffFreqKhz: currentARTCC.frequencyKhz,
                    exactHandoffRole: "center",
                    allowTakeoffClearance: false, allowLandingClearance: false
                ))
            }
        }
        if role == "approach" {
            if let twr = nearbyFacilities.first(where: { $0.airport == dst && $0.role == "tower" }) {
                actions.append(AllowedATCAction(
                    id: "handoff_tower",
                    kind: "handoff",
                    summary: "Handoff to \(twr.name) on \(String(format: "%.3f", Double(twr.frequencyKhz)/1000.0))",
                    exactAltitudeFt: nil, exactHeadingMag: nil, exactSquawk: nil,
                    exactRunway: nil, exactApproach: nil,
                    exactHandoffStation: twr.name,
                    exactHandoffFreqKhz: twr.frequencyKhz,
                    exactHandoffRole: "tower",
                    allowTakeoffClearance: false, allowLandingClearance: false
                ))
            } else {
                let ctaf = nearbyFacilities.first(where: { $0.airport == dst && $0.role == "ctaf" })
                actions.append(AllowedATCAction(
                    id: "release_to_advisory",
                    kind: "untowered_release",
                    summary: "Issue FAA 4-2-10 / 4-8-8: report cancellation of IFR, change to advisory frequency approved",
                    exactAltitudeFt: nil, exactHeadingMag: nil, exactSquawk: nil,
                    exactRunway: nil, exactApproach: nil,
                    exactHandoffStation: ctaf?.name,
                    exactHandoffFreqKhz: ctaf?.frequencyKhz,
                    exactHandoffRole: ctaf != nil ? "ctaf" : nil,
                    allowTakeoffClearance: false, allowLandingClearance: false
                ))
            }
        }

        return actions
    }

    /// Computes the minimum legal altitude floor (terrain MVA when available, else published altitude / current assignment).
    static func minimumSafeAltitudeFt(
        clearance: ClearanceState,
        position: IFRWorldSnapshot.PositionState,
        availableApproaches: [IFRWorldSnapshot.AvailableApproach],
        mva: SafeAltitudeEstimate?
    ) -> Int? {
        if let mvaFt = mva?.estimatedMvaFt {
            return mvaFt
        }
        // Terrain data missing: never vector below published altitude or current assignment (Spec 2.4)
        let published = availableApproaches.compactMap(\.minSafeAltFt).min()
        if let published, let assigned = clearance.assignedAltFt {
            return min(published, assigned)
        }
        return published ?? clearance.assignedAltFt
    }
}

// MARK: - 2.3 Reply Checker (Safety, Data Grounding, Consistency & Callsign Gate)

enum ATCReplyValidator {
    static func validate(
        response: GeminiATCResponse,
        snapshot: IFRWorldSnapshot
    ) -> ReplyValidationResult {
        guard response.shouldRespond else { return .valid }
        var reasons: [String] = []
        let spoken = response.spokenText
        let low = spoken.lowercased()
        let parsed = ATCEngine.parseAviationReadback(spoken)

        // 1. Callsign check: spoken text must address the pilot's callsign
        if !containsValidCallsign(spoken: spoken, snapshot: snapshot) {
            reasons.append("Missing or wrong callsign (expected \(snapshot.spokenCallsign) or \(snapshot.shortCallsign)).")
        }

        // 2. Facility & Frequency grounding: every handoff & spoken frequency must exist in snapshot data
        let validFreqs = Set(snapshot.nearbyFacilities.map(\.frequencyKhz) + [snapshot.currentARTCC.frequencyKhz])
        if let handoff = response.handoff {
            if !validFreqs.contains(where: { abs($0 - handoff.frequencyKhz) <= 5 }) {
                reasons.append("Invented handoff frequency \(String(format: "%.3f", Double(handoff.frequencyKhz) / 1000.0)) MHz not in facility data.")
            }
            let validNames = snapshot.nearbyFacilities.map { $0.name.lowercased() } + [snapshot.currentARTCC.name.lowercased()]
            let hName = handoff.stationName.lowercased()
            if !validNames.contains(where: { $0.contains(hName) || hName.contains($0) }) &&
               !snapshot.nearbyFacilities.contains(where: { abs($0.frequencyKhz - handoff.frequencyKhz) <= 5 }) {
                reasons.append("Invented handoff facility '\(handoff.stationName)' not in facility data.")
            }
        }
        for spokenKhz in parsed.frequenciesKhz {
            if !validFreqs.contains(where: { abs($0 - spokenKhz) <= 5 }) {
                reasons.append("Spoken frequency \(String(format: "%.3f", Double(spokenKhz) / 1000.0)) MHz does not exist in facility data.")
            }
        }

        // 3. Runway grounding: every structured & spoken runway must exist in airport/approach data
        var validRunways: Set<String> = []
        for r in snapshot.depRunways + snapshot.dstRunways {
            validRunways.insert(ReadbackItem.canonicalRunway(r))
        }
        if let r = snapshot.weather.activeDepRunway { validRunways.insert(ReadbackItem.canonicalRunway(r)) }
        if let r = snapshot.weather.activeDstRunway { validRunways.insert(ReadbackItem.canonicalRunway(r)) }
        for app in snapshot.availableApproaches where !app.runway.isEmpty {
            validRunways.insert(ReadbackItem.canonicalRunway(app.runway))
        }
        if let r = snapshot.tacticalGeometry?.runway, !r.isEmpty {
            validRunways.insert(ReadbackItem.canonicalRunway(r))
        }
        if let r = snapshot.activeClearance.clearedRunway, !r.isEmpty {
            validRunways.insert(ReadbackItem.canonicalRunway(r))
        }

        if let rwy = response.updatedClearance?.clearedRunway, !rwy.isEmpty {
            let canon = ReadbackItem.canonicalRunway(rwy)
            if !validRunways.contains(canon) {
                reasons.append("Invented cleared runway '\(rwy)' not in airport runway data.")
            }
        }
        for spokenRwy in parsed.runways {
            if !validRunways.isEmpty && !validRunways.contains(spokenRwy) {
                reasons.append("Spoken runway '\(spokenRwy)' does not exist at departure or destination airport.")
            }
        }

        // 4. Approach grounding
        if let clearedApp = response.updatedClearance?.clearedApproach, !clearedApp.isEmpty {
            let target = clearedApp.uppercased()
            let isVisualOrContact = target.contains("VISUAL") || target.contains("CONTACT") || target.contains("CIRCL")
            let knownApproaches = snapshot.availableApproaches.map { $0.name.uppercased() }
                + [snapshot.filedPlan.loadedApproach?.uppercased(), snapshot.tacticalGeometry?.approachName.uppercased()].compactMap { $0 }
            let knownMatch = isVisualOrContact || knownApproaches.contains { $0 == target || target.contains($0) || $0.contains(target) }
            if !knownApproaches.isEmpty && !knownMatch {
                reasons.append("Invented approach '\(clearedApp)' not in available published approaches.")
            }
            // Reject approach clearance when geometry says past gate / cannot issue
            if let hint = snapshot.tacticalGeometry, !hint.canIssueApproachClearance {
                reasons.append("Approach clearance prohibited: aircraft is inside approach gate or past FAF (must re-sequence).")
            }
        }

        // 5. Fix grounding
        if let fix = response.updatedClearance?.clearedDirectFix, !fix.isEmpty {
            let fUpper = fix.uppercased()
            var knownFixes: Set<String> = [snapshot.filedPlan.departure.uppercased(), snapshot.filedPlan.destination.uppercased()]
            if let alt = snapshot.filedPlan.alternate, !alt.isEmpty { knownFixes.insert(alt.uppercased()) }
            if let limit = response.updatedClearance?.clearanceLimit, !limit.isEmpty { knownFixes.insert(limit.uppercased()) }
            for tok in snapshot.filedPlan.routeString.uppercased().split(whereSeparator: \.isWhitespace) {
                knownFixes.insert(String(tok))
            }
            if let af = snapshot.filedPlan.activeFix { knownFixes.insert(af.uppercased()) }
            if let faf = snapshot.tacticalGeometry?.fafIdent { knownFixes.insert(faf.uppercased()) }
            for app in snapshot.availableApproaches {
                if let faf = app.fafIdent { knownFixes.insert(faf.uppercased()) }
                for t in app.transitions { knownFixes.insert(t.uppercased()) }
            }
            if !knownFixes.contains(fUpper) {
                reasons.append("Direct fix '\(fix)' is not in flight plan or published approaches.")
            }
        }

        // 6. Taxiway grounding (when "via <taxiway>" is spoken)
        let validTaxiways = Set((snapshot.depTaxiways + snapshot.dstTaxiways).map { $0.uppercased() })
        for spokenTwy in extractSpokenTaxiways(from: low) {
            if validTaxiways.isEmpty || !validTaxiways.contains(spokenTwy) {
                reasons.append("Invented taxiway '\(spokenTwy)' not in airport taxiway data.")
            }
        }

        // 7. Safe altitude check (terrain MVA & published floor)
        let isApproachClearance = response.updatedClearance?.clearedApproach != nil
            || snapshot.activeClearance.clearedApproach != nil
            || low.contains("cleared") && low.contains("approach")
        if !snapshot.position.onGround {
            let safeFloor = ATCRulesEngine.minimumSafeAltitudeFt(
                clearance: snapshot.activeClearance,
                position: snapshot.position,
                availableApproaches: snapshot.availableApproaches,
                mva: snapshot.estimatedMVA
            )
            let mvaFloor = snapshot.estimatedMVA?.estimatedMvaFt
            // On vectors/enroute (not already established on final descent), altitude must respect MVA / safe floor
            if let assigned = response.updatedClearance?.assignedAltFt {
                if let mvaFt = mvaFloor, !isApproachClearance, assigned < mvaFt {
                    reasons.append("Assigned altitude \(assigned) ft is below Estimated MVA \(mvaFt) ft.")
                } else if mvaFloor == nil, let floor = safeFloor, !isApproachClearance, assigned < floor {
                    reasons.append("Assigned altitude \(assigned) ft descends below published/current safe altitude \(floor) ft with no terrain data.")
                }
            }
            for spokenAlt in parsed.assignedAltitudes {
                if let mvaFt = mvaFloor, !isApproachClearance, spokenAlt < mvaFt {
                    reasons.append("Spoken altitude \(spokenAlt) ft is below Estimated MVA \(mvaFt) ft.")
                }
            }
        }

        // 8. Legal intercept heading check
        if let hint = snapshot.tacticalGeometry,
           hint.canIssueApproachClearance,
           let assignedHdg = response.updatedClearance?.assignedHdgMag {
            let fac = Double(hint.finalApproachCourseMag)
            let delta = IFRControllerDirector.headingDelta(from: fac, to: Double(assignedHdg))
            let maxAllowedAngle = (hint.alongTrackToFafNm - hint.approachGateFromFafNm) < 2.0 ? 20.0 : 30.0
            if abs(hint.crossTrackNm) > 0.2 {
                // Must turn toward course, not away, and stay within legal intercept cap
                let wrongSide = (hint.crossTrackNm < 0 && delta <= 0) || (hint.crossTrackNm > 0 && delta >= 0)
                if wrongSide {
                    reasons.append("Assigned heading \(String(format: "%03d", assignedHdg)) turns away from final approach course \(String(format: "%03d", hint.finalApproachCourseMag)).")
                }
                if abs(delta) > maxAllowedAngle + 5.0 {
                    reasons.append("Intercept angle \(Int(abs(delta)))° exceeds legal maximum \(Int(maxAllowedAngle))°.")
                }
            }
        }

        // 9. Takeoff & Landing clearance legality (facility role + aircraft position)
        let role = snapshot.activeClearance.activeFacilityRole
        let speaksTakeoff = low.contains("cleared for takeoff") || low.contains("line up and wait")
        if speaksTakeoff || (response.updatedClearance?.isLineUpAndWait == true) {
            if role != "tower" || !snapshot.position.onGround {
                reasons.append("Takeoff/LUAW clearance illegal for role '\(role)' with onGround=\(snapshot.position.onGround).")
            }
        }
        let speaksLanding = low.contains("cleared to land") || low.contains("cleared touch-and-go")
            || low.contains("cleared touch and go") || low.contains("cleared stop-and-go")
            || low.contains("cleared stop and go") || low.contains("cleared for the option")
        if speaksLanding || (response.updatedClearance?.isClearedToLand == true) {
            if role != "tower" || snapshot.position.onGround {
                reasons.append("Landing/option clearance illegal for role '\(role)' with onGround=\(snapshot.position.onGround).")
            }
        }

        // 10. Spoken text <-> structured data consistency
        if let alt = response.updatedClearance?.assignedAltFt, !parsed.assignedAltitudes.isEmpty {
            if !parsed.assignedAltitudes.contains(alt) {
                reasons.append("Spoken altitude \(parsed.assignedAltitudes) does not match structured assignedAltFt \(alt).")
            }
        }
        if let hdg = response.updatedClearance?.assignedHdgMag, !parsed.headings.isEmpty {
            let normHdg = hdg == 0 ? 360 : hdg
            if !parsed.headings.contains(where: { ($0 == 0 ? 360 : $0) == normHdg }) {
                reasons.append("Spoken heading \(parsed.headings) does not match structured assignedHdgMag \(normHdg).")
            }
        }
        if let sqk = response.updatedClearance?.assignedSquawk, !parsed.squawks.isEmpty {
            if !parsed.squawks.contains(sqk) {
                reasons.append("Spoken squawk \(parsed.squawks) does not match structured assignedSquawk \(String(format: "%04d", sqk)).")
            }
        }
        if let handoff = response.handoff, !parsed.frequenciesKhz.isEmpty {
            if !parsed.frequenciesKhz.contains(where: { abs($0 - handoff.frequencyKhz) <= 5 }) {
                reasons.append("Spoken frequency does not match structured handoff frequency \(String(format: "%.3f", Double(handoff.frequencyKhz) / 1000.0)).")
            }
        }

        return ReplyValidationResult(isValid: reasons.isEmpty, reasons: reasons)
    }

    private static func containsValidCallsign(spoken: String, snapshot: IFRWorldSnapshot) -> Bool {
        let low = spoken.lowercased()
        let fullLow = snapshot.spokenCallsign.lowercased()
        let shortLow = snapshot.shortCallsign.lowercased()
        let tailLow = snapshot.callsign.lowercased()
        if low.contains(fullLow) || low.contains(shortLow) || low.contains(tailLow) {
            return true
        }
        // Check last 3 characters of tail in phonetic or alphanumeric form (e.g. "4 sierra romeo" or "4sr")
        let body = snapshot.callsign.uppercased().hasPrefix("N")
            ? String(snapshot.callsign.uppercased().dropFirst())
            : snapshot.callsign.uppercased()
        let last3 = String(body.suffix(3)).lowercased()
        if !last3.isEmpty && low.contains(last3) { return true }
        let phoneticLast3 = ATCEngine.phoneticDigits(String(body.suffix(3))).lowercased()
        if !phoneticLast3.isEmpty && low.contains(phoneticLast3) { return true }
        // Also allow digits + phonetic suffix with "nine" vs "niner"
        let altPhonetic = phoneticLast3.replacingOccurrences(of: "niner", with: "nine")
        if !altPhonetic.isEmpty && low.contains(altPhonetic) { return true }
        return false
    }

    private static let phoneticToLetter: [String: String] = [
        "alpha": "A", "bravo": "B", "charlie": "C", "delta": "D", "echo": "E",
        "foxtrot": "F", "golf": "G", "hotel": "H", "india": "I", "juliet": "J",
        "kilo": "K", "lima": "L", "mike": "M", "november": "N", "oscar": "O",
        "papa": "P", "quebec": "Q", "romeo": "R", "sierra": "S", "tango": "T",
        "uniform": "U", "victor": "V", "whiskey": "W", "x-ray": "X", "xray": "X",
        "yankee": "Y", "zulu": "Z"
    ]

    /// Extracts phonetic taxiway codes spoken immediately after "taxi via ..." (stops at "hold", "cross", "runway", "to", "altimeter").
    private static func extractSpokenTaxiways(from low: String) -> [String] {
        guard let range = low.range(of: "taxi via ") else { return [] }
        let tail = low[range.upperBound...]
        let stopWords: Set<String> = ["hold", "cross", "runway", "rwy", "to", "altimeter", "wind", "contact", "monitor", "welcome"]
        var found: [String] = []
        let segments = tail.split(whereSeparator: { $0 == "," || $0 == "." || $0 == ";" })
        for seg in segments {
            let words = seg.split(whereSeparator: \.isWhitespace).map(String.init)
            var code = ""
            var hitStop = false
            for w in words {
                if stopWords.contains(w) { hitStop = true; break }
                if w == "and" || w == "then" { continue }
                if let letter = phoneticToLetter[w] {
                    code += letter
                } else if w.allSatisfy(\.isNumber) && !code.isEmpty {
                    code += w
                } else if !code.isEmpty {
                    break
                }
            }
            if !code.isEmpty { found.append(code) }
            if hitStop { break }
        }
        return found
    }
}
