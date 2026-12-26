import Foundation

extension ATCEngine {
    // MARK: - Scenario Step Graph Builder (Uses Real AirportBook Frequencies + CRAFT Pacing)

    func buildSteps(for s: FlightScenario) -> [ATCStep] {
        var list: [ATCStep] = []
        let depName = book.entries[s.departure]?.name ?? s.departure
        let dstName = book.entries[s.destination]?.name ?? s.destination
        let cs = spokenCallsign
        let shortCS = shortCallsign

        let depAtis = lookupFreq(airport: s.departure, codes: ["ATIS"])
        let depClnc = lookupFreq(airport: s.departure, codes: ["CLNC", "GND", "APP"])
        let depGnd  = lookupFreq(airport: s.departure, codes: ["GND"])
        let depTwr  = lookupFreq(airport: s.departure, codes: ["TWR"])
        let depCtaf = lookupFreq(airport: s.departure, codes: ["UNICOM", "TWR"]) ?? 0
        let depPt = navigator?.database.find(s.departure, near: nil).first(where: { $0.type == "A" })?.point
        let dstPt = navigator?.database.find(s.destination, near: depPt).first(where: { $0.type == "A" })?.point
        let depCenter = depPt.map { ARTCCDatabase.lookup(at: $0, altitudeFt: s.cruiseAltitudeFt) }
        let dstCenter = dstPt.map { ARTCCDatabase.lookup(at: $0, altitudeFt: s.cruiseAltitudeFt) }
        let depDep  = lookupFreq(airport: s.departure, codes: ["DEP", "APP"]) ?? depCenter?.frequencyKhz ?? 0
        let dstAtis = lookupFreq(airport: s.destination, codes: ["ATIS"])
        let dstApp  = lookupFreq(airport: s.destination, codes: ["APP", "DEP"]) ?? dstCenter?.frequencyKhz ?? depDep
        let dstAppName = lookupFreq(airport: s.destination, codes: ["APP", "DEP"]) != nil
            ? "\(s.destination) Approach"
            : (dstCenter?.sector.name ?? "\(s.destination) Center")
        let dstTwr  = lookupFreq(airport: s.destination, codes: ["TWR"])
        let dstGnd  = lookupFreq(airport: s.destination, codes: ["GND"])
        let dstCtaf = lookupFreq(airport: s.destination, codes: ["UNICOM", "TWR"]) ?? 0

        let depTowered = depTwr != nil
        let dstTowered = dstTwr != nil

        // 1. Departure ATIS / AWOS
        if let depAtis {
            list.append(ATCStep(
                id: "dep-atis",
                title: "Copy \(s.departure) ATIS / AWOS",
                facility: .atis,
                facilityName: "\(s.departure) ATIS",
                frequencyKhz: depAtis,
                situationCue: "Tune \(s.departure) ATIS/AWOS, copy weather onto your EFB scratchpad, and dial the altimeter into the PFD Baro.",
                pilotInitialScript: "(Listen to ATIS broadcast on \(Self.fmt(depAtis)) and set PFD Baro \(String(format: "%.2f", s.weather.altimeterInHg)))",
                atcResponse: "",
                maskClearanceText: true,
                pilotReadbackScript: nil,
                readbackKeywords: [],
                singleTransmission: true
            ))
        }

        // 2. Clearance Delivery (IFR) or Untowered IFR Release — segmented for EFB CRAFT copying!
        if s.isIFR {
            let clncFreq = depTowered ? (depClnc ?? depGnd ?? depDep) : depDep
            let clncName = depTowered ? "\(s.departure) Clearance" : "\(s.departure) Approach (IFR Release)"
            let depHdgText = s.departureHeadingMag.map { String(format: "fly heading %03d", $0) } ?? "fly runway heading"
            let voidClock = Self.utcClockTime(minutesFromNow: 10)
            let nowClock = Self.utcClockTime(minutesFromNow: 0)
            let voidSeg = depTowered ? nil : "Released for departure, clearance void if not off by \(voidClock) Zulu, if not off by \(voidClock) Zulu advise \(clncName) not later than \(voidClock) Zulu of intentions, time \(nowClock) Zulu."
            let sqkStr = String(format: "%04d", s.assignedSquawk)
            let depFreqStr = Self.fmt(depDep)
            var segments = [
                "\(cs), cleared to \(dstName) airport,",
                "via \(s.routeString).",
                "On departure \(depHdgText),",
                "climb and maintain \(Int(s.initialAltitudeFt)), expect \(Int(s.cruiseAltitudeFt)) ten minutes after departure.",
                "Departure frequency \(depFreqStr),",
                "squawk \(sqkStr)."
            ]
            if let voidSeg { segments.append(voidSeg) }

            var keywords = [String(Int(s.initialAltitudeFt)), String(Int(s.cruiseAltitudeFt)), depFreqStr, sqkStr]
            if let hdg = s.departureHeadingMag { keywords.append(String(format: "%03d", hdg)) }

            let nextFreqHint = depTowered ? (depGnd.map { "Contact \(s.departure) Ground on \(Self.fmt($0)) when ready to taxi." } ?? "Ready to taxi.") : "Advise when airborne."
            let nums = [
                s.departureHeadingMag.map { String(format: "Heading %03d", $0) },
                "Climb and maintain \(Int(s.initialAltitudeFt))",
                "Expect \(Int(s.cruiseAltitudeFt)) in ten",
                "Departure frequency \(depFreqStr)",
                "Squawk \(sqkStr)"
            ].compactMap { $0 }.joined(separator: " | ")

            list.append(ATCStep(
                id: "clearance",
                title: depTowered ? "IFR Clearance (CRAFT)" : "Untowered IFR Clearance & Release",
                facility: .clearance,
                facilityName: clncName,
                frequencyKhz: clncFreq,
                situationCue: "Call \(clncName) requesting IFR clearance to \(s.destination) with Information \(s.weather.atisLetter), copy CRAFT onto your EFB, and read back.",
                pilotInitialScript: "\(clncName), \(cs), at the ramp with information \(s.weather.atisLetter), IFR to \(dstName), ready to copy.",
                atcResponse: segments.joined(separator: " "),
                clearanceSegments: segments,
                numbersSummary: nums,
                readbackConfirmSpeech: "\(shortCS), readback correct. \(nextFreqHint)",
                maskClearanceText: true,
                pilotReadbackScript: "Cleared to \(dstName) via \(s.routeString), \(depHdgText), climb and maintain \(Int(s.initialAltitudeFt)), expect \(Int(s.cruiseAltitudeFt)) in ten, departure \(depFreqStr), squawk \(sqkStr), \(shortCS).",
                readbackKeywords: keywords,
                singleTransmission: false
            ))
        }

        // 3. Ground Taxi / CTAF Taxi
        if depTowered, let gnd = depGnd {
            let depTaxi = IFRControllerDirector.spokenTaxiRoute(from: book.entries[s.departure]?.taxiways ?? [])
            let depRwyDisplay = ReadbackItem.displayRunway(s.depRunway)
            let viaClause = depTaxi.map { ", taxi via \($0)" } ?? ", taxi to runway \(depRwyDisplay)"
            let rbVia = depTaxi.map { " via \($0)" } ?? ""
            list.append(ATCStep(
                id: "ground",
                title: "Taxi to Runway \(s.depRunway)",
                facility: .ground,
                facilityName: "\(s.departure) Ground",
                frequencyKhz: gnd,
                situationCue: "Call \(s.departure) Ground ready to taxi with Information \(s.weather.atisLetter). Switch GTX 345 to GND.",
                pilotInitialScript: "\(s.departure) Ground, \(cs), at the FBO with information \(s.weather.atisLetter), ready to taxi.",
                atcResponse: "\(shortCS), \(s.departure) Ground, Runway \(depRwyDisplay)\(viaClause), hold short of Runway \(depRwyDisplay).",
                clearanceSegments: ["\(shortCS), \(s.departure) Ground,", "Runway \(depRwyDisplay)\(viaClause),", "hold short of Runway \(depRwyDisplay)."],
                numbersSummary: "Runway \(depRwyDisplay)\(rbVia) | Hold short Runway \(depRwyDisplay)",
                readbackConfirmSpeech: "\(shortCS), readback correct.",
                maskClearanceText: true,
                pilotReadbackScript: "Runway \(depRwyDisplay)\(rbVia), hold short of Runway \(depRwyDisplay), \(shortCS).",
                readbackKeywords: [s.depRunway, "hold short"],
                singleTransmission: false
            ))
        } else {
            list.append(ATCStep(
                id: "ground-ctaf",
                title: "CTAF Taxi Announcement",
                facility: .ctaf,
                facilityName: "\(s.departure) CTAF",
                frequencyKhz: depCtaf,
                situationCue: "Self-announce taxi to Runway \(s.depRunway) on \(s.departure) CTAF.",
                pilotInitialScript: "\(depName) traffic, \(cs), taxiing to Runway \(s.depRunway), \(depName).",
                atcResponse: "",
                pilotReadbackScript: nil,
                readbackKeywords: [s.depRunway],
                singleTransmission: true
            ))
        }

        // 4. Tower / CTAF Takeoff
        if depTowered, let twr = depTwr {
            let hdgInstr = s.departureHeadingMag.map { String(format: "fly heading %03d, ", $0) } ?? ""
            var kws = [s.depRunway, "takeoff"]
            if let h = s.departureHeadingMag { kws.append(String(format: "%03d", h)) }
            list.append(ATCStep(
                id: "takeoff",
                title: "Takeoff Clearance — RWY \(s.depRunway)",
                facility: .tower,
                facilityName: "\(s.departure) Tower",
                frequencyKhz: twr,
                situationCue: "Switch to \(s.departure) Tower, verify GTX 345 ALT, report holding short Runway \(s.depRunway).",
                pilotInitialScript: "\(s.departure) Tower, \(cs), holding short Runway \(s.depRunway), ready for departure.",
                atcResponse: "\(shortCS), \(s.departure) Tower, wind \(Int(s.weather.windDirectionMag)) at \(Int(s.weather.windSpeedKt)), \(hdgInstr)Runway \(s.depRunway), cleared for takeoff.",
                clearanceSegments: ["\(shortCS), \(s.departure) Tower,", "wind \(Int(s.weather.windDirectionMag)) at \(Int(s.weather.windSpeedKt)),", "\(hdgInstr)Runway \(s.depRunway), cleared for takeoff."],
                numbersSummary: "\(hdgInstr)Runway \(s.depRunway) cleared for takeoff",
                readbackConfirmSpeech: nil,
                maskClearanceText: false,
                pilotReadbackScript: "\(hdgInstr)Runway \(s.depRunway) cleared for takeoff, \(shortCS).",
                readbackKeywords: kws,
                singleTransmission: false
            ))
        } else {
            list.append(ATCStep(
                id: "takeoff-ctaf",
                title: "CTAF Departure Call — RWY \(s.depRunway)",
                facility: .ctaf,
                facilityName: "\(s.departure) CTAF",
                frequencyKhz: depCtaf,
                situationCue: "Verify final clear, set GTX 345 ALT, announce departing Runway \(s.depRunway) on CTAF.",
                pilotInitialScript: "\(depName) traffic, \(cs), departing Runway \(s.depRunway), \(s.departure == s.destination ? "remaining in the pattern" : "departing toward \(s.destination)"), \(depName).",
                atcResponse: "",
                pilotReadbackScript: nil,
                readbackKeywords: [s.depRunway],
                singleTransmission: true
            ))
        }

        // Local Pattern scenario stops after pattern calls!
        if s.departure == s.destination {
            list.append(ATCStep(
                id: "pattern-downwind",
                title: "Pattern — Downwind & Base Calls",
                facility: .ctaf,
                facilityName: "\(s.departure) CTAF",
                frequencyKhz: depCtaf,
                situationCue: "Make midfield downwind and turning base calls on CTAF at pattern altitude (\(Int(s.cruiseAltitudeFt)) ft).",
                pilotInitialScript: "\(depName) traffic, \(shortCS), left downwind Runway \(s.depRunway), full stop, \(depName).",
                atcResponse: "",
                pilotReadbackScript: nil,
                readbackKeywords: [s.depRunway, "downwind"],
                singleTransmission: true
            ))
            list.append(ATCStep(
                id: "final-ctaf",
                title: "Final & Clear of Runway",
                facility: .ctaf,
                facilityName: "\(s.departure) CTAF",
                frequencyKhz: depCtaf,
                situationCue: "Announce final Runway \(s.depRunway), land, and report clear of the runway.",
                pilotInitialScript: "\(depName) traffic, \(shortCS), final Runway \(s.depRunway), full stop, \(depName).",
                atcResponse: "",
                pilotReadbackScript: nil,
                readbackKeywords: [s.depRunway, "final"],
                singleTransmission: true
            ))
            return list
        }

        // 5. Departure / Flight Following Check-In
        let depCallTitle = s.isIFR ? "Departure Check-In & Climb" : "VFR Flight Following Check-In"
        let depPilotScript = s.isIFR
            ? "Departure, \(cs), climbing through \(Int((runways.elevations[s.departure] ?? 700) + 1000)) for \(Int(s.initialAltitudeFt))."
            : "Approach, \(cs), off \(s.departure) climbing to \(Int(s.cruiseAltitudeFt)), request VFR flight following to \(dstName)."
        let depAtcResp = s.isIFR
            ? "\(shortCS), radar contact. Climb and maintain \(Int(s.cruiseAltitudeFt)), proceed on course."
            : "\(shortCS), squawk \(String(format: "%04d", s.assignedSquawk)) and ident, altimeter \(String(format: "%.2f", s.weather.altimeterInHg))."
        let depReadback = s.isIFR
            ? "Climb and maintain \(Int(s.cruiseAltitudeFt)), on course, \(shortCS)."
            : "Squawk \(String(format: "%04d", s.assignedSquawk)), roger, \(shortCS)."
        list.append(ATCStep(
            id: "departure",
            title: depCallTitle,
            facility: .departure,
            facilityName: "\(s.departure) Departure",
            frequencyKhz: depDep,
            situationCue: "Once safely airborne (>500 ft AGL), tune Departure \(Self.fmt(depDep)) and check in.",
            pilotInitialScript: depPilotScript,
            atcResponse: depAtcResp,
            numbersSummary: s.isIFR ? "Climb and maintain \(Int(s.cruiseAltitudeFt))" : "Squawk \(String(format: "%04d", s.assignedSquawk)) | Altimeter \(String(format: "%.2f", s.weather.altimeterInHg))",
            readbackConfirmSpeech: "\(shortCS), roger.",
            maskClearanceText: true,
            pilotReadbackScript: depReadback,
            readbackKeywords: [s.isIFR ? String(Int(s.cruiseAltitudeFt)) : String(format: "%04d", s.assignedSquawk)],
            singleTransmission: false
        ))

        // 6. Enroute / Special Event Step
        switch s.event {
        case .enrouteHold(let fix, let radial, let rightTurns, let efc):
            let cardinal = Self.cardinalDirection(forRadial: radial)
            let radialStr = String(format: "%03d", radial)
            let turnClause = rightTurns ? "" : ", left turns"
            let efcTime = Self.utcClockTime(minutesFromNow: efc)
            let holdSegs = [
                "\(shortCS), hold \(cardinal) of \(fix)",
                "on the \(radialStr) radial\(turnClause), 1 minute legs.",
                "Maintain \(Int(s.cruiseAltitudeFt)),",
                "expect further clearance at \(efcTime) Zulu."
            ]
            var holdKws = [cardinal, fix, radialStr, String(Int(s.cruiseAltitudeFt))]
            if !rightTurns { holdKws.append("left") }
            list.append(ATCStep(
                id: "enroute-hold",
                title: "ATC Holding Clearance at \(fix)",
                facility: .center,
                facilityName: "Center",
                frequencyKhz: dstApp,
                situationCue: "Copy the unpublished holding clearance onto your EFB scratchpad, read back, and program the Hold in GTN!",
                pilotInitialScript: "Center, \(cs), level \(Int(s.cruiseAltitudeFt)).",
                atcResponse: holdSegs.joined(separator: " "),
                clearanceSegments: holdSegs,
                numbersSummary: "Hold \(cardinal) of \(fix) | \(radialStr) radial\(turnClause) | Maintain \(Int(s.cruiseAltitudeFt)) | EFC \(efcTime)Z",
                readbackConfirmSpeech: "\(shortCS), readback correct. Report established in the hold.",
                maskClearanceText: true,
                pilotReadbackScript: "Hold \(cardinal) of \(fix) on the \(radialStr) radial\(turnClause), maintain \(Int(s.cruiseAltitudeFt)), EFC \(efcTime) Zulu, \(shortCS).",
                readbackKeywords: holdKws,
                singleTransmission: false
            ))
        case .com1Failure:
            list.append(ATCStep(
                id: "enroute-lostcom",
                title: "COM 1 Fail — Switch to MIC 2 / COM 2",
                facility: .approach,
                facilityName: "\(s.destination) Approach (COM2)",
                frequencyKhz: dstApp,
                situationCue: "COM 1 failed! Squawk 7600, switch PMA1000BT to MIC 2 + COM 2, tune \(Self.fmt(dstApp)), and re-establish comms.",
                pilotInitialScript: "\(s.destination) Approach, \(cs), level \(Int(s.cruiseAltitudeFt)), lost COM 1, now on COM 2.",
                atcResponse: "\(shortCS), loud and clear on COM 2. Reset squawk \(String(format: "%04d", s.assignedSquawk)), expect \(s.approachName).",
                numbersSummary: "Reset squawk \(String(format: "%04d", s.assignedSquawk)) | Expect \(s.approachName)",
                readbackConfirmSpeech: "\(shortCS), roger.",
                maskClearanceText: true,
                pilotReadbackScript: "Squawk \(String(format: "%04d", s.assignedSquawk)), expect \(s.approachName), \(shortCS).",
                readbackKeywords: [String(format: "%04d", s.assignedSquawk)],
                singleTransmission: false
            ))
        case .ahrsFailure:
            list.append(ATCStep(
                id: "enroute-ahrs",
                title: "Partial Panel AHRS Fail — Declare Abnormal",
                facility: .approach,
                facilityName: "\(s.destination) Approach",
                frequencyKhz: dstApp,
                situationCue: "Primary PFD AHRS failed! Cross-check GI 275 Standby and notify Approach you are partial panel.",
                pilotInitialScript: "\(s.destination) Approach, \(cs), we have a primary AHRS failure, operating on standby GI 275, request vectors for \(s.approachName).",
                atcResponse: "\(shortCS), roger, advise if you need no-gyro vectors. Maintain \(Int(s.cruiseAltitudeFt)), vectors for \(s.approachName).",
                numbersSummary: "Maintain \(Int(s.cruiseAltitudeFt)) | Vectors for \(s.approachName)",
                readbackConfirmSpeech: "\(shortCS), roger.",
                maskClearanceText: false,
                pilotReadbackScript: "Maintain \(Int(s.cruiseAltitudeFt)), vectors for \(s.approachName), \(shortCS).",
                readbackKeywords: [String(Int(s.cruiseAltitudeFt))],
                singleTransmission: false
            ))
        case .engineFailure:
            list.append(ATCStep(
                id: "enroute-mayday",
                title: "Engine Failure — Mayday & Smart Glide",
                facility: .approach,
                facilityName: "Charlotte Approach",
                frequencyKhz: depDep,
                situationCue: "Engine out! Pitch for Vg (\(AircraftProfile.current.vg) kt), activate Smart Glide, squawk 7700, transmit Mayday.",
                pilotInitialScript: "Mayday, Mayday, Mayday, Charlotte Approach, \(cs), engine failure at \(Int(s.cruiseAltitudeFt)) feet, gliding direct nearest airport via Smart Glide, squawking 7700.",
                atcResponse: "\(shortCS), roger Mayday, radar contact. Advise intentions, souls on board, and fuel remaining when able.",
                readbackConfirmSpeech: "\(shortCS), roger, emergency equipment standing by.",
                maskClearanceText: false,
                pilotReadbackScript: "Two souls on board, gliding for landing, \(shortCS).",
                readbackKeywords: ["souls"],
                singleTransmission: false
            ))
            return list
        case .coldTempComp(let tempC):
            list.append(ATCStep(
                id: "enroute-coldtemp",
                title: "Cold Temp Comp (\(tempC)°C) & Descent",
                facility: .center,
                facilityName: "Denver Center",
                frequencyKhz: dstApp,
                situationCue: "Enable Cold Temperature Compensation (\(tempC)°C) in GTN FPL menu and advise Center of corrected altitudes.",
                pilotInitialScript: "Center, \(cs), level \(Int(s.cruiseAltitudeFt)), applying cold temperature altitude corrections for \(s.destination).",
                atcResponse: "\(shortCS), roger, altimeter \(String(format: "%.2f", s.weather.altimeterInHg)), descend at pilot's discretion for \(s.approachName).",
                numbersSummary: "Altimeter \(String(format: "%.2f", s.weather.altimeterInHg))",
                readbackConfirmSpeech: "\(shortCS), roger.",
                maskClearanceText: true,
                pilotReadbackScript: "Altimeter \(String(format: "%.2f", s.weather.altimeterInHg)), descend at pilot's discretion, \(shortCS).",
                readbackKeywords: [String(format: "%.2f", s.weather.altimeterInHg)],
                singleTransmission: false
            ))
        case .none, .missedApproach:
            if s.id == "mtn-19-ksdl-ksez-sedona" {
                list.append(ATCStep(
                    id: "enroute-lean",
                    title: "Cruise Handoff & EIS Lean Assist Drill",
                    facility: .center,
                    facilityName: "Albuquerque Center",
                    frequencyKhz: dstApp,
                    situationCue: "Level at \(Int(s.cruiseAltitudeFt)) ft: open MFD Engine → Lean (ROP/LOP) and pull Mixture in Sim Controls to peak all 6 cylinders, then check in.",
                    pilotInitialScript: "Center, \(cs), level \(Int(s.cruiseAltitudeFt)) VFR to Sedona.",
                    atcResponse: "\(shortCS), Albuquerque Center, altimeter \(String(format: "%.2f", s.weather.altimeterInHg)), descend at pilot's discretion, advise when you have Sedona weather.",
                    numbersSummary: "Altimeter \(String(format: "%.2f", s.weather.altimeterInHg))",
                    readbackConfirmSpeech: "\(shortCS), roger.",
                    maskClearanceText: true,
                    pilotReadbackScript: "Altimeter \(String(format: "%.2f", s.weather.altimeterInHg)), will advise with weather, \(shortCS).",
                    readbackKeywords: [String(format: "%.2f", s.weather.altimeterInHg)],
                    singleTransmission: false
                ))
            } else if s.id == "vfr-04-kjqf-kclt" {
                list.append(ATCStep(
                    id: "enroute-bravo",
                    title: "Class Bravo Entry Clearance",
                    facility: .approach,
                    facilityName: "Charlotte Approach",
                    frequencyKhz: dstApp,
                    situationCue: "Contact Charlotte Approach before entering Class Bravo. Listen for explicit 'Cleared into Class Bravo'!",
                    pilotInitialScript: "Charlotte Approach, \(cs), 12 miles northeast at \(Int(s.cruiseAltitudeFt)) with information \(s.weather.atisLetter), landing Charlotte.",
                    atcResponse: "\(shortCS), cleared into the Charlotte Class Bravo airspace. Maintain \(Int(s.cruiseAltitudeFt)), fly heading 210, expect visual Runway \(s.destRunway).",
                    clearanceSegments: ["\(shortCS), cleared into the Charlotte Class Bravo airspace.", "Maintain \(Int(s.cruiseAltitudeFt)), fly heading 210,", "expect visual Runway \(s.destRunway)."],
                    numbersSummary: "Cleared Class Bravo | Maintain \(Int(s.cruiseAltitudeFt)) | Heading 210 | Runway \(s.destRunway)",
                    readbackConfirmSpeech: "\(shortCS), readback correct.",
                    maskClearanceText: true,
                    pilotReadbackScript: "Cleared into Class Bravo, maintain \(Int(s.cruiseAltitudeFt)), heading 210, \(shortCS).",
                    readbackKeywords: ["bravo", String(Int(s.cruiseAltitudeFt)), "210"],
                    singleTransmission: false
                ))
            }
        }

        // 7. Destination ATIS
        if let dstAtis, s.destination != s.departure {
            list.append(ATCStep(
                id: "dest-atis",
                title: "Copy \(s.destination) ATIS & Brief Approach",
                facility: .atis,
                facilityName: "\(s.destination) ATIS",
                frequencyKhz: dstAtis,
                situationCue: "Tune \(s.destination) ATIS (\(Self.fmt(dstAtis))) on COM2 or COM1, copy onto your EFB, set Baro & Minimums, and pre-tune NAV1 if ILS.",
                pilotInitialScript: "(Copy \(s.destination) ATIS on \(Self.fmt(dstAtis)), verify Baro & Minimums)",
                atcResponse: "",
                maskClearanceText: true,
                pilotReadbackScript: nil,
                readbackKeywords: [],
                singleTransmission: true
            ))
        }

        // 8. Approach Clearance (IFR) or Terminal VFR Arrival (Spec 1.8)
        let appTitle = s.isIFR ? "Approach Clearance — \(s.approachName)" : "Terminal Arrival — \(s.destination)"
        let appElev = runways.elevations[s.destination] ?? 700
        let interceptAlt = Int(((appElev + 2000) / 100).rounded() * 100)
        let dstRwyDisplay = ReadbackItem.displayRunway(s.destRunway)
        let spokenApp = IFRControllerDirector.spokenApproachName(approachTitle: s.approachName, runway: s.destRunway)

        let appSegs: [String]
        let appNumbers: String
        let appReadback: String
        let appKeywords: [String]
        if s.isIFR {
            if let twr = dstTwr {
                let twrFreq = Self.fmt(twr)
                appSegs = [
                    "\(shortCS), \(dstAppName),",
                    "maintain \(interceptAlt) until established,",
                    "cleared \(spokenApp).",
                    "Contact \(s.destination) Tower on \(twrFreq) when established."
                ]
                appNumbers = "Maintain \(interceptAlt) until established | Cleared \(spokenApp) | Tower \(twrFreq)"
                appReadback = "Maintain \(interceptAlt) until established, cleared \(spokenApp), Tower \(twrFreq), \(shortCS)."
                appKeywords = [String(interceptAlt), "cleared", twrFreq]
            } else {
                // Untowered IFR destination (FAA JO 7110.65BB 4-2-10 & 4-8-8)
                appSegs = [
                    "\(shortCS), \(dstAppName),",
                    "maintain \(interceptAlt) until established,",
                    "cleared \(spokenApp).",
                    "Report cancellation of IFR this frequency or with \(dstAppName), change to advisory frequency approved."
                ]
                appNumbers = "Maintain \(interceptAlt) until established | Cleared \(spokenApp) | Advisory frequency approved"
                appReadback = "Maintain \(interceptAlt) until established, cleared \(spokenApp), advisory frequency approved, \(shortCS)."
                appKeywords = [String(interceptAlt), "cleared"]
            }
        } else {
            // VFR arrival: NEVER issue "cleared visual approach" (JO 7110.65BB 7-4-1 is IFR-only)
            if let twr = dstTwr {
                let twrFreq = Self.fmt(twr)
                appSegs = [
                    "\(shortCS), \(dstAppName),",
                    "proceed direct \(s.destination) for Runway \(dstRwyDisplay),",
                    "contact \(s.destination) Tower on \(twrFreq)."
                ]
                appNumbers = "Runway \(dstRwyDisplay) | Tower \(twrFreq)"
                appReadback = "Direct \(s.destination) for Runway \(dstRwyDisplay), Tower \(twrFreq), \(shortCS)."
                appKeywords = [s.destRunway, twrFreq]
            } else {
                appSegs = [
                    "\(shortCS), \(dstAppName),",
                    "radar service terminated, squawk VFR,",
                    "change to advisory frequency approved."
                ]
                appNumbers = "Squawk 1200 | Advisory frequency approved"
                appReadback = "Squawk VFR, advisory frequency approved, \(shortCS)."
                appKeywords = ["vfr"]
            }
        }
        list.append(ATCStep(
            id: "approach",
            title: appTitle,
            facility: .approach,
            facilityName: dstAppName,
            frequencyKhz: dstApp,
            situationCue: "Check in with \(dstAppName) with Information \(s.weather.atisLetter). Copy instructions and read back.",
            pilotInitialScript: "\(dstAppName), \(cs), descending to \(interceptAlt) with information \(s.weather.atisLetter).",
            atcResponse: appSegs.joined(separator: " "),
            clearanceSegments: appSegs,
            numbersSummary: appNumbers,
            readbackConfirmSpeech: "\(shortCS), readback correct.",
            maskClearanceText: true,
            pilotReadbackScript: appReadback,
            readbackKeywords: appKeywords,
            singleTransmission: false
        ))

        // 9. Final Tower / CTAF / Missed Approach
        if case .missedApproach(let divertTo) = s.event {
            let missedSegs = [
                "\(shortCS), roger missed approach,",
                "climb and maintain 3000, fly published missed,",
                "contact Departure on \(Self.fmt(dstApp)) for diversion to \(divertTo)."
            ]
            list.append(ATCStep(
                id: "missed-final",
                title: "Minimums! TO/GA Missed Approach & Divert",
                facility: .tower,
                facilityName: "\(s.destination) Tower",
                frequencyKhz: dstTwr ?? dstCtaf,
                situationCue: "Still IMC at DA! Press TO/GA, verify auto-GPS missed approach, report 'Going Missed' & request diversion to \(divertTo).",
                pilotInitialScript: "\(s.destination) Tower, \(cs), going missed approach on the \(s.approachName), climbing published missed, requesting diversion to \(divertTo).",
                atcResponse: missedSegs.joined(separator: " "),
                clearanceSegments: missedSegs,
                numbersSummary: "Climb and maintain 3000 | Departure \(Self.fmt(dstApp)) | Divert \(divertTo)",
                readbackConfirmSpeech: "\(shortCS), readback correct, good day.",
                maskClearanceText: true,
                pilotReadbackScript: "Climb and maintain 3000, published missed, over to Departure \(Self.fmt(dstApp)), \(shortCS).",
                readbackKeywords: ["3000", "missed", Self.fmt(dstApp)],
                singleTransmission: false
            ))
        } else if dstTowered, let twr = dstTwr {
            list.append(ATCStep(
                id: "tower-final",
                title: "Landing Clearance — \(s.destination) RWY \(s.destRunway)",
                facility: .tower,
                facilityName: "\(s.destination) Tower",
                frequencyKhz: twr,
                situationCue: "Switch to \(s.destination) Tower and report established inbound on \(s.approachName).",
                pilotInitialScript: "\(s.destination) Tower, \(cs), \(s.isIFR ? "inbound on the \(s.approachName)" : "5 miles out for Runway \(s.destRunway)").",
                atcResponse: "\(shortCS), \(s.destination) Tower, wind \(Int(s.weather.windDirectionMag)) at \(Int(s.weather.windSpeedKt)), Runway \(s.destRunway), cleared to land.",
                numbersSummary: "Runway \(s.destRunway), cleared to land",
                readbackConfirmSpeech: nil,
                maskClearanceText: false,
                pilotReadbackScript: "Runway \(s.destRunway), cleared to land, \(shortCS).",
                readbackKeywords: [s.destRunway, "land"],
                singleTransmission: false
            ))
            if let gnd = dstGnd {
                let dstTaxi = IFRControllerDirector.spokenTaxiRoute(from: book.entries[s.destination]?.taxiways ?? [])
                let viaClause = dstTaxi.map { " via \($0)" } ?? ""
                let rbKw = dstTaxi != nil ? [dstTaxi!.split(separator: ",").first.map(String.init)?.trimmingCharacters(in: .whitespaces).lowercased() ?? "fbo"] : ["fbo"]
                list.append(ATCStep(
                    id: "dest-ground",
                    title: "Clear of Runway & Taxi to Parking",
                    facility: .ground,
                    facilityName: "\(s.destination) Ground",
                    frequencyKhz: gnd,
                    situationCue: "After landing rollout, clear Runway \(s.destRunway) and contact \(s.destination) Ground for taxi to FBO.",
                    pilotInitialScript: "\(s.destination) Ground, \(cs), clear of Runway \(s.destRunway), taxi to the FBO.",
                    atcResponse: "\(shortCS), taxi to the FBO\(viaClause). Welcome to \(dstName).",
                    numbersSummary: "Taxi to FBO\(viaClause)",
                    readbackConfirmSpeech: nil,
                    maskClearanceText: false,
                    pilotReadbackScript: "Taxi to FBO\(viaClause), \(shortCS).",
                    readbackKeywords: rbKw,
                    singleTransmission: false
                ))
            }
        } else {
            list.append(ATCStep(
                id: "dest-ctaf",
                title: s.isIFR ? "CTAF Final — RWY \(s.destRunway)" : "CTAF Pattern & Final — RWY \(s.destRunway)",
                facility: .ctaf,
                facilityName: "\(s.destination) CTAF",
                frequencyKhz: dstCtaf,
                situationCue: "Switch to \(s.destination) CTAF (\(Self.fmt(dstCtaf))), announce final Runway \(s.destRunway), and land.",
                pilotInitialScript: "\(dstName) traffic, \(cs), 3 mile final Runway \(dstRwyDisplay), full stop, \(dstName).",
                atcResponse: "",
                pilotReadbackScript: nil,
                readbackKeywords: [s.destRunway],
                singleTransmission: true
            ))
            if s.isIFR {
                list.append(ATCStep(
                    id: "cancel-ifr",
                    title: "Cancel IFR with \(dstAppName)",
                    facility: .approach,
                    facilityName: dstAppName,
                    frequencyKhz: dstApp,
                    situationCue: "After landing safely at untowered \(s.destination), contact \(dstAppName) on \(Self.fmt(dstApp)) to cancel your IFR flight plan.",
                    pilotInitialScript: "\(dstAppName), \(cs), on the ground at \(dstName), cancel IFR.",
                    atcResponse: "\(shortCS), IFR cancellation received, good day.",
                    numbersSummary: "IFR cancellation received",
                    readbackConfirmSpeech: nil,
                    maskClearanceText: false,
                    pilotReadbackScript: nil,
                    readbackKeywords: ["cancel"],
                    singleTransmission: true
                ))
            }
        }

        return list
    }

