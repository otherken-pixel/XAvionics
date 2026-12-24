import SwiftUI

/// The Default Nav, map, VNAV, utilities, checklists, user waypoint creator, and system pages.
extension GTNView {
    var mapPage: some View {
        MFDMap(navigator: navigator, computer: computer, values: values, isLive: isLive,
               data: map, traffic: traffic) {
            show(.info($0))
        }
    }

    var defaultNavPage: some View {
        let g = navigator.guidance
        let speed = values[.groundSpeed] ?? 0
        let ete = g.flatMap { g -> String? in
            speed > 30 ? clock(g.distance / speed * 3600) : nil
        }
        let track: String? = speed > 5 ? values[.groundTrack].map { degrees($0) } : nil
        return HStack(spacing: 2) {
            mapPage
            VStack(spacing: 2) {
                datum("WPT", g?.to.ident)
                datum("DTK", g.map { degrees($0.course) })
                datum("TRK", track)
                datum("DIS", g.map { String(format: "%.1f nm", $0.distance) })
                datum("ETE", ete)
                if let vertical = navigator.vertical {
                    if let off = vertical.deviation {
                        datum("VDEV", String(format: "%+.0f ft", off))
                    } else {
                        datum("TOD", vertical.toTop.map { clock($0) })
                    }
                }
                HStack(spacing: 2) {
                    key("CDI " + (Int(values[.source] ?? 2) == 2 ? "GPS" : "VLOC")) {
                        navigator.toggleCDI(unit: unit)
                    }
                    key(navigator.suspended ? "UNSUSP" : "OBS", lit: navigator.obsCourse != nil) {
                        if navigator.suspended { navigator.unsuspend() } else { navigator.toggleOBS() }
                    }
                }
            }
            .frame(width: 150)
        }
    }

    private func datum(_ name: String, _ value: String?) -> some View {
        HStack {
            Text(name).font(.system(size: 13)).foregroundStyle(.gray)
            Spacer()
            Text(value ?? "___").font(.system(size: 19, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color(red: 1, green: 0.2, blue: 1))
        }
        .padding(.horizontal, 6)
        .frame(maxHeight: .infinity)
        .background(Color.black)
    }

    func clock(_ seconds: Double) -> String {
        let total = Int(max(seconds, 0))
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func line(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).foregroundStyle(.gray)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.system(size: 18))
        .padding(.horizontal, 12)
    }

    // MARK: - VNAV

    var vnavPage: some View {
        let vertical = navigator.vertical
        return VStack(spacing: 7) {
            line("Target", vertical.map { "\(Int($0.altitude)) ft at \($0.ident)" } ?? "No altitude ahead")
            line("Distance", vertical.map { String(format: "%.1f nm", $0.distance) } ?? "___")
            line("Time to TOD", vertical?.toTop.map { clock($0) } ?? "___")
            line("Vertical deviation", vertical?.deviation.map { String(format: "%+.0f ft", $0) } ?? "___")
            line("VS required", vertical.map { String(format: "%.0f fpm", $0.required) } ?? "___")
            line("Target VS", vertical.map { String(format: "%.0f fpm", $0.target) } ?? "___")
            HStack(spacing: 6) {
                key("Angle −") { navigator.vnavAngle = max(navigator.vnavAngle - 0.1, 1.5) }
                Text(String(format: "-%.1f°", navigator.vnavAngle)).font(.system(size: 20).monospacedDigit())
                    .foregroundStyle(.cyan).frame(width: 76)
                key("Angle +") { navigator.vnavAngle = min(navigator.vnavAngle + 0.1, 6.0) }
            }
            HStack(spacing: 6) {
                key("VNAV Enable", lit: navigator.vnavOn) { navigator.vnavOn.toggle() }
                key("VNAV Direct", enabled: vertical != nil) {
                    if let v = vertical { navigator.vnavDirect(to: v.waypointIndex) }
                }
                key("VCALC") { show(.vcalc) }
            }
        }
    }

    @ViewBuilder
    func constraintPage(_ index: Int) -> some View {
        if navigator.plan.indices.contains(index) {
            ConstraintPage(navigator: navigator, index: index) { back() }
        }
    }

