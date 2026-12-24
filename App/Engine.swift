import SwiftUI

/// The engine computations that keep running whichever screen is up:
/// the fuel computer, Lean Assist peaks and how fast each cylinder is cooling.
@MainActor
final class EngineComputer: ObservableObject {
    enum LeanMode: String { case rop = "ROP LEAN", lop = "LOP LEAN", egt = "EGT LEAN" }

    static let cylinders = 6

    /// US gallons. Nil until the pilot enters it.
    @Published private(set) var remaining: Double?
    @Published private(set) var used = 0.0
    @Published var full: Double { didSet { UserDefaults.standard.set(full, forKey: "fuelFull") } }
    @Published var tabs: Double { didSet { UserDefaults.standard.set(tabs, forKey: "fuelTabs") } }

    @Published private(set) var leanMode: LeanMode?
    /// Cylinders in the order their EGT peaked, and the highest EGT (°F) of each.
    @Published private(set) var peaked: [Int] = []
    @Published private(set) var peaks = [Double](repeating: 0, count: cylinders)

    /// CHT change in °F a minute.
    @Published private(set) var rates = [Double](repeating: 0, count: cylinders)
    @Published private(set) var selected: Int?
    private var selectedAt = Date()

    private var last: Date?
    private var history: [(Date, [Double])] = []

    init() {
        let stored = UserDefaults.standard
        remaining = stored.object(forKey: "fuelRemaining") as? Double
        used = stored.double(forKey: "fuelUsed")
        // SR22 G1 POH defaults: 81 gal usable (40.5/side), tabs 56 gal.
        full = stored.object(forKey: "fuelFull") as? Double ?? 81
        tabs = stored.object(forKey: "fuelTabs") as? Double ?? 56
    }

    static func fahrenheit(_ celsius: Double) -> Double { celsius * 9 / 5 + 32 }

    static func oilTempF(_ values: [DataRef: Double]) -> Double? {
        values[.oilTemp].map(fahrenheit)
    }

    /// Avgas weighs about 2.72 kg a US gallon.
    static func gph(_ values: [DataRef: Double]) -> Double? {
        values[.fuelFlow].map { $0 * 3600 / 2.72 }
    }

    static func cht(_ values: [DataRef: Double]) -> [Double?] {
        [DataRef.cht1, .cht2, .cht3, .cht4, .cht5, .cht6].map { values[$0].map(fahrenheit) }
    }

    static func egt(_ values: [DataRef: Double]) -> [Double?] {
        [DataRef.egt1, .egt2, .egt3, .egt4, .egt5, .egt6].map { values[$0].map(fahrenheit) }
    }

    /// A new EST Fuel Remaining starts the count again.
    func setRemaining(_ gallons: Double) {
        remaining = gallons
        used = 0
        save()
    }

    private func save() {
        UserDefaults.standard.set(remaining, forKey: "fuelRemaining")
        UserDefaults.standard.set(used, forKey: "fuelUsed")
    }

    func lean(_ mode: LeanMode?) {
        leanMode = mode
        peaked = []
        peaks = [Double](repeating: 0, count: Self.cylinders)
    }

    func select(_ cylinder: Int) {
        selected = cylinder
        selectedAt = Date()
    }

    /// Called once a second. Nil values mean X-Plane is not talking.
    func update(_ values: [DataRef: Double]?) {
        let now = Date()
        // A long gap means the app was asleep; that time is not counted.
        let elapsed = min(last.map { now.timeIntervalSince($0) } ?? 0, 5)
        last = now
        if selected != nil && now.timeIntervalSince(selectedAt) > 10 { selected = nil }
        guard let values else {
            history = []
            return
        }
        if let flow = Self.gph(values), flow > 0 {
            let burned = flow * elapsed / 3600
            used += burned
            if let left = remaining { remaining = max(left - burned, 0) }
            save()
        }

        let cht = Self.cht(values).map { $0 ?? 0 }
        history.append((now, cht))
        history.removeAll { now.timeIntervalSince($0.0) > 15 }
        if let first = history.first {
            let span = now.timeIntervalSince(first.0)
            if span > 8 {
                rates = cht.indices.map { (cht[$0] - first.1[$0]) / span * 60 }
            }
        }

        if leanMode != nil {
            for (index, temperature) in Self.egt(values).enumerated() {
                guard let temperature else { continue }
                if peaked.contains(index) { continue }
                if temperature > peaks[index] {
                    peaks[index] = temperature
                } else if peaks[index] - temperature >= 6 {
                    peaked.append(index)   // a peak counts once 6° past it
                }
            }
        }
    }
}

