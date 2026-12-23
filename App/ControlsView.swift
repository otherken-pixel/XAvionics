import SwiftUI

/// Autopilot, radios and transponder, for one iPad or a second one beside the PFD.
struct ControlsView: View {
    @ObservedObject var navigator: Navigator
    let level: () -> Void
    let nudge: (Double) -> Void
    let values: [DataRef: Double]
    let isLive: Bool
    let set: (DataRef, Double) -> Void
    let press: (XCommand) -> Void

    @State private var entry = ""

    var body: some View {
        VStack(spacing: 14) {
            if !isLive {
                Text("NO DATA FROM X-PLANE")
                    .font(.headline).padding(6).background(.red)
            }
            autopilot
            audio
            HStack(alignment: .top, spacing: 14) {
                radios
                transponder
            }
        }
        .padding(.top, 52)
        .padding([.horizontal, .bottom], 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.white)
        .disabled(!isLive)
    }

    private func on(_ ref: DataRef, _ level: Double = 1) -> Bool {
        isLive && (values[ref] ?? 0) >= level
    }

    // MARK: - Autopilot

    private var autopilot: some View {
        panel("GFC 500") {
            HStack(spacing: 8) {
                key("AP", lit: on(.autopilot)) { press(.autopilot) }
                // The GFC 500 ignores the FD key while the autopilot is engaged.
                key("FD", lit: on(.director)) { if !on(.autopilot) { press(.flightDirector) } }
                key("YD", lit: on(.yawDamper)) { press(.yawDamper) }
                key("LVL", lit: false) { level() }
                key("HDG", lit: on(.headingMode, 2)) { press(.heading) }
                key("NAV", lit: on(.navMode) || on(.gpsMode), armed: values[.navMode] == 1) { press(.nav) }
                key("APR", lit: on(.approachMode) || on(.glideslopeMode), armed: values[.glideslopeMode] == 1) { press(.approach) }
            }
            HStack(spacing: 8) {
                key("IAS", lit: on(.speedMode, 2)) { press(.indicatedAirspeed) }
                key("VS", lit: on(.vsMode, 2)) { press(.verticalSpeed) }
                key("ALT", lit: on(.altitudeMode, 2), armed: values[.altitudeMode] == 1) { press(.altitude) }
                key("VNAV", lit: navigator.vnavCoupled, armed: navigator.vnavArmed && !navigator.vnavCoupled) {
                    navigator.toggleVNAV()
                }
                key("TO/GA", lit: on(.togaStatus)) { press(.goAround) }
                key("NOSE DN", lit: false) { nudge(-1) }
                key("NOSE UP", lit: false) { nudge(1) }
            }
            HStack(spacing: 24) {
                // Tap a value to sync it, like pushing the knob.
                stepper("HDG", values[.headingBug].map { String(format: "%03.0f°", $0) }, sync: {
                    if let heading = values[.heading] { set(.headingBug, heading.rounded()) }
                }) { turn in
                    guard let bug = values[.headingBug] else { return }
                    set(.headingBug, (bug.rounded() + turn + 360).truncatingRemainder(dividingBy: 360))
                }
                stepper("ALT SEL", values[.selectedAltitude].map { String(format: "%.0f ft", $0) }, sync: {
                    if let altitude = values[.altitude] { set(.selectedAltitude, (altitude / 10).rounded() * 10) }
                }) { turn in
                    guard let selected = values[.selectedAltitude] else { return }
                    set(.selectedAltitude, max(0, selected + turn * 100))
                }
                Text(target).font(.title3.monospacedDigit()).foregroundStyle(.cyan)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var target: String {
        if on(.vsMode, 2) { return String(format: "VS %.0f fpm", values[.selectedVerticalSpeed] ?? 0) }
        if on(.speedMode, 2) { return String(format: "IAS %.0f kt", values[.selectedAirspeed] ?? 0) }
        return ""
    }

    // MARK: - Audio panel

    private var audio: some View {
        panel("PMA1000BT AUDIO") {
            HStack(spacing: 8) {
                key("MIC 1", lit: isLive && values[.micSelect] == 6) { set(.micSelect, 6) }
                key("MIC 2", lit: isLive && values[.micSelect] == 7) { set(.micSelect, 7) }
                Divider().frame(height: 40)
                ForEach(Self.sources, id: \.0) { name, ref in
                    key(name, lit: on(ref)) { set(ref, on(ref) ? 0 : 1) }
                }
            }
        }
    }

    private static let sources: [(String, DataRef)] = [
        ("COM 1", .listenCom1), ("COM 2", .listenCom2), ("NAV 1", .listenNav1),
        ("NAV 2", .listenNav2), ("DME", .listenDME), ("MKR", .listenMarker)]

    // MARK: - Radios

    private var radios: some View {
        panel("COM 1 / NAV 1") {
            radio("COM", active: .com1Active, standby: .com1Standby, divisor: 1000, digits: 3,
                  swap: .swapCom1, coarse: 1000, fine: 25, range: 118000...136975)
            Divider()
            radio("NAV", active: .nav1Active, standby: .nav1Standby, divisor: 100, digits: 2,
                  swap: .swapNav1, coarse: 100, fine: 5, range: 10800...11795)
        }
    }

    private func radio(_ name: String, active: DataRef, standby: DataRef, divisor: Double, digits: Int,
                       swap: XCommand, coarse: Int, fine: Int, range: ClosedRange<Int>) -> some View {
        func shown(_ ref: DataRef) -> String {
            values[ref].map { String(format: "%.\(digits)f", $0 / divisor) } ?? "---"
        }
        // Each knob wraps on its own, as on a real radio.
        func tune(_ megahertz: Int, _ kilohertz: Int) {
            guard let value = values[standby] else { return }
            let current = Int(value.rounded())
            var whole = current / coarse + megahertz
            let low = range.lowerBound / coarse, high = range.upperBound / coarse
            if whole > high { whole = low }
            if whole < low { whole = high }
            let part = ((current % coarse + kilohertz) % coarse + coarse) % coarse
            set(standby, Double(whole * coarse + part))
        }
        return VStack(spacing: 8) {
            HStack {
                Text(name).font(.headline).foregroundStyle(.gray)
                Text(shown(active)).foregroundStyle(.green)
                Spacer()
                key("⇄", lit: false) { press(swap) }.frame(width: 70)
                Spacer()
                Text(shown(standby)).foregroundStyle(.cyan)
            }
            .font(.title2.monospacedDigit())
            HStack(spacing: 8) {
                key("MHz −", lit: false) { tune(-1, 0) }
                key("MHz +", lit: false) { tune(1, 0) }
                key("kHz −", lit: false) { tune(0, -fine) }
                key("kHz +", lit: false) { tune(0, fine) }
            }
        }
    }

    // MARK: - Transponder

    private var transponder: some View {
        panel("GTX 345") {
            HStack {
                Text(entry.isEmpty ? values[.squawk].map { String(format: "%04.0f", $0) } ?? "----"
                                   : entry + String(repeating: "_", count: 4 - entry.count))
                    .font(.largeTitle.monospacedDigit())
                    .foregroundStyle(entry.isEmpty ? .green : .cyan)
                Spacer()
                key("IDENT", lit: false) { press(.ident) }.frame(width: 100)
            }
            ForEach([[0, 1, 2, 3], [4, 5, 6, 7]], id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(row, id: \.self) { digit in
                        key("\(digit)", lit: false) { enter(digit) }
                    }
                }
            }
            HStack(spacing: 8) {
                ForEach([(1, "STBY"), (2, "ON"), (3, "ALT")], id: \.0) { mode, name in
                    key(name, lit: isLive && values[.transponderMode].map { Int($0) } == mode) {
                        set(.transponderMode, Double(mode))
                    }
                }
                key("VFR", lit: false) {
                    entry = ""
                    set(.squawk, 1200)
                }
                key("CLR", lit: false) { entry = "" }
            }
        }
    }

    /// The code is sent once all four digits are in.
    private func enter(_ digit: Int) {
        entry += "\(digit)"
        if entry.count == 4 {
            set(.squawk, Double(entry) ?? 1200)
            entry = ""
        }
    }

    // MARK: - Pieces

    private func panel(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.caption.bold()).foregroundStyle(.gray)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 12))
    }

    private func key(_ title: String, lit: Bool, armed: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                // Green bar: active. White bar: armed.
                Capsule().fill(armed ? .white : (lit ? .green : Color(white: 0.3))).frame(width: 24, height: 4)
                Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    private func stepper(_ name: String, _ value: String?, sync: @escaping () -> Void,
                         turn: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 8) {
            key("−", lit: false) { turn(-1) }.frame(width: 56)
            VStack {
                Text(name).font(.caption).foregroundStyle(.gray)
                Text(value ?? "---").font(.title3.monospacedDigit()).foregroundStyle(.cyan)
            }
            .frame(width: 100)
            .contentShape(Rectangle())
            .onTapGesture(perform: sync)
            key("+", lit: false) { turn(1) }.frame(width: 56)
        }
    }
}
