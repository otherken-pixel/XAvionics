import SwiftUI

extension GTNView {
    // MARK: - Flight plan

    var airports: [Waypoint] {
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

    @ViewBuilder
    var flightPlan: some View {
        // Pilot's Guide §6 (p. 6-12): Active Flight Plan is locked while Smart Glide is active.
        if glide.isActive {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.black)
                    Text("SMART GLIDE ACTIVE").font(.system(size: 16, weight: .heavy)).foregroundStyle(.black)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(Color.yellow, in: RoundedRectangle(cornerRadius: 6))
                if let target = glide.activeAirport {
                    Text("Glide → \(target.airport.ident)  ·  \(target.airportName)")
                        .font(.system(size: 20, weight: .bold)).foregroundStyle(magenta)
                        .lineLimit(1).minimumScaleFactor(0.7)
                    Text(String(format: "%.1f nm · %03.0f° · Est. %+.0f ft AGL",
                                target.distanceNM, target.bearingMag, target.marginFt))
                        .font(.system(size: 16).monospacedDigit()).foregroundStyle(.cyan)
                }
                Text("Flight Plan Unavailable while Smart Glide is active.")
                    .font(.system(size: 15)).foregroundStyle(.gray)
                HStack(spacing: 8) {
                    key("Smart Glide Status", lit: true) { show(.emergency) }
                    key("Cancel Smart Glide") { confirmCancelGlide = true }
                }
            }
            .padding(12)
        } else {
        let totals = cumulative
        VStack(spacing: 2) {
            HStack(spacing: 0) {
                if let off = navigator.offPlan {
                    Text("D→ \(off.ident)").font(.system(size: 21, weight: .bold)).foregroundStyle(magenta)
                        .frame(width: 224, alignment: .leading)
                } else {
                    let from = airports.first?.ident ?? "______"
                    let to = navigator.hasApproach ? destination : (airports.count > 1 ? airports.last!.ident : "______")
                    Text("\(from) / \(to)").font(.system(size: 20, weight: .medium))
                        .frame(width: 224, alignment: .leading)
                }
                Text("ALT").frame(width: 102)
                Button {
                    let all = FplField.allCases
                    fplLeftField = all[(all.firstIndex(of: fplLeftField)! + 1) % all.count]
                } label: {
                    Text(fplLeftField.rawValue).foregroundStyle(.cyan).frame(width: 78)
                }.buttonStyle(.plain)
                Button {
                    let all = FplField.allCases
                    fplRightField = all[(all.firstIndex(of: fplRightField)! + 1) % all.count]
                } label: {
                    Text(fplRightField.rawValue).foregroundStyle(.cyan).frame(maxWidth: .infinity)
                }.buttonStyle(.plain)
            }
            .font(.system(size: 15, weight: .semibold))
            .padding(.horizontal, 10)
            .frame(height: 30)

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
                                row(waypoint, index: index, total: totals[index])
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
                    .padding(.bottom, 6)
                }
                .clipped()
                .onAppear { if autoScroll, let active = navigator.active { proxy.scrollTo(active) } }
                .onChange(of: navigator.active) { _, active in
                    if autoScroll, let active { withAnimation { proxy.scrollTo(active) } }
                }
                .onChange(of: scrollTop) { _, top in withAnimation { proxy.scrollTo(top, anchor: .top) } }
            }
            if !navigator.plan.isEmpty || navigator.offPlan != nil {
                fplDestinationSummaryBar
            }
        }
        }
    }

    /// Garmin GTN 650Xi Flight Plan Destination Summary footer (DEST · CUM DIS · ETE · ETA).
    private var fplDestinationSummaryBar: some View {
        let gs = values[.groundSpeed]
        let dest = navigator.navDestinationIdent ?? "---"
        let remDis = navigator.remainingDistanceNM.map { String(format: "%.1f NM", $0) } ?? "---"
        let destETE = Navigator.formatETE(navigator.destETESeconds(gsKt: gs))
        let destETA = Navigator.formatETA(navigator.destETESeconds(gsKt: gs), useUTC: navTimeUTC)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                Text("DEST").font(.system(size: 10, weight: .bold)).foregroundStyle(.gray)
                Text(dest).font(.system(size: 15, weight: .heavy, design: .monospaced)).foregroundStyle(magenta)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 0) {
                Text("CUM DIS").font(.system(size: 10, weight: .bold)).foregroundStyle(.gray)
                Text(remDis).font(.system(size: 14, weight: .bold, design: .monospaced)).foregroundStyle(.white)
            }
            VStack(alignment: .trailing, spacing: 0) {
                Text("ETE DEST").font(.system(size: 10, weight: .bold)).foregroundStyle(.gray)
                Text(destETE).font(.system(size: 14, weight: .bold, design: .monospaced)).foregroundStyle(.cyan)
            }
            Button {
                navTimeUTC.toggle()
                CockpitHaptics.softkeyTap()
            } label: {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(navTimeUTC ? "ETA (UTC)" : "ETA (LOC)").font(.system(size: 10, weight: .bold)).foregroundStyle(.gray)
                    Text(destETA).font(.system(size: 14, weight: .bold, design: .monospaced)).foregroundStyle(.cyan)
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color(white: 0.12))
        .overlay(alignment: .top) { Rectangle().fill(Color(white: 0.3)).frame(height: 1) }
    }

    private func procedureHeader(_ kind: ProcedureKind, _ name: String) -> some View {
        let airport = airportIdent(kind)
        return HStack(spacing: 4) {
            Button { header = kind } label: {
                VStack(spacing: 1) {
                    Text("\(kind.rawValue) – \(airport)")
                        .font(.system(size: 14, weight: .bold))
                        .lineLimit(1).minimumScaleFactor(0.8)
                    Text(name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.cyan)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                .padding(.vertical, 4)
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

    private func formatFplField(_ field: FplField, legDtk: Double?, distance: Double?, total: Double?, speed: Double) -> String {
        switch field {
        case .dtk: return legDtk.map(degrees) ?? ""
        case .dis: return distance.map { String(format: "%.1f", $0) } ?? ""
        case .cum: return total.map { String(format: "%.1f", $0) } ?? ""
        case .ete:
            guard let d = distance, speed >= 25 else { return "--:--" }
            return Navigator.formatETE(d / speed * 3600)
        case .eta:
            guard let t = total, speed >= 25 else { return "--:--" }
            return Navigator.formatETA(t / speed * 3600, useUTC: navTimeUTC)
        }
    }

    @ViewBuilder
    private func rowWaypointIcon(_ waypoint: Waypoint, isDestination: Bool) -> some View {
        if waypoint.type == "A" {
            airportSymbol.scaleEffect(0.75).overlay(alignment: .topTrailing) {
                if isDestination {
                    Image(systemName: "flag.fill").font(.system(size: 13)).foregroundStyle(.cyan)
                        .offset(x: 4, y: -5)
                }
            }
        } else if waypoint.ident.hasPrefix("RW") {
            Image(systemName: "diamond.fill").font(.system(size: 14)).foregroundStyle(.cyan)
        } else if waypoint.type == "V" {
            ZStack {
                Image(systemName: "hexagon").font(.system(size: 16, weight: .bold))
                Circle().frame(width: 3, height: 3)
            }.foregroundStyle(.cyan)
        } else if waypoint.type == "N" {
            Image(systemName: "circle.dotted.circle").font(.system(size: 16)).foregroundStyle(magenta)
        } else if waypoint.type == "U" {
            Rectangle().fill(.orange).frame(width: 12, height: 12)
        } else {
            Image(systemName: "triangle.fill").font(.system(size: 13)).foregroundStyle(.cyan)
        }
    }

    /// One waypoint row (Pilot's Guide §3 p. 3-78):
    /// Active leg DTK/DIS in magenta, direct-tap ALT cell with Garmin overbar/underbar notation,
    /// waypoint type icons, inline lowercase role tag (iaf/faf/map/mahp), and parallel track -p tag.
    func row(_ waypoint: Waypoint, index: Int?, total: Double?) -> some View {
        let current = navigator.offPlan == nil ? index != nil && navigator.active == index : index == nil
        let isFromRow = navigator.offPlan == nil && index != nil && navigator.active == (index! + 1)
        let previous = index.flatMap { $0 > 0 ? navigator.plan[$0 - 1].point : nil }
        let distance = current ? navigator.guidance?.distance
            : previous.map { $0.distance(to: waypoint.point) }
        let legDtk: Double? = current ? navigator.guidance?.course
            : previous.map { normalized($0.bearing(to: waypoint.point) - navigator.variation) }
        let speed = values[.groundSpeed] ?? 0
        let leftValue = formatFplField(fplLeftField, legDtk: legDtk, distance: distance, total: total, speed: speed)
        let rightValue = formatFplField(fplRightField, legDtk: legDtk, distance: distance, total: total, speed: speed)
        let destinationRow = index == navigator.plan.count - 1 && waypoint.type == "A"
        var name = book.entries[waypoint.ident]?.name ?? waypoint.kind
        if waypoint.type != "A" { name = waypoint.kind }
        if navigator.hold(for: waypoint) != nil { name += " · hold" }
        let roleTag: String? = {
            if let role = waypoint.leg?.role { return role.rawValue }
            if waypoint.leg?.missed == true && navigator.hold(for: waypoint) != nil { return "mahp" }
            return nil
        }()
        let isParallel = navigator.offsetMiles != 0 && index != nil && waypoint.leg?.kind != .approach && navigator.offPlan == nil
        let shownC = navigator.shownConstraint(waypoint)
        let activeC = navigator.activeConstraint(waypoint)
        let isVnavTarget = index != nil && navigator.vertical?.waypointIndex == index
        let altColor: Color = {
            if isVnavTarget { return magenta }
            if activeC != nil { return .cyan }
            return .white
        }()
        let isTempComped = navigator.tempCompEnabled && (navigator.destTempC ?? 15) < 0 && shownC != nil
        let isPilotEdited = waypoint.target != nil

        return HStack(spacing: 0) {
            Button {
                if let index { show(.waypointOptions(index)) }
                else { openDirectTo(waypoint) }
            } label: {
                HStack(spacing: 4) {
                    if current {
                        Text(index == nil ? "D→" : "↳")
                            .font(.system(size: index == nil ? 17 : 23, weight: .bold))
                            .foregroundStyle(magenta)
                    } else if isFromRow {
                        Rectangle().fill(magenta).frame(width: 4, height: 34).offset(y: 17)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Text(waypoint.ident + (isParallel ? "-p" : ""))
                                .font(.system(size: 23, weight: .bold))
                                .foregroundStyle(current ? magenta : .cyan)
                                .lineLimit(1).minimumScaleFactor(0.75)
                            if let roleTag {
                                Text(roleTag).font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(current ? magenta : .white.opacity(0.85))
                            }
                        }
                        Text(name).font(.system(size: 13)).foregroundStyle(.gray).lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    rowWaypointIcon(waypoint, isDestination: destinationRow)
                }
                .padding(.horizontal, 8)
                .frame(width: 224, height: 70)
                .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(current ? magenta.opacity(0.85) : Color(white: 0.4), lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Direct-tap ALT cell with authentic Garmin overbar/underbar notation (Pilot's Guide §3 p. 3-78).
            Button {
                if let index { show(.constraint(index)) }
            } label: {
                VStack(spacing: 1) {
                    if let c = shownC {
                        ConstraintAltitudeBadge(constraint: c, color: altColor,
                                                tempComp: isTempComped, pilotEdited: isPilotEdited)
                    } else {
                        Text("_____").font(.system(size: 14)).foregroundStyle(.gray.opacity(0.45))
                    }
                    if let limit = waypoint.speed {
                        Text("\(limit)kt").font(.system(size: 12)).foregroundStyle(.cyan)
                    }
                }
                .frame(width: 102, height: 70)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(index == nil)

            Rectangle().fill(Color(white: 0.3)).frame(width: 1, height: 64)
            Text(leftValue)
                .font(.system(size: 18, weight: current ? .bold : .regular).monospacedDigit())
                .foregroundStyle(current ? magenta : .white)
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(width: 78)
            Rectangle().fill(Color(white: 0.3)).frame(width: 1, height: 64)
            Text(rightValue)
                .font(.system(size: 18, weight: current ? .bold : .regular).monospacedDigit())
                .foregroundStyle(current ? magenta : .white)
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
        }
        .frame(height: 70)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.4), lineWidth: 1))
    }

    // MARK: - Menus

    func grid<Content: View>(@ViewBuilder _ keys: () -> Content) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8,
                  content: keys)
    }

    @ViewBuilder
    func waypointOptions(_ index: Int) -> some View {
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

    var flightPlanMenu: some View {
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

    var tempCompPage: some View {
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

    var catalog: some View {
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
}