    func initialStepIndex(for start: SimStartPoint, in steps: [ATCStep]) -> Int {
        switch start {
        case .ramp: return 0
        case .holdShort:
            return steps.firstIndex(where: { $0.id.contains("takeoff") }) ?? 0
        case .enroute:
            return steps.firstIndex(where: { $0.id.contains("enroute") || $0.id.contains("departure") }) ?? 0
        case .approach:
            return steps.firstIndex(where: { $0.id.contains("dest-atis") || $0.id.contains("approach") }) ?? max(0, steps.count - 3)
        case .finalApproach:
            return steps.firstIndex(where: { $0.id.contains("final") || $0.id.contains("missed") }) ?? max(0, steps.count - 1)
        }
    }

    func recordDebriefReport() {
        guard let s = activeScenario else { return }
        let completed = steps.filter(\.completed).count
        let pct: Int? = readbackChecksTotal > 0
            ? Int((Double(readbackChecksMatched) / Double(readbackChecksTotal) * 100).rounded())
            : nil
        let checksPassed = liveChecks.filter(\.satisfied).count
        let grade: String
        if let pct {
            if wrongFreqAttempts == 0 && pct >= 90 {
                grade = "CHECKRIDE PASS · SHARP"
            } else if wrongFreqAttempts <= 2 && pct >= 70 {
                grade = "PASS · GOOD COMMS"
            } else {
                grade = "PRACTICE AGAIN"
            }
        } else {
            grade = wrongFreqAttempts == 0 ? "COMPLETED · NOT GRADED" : "PRACTICE AGAIN"
        }
        var notes: [String] = []
        notes.append("Completed \(completed)/\(steps.count) real-world ATC & flight steps")
        notes.append(pct.map { "Radio readback accuracy: \($0)%" } ?? "Radio readback accuracy: Not graded")
        if wrongFreqAttempts > 0 {
            notes.append("Frequency/MIC tuning corrections needed: \(wrongFreqAttempts)")
        } else {
            notes.append("Zero wrong-frequency or wrong-MIC transmissions!")
        }
        let freqPct: Int? = scenarioFreqChecksTotal > 0
            ? max(0, Int((Double(max(0, scenarioFreqChecksTotal - wrongFreqAttempts)) / Double(scenarioFreqChecksTotal) * 100).rounded()))
            : nil
        let scores = DebriefCategoryScores(
            readbacksPct: pct,
            frequencyUsePct: freqPct,
            altitudeHeadingPct: nil,
            airspacePct: nil,
            phraseologyPct: nil
        )
        let report = MissionDebriefReport(
            scenarioTitle: s.title,
            route: s.routeBadge,
            completedAt: Date(),
            stepsCompleted: completed,
            totalSteps: steps.count,
            wrongFreqAttempts: wrongFreqAttempts,
            readbackScorePct: pct,
            cockpitChecksPassed: checksPassed,
            cockpitChecksTotal: max(1, liveChecks.count),
            grade: grade,
            highlights: notes,
            categoryScores: scores,
            deductions: scenarioDeductions
        )
        debriefReports.insert(report, at: 0)

        var categoryScores: [String: Int] = [:]
        if let value = scores.readbacksPct { categoryScores["readbacks"] = value }
        if let value = scores.frequencyUsePct { categoryScores["frequencyUse"] = value }
        recordCoachingSession(
            scenarioID: s.id,
            kind: .scenario,
            grade: grade,
            overallScore: pct,
            categoryScores: categoryScores,
            readbackAccuracy: pct,
            mistakes: notes,
            title: s.title,
            route: s.routeBadge,
            stepsCompleted: completed,
            totalSteps: steps.count,
            wrongFreqAttempts: wrongFreqAttempts,
            cockpitChecksPassed: checksPassed,
            cockpitChecksTotal: max(1, liveChecks.count),
            highlights: notes,
            deductions: scenarioDeductions
        )
        recordCoachingSession(
            scenarioID: s.id,
            kind: .debrief,
            grade: grade,
            overallScore: pct,
            categoryScores: categoryScores,
            readbackAccuracy: pct,
            mistakes: notes,
            title: s.title,
            route: s.routeBadge,
            stepsCompleted: completed,
            totalSteps: steps.count,
            wrongFreqAttempts: wrongFreqAttempts,
            cockpitChecksPassed: checksPassed,
            cockpitChecksTotal: max(1, liveChecks.count),
            highlights: notes,
            deductions: scenarioDeductions
        )
        // Badges use the best grade across the append-only session list.
        let best = CoachingSessionStore.shared.stats(
            for: PilotProfileStore.shared.activeProfileID ?? UUID()
        ).bestGrades[s.id] ?? grade
        completedScenarioGrades[s.id] = best
        UserDefaults.standard.set(completedScenarioGrades, forKey: "completedScenarioGrades")

        appendLog(.coach, station: "COMPLETE", text: "Flight complete — \(grade)! View full Radio + ACS Approach scorecard in Instructor (🎓).", badge: "DONE")
    }
}
