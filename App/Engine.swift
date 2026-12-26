import SwiftUI

/// The engine computations that keep running whichever screen is up:
/// the fuel computer, Lean Assist peaks and how fast each cylinder is cooling.
@MainActor
final class EngineComputer: ObservableObject {
    enum LeanMode: String { case rop = "ROP LEAN", lop = "LOP LEAN", egt = "EGT LEAN" }
    enum OilTempSourceUnit: String, CaseIterable {
        case auto = "Auto (SR22 °F / Others °C)"
        case fahrenheit = "Direct °F (X-Plane SR22)"
        case celsius = "Convert °C → °F"
    }

    /// Dynamic cylinder count from the active `AircraftProfile`.
    static var cylinders: Int { AircraftProfile.current.cylinders }
    var cylinders: Int { AircraftProfile.current.cylinders }

    /// X-Plane 12 100LL Avgas density (~5.87 lb/gal = 2.662 kg/US gal).
    static let avgasKgPerGallon = 2.662

    /// US gallons. Nil until the pilot enters it.
    @Published private(set) var remaining: Double?
    @Published private(set) var used = 0.0
    @Published var full: Double { didSet { UserDefaults.standard.set(full, forKey: SettingKey.fuelFull) } }
    @Published var tabs: Double { didSet { UserDefaults.standard.set(tabs, forKey: SettingKey.fuelTabs) } }

    @Published private(set) var leanMode: LeanMode?
    /// Cylinders in the order their EGT peaked, and the highest EGT (°F) of each.
    @Published private(set) var peaked: [Int] = []
    @Published private(set) var peaks = [Double](repeating: 0, count: AircraftProfile.current.cylinders)
    /// 3-second reverse-video "PEAK XXXX" flash when a target peak is detected (Pilot's Guide §8.5.2 p. 8-16).
    @Published private(set) var recentPeakBanner: (cylinder: Int, temp: Double, at: Date)? = nil

    /// CHT change in °F a minute.
    @Published private(set) var rates = [Double](repeating: 0, count: AircraftProfile.current.cylinders)
    @Published private(set) var selected: Int?
    private var selectedAt = Date()

    private var last: Date?
    private var lastSavedAt = Date.distantPast
    private var history: [(Date, [Double])] = []
    private nonisolated(unsafe) var profileObserver: NSObjectProtocol?

