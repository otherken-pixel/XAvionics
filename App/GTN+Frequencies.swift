import SwiftUI

extension GTNView {
    // MARK: - Frequency Keypad & Find

    func frequencyPad(com: Bool) -> some View {
        let places = com ? 6 : 5
        let standby: DataRef = com ? comStandbyRef : navStandbyRef
        let value = Int(typed + String(repeating: "0", count: max(0, places - typed.count)))
        let valid: Int? = value.flatMap { v in
            guard !typed.isEmpty else { return nil }
            if com {
                return ComChannel.isValid(khz: v, is833: com833) ? v : nil
            } else {
                return (10800...11795).contains(v) && v % 5 == 0 ? v : nil
            }
        }
        let current = values[standby].map { String(format: com ? "%.3f" : "%.2f", $0 / (com ? 1000 : 100)) }
        var entryStr = typed
        if entryStr.count > 3 { entryStr.insert(".", at: entryStr.index(entryStr.startIndex, offsetBy: 3)) }

        func enter(transfer: Bool) {
            if let valid { set(standby, Double(valid)) }
            if transfer { press(com ? swapComCommand : swapNavCommand) }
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

    func findFrequencyPage(com: Bool) -> some View {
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
                                set(comStandbyRef, 121500)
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
                                            set(comStandbyRef, Double(radio.khz))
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
                                set(navStandbyRef, Double(loc.frequency))
                                dismissFreqFind()
                            }
                        }
                        if let ship = navigator.position {
                            let vors = navigator.database.nearestVORs(near: ship)
                            ForEach(Array(vors.enumerated()), id: \.offset) { _, vor in
                                if let freq = vor.runway {
                                    let dist = ship.distance(to: vor.point)
                                    Button {
                                        set(navStandbyRef, Double(freq))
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

    var weatherPage: some View {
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
}
