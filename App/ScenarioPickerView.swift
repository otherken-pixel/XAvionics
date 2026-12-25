import SwiftUI

/// Filterable browser for the 22 curated offline flight scenarios plus a Free Flight / Custom Route builder.
struct ScenarioPickerView: View {
    @EnvironmentObject private var navigator: Navigator
    @EnvironmentObject private var simulator: FlightSimulator
    @EnvironmentObject private var atc: ATCEngine
    @Environment(\.dismiss) private var dismiss

    @State private var selectedCategory: ScenarioCategory? = nil
    @State private var selectedDifficulty: ScenarioDifficulty? = nil
    @State private var onlyUncompleted = false
    @State private var searchText = ""
    @State private var startPoint: SimStartPoint = .ramp
    @State private var preloadPlan = true
    @State private var showCustomBuilder = false

    // Custom Free Flight state
    @State private var customDep = "KUZA"
    @State private var customDest = "KGSP"
    @State private var customIFR = true
    @State private var customCruiseFt = 6000.0
    @State private var customAltimeter = 30.12
    @State private var customWindDir = 220.0
    @State private var customWindKt = 10.0
    @State private var customIMC = false
    @State private var customError: String? = nil

    @State private var runways = RunwayDatabase.empty
    @State private var book = AirportBook()

