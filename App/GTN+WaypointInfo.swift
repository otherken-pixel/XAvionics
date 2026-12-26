import SwiftUI

extension GTNView {
    // MARK: - Waypoints & FastFind

    func entry(_ purpose: Purpose) -> some View {
        let airportOnly: String? = {
            if case .procedureAirport = purpose { return "A" }
            return nil
        }()
        let matches = navigator.fastFind(typed, typeFilter: airportOnly, limit: 6)
        let rows = ["1234567890", "QWERTYUIOP", "ASDFGHJKL", "ZXCVBNM"]
        return VStack(spacing: 4) {
            if purpose == .directTo { directTabs }
            HStack(spacing: 8) {
                Text(typed.isEmpty ? "_____" : typed)
                    .font(.system(size: 26, design: .monospaced)).foregroundStyle(.cyan)
                    .frame(maxWidth: .infinity)
                key("Backspace") { if !typed.isEmpty { typed.removeLast() } }.frame(width: 110)
                key("Enter", enabled: !matches.isEmpty) {
                    if let first = matches.first { choose(first, for: purpose) }
                }
                .frame(width: 96)
            }
            if let first = matches.first {
                Button { choose(first, for: purpose) } label: { summary(first) }
                    .buttonStyle(.plain)
            } else {
                Text(typed.isEmpty ? "FastFind: type identifier" : "No matches found")
                    .foregroundStyle(.gray).frame(height: 36)
            }
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 4) {
                    ForEach(row.map { String($0) }, id: \.self) { letter in
                        key(letter) { if typed.count < 6 { typed += letter } }
                    }
                }
            }
        }
    }

    func choose(_ waypoint: Waypoint, for purpose: Purpose) {
        navigator.noteRecent(waypoint)
        switch purpose {
        case .directTo:
            openDirectTo(waypoint)
        case .info: show(.info(waypoint))
        case .insert(let index):
            navigator.insert(waypoint, at: index)
            typed = ""
            stack = [.flightPlan]
        case .procedureAirport:
            procIdent = waypoint.ident
            procName = nil
            procTransition = nil
            procRunway = nil
            back()
        }
    }

    func summary(_ waypoint: Waypoint) -> some View {
        HStack {
            Text(waypoint.ident).font(.title3.bold().monospaced()).foregroundStyle(.cyan)
            Text(book.entries[waypoint.ident]?.name ?? "\(waypoint.kind) · \(waypoint.region)")
                .foregroundStyle(.gray).lineLimit(1)
            Spacer()
            if let position = navigator.position {
                let brgMag = normalized(position.bearing(to: waypoint.point) - navigator.variation)
                let hdgMag = values[.heading] ?? values[.magHeading] ?? 0
                Image(systemName: "arrow.up")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.cyan)
                    .rotationEffect(.degrees(brgMag - hdgMag))
                Text(degrees(brgMag))
                Text(String(format: "%.1f nm", position.distance(to: waypoint.point)))
                    .frame(width: 74, alignment: .trailing)
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 38)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
    }

    func directTo(_ waypoint: Waypoint) -> some View {
        VStack(spacing: 10) {
            directTabs
            Button { show(.entry(.directTo)) } label: { summary(waypoint) }.buttonStyle(.plain)
            HStack(spacing: 8) {
                key("Course To  \(directCourse.map(degrees) ?? "___°")") { show(.course(waypoint)) }
                key("Hold") { openHold(.direct(waypoint), nil) }
            }
            key("Activate Direct-To", enabled: navigator.position != nil) {
                navigator.directTo(waypoint, course: directCourse)
                typed = ""
                // Pilot's Guide §3 (p. 3-127): Activating Direct-To automatically opens the Map page.
                stack = [.map]
            }
            HStack(spacing: 8) {
                key("Remove", enabled: navigator.offPlan != nil) {
                    navigator.removeDirect()
                    stack = [.flightPlan]
                }
                key("Cancel") { back() }
            }
        }
    }

    var directTabs: some View {
        HStack(spacing: 6) {
            key("WPT", lit: page == .entry(.directTo)) { stack[stack.count - 1] = .entry(.directTo) }
            key("FPL", lit: page == .directFPL) { stack[stack.count - 1] = .directFPL }
            key("NRST APT", lit: page == .directNearest) { stack[stack.count - 1] = .directNearest }
            key("Recent", lit: page == .directRecent) { stack[stack.count - 1] = .directRecent }
        }
    }

    var directFPL: some View {
        VStack(spacing: 6) {
            directTabs
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(Array(navigator.plan.enumerated()), id: \.offset) { _, waypoint in
                        Button { openDirectTo(waypoint) } label: { summary(waypoint) }
                            .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    var directRecent: some View {
        VStack(spacing: 6) {
            directTabs
            ScrollView {
                VStack(spacing: 4) {
                    if navigator.recentWaypoints.isEmpty {
                        Text("No recent waypoints").foregroundStyle(.gray)
                    }
                    ForEach(Array(navigator.recentWaypoints.enumerated()), id: \.offset) { _, waypoint in
                        Button { openDirectTo(waypoint) } label: { summary(waypoint) }
                            .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    var directNearest: some View {
        let found = navigator.position.map { ship in
            navigator.database.nearby(ship, radius: 200)
                .filter { $0.type == "A" && ship.distance(to: $0.point) <= 200 }
                .sorted { ship.distance(to: $0.point) < ship.distance(to: $1.point) }
        } ?? []
        return VStack(spacing: 6) {
            directTabs
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(Array(found.prefix(25).enumerated()), id: \.offset) { _, waypoint in
                        Button { openDirectTo(waypoint) } label: { summary(waypoint) }
                            .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Course and hold

    func digits(_ text: Binding<String>) -> some View {
        VStack(spacing: 6) {
            ForEach([["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["0"]], id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(row, id: \.self) { digit in
                        key(digit) {
                            let next = text.wrappedValue + digit
                            text.wrappedValue = next.count <= 3 && Int(next)! <= 360 ? next : digit
                        }
                    }
                }
            }
        }
    }

    func coursePad(_ waypoint: Waypoint) -> some View {
        VStack(spacing: 8) {
            Text(typed.isEmpty ? "___°" : typed + "°").font(.largeTitle.monospacedDigit()).foregroundStyle(.cyan)
            digits($typed)
            key("Enter") {
                directCourse = Double(typed)
                back()
            }
        }
        .frame(maxWidth: 420)
    }

    func openHold(_ target: HoldTarget, _ spec: HoldSpec?) {
        holdCourse = spec.map { String(format: "%03.0f", $0.course) } ?? ""
        holdOutbound = false
        holdRight = spec?.right ?? true
        holdByDistance = spec?.miles != nil
        holdLength = spec?.miles ?? spec?.minutes ?? 1
        show(.hold(target))
    }

    func holdPage(_ target: HoldTarget) -> some View {
        let previewEntry: String = {
            guard var c = Double(holdCourse) else { return "---" }
            if holdOutbound { c = normalized(c + 180) }
            let hdg = values[.heading] ?? 0
            return Pattern.entry(heading: hdg, inbound: c, right: holdRight).rawValue
        }()
        return VStack(spacing: 5) {
            HStack {
                Text("Course")
                Text(holdCourse.isEmpty ? "___°" : holdCourse + "°")
                    .font(.title2.monospacedDigit()).foregroundStyle(.cyan)
                Spacer()
                Text("Entry: \(previewEntry)").font(.headline).foregroundStyle(.yellow)
            }
            digits($holdCourse)
            HStack(spacing: 8) {
                key("Dir: \(holdOutbound ? "Outbound" : "Inbound")") { holdOutbound.toggle() }
                key("Turn: \(holdRight ? "Right" : "Left")") { holdRight.toggle() }
            }
            HStack(spacing: 8) {
                key("Leg: \(holdByDistance ? "Dist" : "Time")") {
                    holdByDistance.toggle()
                    holdLength = holdByDistance ? 4 : 1
                }
                key("−") { holdLength = max(holdLength - (holdByDistance ? 1 : 0.5), holdByDistance ? 1 : 0.5) }
                Text(holdByDistance ? String(format: "%.0f nm", holdLength) : String(format: "%.1f min", holdLength))
                    .font(.title3.monospacedDigit()).frame(width: 90)
                key("+") { holdLength += holdByDistance ? 1 : 0.5 }
            }
            key("Load Hold", enabled: Double(holdCourse) != nil) { loadHold(target) }
        }
        .frame(maxWidth: 480)
    }

    func loadHold(_ target: HoldTarget) {
        guard var course = Double(holdCourse) else { return }
        if holdOutbound { course = normalized(course + 180) }
        var spec = HoldSpec(course: course, right: holdRight)
        if holdByDistance { spec.miles = holdLength } else { spec.minutes = holdLength }
        switch target {
        case .plan(let index): navigator.setHold(spec, at: index)
        case .direct(let waypoint): navigator.activateHold(spec, at: waypoint)
        }
        stack = [.flightPlan]
    }

    // MARK: - Airways

    func airwayPage(_ index: Int) -> some View {
        VStack(spacing: 8) {
            if airways.links.isEmpty {
                Text("No airway goes through this waypoint").foregroundStyle(.gray)
            }
            grid {
                ForEach(airways.links.keys.sorted(), id: \.self) { name in
                    key(name) { show(.airwayExit(index, name)) }
                }
            }
        }
    }

    @ViewBuilder
    func airwayExits(_ index: Int, _ name: String) -> some View {
        if navigator.plan.indices.contains(index) {
            let entry = navigator.plan[index]
            let paths = airways.exits(name, from: entry)
            let sorted = airwayByDistance ? paths : paths.sorted { $0.last!.ident < $1.last!.ident }
            VStack(spacing: 6) {
                key("Sort: \(airwayByDistance ? "Distance" : "Alphabetical")") { airwayByDistance.toggle() }
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(sorted, id: \.self) { path in
                            key("\(path.last!.ident)  ·  \(path.count) waypoints") {
                                let points = path.compactMap { fix -> Waypoint? in
                                    var point = navigator.database.fix(fix.ident, region: fix.region, near: entry.point)
                                    point?.airway = name
                                    return point
                                }
                                navigator.loadAirway(points, after: index)
                                stack = [.flightPlan]
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Waypoint Info (Tabbed: Info / Freqs / Runways / METAR)

    func info(_ waypoint: Waypoint) -> some View {
        let entry = book.entries[waypoint.ident]
        return VStack(spacing: 8) {
            summary(waypoint)
            if waypoint.type == "A" {
                HStack(spacing: 6) {
                    ForEach(InfoTab.allCases, id: \.self) { tab in
                        key(tab.rawValue, lit: infoTab == tab) {
                            infoTab = tab
                            if tab == .weather { fetchMetar(waypoint.ident) }
                        }
                    }
                }
            }
            switch waypoint.type == "A" ? infoTab : .info {
            case .info:
                Text(Self.formatDegreesMinutes(lat: waypoint.lat, lon: waypoint.lon))
                    .font(.system(size: 16, design: .monospaced))
                    .foregroundStyle(.gray)
                if waypoint.type == "A" {
                    HStack(spacing: 12) {
                        if let elev = runways.elevations[waypoint.ident] {
                            Text("Elev \(Int(elev.rounded())) ft").foregroundStyle(.white)
                        }
                        if let runway = waypoint.runway {
                            Text("Longest RWY \(runway) ft").foregroundStyle(.white)
                        }
                    }
                    .font(.system(size: 15))
                }
                HStack(spacing: 8) {
                    key("Direct-To") { openDirectTo(waypoint) }
                    key("Add to FPL") {
                        navigator.insert(waypoint, at: navigator.plan.count)
                        stack = [.flightPlan]
                    }
                    if waypoint.type == "A" {
                        key("PROC") {
                            procIdent = waypoint.ident
                            procName = nil
                            procTransition = nil
                            procRunway = nil
                            procOpen = nil
                            show(.procedure(.approach))
                        }
                        key("Charts") { show(.charts(waypoint.ident)) }
                    }
                }
            case .freqs:
                let radios = entry?.radios ?? []
                if radios.isEmpty {
                    Text("No frequencies in database").foregroundStyle(.gray)
                } else {
                    let currentComStby = values[comStandbyRef].map { Int($0.rounded()) }
                    let currentNavStby = values[navStandbyRef].map { Int($0.rounded()) }
                    VStack(spacing: 4) {
                        ForEach(radios, id: \.self) { radio in
                            let tunable = radio.isVhfCom || radio.isVhfNav
                            let canTap = isLive && tunable
                            let inStandby = (radio.isVhfCom && currentComStby.map { abs($0 - radio.khz) < 6 } == true)
                                || (radio.isVhfNav && currentNavStby == radio.khz / 10)
                            let justLoaded = loadedFreqKhz == radio.khz
                            Button {
                                loadStandby(radio)
                            } label: {
                                HStack(spacing: 8) {
                                    Text(radio.displayName).bold()
                                        .lineLimit(1).minimumScaleFactor(0.8)
                                    Spacer(minLength: 8)
                                    Text(radio.isVhfNav
                                         ? String(format: "%.2f", Double(radio.khz) / 1000)
                                         : String(format: "%.3f", Double(radio.khz) / 1000))
                                        .font(.title3.monospacedDigit())
                                        .foregroundStyle(tunable ? .cyan : .gray)
                                    Group {
                                        if !tunable {
                                            Text("UHF").foregroundStyle(.gray)
                                        } else if !isLive {
                                            Text("OFFLINE").foregroundStyle(.gray)
                                        } else if justLoaded {
                                            Text("LOADED").bold().foregroundStyle(.green)
                                        } else if inStandby {
                                            Text("IN STBY").bold().foregroundStyle(.green)
                                        } else {
                                            Text(radio.isVhfNav ? "→ NAV STBY" : "→ STBY").foregroundStyle(.gray)
                                        }
                                    }
                                    .font(.caption)
                                    .frame(minWidth: 68, alignment: .trailing)
                                }
                                .padding(.horizontal, 10).frame(height: 36)
                                .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(justLoaded || inStandby ? Color.green.opacity(0.75) : Color.clear, lineWidth: 1)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!canTap)
                            .opacity(canTap ? 1 : 0.55)
                        }
                    }
                }
            case .runways:
                let rwys = entry?.runways ?? []
                if rwys.isEmpty {
                    Text(waypoint.runway.map { "Longest runway \($0) ft (re-run build_airports.py for full list)" } ?? "No runway data")
                        .foregroundStyle(.gray)
                } else {
                    VStack(spacing: 4) {
                        ForEach(rwys, id: \.self) { r in
                            let windInfo = runwayWind(r.ends)
                            HStack {
                                Text("RWY \(r.ends)").bold().foregroundStyle(.cyan)
                                Spacer()
                                if !windInfo.isEmpty {
                                    Text(windInfo).font(.caption.monospacedDigit()).foregroundStyle(.yellow)
                                }
                                Text("\(r.lengthFt)×\(r.widthFt)")
                                Text(r.surface).foregroundStyle(.gray)
                                if r.lighted { Image(systemName: "lightbulb.fill").foregroundStyle(.yellow) }
                            }
                            .font(.subheadline.monospacedDigit())
                            .padding(.horizontal, 8).frame(height: 34)
                            .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
            case .weather:
                if metarLoading {
                    Text("Loading METAR/TAF…").foregroundStyle(.gray)
                } else {
                    Text(metarText.isEmpty ? "Tap METAR to load live FAA weather." : metarText)
                        .font(.system(size: 14, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
    }

    func loadStandby(_ radio: AirportBook.Radio) {
        guard isLive else { return }
        if radio.isVhfCom {
            knobOnNav = false
            set(comStandbyRef, Double(radio.khz))
        } else if radio.isVhfNav {
            knobOnNav = true
            set(navStandbyRef, Double(radio.khz / 10))
        } else {
            return
        }
        let target = radio.khz
        loadedFreqKhz = target
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            if loadedFreqKhz == target { loadedFreqKhz = nil }
        }
    }

    /// Computes headwind / crosswind for the first runway end from live X-Plane wind.
    func runwayWind(_ ends: String) -> String {
        guard let from = values[.windFrom], let speed = values[.windSpeed], speed >= 2 else { return "" }
        let firstEnd = ends.split(separator: "/").first.map(String.init) ?? ""
        let digits = firstEnd.prefix { $0.isNumber }
        guard let num = Double(digits), num > 0 else { return "" }
        let rwyHdg = num * 10
        let rel = (from - rwyHdg).radians
        let hw = Int((speed * cos(rel)).rounded())
        let xw = Int(abs(speed * sin(rel)).rounded())
        return "\(hw >= 0 ? "HW" : "TW")\(abs(hw)) XW\(xw)"
    }

    /// Garmin coordinate format: "N 34°59.27'  W 081°03.43'".
    static func formatDegreesMinutes(lat: Double, lon: Double) -> String {
        func part(_ value: Double, pos: String, neg: String, degWidth: Int) -> String {
            let hemi = value >= 0 ? pos : neg
            let absVal = abs(value)
            let deg = Int(absVal)
            let min = (absVal - Double(deg)) * 60.0
            return String(format: "%@ %0*d°%05.2f'", hemi, degWidth, deg, min)
        }
        return "\(part(lat, pos: "N", neg: "S", degWidth: 2))   \(part(lon, pos: "E", neg: "W", degWidth: 3))"
    }

    func fetchMetar(_ ident: String) {
        metarLoading = true
        metarText = ""
        Task {
            let text = await WeatherService.fetchMetarTaf(ident: ident)
            await MainActor.run {
                metarText = text
                metarLoading = false
            }
        }
    }

    var messages: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if !navigator.pendingImports.isEmpty {
                    ForEach(navigator.pendingImports) { imported in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Flight Stream: \(imported.name)").font(.headline).foregroundStyle(.cyan)
                                Text(imported.summaryRoute).font(.caption).foregroundStyle(.gray).lineLimit(1)
                            }
                            Spacer()
                            key("Preview") { show(.connextPreview(imported.id)) }.frame(width: 110)
                        }
                        .padding(8)
                        .background(Color(red: 0.05, green: 0.14, blue: 0.2), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                if navigator.advisories.isEmpty {
                    Text("No messages").foregroundStyle(.gray)
                }
                ForEach(navigator.advisories, id: \.self) { message in
                    Text(message).font(.title3).foregroundStyle(.yellow)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { navigator.unread = false }
        .onChange(of: navigator.advisories) { navigator.unread = false }
    }

}
