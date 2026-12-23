import SwiftUI

/// The navigator, laid out like a GTN 650Xi: Menu, MSG and Back down the left,
/// the radios and transponder down the right, the annunciator bar along the
/// bottom, and Home and Direct-To on the bezel.
struct GTNView: View {
    @ObservedObject var navigator: Navigator
    @ObservedObject var computer: EngineComputer
    let traffic: [Int: Target]
    let values: [DataRef: Double]
    let isLive: Bool
    let set: (DataRef, Double) -> Void
    let press: (XCommand) -> Void

    enum Page: Equatable {
        case home, flightPlan, catalog, nearest, messages
        case nearestList(String)
        case procedures
        case procedure(ProcedureKind)
        case flightPlanMenu
        case waypointOptions(Int)
        case info(Waypoint)
        case entry(Purpose)
        case directTo(Waypoint)
        case directFPL, directNearest
        case course(Waypoint)
        case hold(HoldTarget)
        case airway(Int)
        case airwayExit(Int, String)
        case com, nav, transponder
        case defaultNav, map, trafficPage
        case vnav, vcalc, constraint(Int)
        case alongTrack(Int), parallel, preview(ProcedureKind)
        case charts(String)
        case utilities, timers, winds, userPoints, system, selfTest
    }

    enum HoldTarget: Equatable {
        case plan(Int)
        case direct(Waypoint)
    }

    enum Purpose: Equatable {
        case directTo, info
        case insert(Int)
        case procedureAirport(ProcedureKind)
    }

    enum Field { case procedure, transition, runway }

    /// Pages opened so far; Back returns through them.
    @State var stack: [Page] = [.flightPlan]
    /// The procedure whose header was tapped in the flight plan.
    @State private var header: ProcedureKind?
    @State private var confirmDelete = false
    @State var typed = ""
    @State private var directCourse: Double?
    @State private var holdCourse = ""
    @State private var holdOutbound = false
    @State private var holdRight = true
    @State private var holdByDistance = false
    @State private var holdLength = 1.0
    @State private var airways = Airways(links: [:])
    @State private var airwayByDistance = true
    @AppStorage("autoScroll") private var autoScroll = true
    @AppStorage("destination") var destination = ""

    // The procedure being chosen.
    @State var procIdent = ""
    @State var procName: String?
    @State var procTransition: String?
    @State var procRunway: String?
    @State var procOpen: Field?

    /// Which radio the windows and knob work on; push the knob to change.
    @State private var knobOnNav = false
    @State private var scrollTop = 0
    @State private var book = AirportBook()
    @State var map = MapData()

    private let magenta = Color(red: 1, green: 0.2, blue: 1)
    var page: Page { stack.last ?? .home }

    var body: some View {
        GeometryReader { space in
            // Drawn at one size and scaled to fit, so the proportions match the unit.
            AnyView(unit)
                .scaleEffect(min(space.size.width / 843, space.size.height / 403))
                .position(x: space.size.width / 2, y: space.size.height / 2)
        }
        .padding(.top, 44)
        .foregroundStyle(.white)
        .task {
            book = await Task.detached { AirportBook.load() }.value
            map = await Task.detached { MapData.load() }.value
        }
        .onChange(of: page == .selfTest) { _, testing in
            navigator.selfTest = testing
            if !testing { navigator.release() }
        }
        .onDisappear {
            if navigator.selfTest {
                navigator.selfTest = false
                navigator.release()
            }
        }
        .alert("Delete the active flight plan?", isPresented: $confirmDelete) {
            Button("Cancel", role: .cancel) {}
            Button("OK", role: .destructive) {
                navigator.clear()
                stack = [.flightPlan]
            }
        }
        .confirmationDialog(header.map { "\($0.rawValue) options" } ?? "",
                            isPresented: Binding(get: { header != nil }, set: { if !$0 { header = nil } }),
                            titleVisibility: .visible) {
            if let kind = header {
                if kind == .approach, let start = navigator.approachStart {
                    Button("Activate Approach") { navigator.activateProcedure(at: start) }
                    Button("Activate Vectors to Final") { navigator.vectorsToFinal(from: start) }
                    Button("Activate Missed Approach") { navigator.activateMissed() }
                }
                Button("Select \(kind.rawValue)") { openProcedure(kind) }
                Button("Remove \(kind.rawValue)", role: .destructive) { navigator.removeProcedure(kind) }
            }
        }
    }

    // MARK: - The unit

