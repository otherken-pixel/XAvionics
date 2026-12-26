import SwiftUI

/// The multi-function display, arranged like a G500 TXi MFD: data bar, SR22 G1 EIS
/// strip, one page at a time, and the page keys along the bottom.
struct MFDView: View {
    @ObservedObject var navigator: Navigator
    @ObservedObject var computer: EngineComputer
    let values: [DataRef: Double]
    let isLive: Bool
    let showFlightPlan: () -> Void
    var showGTNKey: Bool = true
    var topTrailingReserve: CGFloat = 160
    var forceCompact: Bool = false
    var showSplitFullToggle: Bool = false
    var traffic: [Int: Target] = [:]
    var set: ((DataRef, Double) -> Void)? = nil

    private enum Page: String {
        case home = "Home", map = "Map", traffic = "Traffic", terrain = "Terrain"
        case engine = "Engine", weather = "Weather", charts = "Charts"
        case flightPlan = "Flight Plan", waypoints = "Waypoints", nearest = "Nearest"
        case checklists = "Checklists", system = "System"
    }

    private enum Tab: String, CaseIterable {
        case info = "Info", preview = "Preview", runway = "Runway", frequencies = "Frequencies"
        case weather = "Weather Data"
    }

    private enum Column: String, CaseIterable {
        case alt = "ALT", cum = "CUM", dis = "DIS", dtk = "DTK", eta = "ETA", ete = "ETE"
    }

    private enum DataBarField: String, CaseIterable {
        case wpt = "WPT", dtk = "DTK", dis = "DIS", ete = "ETE", eta = "ETA", gs = "GS"
        case trk = "TRK", disDest = "DIS DST", eteDest = "ETE DST", etaDest = "ETA DST"
        case fuel = "FUEL", fod = "FOD", endur = "ENDUR", oat = "OAT", dalt = "DALT", vsr = "VSR"
    }

    @AppStorage("mfdPage") private var page = Page.map
    @AppStorage("mfdBar0") private var bar0 = DataBarField.wpt
    @AppStorage("mfdBar1") private var bar1 = DataBarField.dtk
    @AppStorage("mfdBar2") private var bar2 = DataBarField.dis
    @AppStorage("mfdBar3") private var bar3 = DataBarField.ete
    @AppStorage("mfdBar4") private var bar4 = DataBarField.eta
    @AppStorage("mfdBar5") private var bar5 = DataBarField.gs
    @AppStorage(SettingKey.navTimeUTC) private var navTimeUTC = true
    @AppStorage("fplColumn1") private var column1 = Column.dtk
    @AppStorage("fplColumn2") private var column2 = Column.dis
    @AppStorage("fplColumn3") private var column3 = Column.cum
    @AppStorage("fplCollapse") private var collapse = false
    @AppStorage("nearestRunway") private var minimumRunway = 2500
    @AppStorage(SettingKey.displayBrightness) private var brightness = 1.0
    @AppStorage(SettingKey.gduFullPFD) private var gduFullPFD = false
    @ObservedObject private var glide = SmartGlide.shared
    @State private var mapData = MapData()
    @State private var book = AirportBook()
    @State private var waypoint: Waypoint?
    @State private var tab = Tab.info
    @State private var group = "A"
    @State private var typed = ""
    @State private var find = "Recent"
    @State private var recent: [Waypoint] = []
    @State private var nearestType = "A"
    @State private var editingColumns = false
    @State private var metarIdent = ""
    @State private var metarText = ""
    @State private var metarLoading = false
    @State private var loadedFreqKhz: Int?

    private let magenta = Color(red: 1, green: 0.2, blue: 1)

