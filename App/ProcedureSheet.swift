import SwiftUI

/// The Procedures pages: Departure, Arrival and Approach keys showing what is
/// loaded, the three activate keys, and the page where one is chosen and loaded.
extension GTNView {
    var proceduresPage: some View {
        let start = navigator.approachStart
        let ready = start != nil && navigator.position != nil
        return HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 8) {
                ForEach([ProcedureKind.departure, .arrival, .approach], id: \.self) { kind in
                    let loaded = navigator.plan.first { $0.leg?.kind == kind }?.leg?.name
                    valueKey(kind.rawValue, loaded.map { "\(airportIdent(kind)) – \($0)" }) { openProcedure(kind) }
                }
            }
            VStack(spacing: 8) {
                wideKey("Activate\nApproach", enabled: ready) {
                    if let start { navigator.activateProcedure(at: start) }
                    stack = [.flightPlan]
                }
                wideKey("Activate\nVectors\nTo Final", enabled: ready) {
                    if let start { navigator.vectorsToFinal(from: start) }
                    stack = [.flightPlan]
                }
                wideKey("Activate\nMissed\nApproach", enabled: ready) {
                    navigator.activateMissed()
                    stack = [.flightPlan]
                }
            }
            .frame(width: 130)
        }
        .padding(.horizontal, 8)
    }

    /// A key with its name on top and what is set below, dashes until then.
    private func valueKey(_ title: String, _ value: String?, height: CGFloat = 80,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Text(title).font(.system(size: 19))
                Text(value ?? "_______________").font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.cyan).lineLimit(1).minimumScaleFactor(0.5)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.4), lineWidth: 1) }
        }
        .buttonStyle(.plain)
    }

    private func wideKey(_ title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 19)).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 80)
                .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.4), lineWidth: 1) }
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.3)
    }

    /// Departures start at the first airport in the plan; the rest at the last.
    func openProcedure(_ kind: ProcedureKind) {
        let airports = navigator.plan.filter { $0.type == "A" && $0.leg == nil }.map(\.ident)
        if kind == .departure {
            procIdent = airports.first ?? procIdent
        } else if navigator.hasApproach && !destination.isEmpty {
            procIdent = destination
        } else {
            procIdent = airports.last ?? procIdent
        }
        procName = nil
        procTransition = nil
        procRunway = nil
        procOpen = nil
        refreshChosenAirport()
        show(.procedure(kind))
    }

    func refreshChosenAirport() {
        chosenAirport = navigator.database.find(procIdent, near: navigator.position).first { $0.type == "A" }
            .flatMap { navigator.database.procedures(for: $0) }
    }

    /// In the pilot guide's order: airport, procedure, transition, runway, load.
    func procedurePage(_ kind: ProcedureKind) -> some View {
        let procedures = chosenAirport
        let vectors = "Vectors"
        let joins = procedures.flatMap { found in
            procName.map { found.transitions(kind, $0) + (kind == .approach ? [vectors] : []) }
        } ?? []
        let runways = procedures.flatMap { found in procName.map { found.runwayChoices(kind, $0) } } ?? []

        return Group {
            if let open = procOpen, let procedures {
                let choices = open == .procedure ? procedures.names(kind) : open == .transition ? joins : runways
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 2), spacing: 6) {
                    ForEach(choices, id: \.self) { choice in
                        key(open == .procedure ? AirportProcedures.title(choice) : choice) {
                            switch open {
                            case .procedure:
                                procName = choice
                                procTransition = nil
                                procRunway = nil
                            case .transition: procTransition = choice
                            case .runway: procRunway = choice
                            }
                            procOpen = nil
                        }
                    }
                }
                if choices.isEmpty {
                    Text("None published").foregroundStyle(.gray)
                }
            } else {
                let ready = procName != nil && (joins.isEmpty || procTransition != nil)
                    && (runways.isEmpty || procRunway != nil)
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        valueKey("Airport", procIdent.isEmpty ? nil : procIdent, height: 68) {
                            show(.entry(.procedureAirport(kind)))
                        }
                        valueKey(kind.rawValue, procName.map { AirportProcedures.title($0) }, height: 68) {
                            procOpen = .procedure
                        }
                    }
                    HStack(spacing: 8) {
                        valueKey("Transition", procTransition, height: 68) { procOpen = .transition }
                            .disabled(joins.isEmpty)
                            .opacity(joins.isEmpty ? 0.35 : 1)
                        valueKey("Runway", procRunway, height: 68) { procOpen = .runway }
                            .disabled(runways.isEmpty)
                            .opacity(runways.isEmpty ? 0.35 : 1)
                    }
                    if procedures == nil {
                        Text("No procedures for \(procIdent). Only US airports are included.").foregroundStyle(.gray)
                    }
                    HStack(spacing: 8) {
                        key("Preview", enabled: ready) { show(.preview(kind)) }
                        key("Load \(kind.rawValue)", enabled: ready) { loadProcedure(kind, activate: false) }
                        if kind == .approach {
                            key("Load Approach & Activate", enabled: ready && navigator.position != nil) {
                                loadProcedure(kind, activate: true)
                            }
                        }
                    }
                }
                .padding(.horizontal, 6)
            }
        }
        .onAppear { refreshChosenAirport() }
        .onChange(of: procIdent) { _, _ in refreshChosenAirport() }
    }

    /// The fixes of the chosen procedure, before loading it.
    @ViewBuilder
    func previewPage(_ kind: ProcedureKind) -> some View {
        if let procedures = chosenAirport, let name = procName {
            let legs = procedures.legs(kind, name, transition: procTransition == "Vectors" ? nil : procTransition,
                                       runway: procRunway, database: navigator.database,
                                       variation: navigator.variation)
            let locFreq = legs.compactMap { $0.leg?.localizer }.first
            let locIdent = legs.compactMap { $0.leg?.localizerIdent }.first
            ScrollView {
                VStack(spacing: 4) {
                    if let locFreq {
                        Text(String(format: "Localizer %@  %.2f MHz (auto-loads to NAV STBY)", locIdent ?? "", Double(locFreq) / 100))
                            .font(.subheadline).foregroundStyle(.green).padding(.bottom, 4)
                    }
                    ForEach(Array(legs.enumerated()), id: \.offset) { _, leg in
                        HStack {
                            Text(leg.ident).font(.system(size: 22, weight: .bold)).foregroundStyle(.cyan)
                            Text(leg.leg?.role?.rawValue.uppercased() ?? (leg.leg?.missed == true ? "missed" : ""))
                                .font(.system(size: 15))
                            Spacer()
                            Text(navigator.shownConstraint(leg)?.label ?? "").font(.system(size: 18))
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
        }
    }

    private func loadProcedure(_ kind: ProcedureKind, activate: Bool) {
        guard let procedures = chosenAirport, let name = procName else { return }
        let vectored = procTransition == "Vectors"
        let legs = procedures.legs(kind, name, transition: vectored ? nil : procTransition, runway: procRunway,
                                   database: navigator.database, variation: navigator.variation)
        guard !legs.isEmpty else { return }
        if kind != .departure { destination = procedures.airport.ident }
        let start = navigator.load(legs, kind: kind, airport: procedures.airport)
        if activate {
            if vectored { navigator.vectorsToFinal(from: start) }
            else { navigator.activateProcedure(at: start) }
        }
        // An ILS or localizer goes into the NAV standby frequency.
        if let frequency = legs.compactMap({ $0.leg?.localizer }).first {
            set(.nav1Standby, Double(frequency))
        }
        stack = [.flightPlan]
    }
}
