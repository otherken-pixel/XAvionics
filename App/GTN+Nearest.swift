import SwiftUI

extension GTNView {
    // MARK: - Nearest

    static let categories: [(code: String, name: String)] = [
        ("A", "Airport"), ("F", "INT"), ("V", "VOR"), ("N", "NDB"),
        ("U", "User Waypoint"), ("S", "Airspace"), ("C", "ARTCC"), ("R", "FSS")]

    var nearest: some View {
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
    func symbol(_ code: String) -> some View {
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

    var airportSymbol: some View {
        ZStack {
            Circle().fill(magenta).frame(width: 24, height: 24)
            Rectangle().fill(magenta).frame(width: 34, height: 7)
            Rectangle().fill(magenta).frame(width: 7, height: 34)
            Capsule().fill(.white).frame(width: 22, height: 4).rotationEffect(.degrees(20))
        }
        .frame(width: 34, height: 34)
    }

    func nearList(_ type: String) -> [Waypoint] {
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
    var nearAirspaces: [(space: MapData.Airspace, distance: Double)] {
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

    func nearestList(_ type: String) -> some View {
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
                    set(comStandbyRef, Double(radio.khz))
                }
                .frame(width: 118)
            }
        }
    }
}
