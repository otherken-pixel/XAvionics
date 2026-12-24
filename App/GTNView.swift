import SwiftUI

/// The navigator, laid out like a Garmin GTN 650Xi:
/// Top-left VOL/SQ knob, Menu/MSG/Back down the left, COM/VLOC & XPDR down the right,
/// annunciator bar along the bottom, and HOME / D→ / dual-concentric FMS knob on the right bezel.
struct GTNView: View {
    @ObservedObject var navigator: Navigator
    @ObservedObject var computer: EngineComputer
    @EnvironmentObject var connext: ConnextBridge
    var unit: Int = 1
    let traffic: [Int: Target]
    let values: [DataRef: Double]
    let isLive: Bool
    var identUntil: Date? = nil
    var topPadding: CGFloat = 44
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
        case directFPL, directNearest, directRecent
        case course(Waypoint)
        case hold(HoldTarget)
        case airway(Int)
        case airwayExit(Int, String)
        case com, nav, findFreq(Bool), transponder
        case defaultNav, map, trafficPage, terrainPage
        case vnav, vcalc, constraint(Int), tempComp
        case alongTrack(Int), parallel, preview(ProcedureKind)
        case charts(String)
        case utilities, timers, winds, userPoints, createUserPoint, checklists, weather, system, selfTest
        case connextSetup, connextPreview(UUID), sendToForeFlight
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
    enum InfoTab: String, CaseIterable { case info = "Info", freqs = "Freqs", runways = "Runways", weather = "METAR" }
    enum FplField: String, CaseIterable { case dtk = "DTK", dis = "DIS", cum = "CUM", ete = "ETE", eta = "ETA" }

    /// Pages opened so far; Back returns through them.
    @State var stack: [Page] = [.flightPlan]
    @State private var header: ProcedureKind?
    @State private var airwayMenuName: String?
    @State private var collapsedAirways: Set<String> = []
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
    @State private var infoTab: InfoTab = .info
    @State private var findFreqTab = "Nearest"
    @State private var loadedFreqKhz: Int?
    @State private var monitorStandby = false
    @State private var metarText: String = ""
    @State private var metarLoading = false
    @AppStorage("autoScroll") private var autoScroll = true
    @AppStorage("destination") var destination = ""
    @AppStorage("gtnFplRightField") private var fplRightField = FplField.dis
    @AppStorage("com833") var com833 = false
    @AppStorage("displayBrightness") var brightness = 1.0

    // The procedure being chosen.
    @State var procIdent = ""
    @State var procName: String?
    @State var procTransition: String?
    @State var procRunway: String?
    @State var procOpen: Field?

    /// Which radio the windows and knob work on; push the knob to change.
    @State private var knobOnNav = false
    @State private var scrollTop = 0
    @State var book = AirportBook()
    @State var map = MapData()

    private let magenta = Color(red: 1, green: 0.2, blue: 1)
    var page: Page { stack.last ?? .home }

    var body: some View {
        GeometryReader { space in
            AnyView(unitView)
                .scaleEffect(min(space.size.width / 875, space.size.height / 403))
                .position(x: space.size.width / 2, y: space.size.height / 2)
        }
        .padding(.top, topPadding)
        .foregroundStyle(.white)
        .overlay(Color.black.opacity(max(0, 1.0 - brightness) * 0.7).allowsHitTesting(false))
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
        .confirmationDialog(airwayMenuName.map { "Airway \($0)" } ?? "",
                            isPresented: Binding(get: { airwayMenuName != nil }, set: { if !$0 { airwayMenuName = nil } }),
                            titleVisibility: .visible) {
            if let name = airwayMenuName {
                Button(collapsedAirways.contains(name) ? "Expand Airway" : "Collapse Airway") {
                    if collapsedAirways.contains(name) { collapsedAirways.remove(name) }
                    else { collapsedAirways.insert(name) }
                }
                Button("Remove Airway", role: .destructive) {
                    collapsedAirways.remove(name)
                    navigator.removeAirway(name)
                }
            }
        }
    }

    // MARK: - The unit