    // MARK: - Utilities

    var utilitiesPage: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                key("Timers") { show(.timers) }
                key("VCALC") { show(.vcalc) }
            }
            HStack(spacing: 8) {
                key("Winds Aloft") { show(.winds) }
                key("User Waypoints") { show(.userPoints) }
            }
            HStack(spacing: 8) {
                key("Checklists") { show(.checklists) }
                key("Temp COMP", lit: navigator.tempCompEnabled) { show(.tempComp) }
            }
        }
    }

    var timersPage: some View {
        let running = navigator.timerStart != nil
        return VStack(spacing: 10) {
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                let elapsed = navigator.timerBanked
                    + (navigator.timerStart.map { context.date.timeIntervalSince($0) } ?? 0)
                let left = navigator.timerFrom - elapsed
                Text(clock(navigator.timerFrom > 0 ? abs(left) : elapsed))
                    .font(.system(size: 56).monospacedDigit())
                    .foregroundStyle(navigator.timerFrom > 0 && left < 0 ? .yellow : .white)
            }
            HStack(spacing: 8) {
                key(running ? "Stop" : "Start") {
                    if let start = navigator.timerStart {
                        navigator.timerBanked += Date().timeIntervalSince(start)
                        navigator.timerStart = nil
                    } else {
                        navigator.timerStart = Date()
                    }
                }
                key("Reset") {
                    navigator.timerStart = nil
                    navigator.timerBanked = 0
                }
            }
            HStack(spacing: 8) {
                key("Count Up", lit: navigator.timerFrom == 0) { navigator.timerFrom = 0 }
                key("Down −30s") { navigator.timerFrom = max(navigator.timerFrom - 30, 0) }
                key("Down +30s") { navigator.timerFrom += 30 }
                key("Down +1m") { navigator.timerFrom += 60 }
            }
            if navigator.timerFrom > 0 {
                Text("Counting down from " + clock(navigator.timerFrom)).foregroundStyle(.gray)
            }
        }
    }

    var userPointsPage: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                key("Mark Present Pos", enabled: navigator.position != nil) { navigator.markPosition() }
                key("Create Radial/Dist") { show(.createUserPoint) }
            }
            ForEach(navigator.userWaypoints, id: \.ident) { waypoint in
                HStack(spacing: 6) {
                    Text(waypoint.ident).font(.system(size: 20, weight: .bold)).foregroundStyle(.cyan)
                        .frame(width: 90, alignment: .leading)
                    key("Direct-To") { show(.directTo(waypoint)) }
                    key("Add to Plan") {
                        navigator.insert(waypoint, at: navigator.plan.count)
                        stack = [.flightPlan]
                    }
                    key("Delete") { navigator.deleteUserWaypoint(waypoint) }
                }
            }
        }
    }

    // MARK: - System

    var systemPage: some View {
        let cycle = navigator.database.cycle
        let dates = airacDates(cycle)
        let expired = dates.map { Date() >= $0.expires } ?? true
        let style = Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt)
        return VStack(spacing: 8) {
            line("Database cycle", cycle.isEmpty ? "Unknown" : cycle)
            line("Effective", dates?.effective.formatted(style) ?? "___")
            line("Expires", dates?.expires.formatted(style) ?? "___")
            if expired {
                Text("Database out of date: practice only")
                    .font(.system(size: 15)).foregroundStyle(.yellow)
            }
            HStack(spacing: 8) {
                key("CDI Auto-Switch", lit: navigator.cdiAutoSwitch) {
                    navigator.cdiAutoSwitch.toggle()
                }
                key("COM: \(com833 ? "8.33 kHz" : "25 kHz")", lit: com833) {
                    com833.toggle()
                }
            }
            HStack(spacing: 8) {
                key("Backlight −") { brightness = max(0.25, brightness - 0.15) }
                Text("\(Int(brightness * 100))%").font(.headline.monospacedDigit()).frame(width: 60)
                key("Backlight +") { brightness = min(1.0, brightness + 0.15) }
            }
            HStack(spacing: 8) {
                key("Connext / Flight Stream", lit: connext.isListening) { show(.connextSetup) }
                key("Instrument Self-Test") { show(.selfTest) }
            }
        }
    }

    // MARK: - Connext / Flight Stream 510

    var connextSetupPage: some View {
        ScrollView {
            VStack(spacing: 8) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Flight Stream 510 Bridge").font(.headline).foregroundStyle(.cyan)
                        Text(connext.isListening ? "Wi-Fi Bridge Active" : "Starting Bridge…")
                            .font(.subheadline).foregroundStyle(connext.isListening ? .green : .yellow)
                        if let url = connext.bridgeURLString {
                            Text(url).font(.system(size: 14, design: .monospaced)).foregroundStyle(.white)
                            Text("Scan QR with iPhone camera to push ForeFlight routes or .fpl/.gpx files.")
                                .font(.caption).foregroundStyle(.gray)
                        }
                        if let received = connext.lastReceivedAt {
                            Text("Last import: \(received.formatted(date: .omitted, time: .shortened))")
                                .font(.caption).foregroundStyle(.green)
                        }
                    }
                    Spacer()
                    if let url = connext.bridgeURLString, let qr = QRCodeHelper.image(for: url) {
                        Image(uiImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 96, height: 96)
                            .padding(4)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                .padding(8)
                .background(Color.black, in: RoundedRectangle(cornerRadius: 8))

                HStack(spacing: 8) {
                    key("Auto-Clipboard", lit: connext.watchClipboard) {
                        connext.watchClipboard.toggle()
                    }
                    key("Paste Route Now") {
                        if connext.importFromClipboardNow(strict: false),
                           let first = navigator.pendingImports.first {
                            show(.connextPreview(first.id))
                        }
                    }
                }
                HStack(spacing: 8) {
                    key("GDL90 -> ForeFlight", lit: connext.gdl90Enabled) {
                        connext.gdl90Enabled.toggle()
                    }
                    key("Test Import (KUZA-RDU)") {
                        if let imported = navigator.receiveImportedText("KUZA CLT V20 RDU", source: "Flight Stream Test") {
                            show(.connextPreview(imported.id))
                        }
                    }
                }
                if connext.gdl90Enabled {
                    Text("Broadcasting GDL90 + AHRS + Traffic on UDP :4000 (\(connext.gdl90PacketsSent) pkts) — enable ForeFlight Devices.")
                        .font(.caption).foregroundStyle(.green)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text("Tip: On Mac + iPhone (same Apple ID), just tap FPL -> Send To -> Copy in ForeFlight and Universal Clipboard delivers it automatically.")
                    .font(.caption).foregroundStyle(.gray)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(4)
        }
    }

    @ViewBuilder
    func connextPreviewPage(id: UUID) -> some View {
        if let imported = navigator.pendingImports.first(where: { $0.id == id }) {
            VStack(spacing: 6) {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(imported.name).font(.headline).foregroundStyle(.cyan)
                        Text("\(imported.source) · \(imported.waypoints.count) wpts · \(String(format: "%.1f nm", imported.totalDistanceNM))")
                            .font(.caption.monospacedDigit()).foregroundStyle(.gray)
                    }
                    Spacer()
                }
                if !imported.warnings.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(imported.warnings, id: \.self) { w in
                            Text("⚠ \(w)").font(.caption).foregroundStyle(.yellow)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                    .background(Color.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                }
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(Array(imported.waypoints.enumerated()), id: \.offset) { idx, wp in
                            HStack {
                                Text("\(idx + 1).").font(.caption.monospacedDigit()).foregroundStyle(.gray).frame(width: 24, alignment: .leading)
                                Text(wp.ident).font(.system(size: 18, weight: .bold)).foregroundStyle(.cyan).frame(width: 72, alignment: .leading)
                                Text(wp.airway ?? wp.leg?.name ?? wp.kind).font(.caption).foregroundStyle(.gray)
                                Spacer()
                                if let alt = wp.target {
                                    Text("\(Int(alt)) ft").font(.caption.monospacedDigit()).foregroundStyle(.cyan)
                                }
                                if idx > 0 {
                                    let legNm = imported.waypoints[idx - 1].point.distance(to: wp.point)
                                    Text(String(format: "%.1f nm", legNm)).font(.caption.monospacedDigit()).foregroundStyle(.white)
                                        .frame(width: 58, alignment: .trailing)
                                }
                            }
                            .padding(.horizontal, 8).frame(height: 32)
                            .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                HStack(spacing: 8) {
                    key("Activate", lit: true) {
                        navigator.activateImport(imported.id)
                        stack = [.flightPlan]
                    }
                    key("Store in Catalog") {
                        navigator.storeImport(imported.id)
                        back()
                    }
                    key("Delete") {
                        navigator.discardImport(imported.id)
                        back()
                    }
                }
            }
            .padding(4)
        } else {
            Text("Imported flight plan no longer pending.").foregroundStyle(.gray)
        }
    }

    var sendToForeFlightPage: some View {
        let route = FlightPlanImport.foreflightRouteString(from: navigator.plan)
        let url = FlightPlanImport.foreflightURL(from: navigator.plan) ?? ""
        return VStack(spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Panel -> ForeFlight").font(.headline).foregroundStyle(.cyan)
                    Text(route.isEmpty ? "No active flight plan" : route)
                        .font(.system(size: 14, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
                    Text("Point your iPhone camera at the QR code to open this route directly inside ForeFlight.")
                        .font(.caption).foregroundStyle(.gray)
                }
                if !url.isEmpty, let qr = QRCodeHelper.image(for: url) {
                    Image(uiImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 130, height: 130)
                        .padding(6)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
                }
            }
            HStack(spacing: 8) {
                key("Copy Route String", enabled: !route.isEmpty) {
                    UIPasteboard.general.string = route
                    connext.ignoreOwnClipboardCopy(route)
                }
                key("Copy ForeFlight Link", enabled: !url.isEmpty) {
                    UIPasteboard.general.string = url
                    connext.ignoreOwnClipboardCopy(url)
                }
            }
        }
        .padding(8)
    }

    var selfTestPage: some View {
        VStack(spacing: 10) {
            line("CDI", "Half scale left")
            line("Glideslope", "Half scale up")
            line("TO/FROM", "TO")
            line("Course", values[.course].map { degrees($0) } ?? "___")
            Text("Check these on the PFD with the CDI on GPS. Back ends the test.")
                .font(.system(size: 15)).foregroundStyle(.gray)
        }
    }

    /// The 28-day AIRAC cycle "YYNN" starts and ends on these dates.
    private func airacDates(_ cycle: String) -> (effective: Date, expires: Date)? {
        guard cycle.count == 4, let year = Int(cycle.prefix(2)), let number = Int(cycle.suffix(2)),
              number > 0 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard let epoch = calendar.date(from: DateComponents(year: 2024, month: 1, day: 25)) else { return nil }
        let period: TimeInterval = 28 * 86400
        var found = 0
        for step in -130...260 {
            let date = epoch.addingTimeInterval(Double(step) * period)
            guard calendar.component(.year, from: date) == 2000 + year else { continue }
            found += 1
            if found == number { return (date, date.addingTimeInterval(period)) }
        }
        return nil
    }
}