    private var filtered: [FlightScenario] {
        FlightScenario.all.filter { s in
            if let cat = selectedCategory, s.category != cat { return false }
            if let diff = selectedDifficulty, s.difficulty != diff { return false }
            if onlyUncompleted && atc.completedScenarioGrades[s.id] != nil { return false }
            if !searchText.isEmpty {
                let q = searchText.uppercased()
                let hay = "\(s.title) \(s.subtitle) \(s.departure) \(s.destination) \(s.approachName) \(s.skills.joined(separator: " "))".uppercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                topConfigStrip
                Divider()
                if showCustomBuilder {
                    customRouteBuilder
                } else {
                    categoryFilterBar
                    scenarioList
                }
            }
            .navigationTitle("Offline Practice Scenarios")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(showCustomBuilder ? "22 Scenarios" : "Free Flight") {
                        showCustomBuilder.toggle()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(showCustomBuilder ? .gray : .cyan)
                }
            }
            .searchable(text: $searchText, prompt: "Search airport, approach, or skill (e.g. ILS, HILPT, KCLT)")
            .task {
                async let r = Task.detached { RunwayDatabase.load() }.value
                async let b = Task.detached { AirportBook.load() }.value
                runways = await r
                book = await b
            }
        }
    }

    private var topConfigStrip: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Start Phase").font(.caption2).foregroundStyle(.secondary)
                    Picker("Start Phase", selection: $startPoint) {
                        ForEach(SimStartPoint.allCases) { p in
                            Text(p.rawValue).tag(p)
                        }
                    }
                    .pickerStyle(.menu)
                }
                Spacer()
                Text("\(atc.completedCount)/\(FlightScenario.all.count) Completed")
                    .font(.caption2.bold().monospacedDigit())
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color.green.opacity(0.18), in: Capsule())
                    .foregroundStyle(.green)
                Toggle("Pre-load GTN Route & Approach", isOn: $preloadPlan)
                    .toggleStyle(.switch)
                    .font(.caption)
                    .fixedSize()
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(Color(uiColor: .secondarySystemBackground))
        }
    }

    private var categoryFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip("All (22)", active: selectedCategory == nil && !onlyUncompleted) {
                    selectedCategory = nil
                    onlyUncompleted = false
                }
                filterChip("Uncompleted", symbol: "circle.dashed", active: onlyUncompleted, tint: .green) {
                    onlyUncompleted.toggle()
                }
                ForEach(ScenarioCategory.allCases) { cat in
                    filterChip(cat.rawValue, symbol: cat.symbol, active: selectedCategory == cat) {
                        selectedCategory = (selectedCategory == cat) ? nil : cat
                    }
                }
                Divider().frame(height: 22)
                ForEach(ScenarioDifficulty.allCases) { diff in
                    filterChip(diff.rawValue, active: selectedDifficulty == diff, tint: difficultyColor(diff)) {
                        selectedDifficulty = (selectedDifficulty == diff) ? nil : diff
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
    }

    private func filterChip(_ title: String, symbol: String? = nil, active: Bool, tint: Color = .cyan, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.caption2) }
                Text(title).font(.caption.bold())
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(active ? tint : Color(uiColor: .tertiarySystemBackground), in: Capsule())
            .foregroundStyle(active ? .black : .primary)
        }
        .buttonStyle(.plain)
    }

    private var scenarioList: some View {
        List {
            ForEach(filtered) { scenario in
                scenarioRow(scenario)
            }
        }
        .listStyle(.insetGrouped)
    }

    private func scenarioRow(_ s: FlightScenario) -> some View {
        let isActive = atc.activeScenario?.id == s.id
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("#\(s.number)")
                            .font(.caption.bold().monospacedDigit())
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.cyan.opacity(0.2), in: Capsule())
                            .foregroundStyle(.cyan)
                        Text(s.routeBadge)
                            .font(.subheadline.bold().monospaced())
                        Text(s.isIFR ? "IFR" : "VFR")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(s.isIFR ? Color.purple.opacity(0.25) : Color.green.opacity(0.25), in: Capsule())
                            .foregroundStyle(s.isIFR ? .purple : .green)
                        Text(s.difficulty.rawValue)
                            .font(.caption2.bold())
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(difficultyColor(s.difficulty).opacity(0.22), in: Capsule())
                            .foregroundStyle(difficultyColor(s.difficulty))
                        if isActive {
                            Text("ACTIVE")
                                .font(.caption2.bold())
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.green, in: Capsule())
                                .foregroundStyle(.black)
                        } else if let grade = atc.completedScenarioGrades[s.id] {
                            Label(grade.contains("SHARP") ? "SHARP" : "DONE", systemImage: "checkmark.seal.fill")
                                .font(.caption2.bold())
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.green.opacity(0.22), in: Capsule())
                                .foregroundStyle(.green)
                        }
                    }
                    Text(s.title).font(.headline)
                    Text(s.subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Fly") {
                    launch(s)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
            }

            Text(s.briefing)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                Label("\(s.distanceNM) NM · ~\(s.estimatedMinutes)m", systemImage: "map")
                Label("\(Int(s.cruiseAltitudeFt)) ft", systemImage: "arrow.up.right")
                Label(s.approachName, systemImage: "airplane.arrival")
                Label(s.weather.flightCategory, systemImage: "cloud.sun")
                    .foregroundStyle(categoryColor(s.weather.flightCategory))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(s.skills, id: \.self) { skill in
                        Text(skill)
                            .font(.caption2)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var customRouteBuilder: some View {
        Form {
            Section("Any US Airport Pair (2,999 Real Airports in NavData)") {
                TextField("Departure ICAO (e.g. KUZA)", text: $customDep)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                TextField("Destination ICAO (e.g. KGSP)", text: $customDest)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                Toggle("IFR Flight Plan (auto-selects approach & CRAFT clearance)", isOn: $customIFR)
                Stepper("Cruise Altitude: \(Int(customCruiseFt)) ft", value: $customCruiseFt, in: 2000...17000, step: 500)
            }
            Section("Simulated Weather & ATIS") {
                Toggle("IMC Ceiling (800 ft OVC, 2 SM Vis)", isOn: $customIMC)
                HStack {
                    Text("Altimeter")
                    Spacer()
                    Text(String(format: "%.2f inHg", customAltimeter)).monospacedDigit()
                }
                Slider(value: $customAltimeter, in: 29.40...30.50, step: 0.02)
                HStack {
                    Text("Surface Wind")
                    Spacer()
                    Text("\(Int(customWindDir))° @ \(Int(customWindKt)) kt").monospacedDigit()
                }
                Slider(value: $customWindDir, in: 10...360, step: 10)
                Slider(value: $customWindKt, in: 0...30, step: 2)
            }
            if let customError {
                Section {
                    Text(customError).foregroundStyle(.red).font(.caption)
                }
            }
            Section {
                Button("Launch Free Flight") {
                    let dep = customDep.uppercased().trimmingCharacters(in: .whitespaces)
                    let dst = customDest.uppercased().trimmingCharacters(in: .whitespaces)
                    guard navigator.database.find(dep, near: nil).contains(where: { $0.type == "A" }) else {
                        customError = "Departure airport '\(dep)' not found in local NavData."
                        return
                    }
                    guard navigator.database.find(dst, near: nil).contains(where: { $0.type == "A" }) else {
                        customError = "Destination airport '\(dst)' not found in local NavData."
                        return
                    }
                    customError = nil
                    let wx = SimWeather(
                        atisLetter: ["Alpha","Bravo","Charlie","Delta","Echo","Foxtrot"].randomElement() ?? "Bravo",
                        windDirectionMag: customWindDir,
                        windSpeedKt: customWindKt,
                        visibilitySM: customIMC ? 2.0 : 10.0,
                        ceilingFtAGL: customIMC ? 800 : nil,
                        skyCondition: customIMC ? "overcast at 800" : "few clouds at 5,000",
                        tempC: customIMC ? 12 : 20,
                        dewpointC: customIMC ? 11 : 10,
                        altimeterInHg: (customAltimeter * 100).rounded() / 100
                    )
                    let scenario = FlightScenario.custom(
                        departure: dep, destination: dst, isIFR: customIFR,
                        cruiseAltitudeFt: customCruiseFt, weather: wx,
                        database: navigator.database, runways: runways
                    )
                    launch(scenario)
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func launch(_ scenario: FlightScenario) {
        atc.loadScenario(scenario, startPoint: startPoint, preloadPlan: preloadPlan)
        dismiss()
    }

    private func difficultyColor(_ d: ScenarioDifficulty) -> Color {
        switch d {
        case .student: return .green
        case .instrument: return .orange
        case .checkride: return .red
        }
    }

    private func categoryColor(_ cat: String) -> Color {
        switch cat {
        case "VFR": return .green
        case "MVFR": return .blue
        case "IFR": return .red
        default: return .purple
        }
    }
}
