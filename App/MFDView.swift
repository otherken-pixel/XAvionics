import SwiftUI

/// The multi-function display, arranged like a G500 TXi MFD: data bar, engine
/// strip, one page at a time, and the page keys along the bottom.
/// It shows the flight plan entered on this iPad; the plan is edited on the GTN.
struct MFDView: View {
    @ObservedObject var navigator: Navigator
    @ObservedObject var computer: EngineComputer
    let values: [DataRef: Double]
    let isLive: Bool
    let showFlightPlan: () -> Void
    var traffic: [Int: Target] = [:]

    private enum Page: String {
        case home = "Home", map = "Map", traffic = "Traffic", terrain = "Terrain"
        case engine = "Engine", weather = "Weather", charts = "Charts"
        case flightPlan = "Flight Plan", waypoints = "Waypoints", nearest = "Nearest", system = "System"
    }

    private enum Tab: String, CaseIterable {
        case info = "Info", preview = "Preview", runway = "Runway", frequencies = "Frequencies"
        case weather = "Weather Data", notams = "NOTAMs", directory = "Airport Directory"
    }

    private enum Column: String, CaseIterable {
        case alt = "ALT", cum = "CUM", dis = "DIS", dtk = "DTK", eta = "ETA", ete = "ETE"
    }

    @AppStorage("mfdPage") private var page = Page.map
    @AppStorage("fplColumn1") private var column1 = Column.dtk
    @AppStorage("fplColumn2") private var column2 = Column.dis
    @AppStorage("fplColumn3") private var column3 = Column.cum
    @AppStorage("fplCollapse") private var collapse = false
    @AppStorage("nearestRunway") private var minimumRunway = 2500
    @State private var mapData = MapData()
    @State private var waypoint: Waypoint?
    @State private var tab = Tab.info
    @State private var group = "A"
    @State private var typed = ""
    @State private var find = "Recent"
    @State private var recent: [Waypoint] = []
    @State private var nearestType = "A"
    @State private var editingColumns = false

    private let magenta = Color(red: 1, green: 0.2, blue: 1)

    var body: some View {
        VStack(spacing: 0) {
            data
            HStack(spacing: 0) {
                engine
                ZStack {
                    content.frame(maxWidth: .infinity, maxHeight: .infinity)
                    if !isLive {
                        Text("NO DATA FROM X-PLANE").font(.headline).padding(6).background(.red)
                            .allowsHitTesting(false)
                    } else if navigator.isLoading {
                        Text("Loading map data…").font(.headline).padding(6).background(.black)
                    } else if navigator.database.isEmpty {
                        Text("NO MAP DATA IN THIS BUILD").font(.headline).padding(6).background(.red)
                    }
                }
            }
            pageBar
        }
        .foregroundStyle(.white)
        .task { mapData = await Task.detached { MapData.load() }.value }
    }

    @ViewBuilder
    private var content: some View {
        switch page {
        case .home: home
        case .map:
            MFDMap(navigator: navigator, computer: computer, values: values, isLive: isLive, data: mapData) { open($0) }
        case .engine:
            EnginePage(computer: computer, navigator: navigator, values: values, isLive: isLive)
        case .flightPlan: flightPlan
        case .waypoints: waypoints
        case .nearest: nearest
        case .system: system
        case .charts: charts
        case .traffic: TrafficView(traffic: traffic, position: navigator.position, values: values)
        case .terrain, .weather:
            Text("\(page.rawValue) is not in this practice app").foregroundStyle(.gray)
        }
    }

    private var data: some View {
        let g = navigator.guidance
        let speed = values[.groundSpeed]
        return HStack {
            field("GS", speed.map { String(format: "%.0f kt", $0) })
            // Track means nothing when barely moving.
            field("TRK", (speed ?? 0) > 5 ? values[.groundTrack].map { degrees(normalized($0)) } : nil)
            field("WPT", g?.to.ident)
            field("DTK", g.map { degrees($0.course) })
            field("DIS", g.map { String(format: "%.1f nm", $0.distance) })
            field("ETE", g.flatMap { guidance in
                guard let speed, speed > 30 else { return nil }
                return clock(guidance.distance / speed * 3600)
            })
        }
        .padding(.vertical, 6)
        .padding(.trailing, 160)  // the screen buttons sit here
        .background(Color(white: 0.11))
    }

