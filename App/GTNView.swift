import SwiftUI

/// The navigator, laid out like a Garmin GTN 650Xi:
/// Top-left VOL/SQ knob, Menu/MSG/Back down the left, COM/VLOC & XPDR down the right,
/// annunciator bar along the bottom, and HOME / D→ / dual-concentric FMS knob on the right bezel.
struct GTNView: View {
    @ObservedObject var navigator: Navigator
    @ObservedObject var computer: EngineComputer
    @EnvironmentObject var connext: ConnextBridge
    @ObservedObject var glide = SmartGlide.shared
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
        case emergency, smartGlideAlternates
    }

    enum KnobFocus: Equatable {
        case pageNav, com, nav
    }

    /// 9-slot GTN 650Xi Page Locator bar anchored by NAV (slot 0) and NRST (slot 8).
    enum LocatorSlot: Int, CaseIterable {
        case nav, map, fpl, vnav, trfc, terr, wx, proc, nrst

        var label: String {
            switch self {
            case .nav: return "NAV"
            case .map: return "MAP"
            case .fpl: return "FPL"
            case .vnav: return "VNAV"
            case .trfc: return "TRFC"
            case .terr: return "TERR"
            case .wx: return "WX"
            case .proc: return "PROC"
            case .nrst: return "NRST"
            }
        }

        var page: Page {
            switch self {
            case .nav: return .defaultNav
            case .map: return .map
            case .fpl: return .flightPlan
            case .vnav: return .vnav
            case .trfc: return .trafficPage
            case .terr: return .terrainPage
            case .wx: return .weather
            case .proc: return .procedures
            case .nrst: return .nearestList("A")
            }
        }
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
    @State var header: ProcedureKind?
    @State var airwayMenuName: String?
    @State var collapsedAirways: Set<String> = []
    @State var confirmDelete = false
    @State var confirmSquawk7700 = false
    @State var confirmCancelGlide = false
    @State var typed = ""
    @State var directCourse: Double?
    @State var holdCourse = ""
    @State var holdOutbound = false
    @State var holdRight = true
    @State var holdByDistance = false
    @State var holdLength = 1.0
    @State var airways = Airways(links: [:])
    @State var airwayByDistance = true
    @State var infoTab: InfoTab = .info
    @State var findFreqTab = "Nearest"
    @State var loadedFreqKhz: Int?
    @State var monitorStandby = false
    @State private var comSquelchOpen = false
    @State private var navIdentOn = false
    @State private var radioVolume = 80
    @State var mapMenuOpen = false
    @State private var homePane = 0
    @State private var directHoldCountdown: Int? = nil
    @State private var directHoldTask: Task<Void, Never>? = nil
    @State var metarText: String = ""
    @State var metarLoading = false
    @AppStorage("autoScroll") var autoScroll = true
    @AppStorage(SettingKey.destination) var destination = ""
    @AppStorage("gtnFplLeftField") var fplLeftField = FplField.dtk
    @AppStorage("gtnFplRightField") var fplRightField = FplField.dis
    @AppStorage(SettingKey.navTimeUTC) var navTimeUTC = true
    @AppStorage(SettingKey.mapRange) private var mapRange = 20.0
    @AppStorage(SettingKey.com833) var com833 = false
    @AppStorage(SettingKey.displayBrightness) var brightness = 1.0

    // The procedure being chosen.
    @State var procIdent = ""
    @State var procName: String?
    @State var procTransition: String?
    @State var procRunway: String?
    @State var procOpen: Field?

    /// 3-way GTN 650Xi Dual Concentric Knob focus: Page Nav -> COM STBY -> NAV STBY.
    @State var knobFocus: KnobFocus = .com
    @State var showNavRadio = false
    var knobOnNav: Bool {
        get { showNavRadio }
        nonmutating set { showNavRadio = newValue }
    }
    @State var scrollTop = 0
    @State var book = AirportBook()
    @State var runways = RunwayDatabase.empty
    @State var map = MapData()

    let magenta = Color(red: 1, green: 0.2, blue: 1)
    var page: Page { stack.last ?? .home }

    var body: some View {
        lifecycleContainer
            .alert("Delete the active flight plan?", isPresented: $confirmDelete) {
                Button("Cancel", role: .cancel) {}
                Button("OK", role: .destructive) {
                    navigator.clear()
                    stack = [.flightPlan]
                }
            }
            .alert("Set Transponder to Squawk 7700?", isPresented: $confirmSquawk7700) {
                Button("Cancel", role: .cancel) {}
                Button("Squawk 7700", role: .destructive) {
                    glide.setEmergencySquawk(set: set)
                }
            } message: {
                Text("Transponder will be tuned to emergency code 7700 in ALT mode.")
            }
            .alert("Cancel Smart Glide?", isPresented: $confirmCancelGlide) {
                Button("Keep Active", role: .cancel) {}
                Button("Cancel Smart Glide", role: .destructive) {
                    glide.deactivate(navigator: navigator)
                }
            }
            .modifier(GTNDialogsModifier(
                header: $header,
                airwayMenuName: $airwayMenuName,
                collapsedAirways: $collapsedAirways,
                navigator: navigator,
                airportIdent: { airportIdent($0) },
                onViewCharts: { show(.charts($0)) },
                onSelectProcedure: { openProcedure($0) }
            ))
    }

    private var lifecycleContainer: some View {
        let altBucket = Int((values[.altitude] ?? 0) / 50)
        let latBucket = Int((values[.latitude] ?? 0) * 500)
        return GeometryReader { space in
            AnyView(unitView)
                .scaleEffect(min(space.size.width / 875, space.size.height / 403))
                .position(x: space.size.width / 2, y: space.size.height / 2)
        }
        .padding(.top, topPadding)
        .foregroundStyle(.white)
        .overlay(Color.black.opacity(max(0, 1.0 - brightness) * 0.7).allowsHitTesting(false))
        .task {
            async let b = NavLibrary.airports()
            async let r = NavLibrary.runways()
            async let m = NavLibrary.map()
            book = await b
            runways = await r
            map = await m
        }
        .onChange(of: altBucket) { _, _ in
            if glide.isActive {
                glide.update(navigator: navigator, book: book, runways: runways, values: values)
            }
        }
        .onChange(of: latBucket) { _, _ in
            if glide.isActive {
                glide.update(navigator: navigator, book: book, runways: runways, values: values)
            }
        }
        .onChange(of: page == .selfTest) { _, testing in
            navigator.selfTest = testing
            if !testing { navigator.release() }
        }
        .onDisappear {
            directHoldTask?.cancel()
            if navigator.selfTest {
                navigator.selfTest = false
                navigator.release()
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

    /// Top-left physical VOL / SQ knob (Pilot's Guide §1 p. 1-5, §2 p. 2-38/2-58):
    /// Tap toggles COM Open Squelch (SQ) or NAV IDENT (ID); rotate adjusts volume; hold 2s tunes 121.500.
    private var leftBezel: some View {
        VStack(spacing: 6) {
            Spacer().frame(height: 30)
            ZStack {
                Circle().fill(Color(white: 0.22)).frame(width: 44, height: 44)
                    .overlay(Circle().stroke(Color.gray, lineWidth: 2))
                Text("VOL\nSQ").font(.system(size: 9, weight: .bold)).multilineTextAlignment(.center)
            }
            .onTapGesture {
                toggleVolKnobPush()
            }
            .onLongPressGesture(minimumDuration: 1.5) {
                set(.com1Active, 121500)
            }
            HStack(spacing: 2) {
                Button { radioVolume = max(0, radioVolume - 10) } label: {
                    Text("−").font(.system(size: 11, weight: .bold)).frame(width: 20, height: 18)
                        .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 4))
                }
                Button { radioVolume = min(100, radioVolume + 10) } label: {
                    Text("+").font(.system(size: 11, weight: .bold)).frame(width: 20, height: 18)
                        .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 4))
                }
            }
            .buttonStyle(.plain)
            Spacer().frame(height: 18)
            // Authentic GTN 650Xi left-bezel SD card slot cover
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(white: 0.08))
                .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color(white: 0.26), lineWidth: 1))
                .frame(width: 10, height: 120)
            Spacer()
        }
        .frame(width: 48, height: 403)
    }

    private func toggleVolKnobPush() {
        if showNavRadio {
            navIdentOn.toggle()
        } else {
            comSquelchOpen.toggle()
        }
    }

    private var screen: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    AnyView(leftColumn).frame(width: 81)
                    VStack(spacing: 2) {
                        if let title {
                            HStack(spacing: 6) {
                                if page == .home {
                                    Image(systemName: "house.fill").font(.system(size: 15)).foregroundStyle(.cyan)
                                } else if page == .emergency {
                                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 15)).foregroundStyle(.yellow)
                                }
                                Text(title).font(.system(size: 20, weight: .medium))
                                if page == .home {
                                    Text("\(homePane + 1)/2").font(.system(size: 12)).foregroundStyle(.gray)
                                }
                            }
                            .frame(height: 28)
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
            if let seconds = directHoldCountdown {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.black)
                    Text("Hold D→ for Smart Glide Activation in \(seconds)…")
                        .font(.system(size: 15, weight: .heavy)).foregroundStyle(.black)
                }
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(Color.yellow, in: RoundedRectangle(cornerRadius: 6))
                .padding(.top, 6)
            }
        }
        .frame(width: 723, height: 321)
        .background(Color(red: 0.13, green: 0.13, blue: 0.18))
        .clipped()
    }

    private var scrollsItself: Bool {
        switch page {
        case .flightPlan, .nearestList, .catalog, .directFPL, .directNearest, .directRecent, .airwayExit,
             .defaultNav, .map, .trafficPage, .terrainPage, .findFreq, .checklists, .smartGlideAlternates: return true
        default: return false
        }
    }

    private var bezel: some View {
        VStack(spacing: 14) {
            HStack {
                Spacer()
                // Photocell sensor (top-right bezel)
                Circle().fill(Color(white: 0.06)).frame(width: 8, height: 8)
                    .overlay(Circle().stroke(Color(white: 0.3), lineWidth: 1))
                    .padding(.trailing, 8).padding(.top, 14)
            }
            Spacer().frame(height: 26)
            // Held, HOME goes to the Default Nav page (exact GTN Xi muscle memory!).
            Text("HOME").font(.system(size: 15, weight: .bold)).frame(width: 60, height: 40)
                .background(Color(white: 0.24), in: RoundedRectangle(cornerRadius: 8))
                .onTapGesture { home() }
                .onLongPressGesture(minimumDuration: 0.6) {
                    home()
                    show(.defaultNav)
                }
            // Tap D→ for Direct-To; Hold 2s for Smart Glide (Pilot's Guide §1 p. 1-6, §6 p. 6-8)!
            Text("D→").font(.system(size: 22, weight: .bold)).frame(width: 60, height: 40)
                .background(directHoldCountdown != nil ? Color.yellow : Color(white: 0.24),
                            in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(directHoldCountdown != nil ? .black : .white)
                .onTapGesture {
                    triggerDirectToKey()
                }
                .onLongPressGesture(minimumDuration: 2.0, pressing: { isPressing in
                    if isPressing {
                        startDirectHoldCountdown()
                    } else {
                        cancelDirectHoldCountdown()
                    }
                }, perform: {
                    cancelDirectHoldCountdown()
                    activateSmartGlideAndShow()
                })
            Spacer()
            knob
        }
        .frame(width: 84, height: 403)
        .padding(.bottom, 0)
    }

    private func triggerDirectToKey() {
        if case .waypointOptions(let index) = page, navigator.plan.indices.contains(index) {
            openDirectTo(navigator.plan[index])
        } else if let target = navigator.target {
            openDirectTo(target)
        } else {
            show(.entry(.directTo))
        }
    }

    private func startDirectHoldCountdown() {
        directHoldTask?.cancel()
        directHoldTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            directHoldCountdown = 2
            try? await Task.sleep(for: .milliseconds(850))
            guard !Task.isCancelled else { return }
            directHoldCountdown = 1
        }
    }

    private func cancelDirectHoldCountdown() {
        directHoldTask?.cancel()
        directHoldTask = nil
        directHoldCountdown = nil
    }

    func activateSmartGlideAndShow() {
        if !glide.isActive {
            glide.activate(navigator: navigator, book: book, runways: runways, values: values, set: set)
        }
        if page != .emergency {
            show(.emergency)
        }
    }

    func openDirectTo(_ waypoint: Waypoint) {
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

    /// Lower-right dual-concentric FMS knob (Pilot's Guide §1 p. 1-16):
    /// 3-way push cycle: Page Nav -> COM STBY -> NAV STBY -> Page Nav.
    private var knob: some View {
        let outerLabel = knobFocus == .pageNav ? "PAGE" : "MHz"
        let innerLabel = knobFocus == .pageNav ? (page == .map ? "RNG" : "SCRL") : "kHz"
        let focusLabel = knobFocus == .pageNav ? "PAGE" : knobFocus == .com ? "COM" : "NAV"
        return VStack(spacing: 4) {
            knobPair(outerLabel) { turn(outer: $0) }
            knobPair(innerLabel) { turn(inner: $0) }
            Button { cycleKnobFocus() } label: {
                VStack(spacing: 1) {
                    Text("PUSH").font(.system(size: 10, weight: .bold))
                    Text(focusLabel).font(.system(size: 12, weight: .heavy)).foregroundStyle(.cyan)
                }
                .frame(width: 56, height: 56)
                .background(Color(white: 0.24), in: Circle())
                .overlay(Circle().stroke(Color.gray, lineWidth: 2))
            }
            .buttonStyle(.plain)
        }
        .padding(.bottom, 8)
    }

    private func cycleKnobFocus() {
        switch knobFocus {
        case .pageNav:
            knobFocus = .com
            showNavRadio = false
        case .com:
            knobFocus = .nav
            showNavRadio = true
        case .nav:
            knobFocus = .pageNav
        }
    }

    private func knobPair(_ name: String, turn: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 2) {
            Button { turn(-1) } label: { Image(systemName: "arrow.counterclockwise").frame(width: 28, height: 32) }
                .accessibilityLabel("\(name) knob left")
            Text(name).font(.system(size: 9)).foregroundStyle(.gray)
            Button { turn(1) } label: { Image(systemName: "arrow.clockwise").frame(width: 28, height: 32) }
                .accessibilityLabel("\(name) knob right")
        }
        .buttonStyle(.plain)
        .background(Color(white: 0.2), in: Capsule())
    }

    private func turn(outer: Int = 0, inner: Int = 0) {
        if knobFocus == .pageNav {
            if outer != 0 {
                let all = LocatorSlot.allCases
                let cur = currentLocatorSlot?.rawValue ?? 0
                let next = (cur + outer + all.count) % all.count
                jumpToLocator(all[next])
                return
            }
            if inner != 0 {
                switch page {
                case .map:
                    let ranges: [Double] = [1, 2, 5, 10, 20, 40, 80, 160, 320]
                    let idx = ranges.firstIndex(of: mapRange) ?? 4
                    mapRange = ranges[min(max(idx + inner, 0), ranges.count - 1)]
                case .home:
                    homePane = min(max(homePane + inner, 0), 1)
                default:
                    if let count = scrollCount {
                        let maxTop = max(0, count - 2)
                        scrollTop = min(max(scrollTop + inner, 0), maxTop)
                    } else {
                        let all = LocatorSlot.allCases
                        let cur = currentLocatorSlot?.rawValue ?? 0
                        let next = (cur + inner + all.count) % all.count
                        jumpToLocator(all[next])
                    }
                }
            }
            return
        }
        let onNav = knobFocus == .nav
        let ref: DataRef = onNav ? .nav1Standby : .com1Standby
        guard let now = values[ref].map({ Int($0.rounded()) }) else { return }
        let step = onNav ? 5 : (com833 ? 5 : 25)
        let unitDiv = onNav ? 100 : 1000
        let low = onNav ? 108 : 118, high = onNav ? 117 : 136
        var whole = now / unitDiv + outer
        whole = whole > high ? low : whole < low ? high : whole
        let part = ((now % unitDiv) / step * step + inner * step + unitDiv) % unitDiv
        set(ref, Double(whole * unitDiv + part))
    }

    // MARK: - Left column

    private var leftColumn: some View {
        let volText: String = showNavRadio
            ? (navIdentOn ? "Nav Vol\nID ON" : "Nav Vol\nPsh ID")
            : (comSquelchOpen ? "Com Vol\nSQ ON" : "Com Vol\nPsh Sq")
        let volLit = showNavRadio ? navIdentOn : comSquelchOpen
        return VStack(spacing: 6) {
            Text(volText)
                .font(.system(size: 12)).foregroundStyle(volLit ? .green : .white)
                .multilineTextAlignment(.center)
                .frame(height: 36)
                .onTapGesture { toggleVolKnobPush() }
                .onLongPressGesture(minimumDuration: 1.5) { set(.com1Active, 121500) }
            if page == .flightPlan {
                side("Menu", "list.bullet.rectangle") { show(.flightPlanMenu) }
            } else if page == .map {
                side("Menu", "list.bullet.rectangle", lit: mapMenuOpen) { mapMenuOpen.toggle() }
            } else if page == .defaultNav {
                side("Menu", "list.bullet.rectangle") { show(.vnav) }
            } else if page == .emergency && glide.isActive {
                side("Alt Apt", "airplane.arrival") { show(.smartGlideAlternates) }
            } else {
                Color.clear.frame(height: 79)
            }
            if glide.isActive {
                // Pilot's Guide §6 p. 6-10: Yellow "Glide" key replaces MSG while Smart Glide is active.
                Button {
                    if page != .emergency { show(.emergency) }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "airplane.departure").font(.system(size: 26, weight: .bold))
                            .foregroundStyle(.black)
                        Text("Glide").font(.system(size: 17, weight: .heavy)).foregroundStyle(.black)
                    }
                    .frame(maxWidth: .infinity, minHeight: 79)
                    .background(Color.yellow, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white, lineWidth: 1.5))
                }
                .buttonStyle(.plain)
            } else {
                side("MSG", "m.square.fill", lit: navigator.unread) { if page != .messages { show(.messages) } }
            }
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
        let onNav = showNavRadio
        let name = onNav ? "VLOC\(unit)" : "COM\(unit)"
        let active: DataRef = onNav ? .nav1Active : .com1Active
        let standby: DataRef = onNav ? .nav1Standby : .com1Standby
        let radioFailed = onNav
            ? ((values[unit == 2 ? .failNav2 : .failNav1] ?? 0) >= 6)
            : ((values[unit == 2 ? .failCom2 : .failCom1] ?? 0) >= 6)
        let stbyFocused = (onNav && knobFocus == .nav) || (!onNav && knobFocus == .com)
        func shown(_ ref: DataRef) -> String {
            if radioFailed { return "FAIL" }
            return values[ref].map { String(format: onNav ? "%.2f" : "%.3f", $0 / (onNav ? 100 : 1000)) } ?? "---"
        }
        func station(_ ref: DataRef) -> String {
            guard let raw = values[ref] else { return "" }
            if onNav {
                let freqInt = Int(raw.rounded())
                if let loc = navigator.loadedLocalizer, loc.frequency == freqInt, let id = loc.ident {
                    return "\(id) LOC"
                }
                return navigator.database.navaidIdent(frequency: freqInt, near: navigator.position) ?? ""
            }
            return book.station(Int(raw.rounded()), at: airports)
        }
        let activeBadge: String? = onNav ? (navIdentOn ? "ID" : nil) : (comSquelchOpen ? "SQ" : nil)
        let stbyLabel = (!onNav && monitorStandby) ? "STBY MON" : "STBY"
        let loadedLoc = navigator.loadedLocalizer
        let nav1ActiveInt = Int((values[.nav1Active] ?? 0).rounded())
        let nav1StbyInt = Int((values[.nav1Standby] ?? 0).rounded())
        let needsLocActive = loadedLoc.map { $0.frequency != nav1ActiveInt } ?? false

        return VStack(spacing: 3) {
            // Direct COM / VLOC selector bar so pilots can 1-tap switch to NAV/ILS tuning & flip-flop
            HStack(spacing: 2) {
                Button {
                    showNavRadio = false
                    knobFocus = .com
                } label: {
                    Text("COM\(unit)")
                        .font(.system(size: 11, weight: .bold))
                        .frame(maxWidth: .infinity, minHeight: 20)
                        .background(!onNav ? Color.cyan : Color(white: 0.14), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(!onNav ? .black : .gray)
                }
                Button {
                    showNavRadio = true
                    knobFocus = .nav
                } label: {
                    HStack(spacing: 3) {
                        Text("VLOC\(unit)")
                            .font(.system(size: 11, weight: .bold))
                        if !onNav && needsLocActive {
                            Circle().fill(Color.yellow).frame(width: 5, height: 5)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 20)
                    .background(onNav ? Color.cyan : Color(white: 0.14), in: RoundedRectangle(cornerRadius: 4))
                    .foregroundStyle(onNav ? .black : (needsLocActive ? .yellow : .gray))
                }
            }
            .buttonStyle(.plain)

            // Unified GTN 650Xi Active/STBY radio box with cyan STBY digits and cyan knob-focus border.
            VStack(spacing: 0) {
                Button { press(onNav ? .swapNav1 : .swapCom1) } label: {
                    VStack(spacing: -2) {
                        HStack(spacing: 4) {
                            Text(name).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                            if let activeBadge {
                                Text(activeBadge).font(.system(size: 9, weight: .heavy)).foregroundStyle(.green)
                                    .padding(.horizontal, 3).background(Color.green.opacity(0.2), in: RoundedRectangle(cornerRadius: 3))
                            }
                            Spacer(minLength: 2)
                            Text("\(radioVolume)%").font(.system(size: 10).monospacedDigit()).foregroundStyle(.gray)
                        }
                        Text(shown(active)).font(.system(size: 26, weight: .semibold).monospacedDigit())
                            .foregroundStyle(radioFailed ? .red : .green)
                            .lineLimit(1).minimumScaleFactor(0.75)
                        Text(station(active)).font(.system(size: 10)).frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                    }
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Color.black)
                }
                .buttonStyle(.plain)

                ZStack {
                    Rectangle().fill(Color(white: 0.25)).frame(height: 1)
                    Image(systemName: "arrow.up.arrow.down").font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.cyan)
                        .padding(.horizontal, 6).background(Color.black)
                }
                .frame(height: 8)

                Button { show(onNav ? .nav : .com) } label: {
                    VStack(spacing: -2) {
                        HStack {
                            Text(stbyLabel).font(.system(size: 10)).foregroundStyle(monitorStandby && !onNav ? .green : .white)
                            Spacer()
                        }
                        // Pilot's Guide Color Conventions (p. 1-19 & p. 1-3): Standby frequency is CYAN!
                        Text(shown(standby)).font(.system(size: 25, weight: .semibold).monospacedDigit())
                            .foregroundStyle(radioFailed ? .red : .cyan)
                            .lineLimit(1).minimumScaleFactor(0.75)
                        Text(station(standby)).font(.system(size: 10)).frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundStyle(.cyan.opacity(0.85)).lineLimit(1)
                    }
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Color.black)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(stbyFocused ? Color.cyan : Color.clear, lineWidth: 2))
                }
                .buttonStyle(.plain)

                if onNav, let loc = loadedLoc, loc.frequency != nav1ActiveInt, loc.frequency != nav1StbyInt {
                    Button {
                        set(.nav1Standby, Double(loc.frequency))
                    } label: {
                        Text(String(format: "Load LOC %.2f", Double(loc.frequency) / 100.0))
                            .font(.system(size: 10, weight: .bold).monospacedDigit())
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity, minHeight: 18)
                            .background(Color.yellow)
                    }
                    .buttonStyle(.plain)
                }
            }
            .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.4), lineWidth: 1))

            transponder
            if let course = navigator.obsCourse {
                VStack(spacing: 2) {
                    Text("OBS " + degrees(course)).font(.system(size: 13, weight: .bold).monospacedDigit()).foregroundStyle(.cyan)
                    HStack(spacing: 2) { compactKey("−10") { navigator.turnOBS(-10) }; compactKey("+10") { navigator.turnOBS(10) } }
                    HStack(spacing: 2) { compactKey("−1") { navigator.turnOBS(-1) }; compactKey("+1") { navigator.turnOBS(1) } }
                }
            } else if page == .home {
                HStack(spacing: 1) {
                    scrollKey("Up", "arrowtriangle.up.fill", enabled: homePane > 0) { homePane = 0 }
                    scrollKey("Down", "arrowtriangle.down.fill", enabled: homePane < 1) { homePane = 1 }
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
        case .smartGlideAlternates: return glide.candidates.count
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

    func frequency(_ name: String, _ value: String, _ station: String, _ color: Color,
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

    private var currentLocatorSlot: LocatorSlot? {
        switch page {
        case .defaultNav: return .nav
        case .map: return .map
        case .flightPlan: return .fpl
        case .vnav: return .vnav
        case .trafficPage: return .trfc
        case .terrainPage: return .terr
        case .weather: return .wx
        case .procedures: return .proc
        case .nearest, .nearestList: return .nrst
        default: return nil
        }
    }

    private func jumpToLocator(_ slot: LocatorSlot) {
        if page != slot.page {
            stack = [slot.page]
        }
    }

    /// 3-slot sliding window across the 9-slot GTN 650Xi Page Locator bar (NAV .. NRST).
    private var visibleLocatorSlots: [LocatorSlot] {
        let all = LocatorSlot.allCases
        let activeIdx = currentLocatorSlot?.rawValue ?? 1
        let start = min(max(activeIdx - 1, 0), all.count - 3)
        return Array(all[start..<(start + 3)])
    }

    private var knobIndicatorText: String {
        switch knobFocus {
        case .pageNav: return "PshCom"
        case .com: return "Com/PshNav"
        case .nav: return "Nav/PshPg"
        }
    }

    private var annunciators: some View {
        let isGPS = Int(values[.source] ?? 2) == 2
        let vlocLabel = unit == 2 ? "VLOC2" : "VLOC"
        let procBadge: (String, Color) = {
            if navigator.suspended { return ("SUSP", .yellow) }
            if navigator.isVectored { return ("vtf", magenta) }
            if navigator.guidance?.glide != nil { return ("GP", magenta) }
            return ("", magenta)
        }()
        return HStack(spacing: 1) {
            if !isLive {
                field("NO DATA", 104, .red)
            } else if navigator.isLoading {
                field("Loading", 104, .gray)
            } else if navigator.database.isEmpty {
                field("NO NAV DATA", 104, .red)
            } else if (values[.gpsFailure] ?? 0) >= 6 {
                field("LOI", 104, .yellow)
            } else if glide.isActive {
                field("GLIDE", 104, .yellow)
            } else {
                if let turn = navigator.guidance?.turn {
                    field(turn, 104, .white)
                } else if let top = navigator.vertical?.toTop, top < 60 {
                    field(String(format: "TOD %.0fs", top), 104, .white)
                } else {
                    field(navigator.unread ? "MSG" : "", 104, .yellow)
                }
            }
            if navigator.guidance?.lowAltitude == true {
                field("LOW ALT", 92, .yellow)
            } else {
                field(navigator.guidance?.phase ?? "", 92, .green)
            }
            field(procBadge.0, 56, procBadge.1)
            Button { navigator.toggleCDI(unit: unit) } label: {
                field(isGPS ? "GPS" : vlocLabel, 82, isGPS ? magenta : .green)
            }
            Button {
                if navigator.suspended { navigator.unsuspend() } else { navigator.toggleOBS() }
            } label: {
                field(navigator.suspended ? "UNSUSP" : "OBS", 82,
                      navigator.suspended ? .white : navigator.obsCourse != nil ? .green : .gray)
            }
            HStack(spacing: 1) {
                ForEach(visibleLocatorSlots, id: \.self) { slot in
                    locater(slot.label, selected: currentLocatorSlot == slot) {
                        jumpToLocator(slot)
                    }
                }
            }
            .frame(width: 158)
            .overlay(Rectangle().stroke(knobFocus == .pageNav ? Color.cyan : Color(white: 0.35),
                                        lineWidth: knobFocus == .pageNav ? 1.8 : 1))
            HStack(spacing: 3) {
                Image(systemName: knobFocus == .pageNav ? (page == .map ? "plus.magnifyingglass" : "arrow.up.arrow.down") : "dial.medium")
                    .font(.system(size: 11)).foregroundStyle(.cyan)
                Text(knobIndicatorText).font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.65)
            }
            .frame(width: 142, height: 24)
            .background(Color(white: 0.14))
        }
        .buttonStyle(.plain)
        .frame(height: 24)
    }

    func field(_ text: String, _ width: CGFloat, _ color: Color) -> some View {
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

    var title: String? {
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
        case .emergency: return "Emergency · Smart Glide"
        case .smartGlideAlternates: return "Smart Glide · Alternate Airport"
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

    var content: AnyView {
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
            let ownship: GeoPoint? = {
                guard isLive, let lat = values[.latitude], let lon = values[.longitude] else { return nil }
                return GeoPoint(lat: lat, lon: lon)
            }()
            return AnyView(ChartsView(airports: ident.isEmpty ? navigator.planAirports : [ident],
                                      preferredProcedure: navigator.loadedProcedureName,
                                      groundSpeed: values[.groundSpeed] ?? 0,
                                      ownship: ownship,
                                      trueHeading: values[.trueHeading] ?? values[.heading]))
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
        case .emergency: return AnyView(emergencyPage)
        case .smartGlideAlternates: return AnyView(smartGlideAlternatesPage)
        }
    }

    func degrees(_ value: Double) -> String { String(format: "%03.0f°", value) }

    // MARK: - Home (Authentic GTN 650Xi 4x2 Paginated Grid)

    private var homePage: some View {
        VStack(spacing: 6) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                if homePane == 0 {
                    icon("Map", "globe.americas.fill") { show(.map) }
                    icon("Traffic", "airplane.circle") { show(.trafficPage) }
                    icon("Terrain", "mountain.2.fill") { show(.terrainPage) }
                    icon("Weather", "cloud.bolt.rain.fill") { show(.weather) }
                    icon("Default NAV", "location.north.line.fill") { show(.defaultNav) }
                    icon("Flight Plan", "point.topleft.down.to.point.bottomright.curvepath") { show(.flightPlan) }
                    icon("PROC", "airplane.arrival") { show(.procedures) }
                    icon("Nearest", "location.circle") { show(.nearest) }
                } else {
                    icon("Emergency", "exclamationmark.triangle.fill", tint: glide.isActive ? .yellow : .red) {
                        show(.emergency)
                    }
                    icon("Waypoint Info", "info.circle") { show(.entry(.info)) }
                    icon("Charts", "doc.text") { show(.charts("")) }
                    icon("Checklists", "checklist") { show(.checklists) }
                    icon("Utilities", "briefcase.fill") { show(.utilities) }
                    icon("System", "gearshape.2.fill") { show(.system) }
                    icon("VNAV", "arrow.down.right.circle.fill") { show(.vnav) }
                    icon("Connext", "antenna.radiowaves.left.and.right") { show(.connextSetup) }
                }
            }
        }
    }

    private func icon(_ name: String, _ symbol: String, tint: Color = .cyan, _ action: (() -> Void)?) -> some View {
        Button { action?() } label: {
            tile(name) { Image(systemName: symbol).font(.system(size: 36)).foregroundStyle(tint) }
                .frame(height: 118)
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
        .opacity(action == nil ? 0.35 : 1)
    }

    func tile<Icon: View>(_ name: String, @ViewBuilder icon: () -> Icon) -> some View {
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

private struct GTNDialogsModifier: ViewModifier {
    @Binding var header: ProcedureKind?
    @Binding var airwayMenuName: String?
    @Binding var collapsedAirways: Set<String>
    let navigator: Navigator
    let airportIdent: (ProcedureKind) -> String
    let onViewCharts: (String) -> Void
    let onSelectProcedure: (ProcedureKind) -> Void

    func body(content: Content) -> some View {
        content
            .confirmationDialog(header.map { "\($0.rawValue) options" } ?? "",
                                isPresented: Binding(get: { header != nil }, set: { if !$0 { header = nil } }),
                                titleVisibility: .visible) {
                if let kind = header {
                    if kind == .approach, let start = navigator.approachStart {
                        Button("Activate Approach") { navigator.activateProcedure(at: start) }
                        Button("Activate Vectors to Final") { navigator.vectorsToFinal(from: start) }
                        Button("Activate Missed Approach") { navigator.activateMissed() }
                    }
                    Button("View Charts") { onViewCharts(airportIdent(kind)) }
                    Button("Select \(kind.rawValue)") { onSelectProcedure(kind) }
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