    init() {
        let stored = UserDefaults.standard
        let profile = AircraftProfile.current
        remaining = stored.object(forKey: "fuelRemaining") as? Double
        used = stored.double(forKey: "fuelUsed")
        full = stored.object(forKey: SettingKey.fuelFull) as? Double ?? profile.fuelFullGal
        tabs = stored.object(forKey: SettingKey.fuelTabs) as? Double ?? profile.fuelTabsGal

        profileObserver = NotificationCenter.default.addObserver(
            forName: .aircraftProfileDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncWithCurrentProfile()
            }
        }
    }

    deinit {
        if let observer = profileObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func syncWithCurrentProfile() {
        let profile = AircraftProfile.current
        if full != profile.fuelFullGal { full = profile.fuelFullGal }
        if tabs != profile.fuelTabsGal { tabs = profile.fuelTabsGal }
        ensureCylinderArrays(count: profile.cylinders)
    }

    private func ensureCylinderArrays(count: Int) {
        if peaks.count != count {
            peaks = [Double](repeating: 0, count: count)
            peaked.removeAll { $0 >= count }
        }
        if rates.count != count {
            rates = [Double](repeating: 0, count: count)
            history = []
        }
        if let sel = selected, sel >= count {
            selected = nil
        }
    }

    static func fahrenheit(_ celsius: Double) -> Double { celsius * 9 / 5 + 32 }

    /// Converts X-Plane's `oil_temperature_deg_C[0]` into °F.
    /// X-Plane's Cirrus SR22 (and some GA aircraft) report oil temperature directly in °F on that dataref,
    /// whereas Offline Bench Mode outputs °C.
    static func oilTempF(_ values: [DataRef: Double], isBench: Bool = UserDefaults.standard.bool(forKey: SettingKey.bench)) -> Double? {
        guard let raw = values[.oilTemp] else { return nil }
        let modeRaw = UserDefaults.standard.string(forKey: SettingKey.oilTempSourceUnit) ?? OilTempSourceUnit.auto.rawValue
        let mode = OilTempSourceUnit(rawValue: modeRaw) ?? .auto
        switch mode {
        case .fahrenheit:
            return raw
        case .celsius:
            return fahrenheit(raw)
        case .auto:
            if isBench { return fahrenheit(raw) }
            if raw > 118 || AircraftProfile.current.id.hasPrefix("sr22") {
                return raw
            }
            return fahrenheit(raw)
        }
    }

    /// Fuel flow in US gallons/hour using the active aircraft's fuel density (100LL Avgas or Jet-A).
    static func gph(_ values: [DataRef: Double]) -> Double? {
        let density = AircraftProfile.current.fuelKgPerGal
        return values[.fuelFlow].map { $0 * 3600 / density }
    }

    static func tankGallons(_ kg: Double) -> Double {
        kg / AircraftProfile.current.fuelKgPerGal
    }

    static func cht(_ values: [DataRef: Double]) -> [Double?] {
        [DataRef.cht1, .cht2, .cht3, .cht4, .cht5, .cht6]
            .prefix(cylinders)
            .map { values[$0].map(fahrenheit) }
    }

    static func egt(_ values: [DataRef: Double]) -> [Double?] {
        [DataRef.egt1, .egt2, .egt3, .egt4, .egt5, .egt6]
            .prefix(cylinders)
            .map { values[$0].map(fahrenheit) }
    }

    /// A new EST Fuel Remaining starts the count again.
    func setRemaining(_ gallons: Double) {
        remaining = gallons
        used = 0
        save()
    }

    private func save() {
        lastSavedAt = Date()
        UserDefaults.standard.set(remaining, forKey: "fuelRemaining")
        UserDefaults.standard.set(used, forKey: "fuelUsed")
    }

    func lean(_ mode: LeanMode?) {
        leanMode = mode
        peaked = []
        peaks = [Double](repeating: 0, count: cylinders)
        recentPeakBanner = nil
    }

    func select(_ cylinder: Int) {
        selected = cylinder
        selectedAt = Date()
    }

    /// Called once a second. Nil values mean X-Plane is not talking.
    func update(_ values: [DataRef: Double]?) {
        let now = Date()
        let cylCount = cylinders
        ensureCylinderArrays(count: cylCount)
        // A long gap means the app was asleep; that time is not counted.
        let elapsed = min(last.map { now.timeIntervalSince($0) } ?? 0, 5)
        last = now
        if selected != nil && now.timeIntervalSince(selectedAt) > 10 { selected = nil }
        guard let values else {
            history = []
            return
        }
        var fuelChanged = false
        if remaining == nil, let l = values[.fuelLeft], let r = values[.fuelRight], (l + r) > 0.1 {
            remaining = Self.tankGallons(l + r)
            save()
        }
        if let flow = Self.gph(values), flow > 0, elapsed > 0 {
            let burned = flow * elapsed / 3600
            if burned > 0 {
                used += burned
                if let left = remaining {
                    let next = max(left - burned, 0)
                    if next != left { remaining = next }
                }
                fuelChanged = true
            }
        }
        if fuelChanged && now.timeIntervalSince(lastSavedAt) >= 12.0 {
            save()
        }

        let cht = Self.cht(values).map { $0 ?? 0 }
        history.append((now, cht))
        history.removeAll { now.timeIntervalSince($0.0) > 15 }
        if let first = history.first, first.1.count == cht.count {
            let span = now.timeIntervalSince(first.0)
            if span > 8 {
                let newRates = cht.indices.map { (cht[$0] - first.1[$0]) / span * 60 }
                if newRates.count != rates.count || zip(rates, newRates).contains(where: { abs($0 - $1) >= 0.5 }) {
                    rates = newRates
                }
            }
        }

        if let mode = leanMode {
            updateLeanPeaks(egt: Self.egt(values), mode: mode, now: now)
        }
    }

    /// Pilot's Guide §8.5.2 (p. 8-16): Detects peak once EGT drops >= 6°F, AND keeps updating
    /// `peaks[index]` if EGT later rises above the previously recorded peak!
    func updateLeanPeaks(egt: [Double?], mode: LeanMode, now: Date = Date()) {
        let cylCount = cylinders
        ensureCylinderArrays(count: cylCount)
        for (index, temperature) in egt.prefix(cylCount).enumerated() {
            guard let temperature else { continue }
            if temperature > peaks[index] {
                peaks[index] = temperature
            } else if !peaked.contains(index), peaks[index] - temperature >= 6 {
                peaked.append(index)
                let isTargetPeak = (mode == .rop && peaked.count == 1)
                    || (mode == .lop && peaked.count == cylCount)
                    || (mode == .egt)
                if isTargetPeak {
                    recentPeakBanner = (index, peaks[index], now)
                }
            }
        }
        if let banner = recentPeakBanner, now.timeIntervalSince(banner.at) > 3.0 {
            recentPeakBanner = nil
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

/// Authentic G500 TXi "Sunrise" arc gauge with green/amber/red range bands & radial pointer needle (Pilot's Guide §8.4).
struct RoundGauge: View {
    let name: String
    let value: Double?
    var format = "%.0f"
    let range: ClosedRange<Double>
    var caution: Double? = nil
    var limit = Double.infinity

    private func frac(_ v: Double) -> Double {
        min(max((v - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
    }

    var body: some View {
        let fraction = value.map(frac) ?? 0
        let now = value ?? 0
        let over = now >= limit
        let inCaution = caution.map { now >= $0 } ?? false
        let limitFrac = CGFloat(limit.isFinite ? frac(limit) : 1.0)
        let cautionFrac = CGFloat(caution.map(frac) ?? Double(limitFrac))
        let valueColor: Color = over ? .red : inCaution ? .yellow : .white
        let angleRad = (135.0 + 270.0 * fraction) * .pi / 180.0
        let cosA = CGFloat(cos(angleRad))
        let sinA = CGFloat(sin(angleRad))

        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let cx = geo.size.width * 0.5
            let cy = geo.size.height * 0.5
            let r = side * 0.42
            let p1 = CGPoint(x: cx + cosA * r * 0.45, y: cy + sinA * r * 0.45)
            let p2 = CGPoint(x: cx + cosA * r * 1.08, y: cy + sinA * r * 1.08)

            ZStack {
                Circle().trim(from: 0, to: 0.75)
                    .stroke(Color(white: 0.22), lineWidth: 8)
                    .rotationEffect(.degrees(135))
                Circle().trim(from: 0, to: 0.75 * cautionFrac)
                    .stroke(Color(red: 0.16, green: 0.78, blue: 0.36), lineWidth: 6)
                    .rotationEffect(.degrees(135))
                if cautionFrac < limitFrac {
                    Circle().trim(from: 0.75 * cautionFrac, to: 0.75 * limitFrac)
                        .stroke(Color.yellow, lineWidth: 6)
                        .rotationEffect(.degrees(135))
                }
                if limitFrac < 1.0 {
                    Circle().trim(from: 0.75 * limitFrac, to: 0.75)
                        .stroke(Color.red, lineWidth: 7)
                        .rotationEffect(.degrees(135))
                }
                if value != nil {
                    Path { p in
                        p.move(to: p1)
                        p.addLine(to: p2)
                    }
                    .stroke(over ? Color.red : Color.white, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                }
                VStack(spacing: 0) {
                    Text(value.map { String(format: format, $0) } ?? "---")
                        .font(.title2.bold().monospacedDigit())
                        .foregroundStyle(valueColor)
                    Text(name).font(.caption).foregroundStyle(.gray)
                }
            }
            .padding(6)
        }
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
            VStack(spacing: 8) {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 10) {
                        let profile = AircraftProfile.current
                        HStack(spacing: 14) {
                            RoundGauge(name: "RPM", value: value(.rpm),
                                       range: 0...max(3000, profile.maxRPM + 300),
                                       caution: profile.cautionRPM, limit: profile.maxRPM)
                            RoundGauge(name: "MAN IN", value: value(.manifold), format: "%.1f",
                                       range: 10...max(31, profile.maxMAP + 2),
                                       caution: profile.maxMAP - 0.9, limit: profile.maxMAP)
                            RoundGauge(name: "FFLOW GPH", value: isLive ? EngineComputer.gph(values) : nil,
                                       format: "%.1f", range: 0...max(16, profile.maxFuelFlow + 4),
                                       caution: profile.maxFuelFlow * 0.85, limit: profile.maxFuelFlow)
                        }
                        .frame(height: 136)
                        cylinderGraph
                        HStack(alignment: .top, spacing: 24) {
                            engineData
                            fuelData
                        }
                    }
                    .padding(.bottom, 4)
                }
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
            .padding(10)
            if flyout != .none { panel }
        }
        .overlay { if entry != nil { keypad } }
    }

    // MARK: - Authentic G500 TXi Stacked EGT-over-CHT Cylinder Graph with Peak Saddles (Pilot's Guide §8.5 p. 8-16)

    private var cylinderGraph: some View {
        let profile = AircraftProfile.current
        let cylCount = profile.cylinders
        let cht = isLive ? EngineComputer.cht(values) : Array(repeating: nil, count: cylCount)
        let egt = isLive ? EngineComputer.egt(values) : Array(repeating: nil, count: cylCount)
        let hottestCHT = cht.indices.max { (cht[$0] ?? 0) < (cht[$1] ?? 0) } ?? 0
        let hottestEGT = egt.indices.max { (egt[$0] ?? 0) < (egt[$1] ?? 0) } ?? 0
        let selectedIdx = computer.selected.flatMap { $0 < cylCount ? $0 : nil }
        let shownCHT = selectedIdx ?? hottestCHT, shownEGT = selectedIdx ?? hottestEGT
        let egtVals = egt.compactMap { $0 }
        let egtSpread: Double? = (egtVals.count >= 2) ? ((egtVals.max() ?? 0) - (egtVals.min() ?? 0)) : nil
        let targetPeakCyl: Int? = {
            switch computer.leanMode {
            case .rop: return computer.peaked.first
            case .lop: return computer.peaked.count == cylCount ? computer.peaked.last : nil
            case .egt: return computer.peaked.first
            case nil: return nil
            }
        }()
        let egtRange: ClosedRange<Double> = 900...1700
        let chtRange: ClosedRange<Double> = 100...max(500, profile.redlineCHT + 40)

        return VStack(spacing: 4) {
            HStack {
                if let banner = computer.recentPeakBanner {
                    Text(String(format: "PEAK  %.0f°F  #%d", banner.temp, banner.cylinder + 1))
                        .font(.headline.bold().monospacedDigit())
                        .foregroundStyle(.black)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 4))
                } else {
                    Text("EGT #\(shownEGT + 1)  \(egt[shownEGT].map { String(format: "%.0f°F", $0) } ?? "---")")
                    if let spread = egtSpread {
                        Text(String(format: "Δ%.0f", spread)).font(.subheadline.monospacedDigit()).foregroundStyle(.gray)
                    }
                }
                Spacer()
                if let text = leanText(egt) { Text(text).foregroundStyle(.cyan).bold() }
                Spacer()
                Text("CHT #\(shownCHT + 1)  \(cht[shownCHT].map { String(format: "%.0f°F", $0) } ?? "---")")
                    .foregroundStyle((cht[shownCHT] ?? 0) >= profile.redlineCHT ? .red
                                     : (cht[shownCHT] ?? 0) >= profile.cautionCHT ? .orange : .white)
            }
            .font(.subheadline.bold().monospacedDigit())

            VStack(spacing: 3) {
                // Upper pane: EGT bars + horizontal gridlines + Peak EGT Saddles
                HStack(alignment: .bottom, spacing: 10) {
                    VStack {
                        Text("1600").font(.system(size: 9).monospacedDigit()).foregroundStyle(.gray)
                        Spacer()
                        Text("1300").font(.system(size: 9).monospacedDigit()).foregroundStyle(.gray)
                        Spacer()
                        Text("EGT").font(.system(size: 9, weight: .bold)).foregroundStyle(.gray)
                    }
                    .frame(width: 28)

                    ForEach(0..<cylCount, id: \.self) { index in
                        let isPeaked = computer.peaked.contains(index)
                        let isTarget = targetPeakCyl == index
                        let barColor: Color = isTarget ? .white : isPeaked ? Color(red: 0.78, green: 0.65, blue: 1.0) : Color(white: 0.72)
                        let saddleColor: Color = isTarget ? .white : Color(red: 0.85, green: 0.45, blue: 1.0)
                        let peakVal = index < computer.peaks.count ? computer.peaks[index] : 0
                        GeometryReader { space in
                            let h = space.size.height
                            let valFrac = egt[index].map { min(max(($0 - egtRange.lowerBound) / (egtRange.upperBound - egtRange.lowerBound), 0), 1) } ?? 0
                            let peakFrac = min(max((peakVal - egtRange.lowerBound) / (egtRange.upperBound - egtRange.lowerBound), 0), 1)
                            ZStack(alignment: .bottom) {
                                // Reference gridlines
                                VStack {
                                    Rectangle().fill(Color(white: 0.22)).frame(height: 0.5)
                                    Spacer()
                                    Rectangle().fill(Color(white: 0.22)).frame(height: 0.5)
                                    Spacer()
                                }
                                Rectangle().fill(barColor)
                                    .frame(width: 22, height: max(2, h * valFrac))
                                // Horizontal Peak-EGT Saddle (Pilot's Guide §8.5.2 p. 8-16)
                                if computer.leanMode != nil && isPeaked && peakVal > egtRange.lowerBound {
                                    Rectangle().fill(saddleColor)
                                        .frame(width: 28, height: 3)
                                        .offset(y: -max(4, h * peakFrac - 1.5))
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { if computer.leanMode == nil { computer.select(index) } }
                    }
                }
                .frame(minHeight: 74, maxHeight: 112)

                // Middle divider: Cylinder numbers (and peak delta when leaning)
                HStack(spacing: 10) {
                    Text("°F").font(.system(size: 10, weight: .bold)).foregroundStyle(.gray).frame(width: 28)
                    ForEach(0..<cylCount, id: \.self) { index in
                        let isTarget = targetPeakCyl == index
                        let labelColor: Color = isTarget ? .white : computer.selected == index ? .cyan
                            : (hottestCHT == index && isLive ? .orange : .gray)
                        VStack(spacing: 0) {
                            Text("\(index + 1)").font(.system(size: 13, weight: .heavy)).foregroundStyle(labelColor)
                            if computer.leanMode != nil, computer.peaked.contains(index),
                               index < computer.peaks.count, let nowEgt = egt[index] {
                                Text(String(format: "%+.0f", nowEgt - computer.peaks[index]))
                                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                                    .foregroundStyle(isTarget ? .white : .cyan)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .onTapGesture { if computer.leanMode == nil { computer.select(index) } }
                    }
                }
                .padding(.vertical, 2)
                .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 4))

                // Lower pane: CHT bars + hottest-cylinder orange box + shock-cooling arrows
                HStack(alignment: .bottom, spacing: 10) {
                    VStack {
                        Text("\(Int(profile.redlineCHT))").font(.system(size: 9).monospacedDigit()).foregroundStyle(.red)
                        Spacer()
                        Text("\(Int((profile.redlineCHT + chtRange.lowerBound) * 0.5))").font(.system(size: 9).monospacedDigit()).foregroundStyle(.gray)
                        Spacer()
                        Text("CHT").font(.system(size: 9, weight: .bold)).foregroundStyle(.gray)
                    }
                    .frame(width: 28)

                    ForEach(0..<cylCount, id: \.self) { index in
                        let temp = cht[index] ?? 0
                        let barColor: Color = temp >= profile.redlineCHT ? .red
                            : temp >= profile.cautionCHT ? .orange : Color(white: 0.85)
                        let isHottest = hottestCHT == index && isLive
                        GeometryReader { space in
                            let h = space.size.height
                            let valFrac = cht[index].map { min(max(($0 - chtRange.lowerBound) / (chtRange.upperBound - chtRange.lowerBound), 0), 1) } ?? 0
                            ZStack(alignment: .bottom) {
                                VStack {
                                    Rectangle().fill(Color.red.opacity(0.45)).frame(height: 1)
                                    Spacer()
                                    Rectangle().fill(Color(white: 0.22)).frame(height: 0.5)
                                    Spacer()
                                }
                                Rectangle().fill(barColor)
                                    .frame(width: 22, height: max(2, h * valFrac))
                                    .overlay { Rectangle().stroke(isHottest ? Color.orange : Color.clear, lineWidth: 2) }
                                if !arrows(index).isEmpty {
                                    Text(arrows(index)).font(.system(size: 12, weight: .heavy)).foregroundStyle(.cyan)
                                        .offset(y: -max(12, h * valFrac + 2))
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { if computer.leanMode == nil { computer.select(index) } }
                    }
                }
                .frame(minHeight: 62, maxHeight: 94)
            }
            .padding(8)
            .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    /// One arrow when a head cools faster than 30° a minute, two faster than 60°.
    private func arrows(_ index: Int) -> String {
        guard index < computer.rates.count else { return "" }
        let rate = computer.rates[index]
        return rate < -60 ? "⇊" : rate < -30 ? "↓" : ""
    }

    /// In Lean Assist: how far the cylinder that counts is from its peak.
    /// Rich of peak that is the first to peak; lean of peak, the last.
    private func leanText(_ egt: [Double?]) -> String? {
        guard let mode = computer.leanMode else { return nil }
        let cylCount = computer.cylinders
        let index: Int?
        switch mode {
        case .rop: index = computer.peaked.first
        case .lop: index = computer.peaked.count == cylCount ? computer.peaked.last : nil
        case .egt:
            let sel = computer.selected.flatMap { $0 < egt.count ? $0 : nil }
            let target = sel ?? (egt.indices.max { (egt[$0] ?? 0) < (egt[$1] ?? 0) } ?? 0)
            if target < egt.count, let now = egt[target] {
                return String(format: "EGT LEAN  #%d  %.0f°F", target + 1, now)
            }
            return "EGT LEAN"
        }
        guard let index, index < egt.count, index < computer.peaks.count, let now = egt[index] else {
            return "\(mode.rawValue): \(computer.peaked.count) of \(cylCount) peaked"
        }
        return String(format: "%@  PEAK #%d  Δ %+.0f°F", mode.rawValue, index + 1, now - computer.peaks[index])
    }

    // MARK: - Data blocks

    private var engineData: some View {
        let profile = AircraftProfile.current
        return VStack(spacing: 8) {
            GaugeBar(name: "OIL °F", value: isLive ? EngineComputer.oilTempF(values) : nil,
                     range: 0...max(250, profile.redlineOilTemp + 15),
                     caution: profile.cautionOilTemp, limit: profile.redlineOilTemp)
            GaugeBar(name: "OIL PSI", value: value(.oilPressure), range: 0...100)
            GaugeBar(name: "ALT 1 AMPS", value: value(.amps1), range: 0...60, limit: 60)
            GaugeBar(name: "ALT 2 AMPS", value: value(.amps2), range: 0...20, limit: 20)
            GaugeBar(name: "BAT AMPS", value: value(.batteryAmps), range: -60...60)
            GaugeBar(name: "BUS VOLTS", value: value(.volts), format: "%.1f", range: 0...32, limit: profile.maxVolts)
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

        let tankMax = max(10.0, AircraftProfile.current.fuelFullGal / 2.0)
        return VStack(spacing: 6) {
            GaugeBar(name: "FUEL L GAL", value: value(.fuelLeft).map(EngineComputer.tankGallons), format: "%.1f", range: 0...tankMax)
            GaugeBar(name: "FUEL R GAL", value: value(.fuelRight).map(EngineComputer.tankGallons), format: "%.1f", range: 0...tankMax)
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
                    key("Sync Fuel from Tanks") {
                        if let l = value(.fuelLeft), let r = value(.fuelRight) {
                            computer.setRemaining(EngineComputer.tankGallons(l + r))
                        }
                        flyout = .none
                    }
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
        let profile = AircraftProfile.current
        var list: [String] = []
        if EngineComputer.cht(values).contains(where: { ($0 ?? 0) >= profile.redlineCHT }) { list.append("High CHT") }
        if computer.rates.contains(where: { $0 < -60 }) { list.append("CHT Cooling Rate") }
        if (EngineComputer.oilTempF(values) ?? 0) >= profile.redlineOilTemp { list.append("High Oil Temperature") }
        if (values[.rpm] ?? 0) > 800, let psi = values[.oilPressure], psi < 30 { list.append("Low Oil Pressure") }
        if let volts = values[.volts] {
            if volts >= profile.maxVolts { list.append("High Bus Voltage") }
            if volts < profile.minVolts { list.append("Low Bus Voltage") }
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