/// Create a Garmin User Waypoint by Reference Waypoint + Magnetic Radial + Distance (NM).
struct CreateUserWaypointPage: View {
    @ObservedObject var navigator: Navigator
    let done: () -> Void

    @State private var name = ""
    @State private var refIdent = ""
    @State private var radial = 360.0
    @State private var distance = 10.0

    private var refWaypoint: Waypoint? {
        navigator.find(refIdent).first
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Name").foregroundStyle(.gray).frame(width: 70, alignment: .leading)
                TextField("Optional (e.g. HOLD1)", text: $name)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .padding(6).background(Color.black, in: RoundedRectangle(cornerRadius: 6))
            }
            HStack {
                Text("Ref WPT").foregroundStyle(.gray).frame(width: 70, alignment: .leading)
                TextField("VOR/FIX/APT (e.g. CLT)", text: $refIdent)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .padding(6).background(Color.black, in: RoundedRectangle(cornerRadius: 6))
                if let wp = refWaypoint {
                    Text("✓ \(wp.kind)").font(.caption).foregroundStyle(.green)
                }
            }
            HStack(spacing: 6) {
                Text("Radial").foregroundStyle(.gray).frame(width: 60, alignment: .leading)
                PageKey(title: "−10") { radial = normalized(radial - 10) }
                PageKey(title: "−1") { radial = normalized(radial - 1) }
                Text(String(format: "%03.0f°", radial == 0 ? 360 : radial))
                    .font(.title3.monospacedDigit()).foregroundStyle(.cyan).frame(width: 60)
                PageKey(title: "+1") { radial = normalized(radial + 1) }
                PageKey(title: "+10") { radial = normalized(radial + 10) }
            }
            HStack(spacing: 6) {
                Text("Dist").foregroundStyle(.gray).frame(width: 60, alignment: .leading)
                PageKey(title: "−5") { distance = max(0.5, distance - 5) }
                PageKey(title: "−1") { distance = max(0.5, distance - 1) }
                Text(String(format: "%.1f nm", distance))
                    .font(.title3.monospacedDigit()).foregroundStyle(.cyan).frame(width: 72)
                PageKey(title: "+1") { distance += 1 }
                PageKey(title: "+5") { distance += 5 }
            }
            PageKey(title: "Create User Waypoint", lit: refWaypoint != nil) {
                guard let wp = refWaypoint else { return }
                let pt = wp.point.moved(distance, course: normalized(radial + navigator.variation))
                navigator.addUserWaypoint(name: name.isEmpty ? nil : name, point: pt)
                done()
            }
            .disabled(refWaypoint == nil)
            .opacity(refWaypoint == nil ? 0.35 : 1)
        }
        .padding(8)
    }
}