    var body: some View {
        GeometryReader { geo in
            let compact = forceCompact || geo.size.width < 640
            let eisWidth: CGFloat = geo.size.width < 960 ? 118 : 140
            VStack(spacing: 0) {
                data(compact: compact)
                if compact && page != .engine {
                    compactEngineBar
                }
                HStack(spacing: 0) {
                    if !compact && page != .engine {
                        engine(width: eisWidth)
                    }
                    ZStack {
                        content(compact: compact).frame(maxWidth: .infinity, maxHeight: .infinity)
                        if !isLive {
                            Text("NO DATA FROM X-PLANE").font(.headline).padding(6).background(.red)
                                .allowsHitTesting(false)
                        } else if navigator.isLoading {
                            Text("Loading map data…").font(.headline).padding(6).background(.black)
                        } else if navigator.database.isEmpty {
                            Text("NO MAP DATA IN THIS BUILD").font(.headline).padding(6).background(.red)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                pageBar(compact: compact)
            }
        }
        .foregroundStyle(.white)
        .overlay { Color.black.opacity(max(0, 1.0 - brightness) * 0.7).allowsHitTesting(false) }
        .task {
            mapData = await NavLibrary.map()
            book = await NavLibrary.airports()
        }
    }

    @ViewBuilder
    private func content(compact: Bool) -> some View {
        switch page {
        case .home: home(compact: compact)
        case .map:
            MFDMap(navigator: navigator, computer: computer, values: values, isLive: isLive,
                   data: mapData, traffic: traffic, book: book, set: set) { open($0) }
        case .engine:
            EnginePage(computer: computer, navigator: navigator, values: values, isLive: isLive)
        case .flightPlan: flightPlan
        case .waypoints: waypoints
        case .nearest: nearest
        case .checklists: ChecklistsPage()
        case .system: system
        case .charts: charts
        case .traffic: TrafficView(traffic: traffic, position: navigator.position, values: values)
        case .weather: weatherPage
        case .terrain:
            TerrainView(navigator: navigator, values: values, isLive: isLive)
        }
    }

    private var weatherPage: some View {
        let airports = navigator.planAirports
        let activeIdent = metarIdent.isEmpty ? (airports.last ?? "") : metarIdent
        return VStack(spacing: 10) {
            HStack {
                Text("FAA Live METAR / TAF").font(.headline).foregroundStyle(.cyan)
                Spacer()
                key("Refresh", enabled: !metarLoading && !activeIdent.isEmpty) {
                    loadMetar(activeIdent)
                }
                .frame(width: 110)
            }
            HStack(spacing: 8) {
                ForEach(airports, id: \.self) { ident in
                    key(ident, lit: metarIdent == ident) { loadMetar(ident) }
                }
                if airports.isEmpty {
                    Text("Load a flight plan or open Waypoint Info → Weather Data").foregroundStyle(.gray)
                }
            }
            if metarLoading {
                Text("Fetching FAA METAR/TAF…").foregroundStyle(.gray)
            } else {
                ScrollView {
                    Text(metarText.isEmpty ? "Tap an airport above for live METAR/TAF." : metarText)
                        .font(.system(size: 16, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 8))
            }
            Spacer()
        }
        .padding(14)
        .onAppear {
            if metarText.isEmpty, let dest = airports.last { loadMetar(dest) }
        }
    }

    private func loadMetar(_ ident: String) {
        guard !ident.isEmpty else { return }
        metarIdent = ident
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

    private func barValue(_ item: DataBarField) -> String? {
        let g = navigator.guidance
        let speed = values[.groundSpeed]
        switch item {
        case .gs: return speed.map { String(format: "%.0f kt", $0) }
        case .trk: return (speed ?? 0) > 5 ? values[.groundTrack].map { degrees(normalized($0)) } : nil
        case .wpt: return glide.isActive ? glide.activeAirport?.airport.ident : g?.to.ident
        case .dtk: return g.map { degrees($0.course) }
        case .dis: return g.map { String(format: "%.1f nm", $0.distance) }
        case .ete:
            guard let sec = navigator.activeETESeconds(gsKt: speed) else { return nil }
            return Navigator.formatETE(sec)
        case .eta:
            guard let sec = navigator.activeETESeconds(gsKt: speed) else { return nil }
            return Navigator.formatETA(sec, useUTC: navTimeUTC)
        case .disDest:
            return navigator.remainingDistanceNM.map { String(format: "%.1f nm", $0) }
        case .eteDest:
            guard let sec = navigator.destETESeconds(gsKt: speed) else { return nil }
            return Navigator.formatETE(sec)
        case .etaDest:
            guard let sec = navigator.destETESeconds(gsKt: speed) else { return nil }
            return Navigator.formatETA(sec, useUTC: navTimeUTC)
        case .fuel:
            let rem = computer.remaining ?? values[.fuelLeft].flatMap { l in values[.fuelRight].map { EngineComputer.tankGallons(l + $0) } }
            return rem.map { String(format: "%.1f gal", $0) }
        case .fod:
            let rem = computer.remaining ?? values[.fuelLeft].flatMap { l in values[.fuelRight].map { EngineComputer.tankGallons(l + $0) } }
            guard let rem, let flow = EngineComputer.gph(values), flow > 0.5,
                  let sec = navigator.destETESeconds(gsKt: speed) else { return nil }
            let burned = flow * (sec / 3600.0)
            return String(format: "%.1f gal", rem - burned)
        case .endur:
            let rem = computer.remaining ?? values[.fuelLeft].flatMap { l in values[.fuelRight].map { EngineComputer.tankGallons(l + $0) } }
            guard let rem, let flow = EngineComputer.gph(values), flow > 0.5 else { return nil }
            return clock(rem / flow * 3600)
        case .oat: return values[.airTemp].map { String(format: "%.0f°C", $0) }
        case .dalt:
            guard let oat = values[.airTemp], let alt = values[.altitude] else { return nil }
            let dalt = alt + 120.0 * (oat - (15.0 - 0.00198 * alt))
            return "\(Int(dalt.rounded())) ft"
        case .vsr:
            return navigator.vertical.map { String(format: "%.0f fpm", $0.required) }
        }
    }

    private func cycleBar(_ binding: Binding<DataBarField>) {
        let all = DataBarField.allCases
        let idx = all.firstIndex(of: binding.wrappedValue) ?? 0
        binding.wrappedValue = all[(idx + 1) % all.count]
    }

    private func data(compact: Bool) -> some View {
        HStack(spacing: compact ? 3 : 8) {
            barSlot($bar0, compact: compact)
            barSlot($bar1, compact: compact)
            barSlot($bar2, compact: compact)
            barSlot($bar3, compact: compact)
            barSlot($bar4, compact: compact)
            barSlot($bar5, compact: compact)
            TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
                let blink = navigator.unread && Int(timeline.date.timeIntervalSinceReferenceDate * 2) % 2 == 0
                Button {
                    page = .system
                    navigator.unread = false
                    CockpitHaptics.softkeyTap()
                } label: {
                    Text("ADVISORY")
                        .font(.caption.bold())
                        .foregroundStyle(blink ? .black : (navigator.unread ? .yellow : .white))
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(blink ? Color.yellow : Color(white: 0.22), in: RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)
            }
            if showSplitFullToggle {
                Button {
                    gduFullPFD.toggle()
                    CockpitHaptics.softkeyTap()
                } label: {
                    Text(gduFullPFD ? "FULL" : "SPLIT")
                        .font(.caption.bold()).foregroundStyle(.cyan)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, compact ? 6 : 8)
        .padding(.vertical, compact ? 4 : 6)
        .padding(.trailing, compact ? min(topTrailingReserve, 108) : topTrailingReserve)
        .background(Color(white: 0.11))
    }

    /// Sleek 1-row EIS summary bar used in Portrait / Split MFD mode (443 pt wide)
    /// so 100% of the pane width stays open for Map, FliteCharts, Traffic, and Terrain.
    private var compactEngineBar: some View {
        let profile = AircraftProfile.current
        func val(_ ref: DataRef) -> Double? { isLive ? values[ref] : nil }
        let rpm = val(.rpm).map { "\(Int($0.rounded()))" } ?? "---"
        let man = val(.manifold).map { String(format: "%.1f", $0) } ?? "--.-"
        let gph = isLive ? EngineComputer.gph(values).map { String(format: "%.1f", $0) } ?? "--.-" : "--.-"
        let chtVal = isLive ? EngineComputer.cht(values).prefix(profile.cylinders).compactMap { $0 }.max() : nil
        let cht = chtVal.map { "\(Int($0.rounded()))°" } ?? "---"
        let fuelGal = val(.fuelLeft).flatMap { l in val(.fuelRight).map { EngineComputer.tankGallons(l + $0) } }
        let fuel = fuelGal.map { String(format: "%.0fg", $0) } ?? "--"
        let volts = val(.volts).map { String(format: "%.1fV", $0) } ?? "--"

        return Button {
            page = page == .engine ? .map : .engine
            CockpitHaptics.softkeyTap()
        } label: {
            HStack(spacing: 6) {
                compactEisCell("RPM", rpm, warn: (val(.rpm) ?? 0) > profile.maxRPM)
                compactEisCell("MAN", man)
                compactEisCell("GPH", gph)
                compactEisCell("CHT", cht, warn: (chtVal ?? 0) > profile.cautionCHT)
                compactEisCell("FUEL", fuel)
                compactEisCell("BUS", volts, warn: (val(.volts) ?? 28) < profile.minVolts || (val(.volts) ?? 28) > profile.maxVolts)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(white: 0.08))
            .overlay(alignment: .bottom) { Rectangle().fill(Color(white: 0.2)).frame(height: 1) }
        }
        .buttonStyle(.plain)
    }

    private func compactEisCell(_ label: String, _ value: String, warn: Bool = false) -> some View {
        VStack(spacing: 0) {
            Text(label).font(.system(size: 9, weight: .semibold)).foregroundStyle(.gray)
            Text(value).font(.system(size: 12, weight: .bold).monospacedDigit())
                .foregroundStyle(warn ? .yellow : .green)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }

    private func barSlot(_ binding: Binding<DataBarField>, compact: Bool = false) -> some View {
        Button { cycleBar(binding) } label: {
            field(binding.wrappedValue.rawValue, barValue(binding.wrappedValue), compact: compact)
        }
        .buttonStyle(.plain)
    }

    private func degrees(_ value: Double) -> String { String(format: "%03.0f°", value) }

    private func clock(_ seconds: Double) -> String {
        Navigator.formatETE(seconds)
    }

    private func field(_ name: String, _ value: String?, compact: Bool = false) -> some View {
        VStack(spacing: 0) {
            Text(name).font(compact ? .system(size: 9, weight: .semibold) : .caption2).foregroundStyle(.gray)
            Text(value ?? "---")
                .font((compact ? Font.subheadline.bold() : Font.title3).monospacedDigit())
                .foregroundStyle(magenta)
                .lineLimit(1).minimumScaleFactor(0.45)
        }
        .frame(maxWidth: .infinity)
    }

    private func pageBar(compact: Bool) -> some View {
        let pages: [Page] = [.home, .map, .charts, .terrain, .traffic, .engine,
                             .weather, .flightPlan, .waypoints, .nearest, .checklists]
        return Group {
            if compact {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(pages, id: \.self) { item in
                            Button {
                                page = item
                                CockpitHaptics.softkeyTap()
                            } label: {
                                Text(item.rawValue)
                                    .font(.caption.bold())
                                    .foregroundStyle(page == item ? .cyan : .white)
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 44)
                                    .background(page == item ? Color.cyan.opacity(0.18) : Color(white: 0.2),
                                                in: RoundedRectangle(cornerRadius: 7))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 7)
                                            .stroke(page == item ? Color.cyan : Color.clear, lineWidth: 1)
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                        if showGTNKey {
                            key("GTN", action: showFlightPlan).frame(width: 64)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
                .background(Color(white: 0.11))
            } else {
                HStack(spacing: 4) {
                    ForEach([Page.home, .map, .charts, .terrain, .traffic, .engine, .weather,
                             .flightPlan, .waypoints, .nearest, .checklists], id: \.self) { item in
                        Button {
                            page = item
                            CockpitHaptics.softkeyTap()
                        } label: {
                            Text(item.rawValue).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.5)
                                .foregroundStyle(page == item ? .cyan : .white)
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                    }
                    if showGTNKey {
                        key("GTN", action: showFlightPlan).frame(width: 70)
                    }
                }
                .padding(8)
                .background(Color(white: 0.11))
            }
        }
    }

    private func home(compact: Bool) -> some View {
        let apps: [(Page, String)] = [
            (.map, "globe.americas.fill"), (.traffic, "airplane.circle"), (.terrain, "mountain.2.fill"),
            (.weather, "cloud.bolt.rain.fill"), (.charts, "doc.text"), (.engine, "gauge"),
            (.flightPlan, "point.topleft.down.to.point.bottomright.curvepath"),
            (.waypoints, "info.circle"), (.nearest, "location.circle"), (.checklists, "checklist"),
            (.system, "gearshape.2.fill")]
        let cols = compact ? 3 : 4
        return ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: compact ? 8 : 12), count: cols),
                      spacing: compact ? 8 : 12) {
                ForEach(apps, id: \.0) { app, symbol in
                    Button {
                        page = app
                        CockpitHaptics.softkeyTap()
                    } label: {
                        VStack(spacing: compact ? 4 : 8) {
                            Image(systemName: symbol).font(compact ? .title2 : .largeTitle).foregroundStyle(.cyan)
                            Text(app.rawValue).font(compact ? .caption.bold() : .headline).lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .frame(maxWidth: .infinity, minHeight: compact ? 78 : 112)
                        .background(Color(white: 0.18), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(compact ? 10 : 16)
        }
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

    // MARK: - SR22 G1 Engine Strip (Fixed °F Oil Temp & 40.5 gal/side Fuel)

    private func engine(width: CGFloat) -> some View {
        let profile = AircraftProfile.current
        func value(_ ref: DataRef) -> Double? { isLive ? values[ref] : nil }
        let percent = value(.power).flatMap { power in
            value(.maxPower).flatMap { $0 > 0 ? power / $0 * 100 : nil }
        }
        let cht = isLive ? EngineComputer.cht(values).prefix(profile.cylinders).compactMap { $0 }.max() : nil
        let egt = isLive ? EngineComputer.egt(values).prefix(profile.cylinders).compactMap { $0 }.max() : nil
        let tankMax = max(10.0, profile.fuelFullGal / 2.0)
        return VStack(spacing: 6) {
            GaugeBar(name: "% PWR", value: percent, range: 0...100)
            GaugeBar(name: "RPM", value: value(.rpm), range: 0...profile.maxRPM,
                     caution: profile.cautionRPM, limit: profile.maxRPM)
            GaugeBar(name: "MAN IN", value: value(.manifold), format: "%.1f", range: 10...profile.maxMAP)
            GaugeBar(name: "FFLOW GPH", value: isLive ? EngineComputer.gph(values) : nil,
                     format: "%.1f", range: 0...profile.maxFuelFlow)
            GaugeBar(name: "OIL °F", value: isLive ? EngineComputer.oilTempF(values) : nil,
                     range: 0...max(250, profile.redlineOilTemp + 10),
                     caution: profile.cautionOilTemp, limit: profile.redlineOilTemp)
            GaugeBar(name: "OIL PSI", value: value(.oilPressure), range: 0...100)
            GaugeBar(name: "CHT °F", value: cht,
                     range: 0...max(260, profile.redlineCHT + 40),
                     caution: profile.cautionCHT, limit: profile.redlineCHT)
            GaugeBar(name: "EGT °F", value: egt, range: 0...1800)
            GaugeBar(name: "FUEL L GAL", value: value(.fuelLeft).map(EngineComputer.tankGallons), format: "%.1f", range: 0...tankMax)
            GaugeBar(name: "FUEL R GAL", value: value(.fuelRight).map(EngineComputer.tankGallons), format: "%.1f", range: 0...tankMax)
            GaugeBar(name: "VOLTS", value: value(.volts), format: "%.1f",
                     range: 0...max(32, profile.maxVolts + 2), limit: profile.maxVolts)
        }
        .padding(8)
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .background(Color(white: 0.08))
    }

    // MARK: - Active flight plan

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
            return Navigator.formatETE(shown / speed * 3600)
        case .eta:
            guard let total, speed > 30 else { return "__:__" }
            return Navigator.formatETA(total / speed * 3600, useUTC: navTimeUTC)
        }
    }

    private func hidden(_ index: Int) -> Bool {
        guard collapse else { return false }
        let allAirways = Set(navigator.plan.compactMap(\.airway))
        return navigator.isAirwayCollapsedRow(at: index, collapsedAirways: allAirways)
    }

    private var flightPlan: some View {
        let totals = navigator.cumulativeDistances()
        let activeIdx = navigator.offPlan == nil ? navigator.active : nil
        let columns = [column1, column2, column3]
        return VStack(spacing: 4) {
            HStack {
                if let off = navigator.offPlan {
                    Text("D→ \(off.ident)").font(.headline.bold()).foregroundStyle(magenta)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text("Active Flight Plan").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                    Text(column.rawValue).font(.subheadline.bold()).frame(width: 100, alignment: .trailing)
                }
            }
            .padding(.horizontal, 10)
            if glide.isActive, let target = glide.activeAirport {
                HStack {
                    Text("SMART GLIDE ACTIVE → \(target.airport.ident) (\(String(format: "%+.0f ft AGL", target.marginFt)))")
                        .font(.subheadline.bold()).foregroundStyle(.black)
                    Spacer()
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.yellow, in: RoundedRectangle(cornerRadius: 6))
            }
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
                                    Text(active == index ? "↳" : "").frame(width: 24)
                                    Text(waypoint.ident).font(.title3.bold().monospaced())
                                    Text(waypoint.leg?.role?.rawValue.uppercased() ?? "").font(.subheadline)
                                    Spacer()
                                    ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                                        if column == .alt, let c = navigator.shownConstraint(waypoint) {
                                            let isTarget = navigator.vertical?.waypointIndex == index
                                            let altColor: Color = isTarget ? magenta : (navigator.activeConstraint(waypoint) != nil ? .cyan : .white)
                                            let isTC = navigator.tempCompEnabled && (navigator.destTempC ?? 15) < 0
                                            ConstraintAltitudeBadge(constraint: c, color: altColor,
                                                                    tempComp: isTC, pilotEdited: waypoint.target != nil)
                                                .frame(width: 100, alignment: .trailing)
                                        } else {
                                            let rowTotal: Double? = totals.indices.contains(index) && (activeIdx.map { index >= $0 } ?? (navigator.offPlan == nil))
                                                ? totals[index] : nil
                                            Text(value(column, index, rowTotal))
                                                .frame(width: 100, alignment: .trailing)
                                        }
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
        metarText = ""
        recent = Array(([chosen] + recent.filter { $0.ident != chosen.ident }).prefix(20))
        page = .waypoints
    }

    private var waypoints: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ForEach([("A", "Airport"), ("F", "Intersection"), ("V", "VOR"), ("N", "NDB")],
                        id: \.0) { code, name in
                    key(name, lit: group == code) {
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
        let exact = navigator.fastFind(typed, typeFilter: group, limit: 15)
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
                            else if typed.count < 6 { typed += letter }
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
                Text(book.entries[item.ident]?.name ?? "\(item.kind) · \(item.region)")
                    .foregroundStyle(.gray).lineLimit(1)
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
        let entry = book.entries[waypoint.ident]
        return VStack(spacing: 10) {
            if waypoint.type == "A" {
                HStack(spacing: 4) {
                    ForEach(Tab.allCases, id: \.self) { item in
                        key(item.rawValue, lit: tab == item) {
                            tab = item
                            if item == .weather { loadMetar(waypoint.ident) }
                        }
                    }
                }
            }
            switch waypoint.type == "A" ? tab : .info {
            case .preview:
                preview(waypoint)
            case .runway:
                let rwys = entry?.runways ?? []
                if rwys.isEmpty {
                    Text(waypoint.runway.map { "Longest runway \($0) ft" } ?? "No runway data").font(.title2)
                } else {
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(rwys, id: \.self) { r in
                                HStack {
                                    Text("RWY \(r.ends)").font(.title3.bold()).foregroundStyle(.cyan)
                                    Spacer()
                                    Text("\(r.lengthFt) × \(r.widthFt) ft").monospacedDigit()
                                    Text(r.surface).foregroundStyle(.gray)
                                    if r.lighted { Image(systemName: "lightbulb.fill").foregroundStyle(.yellow) }
                                }
                                .padding(10)
                                .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }
            case .frequencies:
                let radios = entry?.radios ?? []
                if radios.isEmpty {
                    Text("No frequencies available").foregroundStyle(.gray)
                } else {
                    let currentComStby = values[.com1Standby].map { Int($0.rounded()) }
                    let currentNavStby = values[.nav1Standby].map { Int($0.rounded()) }
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(radios, id: \.self) { radio in
                                let tunable = radio.isVhfCom || radio.isVhfNav
                                let canTap = set != nil && isLive && tunable
                                let inStandby = (radio.isVhfCom && currentComStby.map { abs($0 - radio.khz) < 6 } == true)
                                    || (radio.isVhfNav && currentNavStby == radio.khz / 10)
                                let justLoaded = loadedFreqKhz == radio.khz
                                Button {
                                    loadStandby(radio)
                                } label: {
                                    HStack(spacing: 10) {
                                        Text(radio.displayName).font(.headline)
                                            .lineLimit(1).minimumScaleFactor(0.8)
                                        Spacer(minLength: 8)
                                        Text(radio.isVhfNav
                                             ? String(format: "%.2f MHz", Double(radio.khz) / 1000)
                                             : String(format: "%.3f MHz", Double(radio.khz) / 1000))
                                            .font(.title3.monospacedDigit())
                                            .foregroundStyle(tunable ? .cyan : .gray)
                                        if set != nil {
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
                                                    Text(radio.isVhfNav ? "Tap → NAV1 STBY" : "Tap → COM1 STBY").foregroundStyle(.gray)
                                                }
                                            }
                                            .font(.caption)
                                            .frame(minWidth: 108, alignment: .trailing)
                                        }
                                    }
                                    .padding(10)
                                    .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 8))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 8)
                                            .stroke(justLoaded || inStandby ? Color.green.opacity(0.75) : Color.clear, lineWidth: 1)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(!canTap)
                                .opacity(canTap || set == nil ? 1 : 0.55)
                            }
                        }
                    }
                }
            case .weather:
                if metarLoading {
                    Text("Loading METAR/TAF…").foregroundStyle(.gray)
                } else {
                    ScrollView {
                        Text(metarText.isEmpty ? "No METAR loaded" : metarText)
                            .font(.system(size: 16, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                    .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 8))
                }
            default:
                VStack(spacing: 8) {
                    Text(waypoint.ident).font(.largeTitle.bold().monospaced()).foregroundStyle(.cyan)
                    if let name = entry?.name { Text(name).font(.title3) }
                    Text("\(waypoint.kind) · region \(waypoint.region)").foregroundStyle(.gray)
                    Text(GTNView.formatDegreesMinutes(lat: waypoint.lat, lon: waypoint.lon))
                        .font(.subheadline.monospaced())
                        .foregroundStyle(.gray)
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

    private func loadStandby(_ radio: AirportBook.Radio) {
        guard let set, isLive else { return }
        if radio.isVhfCom {
            set(.com1Standby, Double(radio.khz))
        } else if radio.isVhfNav {
            set(.nav1Standby, Double(radio.khz / 10))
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

    private func preview(_ waypoint: Waypoint) -> some View {
        Canvas { context, size in
            let map = Projection(middle: waypoint.point, anchor: CGPoint(x: size.width / 2, y: size.height / 2),
                                 scale: size.height / 20, rotation: 0)
            for item in navigator.database.nearby(waypoint.point, radius: 20) + [waypoint] {
                let at = map.screen(item.point)
                let color: Color = item.ident == waypoint.ident ? magenta : item.type == "A" ? .cyan : .green
                context.stroke(Path(ellipseIn: CGRect(x: at.x - 5, y: at.y - 5, width: 10, height: 10)),
                               with: .color(color), lineWidth: 2)
                context.draw(Text(item.ident).font(.caption).foregroundStyle(color),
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

    private var charts: some View {
        let ownship: GeoPoint? = {
            guard isLive, let lat = values[.latitude], let lon = values[.longitude] else { return nil }
            return GeoPoint(lat: lat, lon: lon)
        }()
        return ChartsView(airports: navigator.planAirports,
                          preferredProcedure: navigator.loadedProcedureName,
                          groundSpeed: values[.groundSpeed] ?? 0,
                          ownship: ownship,
                          trueHeading: values[.trueHeading] ?? values[.heading])
            .padding(10)
    }

    private var system: some View {
        VStack(spacing: 12) {
            Text("G500 TXi System Setup").font(.title3.bold()).foregroundStyle(.cyan)
            Text("Nearest Airport Criteria").font(.headline)
            HStack(spacing: 8) {
                key("−") { minimumRunway = max(minimumRunway - 500, 0) }
                Text("Min runway \(minimumRunway) ft").font(.title3.monospacedDigit()).frame(width: 260)
                key("+") { minimumRunway += 500 }
            }
            VStack(spacing: 4) {
                Text("Display Backlight: \(Int(brightness * 100))%").font(.headline)
                Slider(value: $brightness, in: 0.25...1.0)
            }
            HStack(spacing: 8) {
                key("CDI Auto-Switch: \(navigator.cdiAutoSwitch ? "ON" : "OFF")", lit: navigator.cdiAutoSwitch) {
                    navigator.cdiAutoSwitch.toggle()
                }
                key("ETA Time: \(navTimeUTC ? "UTC (Z)" : "Local")", lit: navTimeUTC) {
                    navTimeUTC.toggle()
                }
                key("Reset Data Bar") {
                    bar0 = .wpt; bar1 = .dtk; bar2 = .dis
                    bar3 = .ete; bar4 = .eta; bar5 = .gs
                }
                key("Checklists") { page = .checklists }
            }
            Text("Tip: Tap any top Data Bar cell (WPT / DTK / DIS / ETE / ETA / GS) to cycle fields including DIS DST, ETE DST, ETA DST, and FOD.")
                .font(.caption).foregroundStyle(.gray)
            let profile = AircraftProfile.current
            Text("Aircraft Profile: \(profile.name) (\(profile.engine) · \(Int(profile.fuelFullGal)) gal · Vg \(profile.vg) kt · \(String(format: "%.1f", profile.glideRatio)):1)")
                .font(.subheadline).foregroundStyle(.gray)
            if !navigator.advisories.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Active Advisories").font(.headline).foregroundStyle(.yellow)
                    ForEach(navigator.advisories, id: \.self) { msg in
                        Text("• \(msg)").font(.subheadline).foregroundStyle(.yellow)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color(white: 0.1), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .frame(maxWidth: 640)
        .padding(16)
    }
}