    private var unitView: some View {
        HStack(alignment: .top, spacing: 8) {
            leftBezel
            VStack(spacing: 0) {
                HStack {
                    Text("GARMIN").font(.system(size: 18, weight: .heavy))
                    Spacer()
                    Text("GTN 650Xi" + (unit == 2 ? " #2" : " #1"))
                        .font(.system(size: 13, weight: .bold)).foregroundStyle(.gray)
                }
                .padding(.horizontal, 8)
                .frame(height: 42)
                AnyView(screen)
                Capsule().fill(Color(white: 0.3)).frame(height: 14).padding(.horizontal, 20).frame(height: 40)
            }
            bezel
        }
        .padding(.horizontal, 8)
        .frame(width: 875, height: 403, alignment: .leading)
        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 14))
    }

    /// Top-left physical VOL / SQ (Push ID / Hold 2s = 121.500) rotary knob on real GTN 650Xi.
    private var leftBezel: some View {
        VStack(spacing: 6) {
            Spacer().frame(height: 34)
            ZStack {
                Circle().fill(Color(white: 0.22)).frame(width: 44, height: 44)
                    .overlay(Circle().stroke(Color.gray, lineWidth: 2))
                Text("VOL\nSQ").font(.system(size: 9, weight: .bold)).multilineTextAlignment(.center)
            }
            .onTapGesture {
                monitorStandby.toggle()
            }
            .onLongPressGesture(minimumDuration: 1.5) {
                set(.com1Active, 121500)
            }
            Text("Hold\n121.5").font(.system(size: 9)).foregroundStyle(.gray).multilineTextAlignment(.center)
            Spacer()
        }
        .frame(width: 48, height: 403)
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
        case .flightPlan, .nearestList, .catalog, .directFPL, .directNearest, .directRecent, .airwayExit,
             .defaultNav, .map, .trafficPage, .findFreq, .checklists: return true
        default: return false
        }
    }

    private var bezel: some View {
        VStack(spacing: 14) {
            Spacer().frame(height: 62)
            // Held, HOME goes to the Default Nav page (exact GTN Xi muscle memory!).
            Text("HOME").font(.system(size: 15, weight: .bold)).frame(width: 60, height: 40)
                .background(Color(white: 0.24), in: RoundedRectangle(cornerRadius: 8))
                .onTapGesture { home() }
                .onLongPressGesture(minimumDuration: 0.6) {
                    home()
                    show(.defaultNav)
                }
            Button {
                // Real GTN Xi: D→ pre-populates with selected waypoint options, or active target!
                if case .waypointOptions(let index) = page, navigator.plan.indices.contains(index) {
                    openDirectTo(navigator.plan[index])
                } else if let target = navigator.target {
                    openDirectTo(target)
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
        .frame(width: 84, height: 403)
        .padding(.bottom, 0)
    }

    private func openDirectTo(_ waypoint: Waypoint) {
        if let ship = navigator.position {
            directCourse = normalized(ship.bearing(to: waypoint.point) - navigator.variation).rounded()
        } else {
            directCourse = nil
        }
        // Replace an active Direct-To tab/entry page so Cancel/Back exits cleanly in one tap.
        switch page {
        case .directTo, .entry(.directTo), .directFPL, .directNearest, .directRecent:
            typed = ""
            stack[stack.count - 1] = .directTo(waypoint)
        default:
            show(.directTo(waypoint))
        }
    }

    // MARK: - Knob

    /// The lower right dual-concentric FMS knob: outer for MHz/coarse, inner for kHz/scroll, push for COM/NAV.
    private var knob: some View {
        VStack(spacing: 4) {
            knobPair("MHz") { turn(outer: $0) }
            knobPair("kHz") { turn(inner: $0) }
            Button { knobOnNav.toggle() } label: {
                VStack(spacing: 1) {
                    Text("PUSH").font(.system(size: 10, weight: .bold))
                    Text(knobOnNav ? "NAV" : "COM").font(.system(size: 12, weight: .heavy)).foregroundStyle(.cyan)
                }
                .frame(width: 56, height: 56)
                .background(Color(white: 0.24), in: Circle())
                .overlay(Circle().stroke(Color.gray, lineWidth: 2))
            }
            .buttonStyle(.plain)
        }
        .padding(.bottom, 8)
    }

    private func knobPair(_ name: String, turn: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 2) {
            Button { turn(-1) } label: { Image(systemName: "arrow.counterclockwise").frame(width: 28, height: 32) }
            Text(name).font(.system(size: 9)).foregroundStyle(.gray)
            Button { turn(1) } label: { Image(systemName: "arrow.clockwise").frame(width: 28, height: 32) }
        }
        .buttonStyle(.plain)
        .background(Color(white: 0.2), in: Capsule())
    }

    private func turn(outer: Int = 0, inner: Int = 0) {
        let ref: DataRef = knobOnNav ? .nav1Standby : .com1Standby
        guard let now = values[ref].map({ Int($0.rounded()) }) else { return }
        let step = knobOnNav ? 5 : (com833 ? 5 : 25)
        let unitDiv = knobOnNav ? 100 : 1000
        let low = knobOnNav ? 108 : 118, high = knobOnNav ? 117 : 136
        var whole = now / unitDiv + outer
        whole = whole > high ? low : whole < low ? high : whole
        let part = ((now % unitDiv) / step * step + inner * step + unitDiv) % unitDiv
        set(ref, Double(whole * unitDiv + part))
    }

    // MARK: - Left column

    private var leftColumn: some View {
        VStack(spacing: 6) {
            Text(monitorStandby ? "Com Vol\nMON ON" : "Com Vol\nPsh Sq")
                .font(.system(size: 12)).foregroundStyle(monitorStandby ? .green : .white)
                .multilineTextAlignment(.center)
                .frame(height: 36)
                .onTapGesture { monitorStandby.toggle() }
                .onLongPressGesture(minimumDuration: 1.5) { set(.com1Active, 121500) }
            if page == .flightPlan {
                side("Menu", "list.bullet.rectangle") { show(.flightPlanMenu) }
            } else if page == .defaultNav || page == .map {
                side("Menu", "list.bullet.rectangle") { show(.vnav) }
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

    var nearbyAirports: [String] {
        guard let ship = navigator.position else { return [] }
        return navigator.database.nearby(ship, radius: 60)
            .filter { $0.type == "A" }
            .sorted { ship.distance(to: $0.point) < ship.distance(to: $1.point) }
            .prefix(40).map(\.ident)
    }

    private var rightColumn: some View {
        let airports = nearbyAirports
        let name = knobOnNav ? "VLOC\(unit)" : "COM\(unit)"
        let active: DataRef = knobOnNav ? .nav1Active : .com1Active
        let standby: DataRef = knobOnNav ? .nav1Standby : .com1Standby
        let radioFailed = knobOnNav
            ? ((values[unit == 2 ? .failNav2 : .failNav1] ?? 0) >= 6)
            : ((values[unit == 2 ? .failCom2 : .failCom1] ?? 0) >= 6)
        func shown(_ ref: DataRef) -> String {
            if radioFailed { return "FAIL" }
            // FIX: Real GTN 650Xi shows 3 decimals for COM (e.g. 123.025) and 2 for VLOC (110.90).
            return values[ref].map { String(format: knobOnNav ? "%.2f" : "%.3f", $0 / (knobOnNav ? 100 : 1000)) } ?? "---"
        }
        func station(_ ref: DataRef) -> String {
            guard !knobOnNav, let khz = values[ref] else { return "" }
            return book.station(Int(khz.rounded()), at: airports)
        }
        return VStack(spacing: 3) {
            frequency(name, shown(active), station(active), radioFailed ? .red : .green) {
                press(knobOnNav ? .swapNav1 : .swapCom1)
            }
            frequency(monitorStandby && !knobOnNav ? "STBY MON" : "STBY  ⇅", shown(standby), station(standby),
                      radioFailed ? .red : .white) {
                show(knobOnNav ? .nav : .com)
            }
            transponder
            if let course = navigator.obsCourse {
                VStack(spacing: 2) {
                    Text("OBS " + degrees(course)).font(.system(size: 13, weight: .bold).monospacedDigit()).foregroundStyle(.cyan)
                    HStack(spacing: 2) { compactKey("−10") { navigator.turnOBS(-10) }; compactKey("+10") { navigator.turnOBS(10) } }
                    HStack(spacing: 2) { compactKey("−1") { navigator.turnOBS(-1) }; compactKey("+1") { navigator.turnOBS(1) } }
                }
            } else if let count = scrollCount {
                let maxTop = max(0, count - 2)
                HStack(spacing: 1) {
                    scrollKey("Up", "arrowtriangle.up.fill", enabled: scrollTop > 0) { scrollTop = max(0, scrollTop - 1) }
                    scrollKey("Down", "arrowtriangle.down.fill", enabled: scrollTop < maxTop) { scrollTop = min(maxTop, scrollTop + 1) }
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
                Text(name).font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading)
                Text(value).font(.system(size: 27, weight: .semibold).monospacedDigit()).foregroundStyle(color)
                    .lineLimit(1).minimumScaleFactor(0.75)
                Text(station).font(.system(size: 11)).frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(.cyan).lineLimit(1)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 62)
            .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.4), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func compactKey(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 26)
                .background(Color.black, in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(white: 0.4), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var transponderMode: String {
        if (values[.failXpndr] ?? 0) >= 6 { return "FAIL" }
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

    private var isIdentActive: Bool {
        if (values[.transponderIdent] ?? 0) >= 1 { return true }
        if let until = identUntil, Date() < until { return true }
        return false
    }

    private var transponder: some View {
        Button { if page != .transponder { show(.transponder) } } label: {
            VStack(spacing: 0) {
                HStack {
                    Text(isIdentActive ? "IDNT" : "XPDR")
                        .foregroundStyle(isIdentActive ? .cyan : .white)
                    if (values[.transponderLight] ?? 0) >= 0.5 {
                        Text("R").foregroundStyle(.green).bold()
                    }
                    Spacer()
                    Text(transponderMode)
                        .foregroundStyle(transponderMode == "ALT" ? .green : transponderMode == "FAIL" ? .red : .white)
                }
                .font(.system(size: 14))
                Text(squawk).font(.system(size: 30, weight: .semibold).monospacedDigit())
                    .foregroundStyle(transponderMode == "ALT" || transponderMode == "ON" ? .green : .white)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 60)
            .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.4), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var transponderPage: some View {
        let pAlt: String = {
            guard let alt = values[.altitude], let baro = values[.baro] else { return "----" }
            let pa = ((alt + (29.92 - baro) * 1000) / 100).rounded() * 100
            return pa >= 18000 ? String(format: "FL%03.0f", pa / 100) : String(format: "%.0f ft", pa)
        }()
        return VStack(spacing: 6) {
            HStack {
                Text(typed.isEmpty ? squawk : typed + String(repeating: "_", count: 4 - typed.count))
                    .font(.system(size: 32, weight: .bold).monospacedDigit()).foregroundStyle(.cyan)
                Spacer()
                Text("P-ALT \(pAlt)").font(.system(size: 16).monospacedDigit()).foregroundStyle(.gray)
            }
            .padding(.horizontal, 8)
            HStack(spacing: 6) {
                ForEach(0..<8, id: \.self) { digit in
                    key("\(digit)") { if typed.count < 4 { typed += "\(digit)" } }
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
                key("OFF", lit: transponderMode == "OFF") { set(.transponderMode, 0) }
                key("STBY", lit: transponderMode == "STBY") { set(.transponderMode, 1) }
                key("GND", lit: transponderMode == "GND") { set(.transponderMode, 5) }
                key("ON", lit: transponderMode == "ON") { set(.transponderMode, 2) }
                key("ALT", lit: transponderMode == "ALT") { set(.transponderMode, 3) }
                key("IDENT", lit: isIdentActive) { press(.ident) }
            }
        }
    }

    // MARK: - Annunciator bar

    private var annunciators: some View {
        let isGPS = Int(values[.source] ?? 2) == 2
        let vlocLabel = unit == 2 ? "VLOC2" : "VLOC"
        return HStack(spacing: 1) {
            if !isLive {
                field("NO DATA", 115, .red)
            } else if navigator.isLoading {
                field("Loading", 115, .gray)
            } else if navigator.database.isEmpty {
                field("NO NAV DATA", 115, .red)
            } else if (values[.gpsFailure] ?? 0) >= 6 {
                field("LOI", 115, .yellow)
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
            Button { navigator.toggleCDI(unit: unit) } label: {
                field(isGPS ? "GPS" : vlocLabel, 94, isGPS ? magenta : .green)
            }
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
            field(knobOnNav ? "PshCom" : "PshNav", 108, .gray)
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
        if case .info = page {
            infoTab = .info
            metarText = ""
        }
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

    private var title: String? {
        switch page {
        case .home: return "Home"
        case .flightPlan, .entry, .directFPL, .directNearest, .directRecent, .defaultNav, .map, .findFreq: return nil
        case .trafficPage: return "Traffic"
        case .terrainPage: return "Terrain · TAWS"
        case .vnav: return "VNAV"
        case .vcalc: return "VCALC"
        case .constraint: return "VNAV Altitude"
        case .tempComp: return "Temperature Compensation"
        case .alongTrack: return "Along Track"
        case .parallel: return "Parallel Track"
        case .preview: return "Preview"
        case .charts: return "Charts"
        case .utilities: return "Utilities"
        case .timers: return "Timers"
        case .winds: return "Winds Aloft"
        case .userPoints: return "User Waypoints"
        case .createUserPoint: return "Create User Waypoint"
        case .checklists: return "SR22 G1 Checklists"
        case .weather: return "METAR / TAF Weather"
        case .system: return "System"
        case .selfTest: return "Instrument Self-Test"
        case .connextSetup: return "Connext · Flight Stream 510"
        case .connextPreview: return "Imported Flight Plan Preview"
        case .sendToForeFlight: return "Send to ForeFlight"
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
        case .com: return "COM\(unit) Standby"
        case .nav: return "NAV\(unit) Standby"
        case .transponder: return "Transponder"
        }
    }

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
        case .directRecent: return AnyView(directRecent)
        case .course(let waypoint): return AnyView(coursePad(waypoint))
        case .hold(let target): return AnyView(holdPage(target))
        case .airway(let index): return AnyView(airwayPage(index))
        case .airwayExit(let index, let name): return AnyView(airwayExits(index, name))
        case .directTo(let waypoint): return AnyView(directTo(waypoint))
        case .com: return AnyView(frequencyPad(com: true))
        case .nav: return AnyView(frequencyPad(com: false))
        case .findFreq(let com): return AnyView(findFrequencyPage(com: com))
        case .transponder: return AnyView(transponderPage)
        case .defaultNav: return AnyView(defaultNavPage)
        case .map: return AnyView(mapPage)
        case .trafficPage:
            return AnyView(TrafficView(traffic: traffic, position: navigator.position, values: values))
        case .terrainPage:
            return AnyView(TerrainView(navigator: navigator, values: values, isLive: isLive))
        case .vnav: return AnyView(vnavPage)
        case .vcalc: return AnyView(VCalcPage(navigator: navigator, values: values))
        case .constraint(let index): return AnyView(constraintPage(index))
        case .tempComp: return AnyView(tempCompPage)
        case .alongTrack(let index): return AnyView(AlongTrackPage(navigator: navigator, index: index) { stack = [.flightPlan] })
        case .parallel: return AnyView(ParallelPage(navigator: navigator) { back() })
        case .preview(let kind): return AnyView(previewPage(kind))
        case .charts(let ident):
            return AnyView(ChartsView(airports: ident.isEmpty ? navigator.planAirports : [ident],
                                      preferredProcedure: navigator.loadedProcedureName,
                                      groundSpeed: values[.groundSpeed] ?? 0))
        case .utilities: return AnyView(utilitiesPage)
        case .timers: return AnyView(timersPage)
        case .winds: return AnyView(WindsPage(values: values))
        case .userPoints: return AnyView(userPointsPage)
        case .createUserPoint: return AnyView(CreateUserWaypointPage(navigator: navigator) { back() })
        case .checklists: return AnyView(ChecklistsPage())
        case .weather: return AnyView(weatherPage)
        case .system: return AnyView(systemPage)
        case .selfTest: return AnyView(selfTestPage)
        case .connextSetup: return AnyView(connextSetupPage)
        case .connextPreview(let id): return AnyView(connextPreviewPage(id: id))
        case .sendToForeFlight: return AnyView(sendToForeFlightPage)
        }
    }

    func degrees(_ value: Double) -> String { String(format: "%03.0f°", value) }

    // MARK: - Frequency Keypad & Find

    private func frequencyPad(com: Bool) -> some View {
        let places = com ? 6 : 5
        let standby: DataRef = com ? .com1Standby : .nav1Standby
        let range = com ? 118000...136995 : 10800...11795
        let value = Int(typed + String(repeating: "0", count: max(0, places - typed.count)))
        let valid = value.flatMap { range.contains($0) && !typed.isEmpty ? $0 : nil }
        let current = values[standby].map { String(format: com ? "%.3f" : "%.2f", $0 / (com ? 1000 : 100)) }
        var entryStr = typed
        if entryStr.count > 3 { entryStr.insert(".", at: entryStr.index(entryStr.startIndex, offsetBy: 3)) }

        func enter(transfer: Bool) {
            if let valid { set(standby, Double(valid)) }
            if transfer { press(com ? .swapCom1 : .swapNav1) }
            back()
        }

        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                key("Find") { show(.findFreq(com)) }
                Text(typed.isEmpty ? current ?? "---" : entryStr)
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
                key("Monitor", lit: com && monitorStandby, enabled: com) { monitorStandby.toggle() }
                key("0") { if typed.count < places { typed += "0" } }
                key("⇅ XFER", enabled: typed.isEmpty || valid != nil) { enter(transfer: true) }
            }
            key("Enter", enabled: valid != nil) { enter(transfer: false) }
        }
        .frame(maxWidth: 440)
    }

    private func dismissFreqFind() {
        back()
        if case .com = page { back() } else if case .nav = page { back() }
    }

    private func findFrequencyPage(com: Bool) -> some View {
        VStack(spacing: 6) {
            if com {
                HStack(spacing: 6) {
                    ForEach(["Nearest", "Flight Plan", "Emergency"], id: \.self) { tab in
                        key(tab, lit: findFreqTab == tab) { findFreqTab = tab }
                    }
                }
                ScrollView {
                    VStack(spacing: 4) {
                        if findFreqTab == "Emergency" {
                            key("GUARD  121.500") {
                                set(.com1Standby, 121500)
                                dismissFreqFind()
                            }
                        } else {
                            let idents = findFreqTab == "Flight Plan" ? navigator.planAirports : Array(nearbyAirports.prefix(8))
                            if idents.isEmpty { Text("No airports found").foregroundStyle(.gray) }
                            ForEach(idents, id: \.self) { ident in
                                if let entry = book.entries[ident], !entry.radios.isEmpty {
                                    Text("\(ident) — \(entry.name)").font(.caption.bold()).foregroundStyle(.cyan)
                                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                                    ForEach(entry.radios.filter(\.isVhfCom), id: \.self) { radio in
                                        Button {
                                            knobOnNav = false
                                            set(.com1Standby, Double(radio.khz))
                                            dismissFreqFind()
                                        } label: {
                                            HStack(spacing: 8) {
                                                Text(radio.displayName).bold()
                                                    .lineLimit(1).minimumScaleFactor(0.8)
                                                Spacer(minLength: 8)
                                                Text(String(format: "%.3f", Double(radio.khz) / 1000))
                                                    .font(.title3.monospacedDigit()).foregroundStyle(.cyan)
                                            }
                                            .padding(.horizontal, 10)
                                            .frame(height: 36)
                                            .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(!isLive)
                                        .opacity(isLive ? 1 : 0.45)
                                    }
                                }
                            }
                        }
                    }
                    .padding(4)
                }
            } else {
                Text("NAV Find: Approach Localizer & Nearest VORs").font(.headline).foregroundStyle(.cyan)
                ScrollView {
                    VStack(spacing: 5) {
                        if let loc = navigator.loadedLocalizer {
                            key(String(format: "LOC %@  %.2f MHz", loc.ident ?? "", Double(loc.frequency) / 100)) {
                                set(.nav1Standby, Double(loc.frequency))
                                dismissFreqFind()
                            }
                        }
                        if let ship = navigator.position {
                            let vors = navigator.database.nearestVORs(near: ship)
                            ForEach(Array(vors.enumerated()), id: \.offset) { _, vor in
                                if let freq = vor.runway {
                                    let dist = ship.distance(to: vor.point)
                                    Button {
                                        set(.nav1Standby, Double(freq))
                                        dismissFreqFind()
                                    } label: {
                                        HStack {
                                            Text(vor.ident).bold().foregroundStyle(.cyan).frame(width: 60, alignment: .leading)
                                            Text(String(format: "%.1f nm", dist)).foregroundStyle(.gray)
                                            Spacer()
                                            Text(String(format: "%.2f", Double(freq) / 100))
                                                .font(.title3.monospacedDigit()).foregroundStyle(.green)
                                        }
                                        .padding(.horizontal, 10).frame(height: 36)
                                        .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(4)
                }
            }
        }
        .padding(4)
    }

    private var weatherPage: some View {
        let fields = navigator.planAirports.isEmpty ? Array(nearbyAirports.prefix(4)) : navigator.planAirports
        return VStack(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(fields, id: \.self) { ident in
                    key(ident) { fetchMetar(ident) }
                }
            }
            if metarLoading {
                Text("Loading FAA METAR/TAF…").foregroundStyle(.gray)
            } else {
                Text(metarText.isEmpty ? "Tap an airport above for live METAR/TAF." : metarText)
                    .font(.system(size: 13, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .onAppear {
            if metarText.isEmpty, let first = fields.last { fetchMetar(first) }
        }
    }

    // MARK: - Home

    private var homePage: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
            icon("Map", "globe.americas.fill") { show(.map) }
            icon("Traffic", "airplane.circle") { show(.trafficPage) }
            icon("Terrain", "mountain.2.fill") { show(.terrainPage) }
            icon("Weather", "cloud.bolt.rain.fill") { show(.weather) }
            icon("Flight Plan", "point.topleft.down.to.point.bottomright.curvepath") { show(.flightPlan) }
            icon("PROC", "airplane.arrival") { show(.procedures) }
            icon("Nearest", "location.circle") { show(.nearest) }
            icon("Waypoint Info", "info.circle") { show(.entry(.info)) }
            icon("Charts", "doc.text") { show(.charts("")) }
            icon("Checklists", "checklist") { show(.checklists) }
            icon("Utilities", "briefcase.fill") { show(.utilities) }
            icon("System", "gearshape.2.fill") { show(.system) }
        }
    }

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
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.space.name).lineLimit(1)
                                    if !item.space.altitudeSummary.isEmpty {
                                        Text(item.space.altitudeSummary).font(.caption).foregroundStyle(.cyan)
                                    }
                                }
                                Spacer()
                                Text("Class \(item.space.kind)").foregroundStyle(.gray)
                                Text(item.distance == 0 ? "Inside" : String(format: "%.1f nm", item.distance))
                                    .frame(width: 80, alignment: .trailing)
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 46)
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
            if let radio {
                key("\(radio.code) \(String(format: "%.3f", Double(radio.khz) / 1000))") {
                    set(.com1Standby, Double(radio.khz))
                }
                .frame(width: 118)
            }
        }
    }

    // MARK: - Flight plan

    private var airports: [Waypoint] {
        navigator.plan.filter { $0.type == "A" && $0.leg == nil }
    }

    func airportIdent(_ kind: ProcedureKind) -> String {
        if kind == .departure { return airports.first?.ident ?? "" }
        if kind == .approach && !destination.isEmpty { return destination }
        return airports.last?.ident ?? destination
    }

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

    private func airwayHidden(_ index: Int) -> Bool {
        guard let name = navigator.plan[index].airway, collapsedAirways.contains(name) else { return false }
        if navigator.plan.indices.contains(navigator.active ?? -1),
           navigator.plan[navigator.active!].airway == name { return false }
        return navigator.plan.indices.contains(index + 1) && navigator.plan[index + 1].airway == name
    }

    private var flightPlan: some View {
        let totals = cumulative
        return VStack(spacing: 2) {
            HStack(spacing: 0) {
                let from = airports.first?.ident ?? "______"
                let to = navigator.hasApproach ? destination : (airports.count > 1 ? airports.last!.ident : "______")
                Text("\(from) / \(to)").font(.system(size: 21, weight: .medium))
                    .frame(width: 240, alignment: .leading)
                Text("ALT").frame(width: 112)
                Text("DTK / \(fplRightField.rawValue)").frame(maxWidth: .infinity)
            }
            .font(.system(size: 16))
            .padding(.horizontal, 10)
            .frame(height: 32)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 6) {
                        if let latest = navigator.pendingImports.first {
                            Button { show(.connextPreview(latest.id)) } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "antenna.radiowaves.left.and.right").foregroundStyle(.cyan)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("FLIGHT STREAM: \(latest.name)").font(.system(size: 16, weight: .bold)).foregroundStyle(.cyan)
                                        Text("\(latest.source) · \(latest.waypoints.count) wpts · Tap to Preview")
                                            .font(.system(size: 12)).foregroundStyle(.white)
                                    }
                                    Spacer()
                                    Text("PREVIEW").font(.system(size: 13, weight: .bold))
                                        .padding(.horizontal, 10).padding(.vertical, 6)
                                        .background(Color.cyan, in: RoundedRectangle(cornerRadius: 6))
                                        .foregroundStyle(.black)
                                }
                                .padding(.horizontal, 10).padding(.vertical, 8)
                                .background(Color(red: 0.04, green: 0.16, blue: 0.24), in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.cyan, lineWidth: 1.5))
                            }
                            .buttonStyle(.plain)
                        }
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
                                let collapsed = collapsedAirways.contains(name)
                                key("Airway – \(name)" + (collapsed ? " (Collapsed)" : "  ·  Options")) {
                                    airwayMenuName = name
                                }
                            }
                            if !airwayHidden(index) {
                                Button { show(.waypointOptions(index)) } label: {
                                    row(waypoint, index: index, total: totals[index])
                                }
                                .buttonStyle(.plain)
                                .id(index)
                            }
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
        let isFromRow = navigator.offPlan == nil && index != nil && navigator.active == (index! + 1)
        let previous = index.flatMap { $0 > 0 ? navigator.plan[$0 - 1].point : nil }
        let distance = current ? navigator.guidance?.distance
            : previous.map { $0.distance(to: waypoint.point) }
        let legDtk: Double? = current ? navigator.guidance?.course
            : previous.map { normalized($0.bearing(to: waypoint.point) - navigator.variation) }
        let speed = values[.groundSpeed] ?? 0
        let rightValue: String = {
            switch fplRightField {
            case .dtk: return legDtk.map(degrees) ?? ""
            case .dis: return distance.map { String(format: "%.1f nm", $0) } ?? ""
            case .cum: return total.map { String(format: "%.1f nm", $0) } ?? ""
            case .ete:
                guard let d = distance, speed > 30 else { return "" }
                return clock(d / speed * 3600)
            case .eta:
                guard let t = total, speed > 30 else { return "" }
                return Date().addingTimeInterval(t / speed * 3600)
                    .formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
            }
        }()
        let destinationRow = index == navigator.plan.count - 1 && waypoint.type == "A"
        var name = book.entries[waypoint.ident]?.name ?? waypoint.kind
        if waypoint.type != "A" { name = waypoint.kind }
        if let role = waypoint.leg?.role { name = "\(role.rawValue)".uppercased() }
        if navigator.hold(for: waypoint) != nil { name += " · hold" }

        return HStack(spacing: 0) {
            HStack(spacing: 4) {
                // Authentic Garmin magenta active-leg bracket connecting FROM -> TO
                if current {
                    Text("↳").font(.system(size: 24, weight: .bold)).foregroundStyle(magenta)
                } else if isFromRow {
                    Rectangle().fill(magenta).frame(width: 4, height: 36).offset(y: 18)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(waypoint.ident).font(.system(size: 26, weight: .bold))
                        .foregroundStyle(current ? magenta : .cyan)
                    Text(name).font(.system(size: 16)).lineLimit(1)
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
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(current ? magenta.opacity(0.8) : Color(white: 0.4), lineWidth: 1))
            VStack(spacing: 2) {
                Text(navigator.shownConstraint(waypoint)?.label ?? "")
                if let limit = waypoint.speed { Text("\(limit) kt").font(.system(size: 15)) }
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            .foregroundStyle(navigator.tempCompEnabled ? .yellow : .cyan).frame(width: 112)
            Rectangle().fill(Color(white: 0.35)).frame(width: 1, height: 70)
            VStack(spacing: 2) {
                Text(legDtk.map(degrees) ?? "").foregroundStyle(.gray).font(.system(size: 16))
                Text(rightValue)
            }
            .frame(maxWidth: .infinity)
        }
        .font(.system(size: 19).monospacedDigit())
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
            let hasConstraint = navigator.activeConstraint(waypoint) != nil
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
                key("Direct-To") { openDirectTo(waypoint) }
                key("Waypoint Info") { show(.info(waypoint)) }
                key("Insert Before") { show(.entry(.insert(index))) }
                key("Insert After") { show(.entry(.insert(index + 1))) }
                key("Load Procedure") { show(.procedures) }
                key("VNAV Altitude") { show(.constraint(index)) }
                key("VNAV Direct", enabled: hasConstraint && navigator.position != nil) {
                    navigator.vnavDirect(to: index)
                    stack = [.flightPlan]
                }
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
            key("Data: \(fplRightField.rawValue)") {
                let all = FplField.allCases
                fplRightField = all[(all.firstIndex(of: fplRightField)! + 1) % all.count]
            }
            key("VNAV") { show(.vnav) }
            key("Temp COMP", lit: navigator.tempCompEnabled) { show(.tempComp) }
            key("Parallel Track", lit: navigator.offsetMiles != 0,
                enabled: navigator.guidance != nil && navigator.target?.leg?.kind != .approach) { show(.parallel) }
            key("Send to ForeFlight", enabled: !navigator.plan.isEmpty) { show(.sendToForeFlight) }
            key("Connext Setup", lit: connext.isListening) { show(.connextSetup) }
            key("Paste Route") {
                if connext.importFromClipboardNow(strict: false), let first = navigator.pendingImports.first {
                    show(.connextPreview(first.id))
                }
            }
            key("Stop nav") {
                navigator.stop()
                back()
            }
        }
    }

    private var tempCompPage: some View {
        let currentTemp = navigator.destTempC ?? (values[.airTemp]?.rounded() ?? 0)
        return VStack(spacing: 10) {
            Text("Destination Temp: \(Int(currentTemp))°C").font(.title2.monospacedDigit()).foregroundStyle(.cyan)
            HStack(spacing: 8) {
                key("−5°C") { navigator.destTempC = currentTemp - 5 }
                key("−1°C") { navigator.destTempC = currentTemp - 1 }
                key("+1°C") { navigator.destTempC = currentTemp + 1 }
                key("+5°C") { navigator.destTempC = currentTemp + 5 }
            }
            key("Temp Comp: \(navigator.tempCompEnabled ? "ON" : "OFF")", lit: navigator.tempCompEnabled) {
                if navigator.destTempC == nil { navigator.destTempC = currentTemp }
                navigator.tempCompEnabled.toggle()
            }
            Text("Applies ICAO cold-temp correction to published constraints when below 0°C.")
                .font(.caption).foregroundStyle(.gray).multilineTextAlignment(.center)
        }
        .padding(8)
    }

    private var catalog: some View {
        ScrollView {
            VStack(spacing: 8) {
                if !navigator.pendingImports.isEmpty {
                    Text("Flight Stream Imports (ForeFlight)").font(.caption.bold()).foregroundStyle(.cyan)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(navigator.pendingImports) { imported in
                        VStack(spacing: 6) {
                            HStack {
                                Text(imported.name).font(.headline).foregroundStyle(.cyan)
                                Spacer()
                                Text("\(imported.waypoints.count) wpts · \(String(format: "%.0f nm", imported.totalDistanceNM))")
                                    .font(.caption.monospacedDigit()).foregroundStyle(.gray)
                            }
                            HStack(spacing: 8) {
                                key("Preview") { show(.connextPreview(imported.id)) }
                                key("Activate") {
                                    navigator.activateImport(imported.id)
                                    stack = [.flightPlan]
                                }
                                key("Store") { navigator.storeImport(imported.id) }
                                key("Delete") { navigator.discardImport(imported.id) }
                            }
                        }
                        .padding(8)
                        .background(Color(red: 0.05, green: 0.14, blue: 0.2), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.cyan.opacity(0.6), lineWidth: 1))
                    }
                    Divider()
                }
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

    // MARK: - Waypoints & FastFind

    private func entry(_ purpose: Purpose) -> some View {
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
                        key(letter) { if typed.count < 5 { typed += letter } }
                    }
                }
            }
        }
    }

    private func choose(_ waypoint: Waypoint, for purpose: Purpose) {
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
        .frame(minHeight: 38)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
    }

    private func directTo(_ waypoint: Waypoint) -> some View {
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
        HStack(spacing: 6) {
            key("WPT", lit: page == .entry(.directTo)) { stack[stack.count - 1] = .entry(.directTo) }
            key("FPL", lit: page == .directFPL) { stack[stack.count - 1] = .directFPL }
            key("NRST APT", lit: page == .directNearest) { stack[stack.count - 1] = .directNearest }
            key("Recent", lit: page == .directRecent) { stack[stack.count - 1] = .directRecent }
        }
    }

    private var directFPL: some View {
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

    private var directRecent: some View {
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
                        Button { openDirectTo(waypoint) } label: { summary(waypoint) }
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

    // MARK: - Waypoint Info (Tabbed: Info / Freqs / Runways / METAR)

    private func info(_ waypoint: Waypoint) -> some View {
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
                Text(String(format: "%.4f, %.4f", waypoint.lat, waypoint.lon)).foregroundStyle(.gray)
                if waypoint.type == "A", let runway = waypoint.runway {
                    Text("Longest runway \(runway) ft")
                }
                HStack(spacing: 8) {
                    key("Direct-To") { openDirectTo(waypoint) }
                    key("Add to FPL") {
                        navigator.insert(waypoint, at: navigator.plan.count)
                        stack = [.flightPlan]
                    }
                    if waypoint.type == "A" {
                        key("Charts") { show(.charts(waypoint.ident)) }
                    }
                }
            case .freqs:
                let radios = entry?.radios ?? []
                if radios.isEmpty {
                    Text("No frequencies in database").foregroundStyle(.gray)
                } else {
                    let currentComStby = values[.com1Standby].map { Int($0.rounded()) }
                    let currentNavStby = values[.nav1Standby].map { Int($0.rounded()) }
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
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(justLoaded || inStandby ? Color.green.opacity(0.75) : Color.clear, lineWidth: 1)
                                )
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

    private func loadStandby(_ radio: AirportBook.Radio) {
        guard isLive else { return }
        if radio.isVhfCom {
            knobOnNav = false
            set(.com1Standby, Double(radio.khz))
        } else if radio.isVhfNav {
            knobOnNav = true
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

    /// Computes headwind / crosswind for the first runway end from live X-Plane wind.
    private func runwayWind(_ ends: String) -> String {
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

    private func fetchMetar(_ ident: String) {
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

    private var messages: some View {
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

/// Live FAA AviationWeather.gov METAR / TAF fetcher (public, no API key required).
enum WeatherService {
    static func fetchMetarTaf(ident: String) async -> String {
        guard let url = URL(string: "https://aviationweather.gov/api/data/metar?ids=\(ident)&format=raw&taf=true") else {
            return "Invalid station identifier"
        }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                return "No METAR/TAF available for \(ident)"
            }
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "No METAR/TAF available for \(ident)" : text
        } catch {
            return "Could not fetch METAR (check internet connection)"
        }
    }
}
