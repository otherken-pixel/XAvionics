import SwiftUI

/// The Default Nav, map, VNAV, utilities and system pages.
extension GTNView {
    var mapPage: some View {
        MFDMap(navigator: navigator, computer: computer, values: values, isLive: isLive, data: map) {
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
                    key("CDI " + (values[.source] == 2 ? "GPS" : "VLOC")) {
                        set(.source, values[.source] == 2 ? 0 : 2)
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
        .font(.system(size: 19))
        .padding(.horizontal, 12)
    }

    // MARK: - VNAV

    var vnavPage: some View {
        let vertical = navigator.vertical
        return VStack(spacing: 8) {
            line("Target", vertical.map { "\(Int($0.altitude)) ft at \($0.ident)" } ?? "No altitude ahead")
            line("Distance", vertical.map { String(format: "%.1f nm", $0.distance) } ?? "___")
            line("Time to top of descent", vertical?.toTop.map { clock($0) } ?? "___")
            line("Vertical deviation", vertical?.deviation.map { String(format: "%+.0f ft", $0) } ?? "___")
            line("Vertical speed required", vertical.map { String(format: "%.0f fpm", $0.required) } ?? "___")
            line("On the set angle", vertical.map { String(format: "%.0f fpm", $0.target) } ?? "___")
            HStack(spacing: 6) {
                key("Angle −") { navigator.vnavAngle = max(navigator.vnavAngle - 0.5, 1.5) }
                Text(String(format: "-%.1f°", navigator.vnavAngle)).font(.system(size: 22).monospacedDigit())
                    .foregroundStyle(.cyan).frame(width: 80)
                key("Angle +") { navigator.vnavAngle = min(navigator.vnavAngle + 0.5, 6) }
            }
            HStack(spacing: 6) {
                key("VNAV Enable", lit: navigator.vnavOn) { navigator.vnavOn.toggle() }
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
            key("Mark Present Position", enabled: navigator.position != nil) { navigator.markPosition() }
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
        return VStack(spacing: 10) {
            line("Database cycle", cycle.isEmpty ? "Unknown" : cycle)
            line("Effective", dates?.effective.formatted(style) ?? "___")
            line("Expires", dates?.expires.formatted(style) ?? "___")
            if expired {
                Text("Database out of date: not for actual IFR navigation")
                    .font(.system(size: 17)).foregroundStyle(.yellow)
            }
            key("Instrument Self-Test") { show(.selfTest) }
        }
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
        // Cycle 2401 took effect on 25 January 2024.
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
        // Seconds until the climb or descent has to start.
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

    /// nil follows the aircraft.
    @State private var indicated: Double?
    @State private var heading: Double?

    var body: some View {
        let airspeed = indicated ?? (values[.airspeed] ?? 0).rounded()
        let nose = heading ?? (values[.heading] ?? 0).rounded()
        let altitude = values[.altitude] ?? 0
        let temperature = (values[.airTemp] ?? 15) + 273.15
        // Density ratio from pressure altitude and the outside temperature.
        let pressure = pow(1 - 6.8756e-6 * altitude, 5.2559)
        let density = pressure / (temperature / 288.15)
        let trueSpeed = airspeed / max(density, 0.3).squareRoot()
        let ground = values[.groundSpeed] ?? 0
        let track = values[.groundTrack] ?? nose
        // Wind is the ground vector less the air vector, named for where it comes from.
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
            Text(title).font(.system(size: 17)).lineLimit(1).minimumScaleFactor(0.5)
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