    private func degrees(_ value: Double) -> String { String(format: "%03.0f°", value) }

    private func clock(_ seconds: Double) -> String {
        String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }

    private func field(_ name: String, _ value: String?) -> some View {
        VStack(spacing: 0) {
            Text(name).font(.caption2).foregroundStyle(.gray)
            Text(value ?? "---").font(.title3.monospacedDigit()).foregroundStyle(magenta)
                .lineLimit(1).minimumScaleFactor(0.5)
        }
        .frame(maxWidth: .infinity)
    }

    private var pageBar: some View {
        HStack(spacing: 4) {
            ForEach([Page.home, .map, .traffic, .terrain, .engine, .weather, .charts,
                     .flightPlan, .waypoints, .nearest], id: \.self) { item in
                Button { page = item } label: {
                    Text(item.rawValue).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.5)
                        .foregroundStyle(page == item ? .cyan : .white)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }
            // Not a TXi key: a quick way to the navigator on this iPad.
            key("GTN", action: showFlightPlan).frame(width: 70)
        }
        .padding(8)
        .background(Color(white: 0.11))
    }

    private var home: some View {
        let apps: [(Page, String)] = [
            (.map, "globe.americas.fill"), (.traffic, "airplane.circle"), (.terrain, "mountain.2.fill"),
            (.weather, "cloud.bolt.rain.fill"), (.charts, "doc.text"), (.engine, "gauge"),
            (.flightPlan, "point.topleft.down.to.point.bottomright.curvepath"),
            (.waypoints, "info.circle"), (.nearest, "location.circle"), (.system, "gearshape.2.fill")]
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
            ForEach(apps, id: \.0) { app, symbol in
                Button { page = app } label: {
                    VStack(spacing: 8) {
                        Image(systemName: symbol).font(.largeTitle).foregroundStyle(.cyan)
                        Text(app.rawValue).font(.headline)
                    }
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .background(Color(white: 0.18), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
    }

    private func key(_ title: String, lit: Bool = false, enabled: Bool = true,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .bottom) {
                    if lit { Capsule().fill(.green).frame(height: 4).padding(.horizontal, 14).padding(.bottom, 3) }
                }
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }

    // MARK: - Engine strip

    /// The gauges always down the side; the Engine page has the rest.
    private var engine: some View {
        func value(_ ref: DataRef) -> Double? { isLive ? values[ref] : nil }
        let percent = value(.power).flatMap { power in
            value(.maxPower).flatMap { $0 > 0 ? power / $0 * 100 : nil }
        }
        let cht = isLive ? EngineComputer.cht(values).compactMap { $0 }.max() : nil
        let egt = isLive ? EngineComputer.egt(values).compactMap { $0 }.max() : nil
        return VStack(spacing: 6) {
            GaugeBar(name: "% PWR", value: percent, range: 0...100)
            GaugeBar(name: "RPM", value: value(.rpm), range: 0...2700, limit: 2710)
            GaugeBar(name: "MAN IN", value: value(.manifold), format: "%.1f", range: 10...31)
            GaugeBar(name: "FFLOW GPH", value: isLive ? EngineComputer.gph(values) : nil,
                     format: "%.1f", range: 0...30)
            GaugeBar(name: "OIL °", value: value(.oilTemp), range: 0...250, limit: 240)
            GaugeBar(name: "OIL PSI", value: value(.oilPressure), range: 0...100)
            GaugeBar(name: "CHT", value: cht, range: 0...500, caution: 420, limit: 460)
            GaugeBar(name: "EGT", value: egt, range: 0...1800)
            GaugeBar(name: "FUEL L GAL", value: value(.fuelLeft).map { $0 / 2.72 }, format: "%.1f", range: 0...46)
            GaugeBar(name: "FUEL R GAL", value: value(.fuelRight).map { $0 / 2.72 }, format: "%.1f", range: 0...46)
            GaugeBar(name: "VOLTS", value: value(.volts), format: "%.1f", range: 0...32)
        }
        .padding(8)
        .frame(width: 140)
        .frame(maxHeight: .infinity)
        .background(Color(white: 0.08))
    }

    // MARK: - Active flight plan

    /// Cumulative distance to each waypoint still ahead.
    private var cumulative: [Int: Double] {
        let plan = navigator.plan
        guard let active = navigator.active, navigator.offPlan == nil, plan.indices.contains(active),
              var total = navigator.guidance?.distance else { return [:] }
        var result = [active: total]
        for index in plan.indices where index > active {
            total += plan[index - 1].point.distance(to: plan[index].point)
            result[index] = total
        }
        return result
    }

    private func value(_ column: Column, _ index: Int, _ total: Double?) -> String {
        let waypoint = navigator.plan[index]
        let previous = index > 0 ? navigator.plan[index - 1].point : nil
        let leg = previous.map { $0.distance(to: waypoint.point) }
        let speed = values[.groundSpeed] ?? 0
        let current = navigator.offPlan == nil && navigator.active == index
        switch column {
        case .alt: return navigator.shownConstraint(waypoint)?.label ?? "_____"
        case .cum: return total.map { String(format: "%.1f nm", $0) } ?? "__._"
        case .dis:
            let shown = current ? navigator.guidance?.distance : leg
            return shown.map { String(format: "%.1f nm", $0) } ?? "__._"
        case .dtk:
            return previous.map { degrees(normalized($0.bearing(to: waypoint.point) - navigator.variation)) } ?? "___°"
        case .ete:
            let shown = current ? navigator.guidance?.distance : leg
            guard let shown, speed > 30 else { return "__:__" }
            return clock(shown / speed * 3600)
        case .eta:
            guard let total, speed > 30 else { return "__:__" }
            return Date().addingTimeInterval(total / speed * 3600)
                .formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        }
    }

    /// With Collapse All Airways, only an airway's exit and the active leg show.
    private func hidden(_ index: Int) -> Bool {
        guard collapse, let name = navigator.plan[index].airway else { return false }
        if navigator.plan.indices.contains(navigator.active ?? -1),
           navigator.plan[navigator.active!].airway == name { return false }
        return navigator.plan.indices.contains(index + 1) && navigator.plan[index + 1].airway == name
    }

    private var flightPlan: some View {
        let totals = cumulative
        let columns = [column1, column2, column3]
        return VStack(spacing: 4) {
            HStack {
                Text("Active Flight Plan").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                    Text(column.rawValue).font(.subheadline.bold()).frame(width: 100, alignment: .trailing)
                }
            }
            .padding(.horizontal, 10)
            if navigator.plan.isEmpty {
                Text("No flight plan. Build it on the GTN.").foregroundStyle(.gray)
            }
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(Array(navigator.plan.enumerated()), id: \.offset) { index, waypoint in
                        if let kind = waypoint.leg?.kind,
                           index == 0 || navigator.plan[index - 1].leg?.kind != kind {
                            section("\(kind.rawValue) – \(waypoint.leg?.name ?? "")")
                        }
                        if let name = waypoint.airway,
                           index == 0 || navigator.plan[index - 1].airway != name {
                            section("Airway – \(name)")
                        }
                        if !hidden(index) {
                            let active = navigator.offPlan == nil ? navigator.active : nil
                            let color: Color = active == index ? magenta
                                : active.map { index < $0 } == true ? .gray : .white
                            Button { open(waypoint) } label: {
                                HStack {
                                    Text(active == index ? "▶" : "").frame(width: 24)
                                    Text(waypoint.ident).font(.title3.bold().monospaced())
                                    Text(waypoint.leg?.role?.rawValue ?? "").font(.subheadline)
                                    Spacer()
                                    ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                                        Text(value(column, index, totals[index]))
                                            .frame(width: 100, alignment: .trailing)
                                    }
                                }
                                .monospacedDigit()
                                .foregroundStyle(color)
                                .padding(.horizontal, 10)
                                .frame(minHeight: 44)
                                .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            if editingColumns {
                HStack(spacing: 8) {
                    key("Column 1: \(column1.rawValue)") { column1 = next(column1) }
                    key("Column 2: \(column2.rawValue)") { column2 = next(column2) }
                    key("Column 3: \(column3.rawValue)") { column3 = next(column3) }
                    key("Restore Defaults") {
                        column1 = .dtk
                        column2 = .dis
                        column3 = .cum
                    }
                }
            }
            HStack(spacing: 8) {
                key("Edit Data Fields", lit: editingColumns) { editingColumns.toggle() }
                key("Collapse All Airways", lit: collapse) { collapse.toggle() }
            }
        }
        .padding(8)
    }

    private func next(_ column: Column) -> Column {
        let all = Column.allCases
        return all[(all.firstIndex(of: column)! + 1) % all.count]
    }

    private func section(_ title: String) -> some View {
        Text(title).font(.headline).foregroundStyle(.cyan)
            .frame(maxWidth: .infinity, minHeight: 32)
            .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 6))
    }

    // MARK: - Waypoint information

    private func open(_ chosen: Waypoint) {
        waypoint = chosen
        group = chosen.type
        tab = .info
        typed = ""
        recent = Array(([chosen] + recent.filter { $0.ident != chosen.ident }).prefix(20))
        page = .waypoints
    }

    private var waypoints: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ForEach([("A", "Airport"), ("F", "Intersection"), ("V", "VOR"), ("R", "VRP"), ("N", "NDB")],
                        id: \.0) { code, name in
                    key(name, lit: group == code, enabled: code != "R") {
                        group = code
                        waypoint = nil
                        typed = ""
                    }
                }
            }
            HStack(spacing: 8) {
                key("WP Identifier: \(waypoint?.ident ?? (typed.isEmpty ? "_____" : typed))") {
                    waypoint = nil
                    typed = ""
                }
            }
            if let waypoint {
                information(waypoint)
            } else {
                selection
            }
        }
        .padding(8)
    }

    private var selection: some View {
        let exact = navigator.database.find(typed, near: navigator.position).filter { $0.type == group }
        let found: [Waypoint]
        switch find {
        case "Nearest": found = closest(group, limit: 25, within: 200, runway: 0)
        case "Flight Plan": found = navigator.plan
        default: found = recent
        }
        return VStack(spacing: 6) {
            HStack(spacing: 8) {
                ForEach(["Recent", "Nearest", "Flight Plan"], id: \.self) { name in
                    key(name, lit: find == name) {
                        find = name
                        typed = ""
                    }
                }
                key("Search Name", enabled: false) {}
                key("Search City", enabled: false) {}
            }
            ScrollView {
                VStack(spacing: 4) {
                    if !typed.isEmpty && exact.isEmpty {
                        Text("No matches found").foregroundStyle(.yellow)
                    }
                    if typed.isEmpty {
                        ForEach(Array(found.enumerated()), id: \.offset) { _, item in summary(item) }
                    } else {
                        ForEach(Array(exact.enumerated()), id: \.offset) { _, item in summary(item) }
                    }
                }
            }
            ForEach(["1234567890", "QWERTYUIOP", "ASDFGHJKL", "ZXCVBNM⌫"], id: \.self) { row in
                HStack(spacing: 4) {
                    ForEach(row.map { String($0) }, id: \.self) { letter in
                        key(letter) {
                            if letter == "⌫" { typed = String(typed.dropLast()) }
                            else if typed.count < 5 { typed += letter }
                        }
                    }
                }
            }
        }
    }

    private func summary(_ item: Waypoint) -> some View {
        Button { open(item) } label: {
            HStack {
                Text(item.ident).font(.title3.bold().monospaced()).foregroundStyle(.cyan)
                Text("\(item.kind) · \(item.region)").foregroundStyle(.gray)
                Spacer()
                if let position = navigator.position {
                    Text(degrees(normalized(position.bearing(to: item.point) - navigator.variation)))
                    Text(String(format: "%.1f nm", position.distance(to: item.point)))
                        .frame(width: 90, alignment: .trailing)
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 40)
            .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func information(_ waypoint: Waypoint) -> some View {
        VStack(spacing: 10) {
            if waypoint.type == "A" {
                HStack(spacing: 4) {
                    ForEach(Tab.allCases, id: \.self) { item in
                        key(item.rawValue, lit: tab == item,
                            enabled: [.info, .preview, .runway].contains(item)) { tab = item }
                    }
                }
            }
            switch waypoint.type == "A" ? tab : .info {
            case .preview:
                preview(waypoint)
            case .runway:
                Text(waypoint.runway.map { "Longest runway \($0) ft" } ?? "No runway data").font(.title2)
            default:
                VStack(spacing: 8) {
                    Text(waypoint.ident).font(.largeTitle.bold().monospaced()).foregroundStyle(.cyan)
                    Text("\(waypoint.kind) · region \(waypoint.region)")
                    Text(String(format: "%.4f, %.4f", waypoint.lat, waypoint.lon)).foregroundStyle(.gray)
                    if let position = navigator.position {
                        Text(String(format: "BRG %03.0f°   DIS %.1f nm",
                                    normalized(position.bearing(to: waypoint.point) - navigator.variation),
                                    position.distance(to: waypoint.point)))
                    }
                }
            }
            Spacer()
        }
    }

    /// The waypoint and what is within 10 NM of it, north up.
    private func preview(_ waypoint: Waypoint) -> some View {
        Canvas { context, size in
            let map = Projection(middle: waypoint.point, anchor: CGPoint(x: size.width / 2, y: size.height / 2),
                                 scale: size.height / 20, rotation: 0)
            for item in navigator.database.nearby(waypoint.point, radius: 20) + [waypoint] {
                let at = map.screen(item.point)
                let color: Color = item.ident == waypoint.ident ? magenta : item.type == "A" ? .cyan : .green
                context.stroke(Path(ellipseIn: CGRect(x: at.x - 5, y: at.y - 5, width: 10, height: 10)),
                               with: .color(color), lineWidth: 2)
                context.draw(Text(item.ident).font(.caption).foregroundColor(color),
                             at: CGPoint(x: at.x, y: at.y + 14))
            }
        }
        .clipped()
    }

    // MARK: - Nearest

    private func closest(_ type: String, limit: Int, within: Double, runway: Int) -> [Waypoint] {
        guard let ship = navigator.position else { return [] }
        return Array(navigator.database.nearby(ship, radius: within)
            .filter { $0.type == type && ship.distance(to: $0.point) <= within && ($0.runway ?? 0) >= (type == "A" ? runway : 0) }
            .sorted { ship.distance(to: $0.point) < ship.distance(to: $1.point) }
            .prefix(limit))
    }

    private var nearest: some View {
        let found = closest(nearestType, limit: 25, within: 200, runway: minimumRunway)
        return VStack(spacing: 6) {
            HStack(spacing: 8) {
                key("Airport", lit: nearestType == "A") { nearestType = "A" }
                key("VOR", lit: nearestType == "V") { nearestType = "V" }
                key("NDB", lit: nearestType == "N") { nearestType = "N" }
            }
            if navigator.position == nil { Text("No position from X-Plane").foregroundStyle(.gray) }
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(Array(found.enumerated()), id: \.offset) { _, item in summary(item) }
                }
            }
        }
        .padding(8)
    }

    // MARK: - Charts and system

    /// No chart database, but the page picks the airport as the unit would.
    private var charts: some View {
        ChartsView(airports: navigator.planAirports)
            .padding(10)
    }

    private var system: some View {
        VStack(spacing: 10) {
            Text("Nearest Airport Criteria").font(.headline)
            HStack(spacing: 8) {
                key("−") { minimumRunway = max(minimumRunway - 500, 0) }
                Text("Min runway \(minimumRunway) ft").font(.title3.monospacedDigit()).frame(width: 260)
                key("+") { minimumRunway += 500 }
            }
            key("Runway Surface", enabled: false) {}
            ForEach([["System Status", "External LRUs", "Setup", "Units"],
                     ["Backlight", "Crew Profile", "Flight Stream", "Aircraft Log"],
                     ["Exceedances", "Export Data Log"]], id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(row, id: \.self) { key($0, enabled: false) {} }
                }
            }
        }
        .frame(maxWidth: 640)
        .padding(16)
    }
}