/// SR22 G1 Normal & IFR Checklists (accessible from GTN and MFD).
struct ChecklistsPage: View {
    struct ListGroup: Identifiable {
        let id: String
        let items: [(String, String)]
    }

    static let groups: [ListGroup] = [
        ListGroup(id: "IFR Cockpit", items: [
            ("Avionics / Navdata", "Current & Self-Test Checked"),
            ("COM 1 / COM 2", "ATIS & Clearance Tuned"),
            ("NAV 1 / NAV 2", "Dep / Backup VOR Checked"),
            ("Altimeter / GI 275", "Set & Within ±75 ft"),
            ("GFC 500 Preflight", "AP / FD / Trim / AP DISC Test"),
            ("Transponder", "Squawk & ALT Mode"),
            ("Flight Plan", "Verified vs Clearance"),
        ]),
        ListGroup(id: "Before Takeoff", items: [
            ("Flaps", "50% (Normal) / 0%"),
            ("Fuel Selector", "Fullest Tank"),
            ("Fuel Pump", "BOOST"),
            ("Mixture", "Full Rich (or Best Power)"),
            ("GFC 500 HDG / ALT", "Runway Hdg & Initial Alt"),
            ("CDI Source", "GPS / VLOC Verified"),
            ("Transponder", "ALT"),
        ]),
        ListGroup(id: "Approach Brief", items: [
            ("ATIS / Altimeter", "Set G500 TXi & GI 275"),
            ("Approach Loaded", "Fixes & Constraints Verified"),
            ("NAV 1 Freq / Course", "Active / Preview Verified"),
            ("Minimums Bug", "Set DA / MDA on PFD"),
            ("Missed Approach", "Alt, Hdg/Fix, TO/GA Briefed"),
            ("Fuel Selector", "Fullest Tank, Pump BOOST"),
            ("Airspeed / Flaps", "90–100 kt FAF / 80 kt Final"),
        ]),
        ListGroup(id: "Missed Approach", items: [
            ("TO/GA Button", "PRESS (Pitch +7.5°, GPS Active)"),
            ("Power", "Full Forward (2700 RPM)"),
            ("Flaps", "50% → 0% (> 80 KIAS)"),
            ("CDI / GTN", "Verify GPS & Missed Active"),
            ("GFC 500", "IAS 101 kt (Vy) + NAV/HDG"),
            ("Report", "Advise ATC Missed"),
        ]),
        ListGroup(id: "Lost Comms (IFR)", items: [
            ("Squawk", "7600"),
            ("Audio Panel", "Check MIC / VOL / Headset / Fail-Safe"),
            ("COM 2 / Guard", "Try COM 2 & 121.500"),
            ("Route (AVE-F)", "Assigned, Vectored, Expected, Filed"),
            ("Altitude (MEA)", "Highest of Min, Expected, Assigned"),
        ]),
    ]