/// A bar gauge: amber from `caution`, red from `limit`.
struct GaugeBar: View {
    let name: String
    let value: Double?
    var format = "%.0f"
    let range: ClosedRange<Double>
    var caution = Double.infinity
    var limit = Double.infinity

    var body: some View {
        let fraction = value.map { min(max(($0 - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1) } ?? 0
        let now = value ?? 0
        let color: Color = now >= limit ? .red : now >= caution ? .orange : .green
        VStack(spacing: 2) {
            HStack {
                Text(name).font(.caption2).foregroundStyle(.gray)
                Spacer()
                Text(value.map { String(format: format, $0) } ?? "---")
                    .font(.callout.monospacedDigit()).foregroundStyle(now >= caution ? color : .white)
            }
            GeometryReader { space in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(white: 0.25))
                    Capsule().fill(color).frame(width: space.size.width * fraction)
                }
            }
            .frame(height: 5)
        }
    }
}

/// A round "sunrise" gauge, as for RPM, manifold pressure and fuel flow.
struct RoundGauge: View {
    let name: String
    let value: Double?
    var format = "%.0f"
    let range: ClosedRange<Double>
    var limit = Double.infinity

    var body: some View {
        let fraction = value.map { min(max(($0 - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1) } ?? 0
        let over = (value ?? 0) >= limit
        ZStack {
            Circle().trim(from: 0, to: 0.75).stroke(Color(white: 0.25), lineWidth: 8)
                .rotationEffect(.degrees(135))
            Circle().trim(from: 0, to: 0.75 * fraction).stroke(over ? .red : .green, lineWidth: 8)
                .rotationEffect(.degrees(135))
            VStack(spacing: 0) {
                Text(value.map { String(format: format, $0) } ?? "---").font(.title2.monospacedDigit())
                    .foregroundStyle(over ? .red : .white)
                Text(name).font(.caption).foregroundStyle(.gray)
            }
        }
        .padding(4)
        .aspectRatio(1, contentMode: .fit)
    }
}

/// The MFD's Engine page: gauges, the cylinder graph, fuel computer, Lean and Menu keys.
struct EnginePage: View {
    @ObservedObject var computer: EngineComputer
    @ObservedObject var navigator: Navigator
    let values: [DataRef: Double]
    let isLive: Bool

    private enum Flyout { case none, menu, lean, advisories }
    private enum Entry { case remaining, full, tabs }
    @State private var flyout = Flyout.none
    @State private var entry: Entry?
    @State private var typed = ""

    private func value(_ ref: DataRef) -> Double? { isLive ? values[ref] : nil }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack(spacing: 14) {
                    RoundGauge(name: "RPM", value: value(.rpm), range: 0...3000, limit: 2710)
                    RoundGauge(name: "MAN IN", value: value(.manifold), format: "%.1f", range: 10...31)
                    RoundGauge(name: "FFLOW GPH", value: isLive ? EngineComputer.gph(values) : nil,
                               format: "%.1f", range: 0...30)
                }
                .frame(maxHeight: 170)
                cylinderGraph
                HStack(alignment: .top, spacing: 24) {
                    engineData
                    fuelData
                }
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    if computer.leanMode == nil {
                        key("Lean") { flyout = flyout == .lean ? .none : .lean }
                        key("Menu") { flyout = flyout == .menu ? .none : .menu }
                    } else {
                        // The engine menu is hidden while leaning; Garmin EIS provides Reset Peak & Monitor.
                        key("Reset Peak") { computer.lean(computer.leanMode) }
                        key("Monitor", lit: true) {
                            computer.lean(nil)
                            flyout = .none
                        }
                    }
                }
            }
            .padding(12)
            if flyout != .none { panel }
        }
        .overlay { if entry != nil { keypad } }
    }

    // MARK: - Cylinders

    private var cylinderGraph: some View {
        let cht = isLive ? EngineComputer.cht(values) : Array(repeating: nil, count: 6)
        let egt = isLive ? EngineComputer.egt(values) : Array(repeating: nil, count: 6)
        let hottestCHT = cht.indices.max { (cht[$0] ?? 0) < (cht[$1] ?? 0) } ?? 0
        let hottestEGT = egt.indices.max { (egt[$0] ?? 0) < (egt[$1] ?? 0) } ?? 0
        let shownCHT = computer.selected ?? hottestCHT, shownEGT = computer.selected ?? hottestEGT

        let egtVals = egt.compactMap { $0 }
        let egtSpread: Double? = (egtVals.count >= 2) ? ((egtVals.max() ?? 0) - (egtVals.min() ?? 0)) : nil

        return VStack(spacing: 4) {
            HStack {
                Text("EGT °F  \(egt[shownEGT].map { String(format: "%.0f", $0) } ?? "---")  #\(shownEGT + 1)")
                if let spread = egtSpread {
                    Text(String(format: "Δ%.0f", spread)).font(.subheadline.monospacedDigit()).foregroundStyle(.gray)
                }
                Spacer()
                if let text = leanText(egt) { Text(text).foregroundStyle(.cyan).bold() }
                Spacer()
                Text("CHT °F  \(cht[shownCHT].map { String(format: "%.0f", $0) } ?? "---")  #\(shownCHT + 1)")
            }
            .font(.headline.monospacedDigit())
            HStack(alignment: .bottom, spacing: 16) {
                ForEach(0..<EngineComputer.cylinders, id: \.self) { index in
                    let isFirstPeak = computer.peaked.first == index
                    let color: Color = isFirstPeak ? Color(red: 1, green: 0.24, blue: 0.94)
                        : computer.selected == index ? .cyan
                        : hottestCHT == index && isLive ? .orange : .white
                    VStack(spacing: 2) {
                        if computer.leanMode != nil, computer.peaked.contains(index), let nowEgt = egt[index] {
                            let diff = nowEgt - computer.peaks[index]
                            Text(String(format: "%+.0f", diff))
                                .font(.system(size: 11, weight: .bold).monospacedDigit())
                                .foregroundStyle(isFirstPeak ? Color(red: 1, green: 0.24, blue: 0.94) : .cyan)
                                .frame(height: 14)
                        } else {
                            Text(arrows(index)).font(.caption.bold()).foregroundStyle(.cyan).frame(height: 14)
                        }
                        GeometryReader { space in
                            HStack(alignment: .bottom, spacing: 3) {
                                bar(egt[index], 800...1700, space.size.height,
                                    isFirstPeak ? Color(red: 1, green: 0.24, blue: 0.94)
                                    : computer.peaked.contains(index) ? .cyan : Color(white: 0.55))
                                bar(cht[index], 100...500, space.size.height,
                                    (cht[index] ?? 0) >= 460 ? .red : (cht[index] ?? 0) >= 420 ? .orange : .green)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        }
                        Text(isFirstPeak ? "\(index + 1)★" : "\(index + 1)").font(.headline).foregroundStyle(color)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { computer.select(index) }
                }
            }
            .frame(minHeight: 150, maxHeight: 260)
            .padding(8)
            .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func bar(_ value: Double?, _ range: ClosedRange<Double>, _ height: CGFloat, _ color: Color) -> some View {
        let fraction = value.map { min(max(($0 - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1) } ?? 0
        return Rectangle().fill(color).frame(width: 14, height: max(height * fraction, 2))
    }

    /// One arrow when a head cools faster than 30° a minute, two faster than 60°.
    private func arrows(_ index: Int) -> String {
        let rate = computer.rates[index]
        return rate < -60 ? "⇊" : rate < -30 ? "↓" : ""
    }

    /// In Lean Assist: how far the cylinder that counts is from its peak.
    /// Rich of peak that is the first to peak; lean of peak, the last.
    private func leanText(_ egt: [Double?]) -> String? {
        guard let mode = computer.leanMode else { return nil }
        let index: Int?
        switch mode {
        case .rop: index = computer.peaked.first
        case .lop: index = computer.peaked.count == EngineComputer.cylinders ? computer.peaked.last : nil
        case .egt:
            let target = computer.selected ?? (egt.indices.max { (egt[$0] ?? 0) < (egt[$1] ?? 0) } ?? 0)
            if let now = egt[target] {
                return String(format: "EGT LEAN  #%d  %.0f°F", target + 1, now)
            }
            return "EGT LEAN"
        }
        guard let index, let now = egt[index] else {
            return "\(mode.rawValue): \(computer.peaked.count) of 6 peaked"
        }
        return String(format: "%@  PEAK #%d  Δ %+.0f°F", mode.rawValue, index + 1, now - computer.peaks[index])
    }

    // MARK: - Data blocks

    private var engineData: some View {
        VStack(spacing: 8) {
            GaugeBar(name: "OIL °F", value: isLive ? EngineComputer.oilTempF(values) : nil, range: 0...250, caution: 220, limit: 240)
            GaugeBar(name: "OIL PSI", value: value(.oilPressure), range: 0...100)
            GaugeBar(name: "ALT 1 AMPS", value: value(.amps1), range: 0...60, limit: 60)
            GaugeBar(name: "ALT 2 AMPS", value: value(.amps2), range: 0...20, limit: 20)
            GaugeBar(name: "BAT AMPS", value: value(.batteryAmps), range: -60...60)
            GaugeBar(name: "BUS VOLTS", value: value(.volts), format: "%.1f", range: 0...32, limit: 30)
        }
    }

    private var fuelData: some View {
        // Range and endurance are worked out only with an active flight plan.
        let flow = isLive ? EngineComputer.gph(values) : nil
        let speed = values[.groundSpeed] ?? 0
        let remaining = computer.remaining
        let active = navigator.target != nil && isLive
        var hours: Double?
        if active, let remaining, let flow, flow > 0.5 { hours = remaining / flow }
        var atDestination: Double?
        if let remaining, let flow, let distance = distanceToDestination, speed > 30 {
            atDestination = remaining - flow * distance / speed
        }

        return VStack(spacing: 6) {
            GaugeBar(name: "FUEL L GAL", value: value(.fuelLeft).map { $0 / 2.72 }, format: "%.1f", range: 0...40.5)
            GaugeBar(name: "FUEL R GAL", value: value(.fuelRight).map { $0 / 2.72 }, format: "%.1f", range: 0...40.5)
            row("EST Fuel Remaining", remaining.map { String(format: "%.1f gal", $0) })
            row("Fuel Used", String(format: "%.1f gal", computer.used))
            row("Endurance", hours.map(clock))
            row("Range", hours.map { String(format: "%.0f nm", $0 * speed) })
            row("Efficiency", active && speed > 30 && (flow ?? 0) > 0.5
                ? String(format: "%.1f nm/gal", speed / flow!) : nil)
            row("Fuel at DEST", atDestination.map { String(format: "%.1f gal", $0) })
            row("Endurance at DEST", atDestination.flatMap { left in
                flow.flatMap { $0 > 0.5 ? clock(max(left, 0) / $0) : nil }
            })
            row("Hobbs", value(.hobbs).map { String(format: "%.1f h", $0 / 3600) })
        }
    }

    private var distanceToDestination: Double? {
        let plan = navigator.plan
        guard navigator.offPlan == nil, let active = navigator.active, plan.indices.contains(active),
              var total = navigator.guidance?.distance else { return navigator.guidance?.distance }
        for index in plan.indices where index > active && plan[index].leg?.missed != true {
            total += plan[index - 1].point.distance(to: plan[index].point)
        }
        return total
    }

    private func clock(_ hours: Double) -> String {
        let minutes = Int(hours * 60)
        return String(format: "%02d+%02d", minutes / 60, minutes % 60)
    }

    private func row(_ name: String, _ value: String?) -> some View {
        HStack {
            Text(name).font(.subheadline).foregroundStyle(.gray).lineLimit(1)
            Spacer()
            Text(value ?? "---").font(.callout.monospacedDigit())
        }
    }

    // MARK: - Menus

    private var panel: some View {
        ScrollView {
            VStack(spacing: 8) {
                switch flyout {
                case .lean:
                    Text("Lean Mode").font(.headline)
                    ForEach([EngineComputer.LeanMode.rop, .lop, .egt], id: \.self) { mode in
                        key(mode.rawValue) {
                            computer.lean(mode)
                            flyout = .none
                        }
                    }
                case .advisories:
                    Text("Engine Advisories").font(.headline)
                    if advisories.isEmpty { Text("None").foregroundStyle(.gray) }
                    ForEach(advisories, id: \.self) { Text($0).foregroundStyle(.yellow) }
                    key("Back") { flyout = .menu }
                default:
                    Text("Engine Menu").font(.headline)
                    key("EST Fuel Remaining") { open(.remaining) }
                    key("Calibrate FFLOW", enabled: false) {}
                    key("Set Full/Tabs") { open(.full) }
                    key("Engine Advisories") { flyout = .advisories }
                    key("Lean Mode") { flyout = .lean }
                }
            }
            .padding(8)
        }
        .frame(width: 220)
        .background(Color(white: 0.08))
    }

    /// The limits used here are for practice; the airplane's POH governs.
    private var advisories: [String] {
        guard isLive else { return [] }
        var list: [String] = []
        if EngineComputer.cht(values).contains(where: { ($0 ?? 0) >= 460 }) { list.append("High CHT") }
        if computer.rates.contains(where: { $0 < -60 }) { list.append("CHT Cooling Rate") }
        if (EngineComputer.oilTempF(values) ?? 0) >= 240 { list.append("High Oil Temperature") }
        if (values[.rpm] ?? 0) > 800, let psi = values[.oilPressure], psi < 30 { list.append("Low Oil Pressure") }
        if let volts = values[.volts] {
            if volts >= 30 { list.append("High Bus Voltage") }
            if volts < 24.5 { list.append("Low Bus Voltage") }
        }
        if let remaining = computer.remaining, let flow = EngineComputer.gph(values), flow > 0.5 {
            if remaining / flow < 0.75 { list.append("Low Endurance") }
            if remaining < 10 { list.append("Low Estimated Fuel Remaining") }
        }
        return list
    }

    // MARK: - Fuel keypad

    private func open(_ what: Entry) {
        entry = what
        typed = ""
        flyout = .none
    }

    private var keypad: some View {
        let title = entry == .remaining ? "EST Fuel Remaining" : entry == .full ? "Fuel Full Capacity" : "Fuel Tab Capacity"
        let current = entry == .remaining ? computer.remaining : entry == .full ? computer.full : computer.tabs
        return VStack(spacing: 8) {
            Text(title).font(.headline)
            Text(typed.isEmpty ? current.map { String(format: "%.1f", $0) } ?? "___" : typed)
                .font(.largeTitle.monospacedDigit()).foregroundStyle(.cyan)
            ForEach(["123", "456", "789", ".0⌫"], id: \.self) { line in
                HStack(spacing: 8) {
                    ForEach(line.map { String($0) }, id: \.self) { digit in
                        key(digit) {
                            if digit == "⌫" { typed = String(typed.dropLast()) }
                            else if typed.count < 5 && !(digit == "." && typed.contains(".")) { typed += digit }
                        }
                    }
                }
            }
            if entry == .remaining {
                HStack(spacing: 8) {
                    key("Full") { typed = String(format: "%g", computer.full) }
                    key("Tab") { typed = String(format: "%g", computer.tabs) }
                    key("Set Full/Tabs") { open(.full) }
                }
            } else {
                HStack(spacing: 8) {
                    key("Full", lit: entry == .full) { open(.full) }
                    key("Tab", lit: entry == .tabs) { open(.tabs) }
                }
            }
            HStack(spacing: 8) {
                key("Cancel") { entry = nil }
                key("Enter", enabled: Double(typed) != nil) {
                    guard let gallons = Double(typed) else { return }
                    switch entry {
                    case .full: computer.full = gallons
                    case .tabs: computer.tabs = gallons
                    default: computer.setRemaining(gallons)
                    }
                    entry = nil
                }
            }
        }
        .padding(16)
        .frame(width: 380)
        .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 12))
    }

    private func key(_ title: String, lit: Bool = false, enabled: Bool = true,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .bottom) {
                    if lit { Capsule().fill(.green).frame(height: 4).padding(.horizontal, 14).padding(.bottom, 3) }
                }
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }
}