    private var unit: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                Text("GARMIN").font(.system(size: 20, weight: .heavy)).frame(height: 42)
                AnyView(screen)
                Capsule().fill(Color(white: 0.3)).frame(height: 14).padding(.horizontal, 20).frame(height: 40)
            }
            bezel
        }
        .padding(.leading, 12)
        .frame(width: 843, height: 403, alignment: .leading)
        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 14))
    }

    private var screen: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                AnyView(leftColumn).frame(width: 81)
                VStack(spacing: 2) {
                    if let title {
                        Text(title).font(.system(size: 20, weight: .medium)).frame(height: 28)
                    }
                    if scrollsItself {
                        content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    } else {
                        ScrollView { content.padding(4) }
                    }
                }
                .frame(width: 499)
                .background(Color(white: 0.09))
                AnyView(rightColumn).frame(width: 143)
            }
            .frame(height: 297)
            AnyView(annunciators)
        }
        .frame(width: 723, height: 321)
        .background(Color(red: 0.13, green: 0.13, blue: 0.18))
        .clipped()
    }

    private var scrollsItself: Bool {
        switch page {
        case .flightPlan, .nearestList, .catalog, .directFPL, .directNearest, .airwayExit,
             .defaultNav, .map, .trafficPage: return true
        default: return false
        }
    }

    private var bezel: some View {
        VStack(spacing: 14) {
            Spacer().frame(height: 62)
            // Held, HOME goes to the Default Nav page.
            Text("HOME").font(.system(size: 15, weight: .bold)).frame(width: 60, height: 40)
                .background(Color(white: 0.24), in: RoundedRectangle(cornerRadius: 8))
                .onTapGesture { home() }
                .onLongPressGesture(minimumDuration: 0.6) {
                    home()
                    show(.defaultNav)
                }
            Button {
                // From a waypoint's options, Direct-To starts with that waypoint.
                if case .waypointOptions(let index) = page, navigator.plan.indices.contains(index) {
                    show(.directTo(navigator.plan[index]))
                } else {
                    show(.entry(.directTo))
                }
            } label: {
                Text("D→").font(.system(size: 22, weight: .bold)).frame(width: 60, height: 40)
                    .background(Color(white: 0.24), in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            Spacer()
            knob
        }
        .frame(width: 96, height: 403)
        .padding(.bottom, 0)
    }

    private func bezelKey(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 15, weight: .bold)).frame(width: 60, height: 40)
                .background(Color(white: 0.24), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Knob

    /// The lower right knob: outer for MHz, inner for kHz, push for COM or NAV.
    private var knob: some View {
        VStack(spacing: 4) {
            knobPair("MHz") { turn(outer: $0) }
            knobPair("kHz") { turn(inner: $0) }
            Button { knobOnNav.toggle() } label: {
                Text("Push").font(.system(size: 13, weight: .bold)).frame(width: 56, height: 56)
                    .background(Color(white: 0.24), in: Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.bottom, 8)
    }

    private func knobPair(_ name: String, turn: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 2) {
            Button { turn(-1) } label: { Image(systemName: "arrow.counterclockwise").frame(width: 32, height: 34) }
            Text(name).font(.system(size: 10)).foregroundStyle(.gray)
            Button { turn(1) } label: { Image(systemName: "arrow.clockwise").frame(width: 32, height: 34) }
        }
        .buttonStyle(.plain)
        .background(Color(white: 0.2), in: Capsule())
    }

    private func turn(outer: Int = 0, inner: Int = 0) {
        let ref: DataRef = knobOnNav ? .nav1Standby : .com1Standby
        guard let now = values[ref].map({ Int($0) }) else { return }
        // COM is in kHz, NAV in tens of kHz.
        let unit = knobOnNav ? 100 : 1000, step = knobOnNav ? 5 : 25
        let low = knobOnNav ? 108 : 118, high = knobOnNav ? 117 : 136
        var whole = now / unit + outer
        whole = whole > high ? low : whole < low ? high : whole
        let part = ((now % unit) / step * step + inner * step + unit) % unit
        set(ref, Double(whole * unit + part))
    }

    // MARK: - Left column

    private var leftColumn: some View {
        VStack(spacing: 6) {
            Text("Com Vol\nPsh Sq").font(.system(size: 13)).multilineTextAlignment(.center)
                .frame(height: 36)
                // Held, the volume knob puts the emergency frequency in use.
                .onLongPressGesture(minimumDuration: 2) { set(.com1Active, 121500) }
            if page == .flightPlan {
                side("Menu", "list.bullet.rectangle") { show(.flightPlanMenu) }
            } else {
                Color.clear.frame(height: 79)
            }
            side("MSG", "m.square.fill", lit: navigator.unread) { if page != .messages { show(.messages) } }
            side("Back", "arrow.uturn.backward", enabled: stack.count > 1 || page != .home) { back() }
        }
        .padding(.horizontal, 2)
    }

    private func side(_ title: String, _ symbol: String, lit: Bool = false, enabled: Bool = true,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(lit ? .yellow : .cyan)
                Text(title).font(.system(size: 17))
            }
            .frame(maxWidth: .infinity, minHeight: 79)
            .background(Color(white: 0.06), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.4), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }

    // MARK: - Right column

    private var nearbyAirports: [String] {
        guard let ship = navigator.position else { return [] }
        return navigator.database.nearby(ship, radius: 60)
            .filter { $0.type == "A" }
            .sorted { ship.distance(to: $0.point) < ship.distance(to: $1.point) }
            .prefix(40).map(\.ident)
    }

    private var rightColumn: some View {
        let airports = nearbyAirports
        let name = knobOnNav ? "VLOC" : "COM"
        let active: DataRef = knobOnNav ? .nav1Active : .com1Active
        let standby: DataRef = knobOnNav ? .nav1Standby : .com1Standby
        func shown(_ ref: DataRef) -> String {
            values[ref].map { String(format: knobOnNav ? "%.2f" : "%.2f", $0 / (knobOnNav ? 100 : 1000)) } ?? "---"
        }
        func station(_ ref: DataRef) -> String {
            guard !knobOnNav, let khz = values[ref] else { return "" }
            return book.station(Int(khz), at: airports)
        }
        return VStack(spacing: 3) {
            frequency(name, shown(active), station(active), .green) { press(knobOnNav ? .swapNav1 : .swapCom1) }
            frequency("STBY  ⇅", shown(standby), station(standby), .white) { show(knobOnNav ? .nav : .com) }
            transponder
            if let course = navigator.obsCourse {
                VStack(spacing: 2) {
                    Text("CRS " + degrees(course)).font(.system(size: 15).monospacedDigit())
                    HStack(spacing: 2) { key("−10") { navigator.turnOBS(-10) }; key("+10") { navigator.turnOBS(10) } }
                    HStack(spacing: 2) { key("−1") { navigator.turnOBS(-1) }; key("+1") { navigator.turnOBS(1) } }
                }
            } else if let count = scrollCount {
                HStack(spacing: 1) {
                    scrollKey("Up", "arrowtriangle.up.fill", enabled: scrollTop > 0) { scrollTop -= 1 }
                    scrollKey("Down", "arrowtriangle.down.fill", enabled: scrollTop < count - 2) { scrollTop += 1 }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(2)
    }

    private var scrollCount: Int? {
        switch page {
        case .flightPlan: return navigator.plan.count + 1
        case .nearestList(let type): return type == "S" ? nearAirspaces.count : nearList(type).count
        default: return nil
        }
    }

    private func scrollKey(_ title: String, _ symbol: String, enabled: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 28)).foregroundStyle(.cyan)
                Text(title).font(.system(size: 16))
            }
            .frame(maxWidth: .infinity, minHeight: 74)
            .background(Color(white: 0.06), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }

    private func frequency(_ name: String, _ value: String, _ station: String, _ color: Color,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: -2) {
                Text(name).font(.system(size: 14)).frame(maxWidth: .infinity, alignment: .leading)
                Text(value).font(.system(size: 31, weight: .semibold).monospacedDigit()).foregroundStyle(color)
                Text(station).font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 70)
            .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.4), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var transponderMode: String {
        switch Int(values[.transponderMode] ?? -1) {
        case 0: return "OFF"
        case 1: return "STBY"
        case 2: return "ON"
        case 3: return "ALT"
        case 4: return "TEST"
        case 5: return "GND"
        default: return "---"
        }
    }

    private var squawk: String {
        values[.squawk].map { String(format: "%04.0f", $0) } ?? "----"
    }

    private var transponder: some View {
        Button { if page != .transponder { show(.transponder) } } label: {
            VStack(spacing: 0) {
                HStack {
                    Text("XPDR")
                    Spacer()
                    Text(transponderMode)
                }
                .font(.system(size: 15))
                Text(squawk).font(.system(size: 32, weight: .semibold).monospacedDigit())
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 66)
            .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.4), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var transponderPage: some View {
        VStack(spacing: 6) {
            Text(typed.isEmpty ? squawk : typed + String(repeating: "_", count: 4 - typed.count))
                .font(.system(size: 32).monospacedDigit()).foregroundStyle(.cyan)
            HStack(spacing: 6) {
                ForEach(0..<8, id: \.self) { digit in
                    key("\(digit)") {
                        if typed.count < 4 { typed += "\(digit)" }
                    }
                }
            }
            HStack(spacing: 6) {
                key("Backspace") { if !typed.isEmpty { typed.removeLast() } }
                key("VFR") { typed = "1200" }
                key("Enter", enabled: typed.count == 4) {
                    if let code = Double(typed) { set(.squawk, code) }
                    back()
                }
            }
            HStack(spacing: 6) {
                key("Standby", lit: transponderMode == "STBY") { set(.transponderMode, 1) }
                key("On", lit: transponderMode == "ON") { set(.transponderMode, 2) }
                key("Altitude Reporting", lit: transponderMode == "ALT") { set(.transponderMode, 3) }
                key("Ident") { press(.ident) }
            }
        }
    }

    // MARK: - Annunciator bar

    private var annunciators: some View {
        HStack(spacing: 1) {
            if !isLive {
                field("NO DATA", 115, .red)
            } else if navigator.isLoading {
                field("Loading", 115, .gray)
            } else if navigator.database.isEmpty {
                field("NO NAV DATA", 115, .red)
            } else {
                if let turn = navigator.guidance?.turn {
                    field(turn, 115, .white)
                } else if let top = navigator.vertical?.toTop, top < 60 {
                    field(String(format: "TOD %.0fs", top), 115, .white)
                } else {
                    field(navigator.unread ? "MSG" : "", 115, .yellow)
                }
            }
            if navigator.guidance?.lowAltitude == true {
                field("LOW ALT", 107, .yellow)
            } else {
                field(navigator.guidance?.phase ?? "", 107, .green)
            }
            field(navigator.isVectored ? "vtf" : navigator.guidance?.glide != nil ? "GP" : "", 58, magenta)
            Button { set(.source, values[.source] == 2 ? 0 : 2) } label: {
                field(values[.source] == 2 ? "GPS" : "VLOC", 94, values[.source] == 2 ? magenta : .green)
            }
            // As on the GTN, this reads UNSUSP while sequencing is suspended.
            Button {
                if navigator.suspended { navigator.unsuspend() } else { navigator.toggleOBS() }
            } label: {
                field(navigator.suspended ? "UNSUSP" : "OBS", 87,
                      navigator.suspended ? .white : navigator.obsCourse != nil ? .green : .gray)
            }
            HStack(spacing: 1) {
                locater("MAP", selected: page == .map) { if page != .map { show(.map) } }
                locater("FPL", selected: page == .flightPlan) { if page != .flightPlan { show(.flightPlan) } }
                locater("TRFC", selected: page == .trafficPage) { if page != .trafficPage { show(.trafficPage) } }
            }
            .frame(width: 146)
            .overlay(Rectangle().stroke(.cyan, lineWidth: 1.5))
            field(knobOnNav ? "PshNav" : "PshCom", 108, .gray)
        }
        .buttonStyle(.plain)
        .frame(height: 24)
    }

    private func field(_ text: String, _ width: CGFloat, _ color: Color) -> some View {
        Text(text).font(.system(size: 18, weight: .medium)).foregroundStyle(color)
            .lineLimit(1).minimumScaleFactor(0.6)
            .frame(width: width, height: 24)
            .background(Color(white: 0.14))
    }

    private func locater(_ text: String, selected: Bool, enabled: Bool = true,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text).font(.system(size: 14)).foregroundStyle(selected ? .black : .white)
                .frame(maxWidth: .infinity, minHeight: 24)
                .background(selected ? Color.cyan : Color(white: 0.14))
        }
        .disabled(!enabled)
    }

    // MARK: - Moving around

    func show(_ page: Page) {
        typed = ""
        scrollTop = 0
        stack.append(page)
    }

    func back() {
        typed = ""
        scrollTop = 0
        if procOpen != nil, case .procedure = page {
            procOpen = nil
            return
        }
        if stack.count > 1 { stack.removeLast() } else { stack = [.home] }
    }

    private func home() {
        typed = ""
        scrollTop = 0
        stack = [.home]
    }

    /// Pages with their own header, or that need the room, have no title.
    private var title: String? {
        switch page {
        case .home: return "Home"
        case .flightPlan, .entry, .directFPL, .directNearest, .defaultNav, .map: return nil
        case .trafficPage: return "Traffic"
        case .vnav: return "VNAV"
        case .vcalc: return "VCALC"
        case .constraint: return "VNAV Altitude"
        case .alongTrack: return "Along Track"
        case .parallel: return "Parallel Track"
        case .preview: return "Preview"
        case .charts: return "Charts"
        case .utilities: return "Utilities"
        case .timers: return "Timers"
        case .winds: return "Winds Aloft"
        case .userPoints: return "User Waypoints"
        case .system: return "System"
        case .selfTest: return "Instrument Self-Test"
        case .catalog: return "Flight Plan Catalog"
        case .nearest: return "Nearest"
        case .nearestList(let type): return "Nearest \(Self.categories.first { $0.code == type }?.name ?? "")"
        case .procedures: return "Procedures"
        case .procedure(let kind): return kind.rawValue
        case .messages: return "Messages"
        case .flightPlanMenu: return "Flight Plan Menu"
        case .waypointOptions(let index):
            return navigator.plan.indices.contains(index) ? navigator.plan[index].ident : "Waypoint"
        case .info: return "Waypoint Info"
        case .directTo: return "Direct-To"
        case .course: return "Course To"
        case .hold: return "Hold at Waypoint"
        case .airway: return "Select Airway"
        case .airwayExit(_, let name): return "\(name): Select Exit"
        case .com: return "COM Standby"
        case .nav: return "NAV Standby"
        case .transponder: return "Transponder"
        }
    }

    /// Each page is type-erased: one switch over all of them made a view type so
    /// deeply nested that building it overflowed the stack on the iPad.
    private var content: AnyView {
        switch page {
        case .home: return AnyView(homePage)
        case .flightPlan: return AnyView(flightPlan)
        case .catalog: return AnyView(catalog)
        case .nearest: return AnyView(nearest)
        case .nearestList(let type): return AnyView(nearestList(type))
        case .procedures: return AnyView(proceduresPage)
        case .procedure(let kind): return AnyView(procedurePage(kind))
        case .messages: return AnyView(messages)
        case .flightPlanMenu: return AnyView(flightPlanMenu)
        case .waypointOptions(let index): return AnyView(waypointOptions(index))
        case .info(let waypoint): return AnyView(info(waypoint))
        case .entry(let purpose): return AnyView(entry(purpose))
        case .directFPL: return AnyView(directFPL)
        case .directNearest: return AnyView(directNearest)
        case .course(let waypoint): return AnyView(coursePad(waypoint))
        case .hold(let target): return AnyView(holdPage(target))
        case .airway(let index): return AnyView(airwayPage(index))
        case .airwayExit(let index, let name): return AnyView(airwayExits(index, name))
        case .directTo(let waypoint): return AnyView(directTo(waypoint))
        case .com: return AnyView(frequencyPad(com: true))
        case .nav: return AnyView(frequencyPad(com: false))
        case .transponder: return AnyView(transponderPage)
        case .defaultNav: return AnyView(defaultNavPage)
        case .map: return AnyView(mapPage)
        case .trafficPage:
            return AnyView(TrafficView(traffic: traffic, position: navigator.position, values: values))
        case .vnav: return AnyView(vnavPage)
        case .vcalc: return AnyView(VCalcPage(navigator: navigator, values: values))
        case .constraint(let index): return AnyView(constraintPage(index))
        case .alongTrack(let index): return AnyView(AlongTrackPage(navigator: navigator, index: index) { stack = [.flightPlan] })
        case .parallel: return AnyView(ParallelPage(navigator: navigator) { back() })
        case .preview(let kind): return AnyView(previewPage(kind))
        case .charts(let ident):
            return AnyView(ChartsView(airports: ident.isEmpty ? navigator.planAirports : [ident]))
        case .utilities: return AnyView(utilitiesPage)
        case .timers: return AnyView(timersPage)
        case .winds: return AnyView(WindsPage(values: values))
        case .userPoints: return AnyView(userPointsPage)
        case .system: return AnyView(systemPage)
        case .selfTest: return AnyView(selfTestPage)
        }
    }

    func degrees(_ value: Double) -> String { String(format: "%03.0f°", value) }

    private func frequencyPad(com: Bool) -> some View {
        let places = com ? 6 : 5
        let standby: DataRef = com ? .com1Standby : .nav1Standby
        let range = com ? 118000...136975 : 10800...11795
        // Missing places at the end are zeros, as on the unit.
        let value = Int(typed + String(repeating: "0", count: places - typed.count))
        let valid = value.flatMap { range.contains($0) && !typed.isEmpty ? $0 : nil }
        let current = values[standby].map { String(format: com ? "%.3f" : "%.2f", $0 / (com ? 1000 : 100)) }
        var entry = typed
        if entry.count > 3 { entry.insert(".", at: entry.index(entry.startIndex, offsetBy: 3)) }

        func enter(transfer: Bool) {
            if let valid { set(standby, Double(valid)) }
            if transfer { press(com ? .swapCom1 : .swapNav1) }
            back()
        }

        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                key("Find", enabled: false) {}
                Text(typed.isEmpty ? current ?? "---" : entry)
                    .font(.title.monospacedDigit()).foregroundStyle(.cyan)
                    .frame(maxWidth: .infinity)
                key("Backspace") { if !typed.isEmpty { typed.removeLast() } }
            }
            ForEach([["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"]], id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(row, id: \.self) { digit in
                        key(digit) { if typed.count < places { typed += digit } }
                    }
                }
            }
            HStack(spacing: 8) {
                key("Monitor", enabled: false) {}
                key("0") { if typed.count < places { typed += "0" } }
                key("⇅ XFER", enabled: typed.isEmpty || valid != nil) { enter(transfer: true) }
            }
            key("Enter", enabled: valid != nil) { enter(transfer: false) }
        }
        .frame(maxWidth: 440)
    }

    // MARK: - Home

    private var homePage: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
            icon("Map", "globe.americas.fill") { show(.map) }
            icon("Traffic", "airplane.circle") { show(.trafficPage) }
            icon("Terrain", "mountain.2.fill", nil)
            icon("Weather", "cloud.bolt.rain.fill", nil)
            icon("Flight Plan", "point.topleft.down.to.point.bottomright.curvepath") { show(.flightPlan) }
            icon("PROC", "airplane.arrival") { show(.procedures) }
            icon("Nearest", "location.circle") { show(.nearest) }
            icon("Waypoint Info", "info.circle") { show(.entry(.info)) }
            icon("Charts", "doc.text") { show(.charts("")) }
            icon("Services", "phone.fill", nil)
            icon("Utilities", "briefcase.fill") { show(.utilities) }
            icon("System", "gearshape.2.fill") { show(.system) }
        }
    }

    /// A Home page app. Ones not built yet are dimmed.
    private func icon(_ name: String, _ symbol: String, _ action: (() -> Void)?) -> some View {
        Button { action?() } label: {
            tile(name) { Image(systemName: symbol).font(.system(size: 30)).foregroundStyle(.cyan) }
                .frame(height: 80)
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
        .opacity(action == nil ? 0.35 : 1)
    }

    private func tile<Icon: View>(_ name: String, @ViewBuilder icon: () -> Icon) -> some View {
        VStack(spacing: 4) {
            icon().frame(maxHeight: .infinity)
            Text(name).font(.system(size: 17)).lineLimit(2).minimumScaleFactor(0.6)
                .multilineTextAlignment(.center)
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(white: 0.4), lineWidth: 1))
    }

    // MARK: - Nearest

    private static let categories: [(code: String, name: String)] = [
        ("A", "Airport"), ("F", "INT"), ("V", "VOR"), ("N", "NDB"),
        ("U", "User Waypoint"), ("S", "Airspace"), ("C", "ARTCC"), ("R", "FSS")]

    private var nearest: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
            ForEach(Self.categories, id: \.code) { category in
                let built = !["C", "R"].contains(category.code)
                Button { show(.nearestList(category.code)) } label: {
                    tile(category.name) { symbol(category.code) }.frame(height: 116)
                }
                .buttonStyle(.plain)
                .disabled(!built)
                .opacity(built ? 1 : 0.35)
            }
        }
        .padding(.horizontal, 6)
    }

    @ViewBuilder
    private func symbol(_ code: String) -> some View {
        switch code {
        case "A": airportSymbol.scaleEffect(1.6)
        case "F": Image(systemName: "triangle.fill").font(.system(size: 44)).foregroundStyle(.cyan)
        case "V": ZStack {
            Image(systemName: "hexagon").font(.system(size: 48, weight: .bold))
            Circle().frame(width: 7, height: 7)
        }.foregroundStyle(.cyan)
        case "N": Image(systemName: "circle.dotted.circle").font(.system(size: 46)).foregroundStyle(magenta)
        case "U": Rectangle().fill(.orange).frame(width: 42, height: 42)
        case "S": Image(systemName: "cylinder").font(.system(size: 44)).foregroundStyle(.cyan)
        case "C": Image(systemName: "antenna.radiowaves.left.and.right").font(.system(size: 36)).foregroundStyle(.cyan)
        default: Image(systemName: "headphones").font(.system(size: 42))
        }
    }

    private var airportSymbol: some View {
        ZStack {
            Circle().fill(magenta).frame(width: 24, height: 24)
            Rectangle().fill(magenta).frame(width: 34, height: 7)
            Rectangle().fill(magenta).frame(width: 7, height: 34)
            Capsule().fill(.white).frame(width: 22, height: 4).rotationEffect(.degrees(20))
        }
        .frame(width: 34, height: 34)
    }

    private func nearList(_ type: String) -> [Waypoint] {
        guard let ship = navigator.position else { return [] }
        if type == "U" {
            return navigator.userWaypoints.sorted { ship.distance(to: $0.point) < ship.distance(to: $1.point) }
        }
        // Intersections are dense, and the map index holds only airports and navaids.
        let around = type == "F" ? navigator.database.nearbyFixes(ship, radius: 30)
            : navigator.database.nearby(ship, radius: 200)
        return Array(around
            .filter { $0.type == type && ship.distance(to: $0.point) <= 200 }
            .sorted { ship.distance(to: $0.point) < ship.distance(to: $1.point) }
            .prefix(25))
    }

    /// Airspaces within 40 NM, nearest first; 0 when inside its outline.
    private var nearAirspaces: [(space: MapData.Airspace, distance: Double)] {
        guard let ship = navigator.position else { return [] }
        return map.airspaces.compactMap { space -> (space: MapData.Airspace, distance: Double)? in
            if space.south > ship.lat + 1 || space.north < ship.lat - 1
                || space.west > ship.lon + 1.2 || space.east < ship.lon - 1.2 { return nil }
            var inside = false
            var previous = space.corners[space.corners.count - 1]
            for corner in space.corners {
                if (corner.lat > ship.lat) != (previous.lat > ship.lat),
                   ship.lon < (previous.lon - corner.lon) * (ship.lat - corner.lat) / (previous.lat - corner.lat) + corner.lon {
                    inside.toggle()
                }
                previous = corner
            }
            let distance = inside ? 0 : space.corners.map { ship.distance(to: $0) }.min() ?? 999
            return distance <= 40 ? (space, distance) : nil
        }
        .sorted { $0.distance < $1.distance }
    }

    private func nearestList(_ type: String) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 4) {
                    if navigator.position == nil { Text("No position from X-Plane").foregroundStyle(.gray) }
                    if type == "S" {
                        ForEach(Array(nearAirspaces.enumerated()), id: \.offset) { index, item in
                            HStack {
                                Text(item.space.name).lineLimit(1)
                                Spacer()
                                Text("Class \(item.space.kind)").foregroundStyle(.gray)
                                Text(item.distance == 0 ? "Inside" : String(format: "%.1f nm", item.distance))
                                    .frame(width: 80, alignment: .trailing)
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 44)
                            .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
                            .id(index)
                        }
                    } else {
                        ForEach(Array(nearList(type).enumerated()), id: \.offset) { index, waypoint in
                            nearRow(waypoint).id(index)
                        }
                    }
                }
                .padding(4)
            }
            .onChange(of: scrollTop) { _, top in withAnimation { proxy.scrollTo(top, anchor: .top) } }
        }
    }

    private func nearRow(_ waypoint: Waypoint) -> some View {
        let radios = book.entries[waypoint.ident]?.radios ?? []
        let radio = radios.first { $0.code == "TWR" } ?? radios.first { $0.code == "UNICOM" }
        return HStack(spacing: 6) {
            Button { show(.info(waypoint)) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(waypoint.ident).font(.system(size: 22, weight: .bold)).foregroundStyle(.cyan)
                        Text(book.entries[waypoint.ident]?.name ?? waypoint.kind)
                            .font(.system(size: 12)).lineLimit(1)
                    }
                    Spacer()
                    if let ship = navigator.position {
                        VStack(alignment: .trailing) {
                            Text(degrees(normalized(ship.bearing(to: waypoint.point) - navigator.variation)))
                            Text(String(format: "%.1f nm", ship.distance(to: waypoint.point)))
                        }
                        .font(.system(size: 15).monospacedDigit())
                    }
                    if waypoint.type == "A" {
                        Text(waypoint.runway.map { "\($0) ft" } ?? "").font(.system(size: 14))
                            .frame(width: 66, alignment: .trailing)
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 52)
                .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Puts the airport's frequency in COM standby.
            if let radio {
                key("\(radio.code) \(String(format: "%.2f", Double(radio.khz) / 1000))") {
                    set(.com1Standby, Double(radio.khz))
                }
                .frame(width: 110)
            }
        }
    }

    // MARK: - Flight plan

    private var airports: [Waypoint] {
        navigator.plan.filter { $0.type == "A" && $0.leg == nil }
    }

    /// The airport a procedure belongs to.
    func airportIdent(_ kind: ProcedureKind) -> String {
        if kind == .departure { return airports.first?.ident ?? "" }
        if kind == .approach && !destination.isEmpty { return destination }
        return airports.last?.ident ?? destination
    }

    /// Distance to run to each waypoint still ahead.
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

    private var flightPlan: some View {
        let totals = cumulative
        return VStack(spacing: 2) {
            HStack(spacing: 0) {
                let from = airports.first?.ident ?? "______"
                let to = navigator.hasApproach ? destination : (airports.count > 1 ? airports.last!.ident : "______")
                Text("\(from) / \(to)").font(.system(size: 22, weight: .medium))
                    .frame(width: 246, alignment: .leading)
                Text("ALT").frame(width: 112)
                Text("DIS / ETA").frame(maxWidth: .infinity)
            }
            .font(.system(size: 18))
            .padding(.horizontal, 10)
            .frame(height: 34)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 6) {
                        // Nothing goes to X-Plane until a leg or Direct-To is active.
                        if navigator.target == nil && navigator.plan.count > 1 && navigator.position != nil {
                            key("Not navigating: Activate Flight Plan") { navigator.activatePlan() }
                        }
                        if let off = navigator.offPlan {
                            row(off, index: nil, total: navigator.guidance?.distance)
                        }
                        ForEach(Array(navigator.plan.enumerated()), id: \.offset) { index, waypoint in
                            if let kind = waypoint.leg?.kind,
                               index == 0 || navigator.plan[index - 1].leg?.kind != kind {
                                procedureHeader(kind, waypoint.leg?.name ?? "")
                            }
                            if let name = waypoint.airway,
                               index == 0 || navigator.plan[index - 1].airway != name {
                                key("Airway – \(name)  ·  Remove Airway") { navigator.removeAirway(name) }
                            }
                            Button { show(.waypointOptions(index)) } label: {
                                row(waypoint, index: index, total: totals[index])
                            }
                            .buttonStyle(.plain)
                            .id(index)
                        }
                        Button { show(.entry(.insert(navigator.plan.count))) } label: {
                            Text("Add Waypoint").font(.system(size: 22))
                                .frame(maxWidth: .infinity, minHeight: 74)
                                .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.4), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .id(navigator.plan.count)
                    }
                    .padding(.horizontal, 6)
                }
                .onAppear { if autoScroll, let active = navigator.active { proxy.scrollTo(active) } }
                .onChange(of: navigator.active) { _, active in
                    if autoScroll, let active { withAnimation { proxy.scrollTo(active) } }
                }
                .onChange(of: scrollTop) { _, top in withAnimation { proxy.scrollTo(top, anchor: .top) } }
            }
        }
    }

    private func procedureHeader(_ kind: ProcedureKind, _ name: String) -> some View {
        let airport = airportIdent(kind)
        return HStack(spacing: 4) {
            Button { header = kind } label: {
                VStack(spacing: 0) {
                    Text("\(kind.rawValue) – \(airport)")
                    Text(name)
                }
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            key("APT Info") {
                if let found = navigator.database.find(airport, near: navigator.position).first(where: { $0.type == "A" }) {
                    show(.info(found))
                }
            }
            .frame(width: 90)
        }
    }

    /// One waypoint. `index` is nil for a Direct-To that is not in the plan.
    private func row(_ waypoint: Waypoint, index: Int?, total: Double?) -> some View {
        let current = navigator.offPlan == nil ? index != nil && navigator.active == index : index == nil
        let previous = index.flatMap { $0 > 0 ? navigator.plan[$0 - 1].point : nil }
        let distance = current ? navigator.guidance?.distance
            : previous.map { $0.distance(to: waypoint.point) }
        let speed = values[.groundSpeed] ?? 0
        let eta = total.flatMap { total -> String? in
            guard speed > 30 else { return nil }
            return Date().addingTimeInterval(total / speed * 3600)
                .formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        }
        let destinationRow = index == navigator.plan.count - 1 && waypoint.type == "A"
        var name = book.entries[waypoint.ident]?.name ?? waypoint.kind
        if waypoint.type != "A" { name = waypoint.kind }
        if let role = waypoint.leg?.role { name = "\(role.rawValue)".uppercased() }
        if navigator.hold(for: waypoint) != nil { name += " · hold" }

        return HStack(spacing: 0) {
            HStack(spacing: 4) {
                if current {
                    Rectangle().fill(magenta).frame(width: 5)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(waypoint.ident).font(.system(size: 27, weight: .bold))
                        .foregroundStyle(current ? magenta : .cyan)
                    Text(name).font(.system(size: 17)).lineLimit(1)
                }
                Spacer(minLength: 0)
                if waypoint.type == "A" {
                    airportSymbol.overlay(alignment: .topTrailing) {
                        if destinationRow {
                            Image(systemName: "flag.fill").font(.system(size: 18)).foregroundStyle(.cyan)
                                .offset(x: 6, y: -8)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .frame(width: 240, height: 74)
            .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.4), lineWidth: 1))
            VStack(spacing: 2) {
                Text(navigator.shownConstraint(waypoint)?.label ?? "")
                if let limit = waypoint.speed { Text("\(limit) kt").font(.system(size: 16)) }
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            .foregroundStyle(.cyan).frame(width: 112)
            Rectangle().fill(Color(white: 0.35)).frame(width: 1, height: 70)
            VStack(spacing: 2) {
                Text(distance.map { String(format: "%.1f nm", $0) } ?? "")
                Text(eta ?? "")
            }
            .frame(maxWidth: .infinity)
        }
        .font(.system(size: 20).monospacedDigit())
        .frame(height: 74)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.4), lineWidth: 1))
        .contentShape(Rectangle())
    }

    // MARK: - Menus

    private func grid<Content: View>(@ViewBuilder _ keys: () -> Content) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8,
                  content: keys)
    }

    @ViewBuilder
    private func waypointOptions(_ index: Int) -> some View {
        if navigator.plan.indices.contains(index) {
            let waypoint = navigator.plan[index]
            let pattern = navigator.hold(for: waypoint)
            if pattern != nil {
                grid {
                    key("Activate Hold", enabled: navigator.position != nil) {
                        navigator.directTo(waypoint)
                        stack = [.flightPlan]
                    }
                    key("Edit Hold") { openHold(.plan(index), pattern) }
                    key("Exit Hold", enabled: navigator.suspended && navigator.active == index) {
                        navigator.unsuspend()
                        stack = [.flightPlan]
                    }
                    key("Remove Hold") {
                        navigator.setHold(nil, at: index)
                        back()
                    }
                }
                Divider()
            }
            grid {
                key("Activate Leg", enabled: index > 0) {
                    navigator.activateLeg(index)
                    back()
                }
                key("Direct-To") { show(.directTo(waypoint)) }
                key("Waypoint Info") { show(.info(waypoint)) }
                key("Insert Before") { show(.entry(.insert(index))) }
                key("Insert After") { show(.entry(.insert(index + 1))) }
                key("Load Procedure") {
                    show(.procedures)
                }
                key("VNAV Altitude") { show(.constraint(index)) }
                key("Along Track") { show(.alongTrack(index)) }
                key("Hold at Waypoint", enabled: pattern == nil) { openHold(.plan(index), nil) }
                key("View Charts") {
                    let airport = waypoint.type == "A" ? waypoint.ident
                        : waypoint.leg.map { airportIdent($0.kind) } ?? ""
                    show(.charts(airport))
                }
                key("Load Airway", enabled: waypoint.leg == nil) {
                    airways = Airways.through(waypoint)
                    show(.airway(index))
                }
                key("Load SAR", enabled: false) {}
                key("Remove") {
                    navigator.remove(at: index)
                    back()
                }
            }
        }
    }

    private var flightPlanMenu: some View {
        grid {
            key("Delete", enabled: !navigator.plan.isEmpty) { confirmDelete = true }
            key("Invert", enabled: !navigator.plan.isEmpty) {
                navigator.invert()
                back()
            }
            key("Catalog") { show(.catalog) }
            key("Auto Scroll", lit: autoScroll) { autoScroll.toggle() }
            key("Edit Data Fields", enabled: false) {}
            key("VNAV") { show(.vnav) }
            key("Temperature COMP", enabled: false) {}
            key("Parallel Track", lit: navigator.offsetMiles != 0,
                enabled: navigator.guidance != nil && navigator.target?.leg?.kind != .approach) { show(.parallel) }
            // Not a GTN key: hands the needles back to X-Plane.
            key("Stop nav") {
                navigator.stop()
                back()
            }
        }
    }

    private var catalog: some View {
        ScrollView {
            VStack(spacing: 8) {
                ForEach(Array(navigator.catalog.enumerated()), id: \.offset) { index, plan in
                    VStack(spacing: 6) {
                        Text("\(plan.first?.ident ?? "") / \(plan.last?.ident ?? "")  ·  \(plan.count) waypoints")
                            .font(.headline)
                        HStack(spacing: 8) {
                            key("Activate") {
                                navigator.activateStored(index, inverted: false)
                                stack = [.flightPlan]
                            }
                            key("Invert & Activate") {
                                navigator.activateStored(index, inverted: true)
                                stack = [.flightPlan]
                            }
                            key("Delete") { navigator.deleteStored(index) }
                        }
                    }
                    .padding(8)
                    .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 10))
                }
                key("Store Active Flight Plan", enabled: !navigator.plan.isEmpty) { navigator.storePlan() }
                key("Delete All", enabled: !navigator.catalog.isEmpty) { navigator.deleteAllStored() }
            }
        }
    }

    // MARK: - Waypoints

    private func entry(_ purpose: Purpose) -> some View {
        let matches = navigator.find(typed).filter {
            if case .procedureAirport = purpose { return $0.type == "A" }
            return true
        }
        let rows = ["1234567890", "QWERTYUIOP", "ASDFGHJKL", "ZXCVBNM"]
        return VStack(spacing: 5) {
            if purpose == .directTo { directTabs }
            HStack(spacing: 8) {
                Text(typed.isEmpty ? "_____" : typed)
                    .font(.system(size: 28, design: .monospaced)).foregroundStyle(.cyan)
                    .frame(maxWidth: .infinity)
                key("Backspace") { if !typed.isEmpty { typed.removeLast() } }.frame(width: 110)
                key("Enter", enabled: !matches.isEmpty) {
                    if let first = matches.first { choose(first, for: purpose) }
                }
                .frame(width: 100)
            }
            // The nearest match. Tap it to use it.
            if let first = matches.first {
                Button { choose(first, for: purpose) } label: { summary(first) }
                    .buttonStyle(.plain)
            } else {
                Text(typed.isEmpty ? "Enter an identifier" : "No matches found")
                    .foregroundStyle(.gray).frame(height: 40)
            }
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 5) {
                    ForEach(row.map { String($0) }, id: \.self) { letter in
                        key(letter) { if typed.count < 5 { typed += letter } }
                    }
                }
            }
        }
    }

    private func choose(_ waypoint: Waypoint, for purpose: Purpose) {
        switch purpose {
        case .directTo:
            directCourse = nil
            show(.directTo(waypoint))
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

    private func summary(_ waypoint: Waypoint) -> some View {
        HStack {
            Text(waypoint.ident).font(.title3.bold().monospaced()).foregroundStyle(.cyan)
            Text(book.entries[waypoint.ident]?.name ?? "\(waypoint.kind) · \(waypoint.region)")
                .foregroundStyle(.gray).lineLimit(1)
            Spacer()
            if let position = navigator.position {
                Text(degrees(normalized(position.bearing(to: waypoint.point) - navigator.variation)))
                Text(String(format: "%.1f nm", position.distance(to: waypoint.point)))
                    .frame(width: 80, alignment: .trailing)
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 40)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
    }

    private func directTo(_ waypoint: Waypoint) -> some View {
        VStack(spacing: 12) {
            summary(waypoint)
            HStack(spacing: 8) {
                key("Course To  \(directCourse.map(degrees) ?? "___°")") { show(.course(waypoint)) }
                key("Hold") { openHold(.direct(waypoint), nil) }
                key("SAR", enabled: false) {}
            }
            key("Activate Direct-To", enabled: navigator.position != nil) {
                navigator.directTo(waypoint, course: directCourse)
                typed = ""
                stack = [.flightPlan]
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

    private var directTabs: some View {
        HStack(spacing: 8) {
            key("Waypoint", lit: page == .entry(.directTo)) { stack[stack.count - 1] = .entry(.directTo) }
            key("FPL", lit: page == .directFPL) { stack[stack.count - 1] = .directFPL }
            key("NRST APT", lit: page == .directNearest) { stack[stack.count - 1] = .directNearest }
        }
    }

    private var directFPL: some View {
        VStack(spacing: 6) {
            directTabs
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(Array(navigator.plan.enumerated()), id: \.offset) { _, waypoint in
                        Button {
                            directCourse = nil
                            show(.directTo(waypoint))
                        } label: { summary(waypoint) }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    /// Up to 25 airports within 200 NM, closest first.
    private var directNearest: some View {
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
                        Button {
                            directCourse = nil
                            show(.directTo(waypoint))
                        } label: { summary(waypoint) }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Course and hold

    private func digits(_ text: Binding<String>) -> some View {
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

    private func coursePad(_ waypoint: Waypoint) -> some View {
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

    private func openHold(_ target: HoldTarget, _ spec: HoldSpec?) {
        holdCourse = spec.map { String(format: "%03.0f", $0.course) } ?? ""
        holdOutbound = false
        holdRight = spec?.right ?? true
        holdByDistance = spec?.miles != nil
        holdLength = spec?.miles ?? spec?.minutes ?? 1
        show(.hold(target))
    }

    private func holdPage(_ target: HoldTarget) -> some View {
        VStack(spacing: 6) {
            HStack {
                Text("Course")
                Text(holdCourse.isEmpty ? "___°" : holdCourse + "°")
                    .font(.title.monospacedDigit()).foregroundStyle(.cyan)
            }
            digits($holdCourse)
            HStack(spacing: 8) {
                key("Direction: \(holdOutbound ? "Outbound" : "Inbound")") { holdOutbound.toggle() }
                key("Turn: \(holdRight ? "Right" : "Left")") { holdRight.toggle() }
            }
            HStack(spacing: 8) {
                key("Leg: \(holdByDistance ? "Distance" : "Time")") {
                    holdByDistance.toggle()
                    holdLength = holdByDistance ? 4 : 1
                }
                key("−") { holdLength = max(holdLength - (holdByDistance ? 1 : 0.5), holdByDistance ? 1 : 0.5) }
                Text(holdByDistance ? String(format: "%.0f nm", holdLength) : String(format: "%.1f min", holdLength))
                    .font(.title3.monospacedDigit()).frame(width: 100)
                key("+") { holdLength += holdByDistance ? 1 : 0.5 }
            }
            key("Load Hold", enabled: Double(holdCourse) != nil) { loadHold(target) }
        }
        .frame(maxWidth: 480)
    }

    private func loadHold(_ target: HoldTarget) {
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

    private func airwayPage(_ index: Int) -> some View {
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
    private func airwayExits(_ index: Int, _ name: String) -> some View {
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

    private func info(_ waypoint: Waypoint) -> some View {
        VStack(spacing: 12) {
            summary(waypoint)
            Text(String(format: "%.4f, %.4f", waypoint.lat, waypoint.lon)).foregroundStyle(.gray)
            if waypoint.type == "A", let runway = waypoint.runway {
                Text("Longest runway \(runway) ft")
            }
            HStack(spacing: 8) {
                key("Direct-To") { show(.directTo(waypoint)) }
                key("Add to Flight Plan") {
                    navigator.insert(waypoint, at: navigator.plan.count)
                    stack = [.flightPlan]
                }
            }
        }
    }

    private var messages: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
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

    // MARK: - Keys

    func key(_ title: String, lit: Bool = false, enabled: Bool = true,
             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 17)).lineLimit(1).minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.4), lineWidth: 1))
                .overlay(alignment: .bottom) {
                    if lit { Capsule().fill(.green).frame(height: 3).padding(.horizontal, 10).padding(.bottom, 3) }
                }
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }
}