    @State private var selectedGroup = 0
    @State private var checked: Set<String> = []

    var body: some View {
        let group = Self.groups[selectedGroup]
        VStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(Self.groups.enumerated()), id: \.offset) { idx, g in
                        PageKey(title: g.id, lit: selectedGroup == idx) { selectedGroup = idx }
                            .frame(width: 120)
                    }
                }
            }
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(Array(group.items.enumerated()), id: \.offset) { idx, item in
                        let keyId = "\(group.id)-\(idx)"
                        let done = checked.contains(keyId)
                        Button {
                            if done { checked.remove(keyId) } else { checked.insert(keyId) }
                        } label: {
                            HStack {
                                Image(systemName: done ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(done ? .green : .cyan)
                                Text(item.0).bold()
                                Spacer()
                                Text(item.1).foregroundStyle(done ? .green : .gray)
                            }
                            .font(.subheadline)
                            .padding(.horizontal, 10).frame(minHeight: 36)
                            .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            HStack(spacing: 8) {
                PageKey(title: "Reset List") {
                    for idx in group.items.indices { checked.remove("\(group.id)-\(idx)") }
                }
                PageKey(title: "Next List") {
                    selectedGroup = (selectedGroup + 1) % Self.groups.count
                }
            }
        }
        .padding(6)
    }
}

/// Vertical speed calculator: be at an altitude some distance short of or past a waypoint.
struct VCalcPage: View {
    @ObservedObject var navigator: Navigator
    let values: [DataRef: Double]

    @AppStorage("vcalcAltitude") private var altitude = 3000.0
    @AppStorage("vcalcOffset") private var offset = 0.0     // nm before the waypoint
    @AppStorage("vcalcSpeed") private var speed = 500.0     // fpm

    var body: some View {
        let now = values[.altitude] ?? 0
        let ground = values[.groundSpeed] ?? 0
        let distance = navigator.guidance.map { $0.distance - offset }
        let change = now - altitude
        let start = distance.flatMap { distance -> Double? in
            guard ground > 40 else { return nil }
            return (distance - abs(change) / speed / 60 * ground) / ground * 3600
        }
        let required = distance.flatMap { distance -> Double? in
            ground > 40 && distance > 0.1 ? -change / (distance / ground * 60) : nil
        }
        let begin: String = start.map {
            $0 > 0 ? String(format: "%02d:%02d", Int($0) / 60, Int($0) % 60) : "now"
        } ?? "___"
        return VStack(spacing: 6) {
            stepper("Target altitude", "\(Int(altitude)) ft") { altitude = max(altitude + Double($0) * 100, 0) }
            stepper(offset >= 0 ? "Distance before" : "Distance after",
                    String(format: "%.0f nm %@", abs(offset), navigator.guidance?.to.ident ?? "WPT")) {
                offset += Double($0)
            }
            stepper("Vertical speed", "\(Int(speed)) fpm") { speed = max(speed + Double($0) * 100, 100) }
            Text("Time to start: " + begin)
            Text("Vertical speed required: " + (required.map { String(format: "%.0f fpm", $0) } ?? "___"))
        }
        .font(.system(size: 19))
    }

    private func stepper(_ name: String, _ value: String, step: @escaping (Int) -> Void) -> some View {
        HStack {
            Text(name).foregroundStyle(.gray).frame(width: 140, alignment: .leading)
            Button("−") { step(-1) }.frame(width: 50, height: 34).background(Color.black)
            Text(value).monospacedDigit().foregroundStyle(.cyan).frame(maxWidth: .infinity)
            Button("+") { step(1) }.frame(width: 50, height: 34).background(Color.black)
        }
        .padding(.horizontal, 8)
    }
}

/// Wind worked out from what is entered against the GPS ground speed and track.
struct WindsPage: View {
    let values: [DataRef: Double]

    @State private var indicated: Double?
    @State private var heading: Double?

    var body: some View {
        let airspeed = indicated ?? (values[.airspeed] ?? 0).rounded()
        let nose = heading ?? (values[.heading] ?? 0).rounded()
        let altitude = values[.altitude] ?? 0
        let temperature = (values[.airTemp] ?? 15) + 273.15
        let pressure = pow(1 - 6.8756e-6 * altitude, 5.2559)
        let density = pressure / (temperature / 288.15)
        let trueSpeed = airspeed / max(density, 0.3).squareRoot()
        let ground = values[.groundSpeed] ?? 0
        let track = values[.groundTrack] ?? nose
        let east = ground * sin(track.radians) - trueSpeed * sin(nose.radians)
        let north = ground * cos(track.radians) - trueSpeed * cos(nose.radians)
        let speed = (east * east + north * north).squareRoot()
        let from = normalized(atan2(-east, -north).degrees)
        let head = speed * cos((from - nose).radians)
        return VStack(spacing: 8) {
            stepper("Indicated airspeed", String(format: "%.0f kt", airspeed)) { indicated = max(airspeed + Double($0), 0) }
            stepper("Heading", String(format: "%03.0f°", nose)) { heading = normalized(nose + Double($0)) }
            Text(String(format: "Altitude %.0f ft · TAS %.0f kt · GS %.0f kt", altitude, trueSpeed, ground))
                .foregroundStyle(.gray)
            Text(ground > 30 ? String(format: "Wind %03.0f° at %.0f kt", from, speed) : "Wind ___")
                .font(.system(size: 26))
            if ground > 30 {
                Text(String(format: "%@ %.0f kt", head >= 0 ? "Headwind" : "Tailwind", abs(head)))
            }
        }
        .font(.system(size: 18))
    }

    private func stepper(_ name: String, _ value: String, step: @escaping (Int) -> Void) -> some View {
        HStack {
            Text(name).foregroundStyle(.gray).frame(width: 160, alignment: .leading)
            Button("−") { step(-1) }.frame(width: 50, height: 34).background(Color.black)
            Text(value).monospacedDigit().foregroundStyle(.cyan).frame(maxWidth: .infinity)
            Button("+") { step(1) }.frame(width: 50, height: 34).background(Color.black)
        }
        .padding(.horizontal, 8)
    }
}

/// An altitude, how it applies, and a speed limit for one waypoint.
struct ConstraintPage: View {
    @ObservedObject var navigator: Navigator
    let index: Int
    let done: () -> Void

    private enum Entry { case altitude, floor, speed }
    @State private var entry = Entry.altitude
    @State private var kind = ConstraintKind.at
    @State private var altitude = ""
    @State private var floor = ""
    @State private var speed = ""

    var body: some View {
        if navigator.plan.indices.contains(index) {
            let waypoint = navigator.plan[index]
            VStack(spacing: 5) {
                Text("\(waypoint.ident): " + (navigator.shownConstraint(waypoint)?.label ?? "none"))
                    .font(.system(size: 17))
                HStack(spacing: 6) {
                    ForEach(ConstraintKind.allCases, id: \.self) { choice in
                        button(choice.rawValue, lit: kind == choice) {
                            kind = choice
                            if choice != .between && entry == .floor { entry = .altitude }
                        }
                    }
                }
                HStack(spacing: 6) {
                    button((altitude.isEmpty ? "_____" : altitude) + " ft", lit: entry == .altitude) { entry = .altitude }
                    if kind == .between {
                        button("low " + (floor.isEmpty ? "_____" : floor), lit: entry == .floor) { entry = .floor }
                    }
                    button((speed.isEmpty ? "___" : speed) + " kt", lit: entry == .speed) { entry = .speed }
                }
                ForEach([["1", "2", "3", "4", "5"], ["6", "7", "8", "9", "0"]], id: \.self) { row in
                    HStack(spacing: 6) {
                        ForEach(row, id: \.self) { digit in
                            button(digit) { change { if $0.count < (entry == .speed ? 3 : 5) { $0 += digit } } }
                        }
                    }
                }
                HStack(spacing: 6) {
                    button("Backspace") { change { if !$0.isEmpty { $0.removeLast() } } }
                    button("Remove") {
                        navigator.setConstraint(nil, at: index)
                        navigator.setSpeed(nil, at: index)
                        done()
                    }
                    button("Enter") {
                        if let value = Double(altitude) {
                            let low = kind == .between ? Double(floor) : nil
                            if kind != .between || (low ?? .infinity) < value {
                                navigator.setConstraint(value, at: index, kind: kind, floor: low)
                            } else {
                                return
                            }
                        }
                        if let limit = Int(speed) { navigator.setSpeed(limit, at: index) }
                        done()
                    }
                }
            }
        }
    }

    private func change(_ edit: (inout String) -> Void) {
        switch entry {
        case .altitude: edit(&altitude)
        case .floor: edit(&floor)
        case .speed: edit(&speed)
        }
    }

    private func button(_ title: String, lit: Bool = false, action: @escaping () -> Void) -> some View {
        PageKey(title: title, lit: lit, action: action)
    }
}

/// A plain GTN key for the pages that are views of their own.
struct PageKey: View {
    let title: String
    var lit = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 16)).lineLimit(1).minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .stroke(lit ? Color.cyan : Color(white: 0.4), lineWidth: lit ? 2 : 1))
        }
        .buttonStyle(.plain)
    }
}

/// Adds a waypoint a distance before or after this one.
struct AlongTrackPage: View {
    @ObservedObject var navigator: Navigator
    let index: Int
    let done: () -> Void

    @State private var miles = 5.0
    @State private var before = true

    var body: some View {
        VStack(spacing: 10) {
            if navigator.plan.indices.contains(index) {
                Text(String(format: "%.0f NM %@ %@", miles, before ? "before" : "after", navigator.plan[index].ident))
                    .font(.system(size: 28)).foregroundStyle(.cyan)
                HStack(spacing: 8) {
                    PageKey(title: "Before", lit: before) { before = true }
                    PageKey(title: "After", lit: !before) { before = false }
                }
                HStack(spacing: 8) {
                    PageKey(title: "−5") { miles = max(miles - 5, 1) }
                    PageKey(title: "−1") { miles = max(miles - 1, 1) }
                    PageKey(title: "+1") { miles += 1 }
                    PageKey(title: "+5") { miles += 5 }
                }
                PageKey(title: "Enter") {
                    navigator.insertAlongTrack(index, miles: miles, before: before)
                    done()
                }
                Text("Must be shorter than the leg.").font(.system(size: 14)).foregroundStyle(.gray)
            }
        }
    }
}

/// Flies a line parallel to the flight plan.
struct ParallelPage: View {
    @ObservedObject var navigator: Navigator
    let done: () -> Void

    @State private var miles = 1.0
    @State private var right = true

    var body: some View {
        VStack(spacing: 10) {
            Text(String(format: "%.0f NM %@", miles, right ? "right" : "left"))
                .font(.system(size: 28)).foregroundStyle(.cyan)
            HStack(spacing: 8) {
                PageKey(title: "Left", lit: !right) { right = false }
                PageKey(title: "Right", lit: right) { right = true }
            }
            HStack(spacing: 8) {
                PageKey(title: "−1") { miles = max(miles - 1, 1) }
                PageKey(title: "+1") { miles = min(miles + 1, 99) }
            }
            HStack(spacing: 8) {
                PageKey(title: "Activate") {
                    navigator.offsetMiles = right ? miles : -miles
                    done()
                }
                PageKey(title: "Cancel Parallel Track") {
                    navigator.offsetMiles = 0
                    done()
                }
            }
        }
    }
}
