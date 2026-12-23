import Foundation

struct Guidance {
    let to: Waypoint
    let course: Double      // magnetic
    let bearing: Double     // magnetic
    let distance: Double
    let cross: Double       // positive when right of course
    let isFrom: Bool
    let fullScale: Double
    let phase: String
    /// Dots of glidepath deflection, positive when the path is below. nil: no glidepath.
    var glide: Double?
    /// The coming turn, shown in the last seconds before it.
    var turn: String?
    var lowAltitude = false
}

/// What a satellite approach is flown as.
func approachMode(_ leg: LegInfo?) -> String {
    if leg?.localizer != nil { return "APR" }
    switch (leg?.service, leg?.glidepath != nil) {
    case ("LPV", true): return "LPV"
    case ("LP", true): return "LP+V"
    case ("LP", false): return "LP"
    case (_, true): return "LNAV+V"
    default: return "LNAV"
    }
}

/// The GPS navigator. It flies the flight plan and drives X-Plane's GPS needles.
/// Run it on one iPad only: the one showing the GTN screen.
@MainActor
final class Navigator: ObservableObject {
    @Published private(set) var plan: [Waypoint] = []
    /// Index in `plan` of the waypoint being flown to.
    @Published private(set) var active: Int?
    /// A Direct-To waypoint that is not in the flight plan.
    @Published private(set) var offPlan: Waypoint?
    @Published private(set) var obsCourse: Double?  // magnetic; sequencing is suspended
    @Published private(set) var guidance: Guidance?
    @Published private(set) var database = NavDatabase.none
    @Published private(set) var isLoading = true

    /// Sequencing is held: at the missed approach point, a hold or vectors.
    @Published private(set) var suspended = false
    /// What the pilot needs to do next.
    @Published private(set) var message: String?

    /// Vectors to final is active ("vtf").
    @Published private(set) var isVectored = false
    /// The pop-up shown on reaching the missed approach point.
    @Published var missedPrompt = false
    /// Missed approach was activated early: sequence through the missed approach
    /// point without suspending.
    private var missedArmed = false
    /// The hold or procedure turn being flown.
    @Published private(set) var pattern: Pattern?
    /// The CDI switches to the localizer by itself once per approach.
    private var switchedToVLOC = false
    /// Parallel track: nautical miles right (+) or left (-) of the flight plan.
    @Published var offsetMiles = 0.0
    /// Every advisory that applies now, and whether any is unread.
    @Published var advisories: [String] = []
    @Published var unread = false
    /// The GFC 500's VNAV: armed by the key, coupled once it is flying the path.
    @Published var vnavArmed = false
    @Published var vnavCoupled = false
    var coupledAt = Date.distantPast
    /// Where the active leg starts after a Direct-To.
    private var origin: GeoPoint?
    private weak var link: XPlaneLink?
    private var timer: Timer?
    private var overriding = false

    init() {
        if let data = UserDefaults.standard.data(forKey: "plan"),
           let saved = try? JSONDecoder().decode([Waypoint].self, from: data) {
            plan = saved
        }
        Task {
            database = await Task.detached { NavDatabase.load() }.value
            isLoading = false
        }
    }

    func attach(_ link: XPlaneLink) {
        self.link = link
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
    }

    // MARK: - Aircraft

    /// Departure and destination airports of the plan, for the charts.
    var planAirports: [String] {
        var seen: [String] = []
        let fields = plan.filter { $0.type == "A" && $0.leg == nil }.map(\.ident)
        let destination = UserDefaults.standard.string(forKey: "destination") ?? ""
        for ident in fields + (plan.contains { $0.leg?.kind == .approach } ? [destination] : [])
        where !ident.isEmpty && !seen.contains(ident) {
            seen.append(ident)
        }
        return seen
    }

    var liveValues: [DataRef: Double] {
        guard let link, link.isLive else { return [:] }
        return link.values
    }

    func command(_ ref: DataRef, _ value: Double) { link?.set(ref, to: value) }

    func keypress(_ command: XCommand) { link?.press(command) }

    var position: GeoPoint? {
        guard let link, link.isLive, let lat = link.values[.latitude], let lon = link.values[.longitude]
        else { return nil }
        return GeoPoint(lat: lat, lon: lon)
    }

    /// Degrees east: true = magnetic + variation.
    var variation: Double {
        guard let t = link?.values[.trueHeading], let m = link?.values[.magHeading] else { return 0 }
        return normalized(t - m + 180) - 180
    }

    /// Where the active leg begins, for drawing it.
    var legStart: GeoPoint? {
        if offPlan != nil { return origin }
        return active.flatMap { start(of: $0) }
    }

    var target: Waypoint? {
        if let offPlan { return offPlan }
        guard let active, plan.indices.contains(active) else { return nil }
        return plan[active]
    }

    // MARK: - Editing

    func insert(_ waypoint: Waypoint, at index: Int) {
        let index = min(max(index, 0), plan.count)
        plan.insert(waypoint, at: index)
        if let current = active, index <= current { active = current + 1 }
        save()
        activatePlan()
    }

    /// As on a GTN, a plan that is not yet being flown starts navigating by
    /// itself, on the leg closest to the aircraft.
    func activatePlan() {
        guard target == nil, plan.count > 1, let position else { return }
        func detour(_ index: Int) -> Double {
            position.distance(to: plan[index - 1].point) + position.distance(to: plan[index].point)
                - plan[index - 1].point.distance(to: plan[index].point)
        }
        let legs = (1..<plan.count).filter { plan[$0].leg?.missed != true }
        if let closest = legs.min(by: { detour($0) < detour($1) }) { activateLeg(closest) }
    }

    func remove(at index: Int) {
        guard plan.indices.contains(index) else { return }
        plan.remove(at: index)
        if let current = active {
            if index < current { active = current - 1 }
            else if index == current { stop() }
        }
        save()
    }

    func clear() {
        stop()
        plan = []
        save()
    }

    func directTo(_ waypoint: Waypoint, course: Double? = nil) {
        guard let position else { return }
        suspended = false
        isVectored = false
        pattern = nil
        offsetMiles = 0
        // A course to the waypoint is a line drawn back from it.
        origin = course.map { waypoint.point.moved(30, course: normalized($0 + variation + 180)) } ?? position
        obsCourse = nil
        if let index = plan.firstIndex(of: waypoint) {
            active = index
            offPlan = nil
        } else {
            active = nil
            offPlan = waypoint
        }
        update()
    }

    /// Fly the leg that ends at this flight plan waypoint.
    func activateLeg(_ index: Int) {
        guard plan.indices.contains(index) else { return }
        pattern = nil
        guard index > 0 else { return directTo(plan[0]) }
        offPlan = nil
        obsCourse = nil
        origin = nil
        suspended = false
        isVectored = false
        active = index
        // Some legs start from wherever the aircraft is.
        if plan[index].leg?.direct == true { origin = position }
        update()
    }

    func stop() {
        active = nil
        offPlan = nil
        origin = nil
        obsCourse = nil
        suspended = false
        isVectored = false
        missedPrompt = false
        missedArmed = false
        pattern = nil
        message = nil
        guidance = nil
        offsetMiles = 0
        vnavArmed = false
        vnavCoupled = false
        // Release even if this run never took over: an earlier one may have.
        overriding = true
        release()
    }

    func toggleOBS() {
        obsCourse = obsCourse == nil ? guidance.map { $0.course.rounded() } : nil
    }

    func turnOBS(_ degrees: Double) {
        if let obsCourse { self.obsCourse = normalized(obsCourse + degrees) }
    }

    /// Flight plan menu, Invert. Procedures only run one way, so they come out.
    func invert() {
        stop()
        plan = plan.filter { $0.leg == nil }.reversed()
        save()
        activatePlan()
    }

    // MARK: - VNAV, timers and user waypoints

    /// The current vertical profile, when there is an altitude ahead.
    @Published private(set) var vertical: VerticalPath?
    @Published var vnavOn = true
    @Published var vnavAngle = 3.0

    private func updateVNAV() {
        guard vnavOn, let altitude = link?.values[.altitude], let speed = link?.values[.groundSpeed] else {
            vertical = nil
            return
        }
        vertical = verticalPath(altitude: altitude, speed: speed, angle: vnavAngle)
    }

    func edit(_ index: Int, _ change: (inout Waypoint) -> Void) {
        change(&plan[index])
        save()
    }

    /// The flight timer: when it was started, and time banked before that.
    @Published var timerStart: Date?
    @Published var timerBanked: TimeInterval = 0
    /// Counting down from this many seconds; 0 counts up.
    @Published var timerFrom: TimeInterval = 0

    @Published private(set) var userWaypoints: [Waypoint] = {
        guard let data = UserDefaults.standard.data(forKey: "userWaypoints"),
              let saved = try? JSONDecoder().decode([Waypoint].self, from: data) else { return [] }
        return saved
    }()

    func markPosition() {
        guard let position else { return }
        var number = 1
        while userWaypoints.contains(where: { $0.ident == String(format: "USR%02d", number) }) { number += 1 }
        userWaypoints.append(Waypoint(ident: String(format: "USR%02d", number), type: "U",
                                      lat: position.lat, lon: position.lon, region: ""))
        saveUserWaypoints()
    }

    func deleteUserWaypoint(_ waypoint: Waypoint) {
        userWaypoints.removeAll { $0 == waypoint }
        saveUserWaypoints()
    }

    private func saveUserWaypoints() {
        UserDefaults.standard.set(try? JSONEncoder().encode(userWaypoints), forKey: "userWaypoints")
    }

    /// Exact identifiers, the pilot's own waypoints first.
    func find(_ ident: String) -> [Waypoint] {
        userWaypoints.filter { $0.ident == ident.uppercased() } + database.find(ident, near: position)
    }

    /// Drives the needles to the self-test values while its page is open.
    var selfTest = false

    // MARK: - Holds and airways

    func hold(for waypoint: Waypoint) -> HoldSpec? {
        waypoint.hold ?? waypoint.leg?.holdCourse.map {
            HoldSpec(course: $0, right: waypoint.leg?.holdTurn != "L")
        }
    }

    func setHold(_ spec: HoldSpec?, at index: Int) {
        guard plan.indices.contains(index) else { return }
        let flying = offPlan == nil && active == index
        plan[index].hold = spec
        plan[index].leg?.holdCourse = nil
        if flying && pattern != nil {
            pattern = nil
            suspended = false
        }
        save()
    }

    /// Direct-To a hold, from the Direct-To window.
    func activateHold(_ spec: HoldSpec, at waypoint: Waypoint) {
        var held = waypoint
        held.hold = spec
        directTo(held)
    }

    /// Adds an airway after its entry waypoint.
    func loadAirway(_ points: [Waypoint], after index: Int) {
        guard plan.indices.contains(index), let exit = points.last else { return }
        let target = self.target
        // If the exit is already the next waypoint, the airway ends there.
        if plan.indices.contains(index + 1), plan[index + 1].ident == exit.ident { plan.remove(at: index + 1) }
        plan.insert(contentsOf: points, at: index + 1)
        if let target, offPlan == nil, active != nil { active = plan.firstIndex(of: target) }
        save()
        activatePlan()
    }

    /// Takes out an airway's fixes, keeping its entry and exit.
    func removeAirway(_ name: String) {
        guard let last = plan.lastIndex(where: { $0.airway == name }) else { return }
        let target = self.target
        plan[last].airway = nil
        plan.removeAll { $0.airway == name }
        if let target, offPlan == nil, active != nil {
            active = plan.firstIndex(of: target)
            if active == nil { stop() }
        }
        save()
        activatePlan()
    }

    /// The Direct-To window's Remove key: back to the flight plan.
    func removeDirect() {
        stop()
        activatePlan()
    }

    // MARK: - Catalog

    /// Stored flight plans.
    @Published private(set) var catalog: [[Waypoint]] = {
        guard let data = UserDefaults.standard.data(forKey: "catalog"),
              let saved = try? JSONDecoder().decode([[Waypoint]].self, from: data) else { return [] }
        return saved
    }()

    func storePlan() {
        guard !plan.isEmpty, catalog.count < 99, !catalog.contains(plan) else { return }
        catalog.append(plan)
        saveCatalog()
    }

    func activateStored(_ index: Int, inverted: Bool) {
        guard catalog.indices.contains(index) else { return }
        stop()
        plan = catalog[index]
        if inverted {
            invert()
        } else {
            save()
            activatePlan()
        }
    }

    func deleteStored(_ index: Int) {
        guard catalog.indices.contains(index) else { return }
        catalog.remove(at: index)
        saveCatalog()
    }

    func deleteAllStored() {
        catalog = []
        saveCatalog()
    }

    private func saveCatalog() {
        UserDefaults.standard.set(try? JSONEncoder().encode(catalog), forKey: "catalog")
    }

    // MARK: - Procedures

    /// Puts a procedure into the flight plan, replacing one of the same kind.
    /// Returns the index of its first waypoint.
    @discardableResult
    func load(_ legs: [Waypoint], kind: ProcedureKind, airport: Waypoint) -> Int {
        let target = self.target
        plan.removeAll { $0.leg?.kind == kind }
        var start: Int
        switch kind {
        case .departure:
            if plan.first?.ident != airport.ident { plan.insert(airport, at: 0) }
            start = 1
        case .arrival:
            start = plan.firstIndex { $0.leg?.kind == .approach }
                ?? plan.lastIndex { $0.ident == airport.ident && $0.type == "A" } ?? plan.count
        case .approach:
            // The approach ends at the runway, so the airport itself comes out.
            if plan.count > 1, plan.last?.ident == airport.ident { plan.removeLast() }
            start = plan.count
        }
        plan.insert(contentsOf: legs, at: start)
        // Keep flying what was being flown.
        if let target, let index = plan.firstIndex(of: target) {
            active = index
            offPlan = nil
        } else if active != nil {
            stop()
        }
        save()
        // A departure or arrival is flown with the rest of the plan. An approach
        // waits for Activate.
        if kind != .approach { activatePlan() }
        return start
    }

    func activateProcedure(at start: Int) {
        guard plan.indices.contains(start) else { return }
        switchedToVLOC = false
        missedArmed = false
        directTo(plan[start])
    }

    func removeProcedure(_ kind: ProcedureKind) {
        if target?.leg?.kind == kind { stop() }
        let target = self.target
        plan.removeAll { $0.leg?.kind == kind }
        if let target, active != nil { active = plan.firstIndex(of: target) }
        save()
    }

    var hasApproach: Bool { plan.contains { $0.leg?.kind == .approach } }
    var approachStart: Int? { plan.firstIndex { $0.leg?.kind == .approach } }

    /// GTN pilot guide: activated early, guidance stays on the final approach
    /// course to the missed approach point and then sequences on by itself.
    func activateMissed() {
        guard let index = plan.firstIndex(where: { $0.leg?.missed == true }) else { return }
        missedPrompt = false
        if let current = active, current < index, plan[current].leg?.kind == .approach, !suspended {
            missedArmed = true
        } else if suspended && target?.leg?.role == .map {
            unsuspend()
        } else {
            offPlan = nil
            obsCourse = nil
            suspended = false
            sequence(to: index)
            update()
        }
    }

    /// Join the final approach course outside the final approach fix.
    func vectorsToFinal(from start: Int) {
        guard let faf = plan.indices.first(where: { $0 >= start && plan[$0].leg?.role == .faf }) else { return }
        offPlan = nil
        obsCourse = nil
        origin = nil
        suspended = false
        switchedToVLOC = false
        missedArmed = false
        pattern = nil
        isVectored = true
        active = faf
        update()
    }

    /// The UNSUSP key: let sequencing carry on.
    func unsuspend() {
        missedPrompt = false
        suspended = false
        // In a hold, sequencing carries on at the next crossing of the fix.
        if pattern != nil { return update() }
        if let index = active, index + 1 < plan.count { sequence(to: index + 1) }
        update()
    }

    private func sequence(to index: Int) {
        pattern = nil
        isVectored = false
        origin = plan[index].leg?.direct == true ? position : nil
        active = index
    }

    /// Hands the GPS needles back to X-Plane.
    func release() {
        guard overriding else { return }
        link?.write("sim/operation/override/override_gps", 0)
        overriding = false
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(plan), forKey: "plan")
    }

    // MARK: - Guidance

    private func start(of index: Int) -> GeoPoint? {
        origin ?? (index > 0 ? plan[index - 1].point : nil)
    }

    private func update() {
        defer { refreshAdvisories() }
        if selfTest { return driveSelfTest() }
        guard let link, let position, let to = target else {
            vertical = nil
            guidance = nil
            release()
            return
        }
        let variation = variation
        let leg = to.leg
        if pattern != nil && obsCourse == nil {
            return flyPattern(to, from: position, link: link)
        }
        var inbound: Double
        if let obsCourse {
            inbound = normalized(obsCourse + variation)
        } else if isVectored, let index = active, index + 1 < plan.count {
            inbound = normalized(plan[index + 1].point.bearing(to: to.point) + 180)
        } else if origin == nil, let course = leg?.course {
            inbound = normalized(course + variation)
        } else if let start = offPlan != nil ? origin : active.flatMap({ start(of: $0) }),
                  start.distance(to: to.point) > 0.05 {
            inbound = normalized(to.point.bearing(to: start) + 180)
        } else {
            inbound = position.bearing(to: to.point)
        }
        var track = position.track(to: to.point, inbound: inbound)
        // A parallel track ends at the approach, and does not apply off the plan.
        if offsetMiles != 0 {
            if leg?.kind == .approach { offsetMiles = 0 }
            else if offPlan == nil && obsCourse == nil { track.cross -= offsetMiles }
        }
        let distance = position.distance(to: to.point)
        let speed = link.values[.groundSpeed] ?? 0
        let altitude = link.values[.altitude] ?? 0

        // Vectors to final waits while the aircraft is past the FAF.
        let established = track.remaining > 0 && abs(track.cross) < 1
        if isVectored && suspended && established { suspended = false }
        if isVectored && track.remaining < -0.2 && leg?.role == .faf { suspended = true }

        let spec = hold(for: to)
        let reverses = spec != nil || leg?.reversal != nil
        if obsCourse == nil, !suspended, speed > 40, track.remaining <= 0.05, reverses {
            startPattern(to, spec: spec, speed: speed)
            return update()
        }

        var turnAdvice: String?
        if obsCourse == nil, !suspended, !reverses, let index = active {
            if let target = leg?.untilAltitude {
                if altitude >= target, index + 1 < plan.count {
                    sequence(to: index + 1)
                    return update()
                }
            } else if speed > 40 {
                if leg?.role == .map || leg?.vectors == true {
                    // These are flown over, then sequencing waits for the pilot.
                    if track.remaining <= 0.05 {
                        if leg?.role == .map && missedArmed && index + 1 < plan.count {
                            missedArmed = false
                            sequence(to: index + 1)
                            return update()
                        }
                        suspended = true
                        if leg?.role == .map { missedPrompt = true }
                    }
                } else if index + 1 < plan.count {
                    let next = plan[index + 1]
                    let turn = next.leg?.course.map { normalized($0 + variation) }
                        ?? to.point.bearing(to: next.point)
                    let early = leg?.flyOver == true ? 0.05 : lead(speed: speed, from: inbound, to: turn)
                    let change = normalized(turn - inbound + 180) - 180
                    let seconds = max(Int((track.remaining - early) / speed * 3600), 0)
                    if seconds <= 10 && abs(change) >= 10 {
                        turnAdvice = String(format: "TURN %@ %03.0f° %ds", change > 0 ? "R" : "L",
                                            normalized(turn - variation), seconds)
                    }
                    if track.remaining <= early && (!isVectored || abs(track.cross) < 1) {
                        sequence(to: index + 1)
                        return update()
                    }
                }
            }
        }

        // The final approach: the runway (missed approach point) is next.
        let onFinal = leg?.role == .map && !suspended
        let airports = [plan.first, plan.last, offPlan].compactMap { $0 }.filter { $0.type == "A" }
        let nearProcedure = leg != nil || airports.contains { position.distance(to: $0.point) < 30 }
        var fullScale = nearProcedure ? 1.0 : 2.0
        var phase = nearProcedure ? "TERM" : "ENR"
        if onFinal {
            fullScale = 0.3
            phase = approachMode(leg)
        } else if leg?.kind == .departure {
            phase = "DPRT"
        } else if leg?.missed == true {
            phase = "MAPR"
        } else if leg?.kind == .approach && leg?.role == .faf && distance < 2 && track.remaining > 0 {
            // The needle tightens over the last 2 NM to the final approach fix.
            fullScale = 0.3 + 0.7 * distance / 2
            let end = active.flatMap { index in plan[index...].first { $0.leg?.role == .map }?.leg }
            phase = approachMode(end ?? leg)
        }

        var new = Guidance(to: to, course: normalized(track.course - variation),
                           bearing: normalized(position.bearing(to: to.point) - variation),
                           distance: distance, cross: track.cross, isFrom: track.remaining < 0,
                           fullScale: fullScale, phase: phase)

        // Advisory glidepath, from the final approach fix to the runway.
        if !suspended, let index = active,
           let end = plan.indices.first(where: { $0 >= index && plan[$0].leg?.role == .map }),
           let angle = plan[end].leg?.glidepath, let threshold = plan[end].leg?.altitude,
           end == index || (end == index + 1 && distance < 3) {
            let miles = end == index ? distance : distance + to.point.distance(to: plan[end].point)
            let feet = miles * 6076.12
            let path = threshold + feet * tan(angle.radians)
            let perDot = max(feet * tan(0.7.radians) / 2.5, 20)
            new.glide = min(max((altitude - path) / perDot, -2.5), 2.5)
        }

        new.turn = turnAdvice
        // GTN: an alert when well below the final approach fix altitude near it.
        if !suspended && leg?.role == .faf && distance < 2, let floor = leg?.altitude {
            new.lowAltitude = altitude < floor - 164
        }
        switchToLocalizer(leg, cross: track.cross, distance: distance, link: link)
        guidance = new
        message = advice(leg, link: link)
        if new.lowAltitude { message = "LOW ALT" }
        updateVNAV()
        flyVNAV()
        drive(new, speed: speed)
    }

    private func startPattern(_ to: Waypoint, spec: HoldSpec?, speed: Double) {
        let variation = variation
        if let spec {
            let heading = link?.values[.trueHeading] ?? 0
            // A hold published as a course reversal is flown once, unless the
            // pilot has set up their own hold at that fix.
            let once = to.hold == nil && to.leg?.holdOnce == true
            pattern = .hold(fix: to.point, inbound: normalized(spec.course + variation), right: spec.right,
                            length: spec.miles ?? speed * spec.minutes / 60,
                            // Turn diameter at standard rate.
                            width: max(speed / 188.5, 1), heading: heading, once: once)
            suspended = !once
        } else if let leg = to.leg?.reversal {
            pattern = .procedureTurn(fix: to.point, leg: normalized(leg + variation),
                                     right: to.leg?.holdTurn != "L", speed: speed)
            suspended = false
        }
        origin = nil
    }

    private func flyPattern(_ fix: Waypoint, from position: GeoPoint, link: XPlaneLink) {
        guard var flying = pattern else { return }
        let speed = link.values[.groundSpeed] ?? 0
        let inbound = flying.course(flying.index)
        let track = position.track(to: flying.end, inbound: inbound)
        let atFix = flying.end == flying.fix
        let last = flying.index + 2 == flying.points.count
        let early = atFix || last ? 0.05 : lead(speed: speed, from: inbound, to: flying.course(flying.index + 1))
        if speed > 40 && track.remaining <= early {
            if atFix && !suspended {
                // Done: a course reversal, or UNSUSP was pressed.
                pattern = nil
                if let index = active, index + 1 < plan.count, offPlan == nil {
                    sequence(to: index + 1)
                } else {
                    origin = position
                    suspended = true
                }
            } else {
                flying.index = last ? flying.loop ?? 0 : flying.index + 1
                pattern = flying
            }
            return update()
        }
        let variation = variation
        let new = Guidance(to: fix, course: normalized(track.course - variation),
                           bearing: normalized(position.bearing(to: flying.end) - variation),
                           distance: position.distance(to: fix.point), cross: track.cross,
                           isFrom: false, fullScale: 1, phase: "TERM")
        guidance = new
        if flying.loop == nil {
            message = "\(flying.name): sequences on by itself"
        } else {
            message = suspended ? "\(flying.name): tap UNSUSP to leave at the fix" : "Leaving the hold at the fix"
        }
        drive(new, speed: speed)
    }

    /// GTN pilot guide: the CDI goes from GPS to VLOC within 1.2 NM of the final
    /// course, 2 to 15 NM from the final approach fix.
    private func switchToLocalizer(_ leg: LegInfo?, cross: Double, distance: Double, link: XPlaneLink) {
        guard !switchedToVLOC, !suspended, leg?.role == .faf, let frequency = leg?.localizer,
              link.values[.source] == 2, link.values[.nav1Active] == Double(frequency),
              abs(cross) < 1.2, distance > 2, distance < 15 else { return }
        switchedToVLOC = true
        link.set(.source, to: 0)
    }

    private func advice(_ leg: LegInfo?, link: XPlaneLink) -> String? {
        if suspended {
            if leg?.role == .map { return "Missed approach point: tap UNSUSP for the missed approach" }
            if isVectored { return "Sequencing resumes once established before the FAF" }
            return "Expect vectors"
        }
        if let target = leg?.untilAltitude { return String(format: "Climb to %.0f ft", target) }
        if let frequency = leg?.localizer, link.values[.nav1Active] != Double(frequency) {
            return String(format: "Make the localizer %.2f the active NAV frequency", Double(frequency) / 100)
        }
        return leg?.altitudeText
    }

    /// How far before a waypoint to start the turn: a 25 degree bank at this speed.
    private func lead(speed: Double, from: Double, to: Double) -> Double {
        let change = min(abs(normalized(to - from + 180) - 180), 120)
        let metersPerSecond = speed * 0.514444
        let radius = metersPerSecond * metersPerSecond / (9.81 * tan(25.0.radians)) / 1852
        return max(radius * tan(change.radians / 2), 0.1)
    }

    /// CDI half left, glideslope half up, TO flag, course as selected.
    private func driveSelfTest() {
        guard let link else { return }
        link.write("sim/operation/override/override_gps", 1)
        overriding = true
        let course = link.values[.course] ?? 0
        for (name, value) in [("gps_course_degtm", course), ("gps_hdef_dot", -1.25), ("gps_fromto", 1),
                              ("gps_has_glideslope", 1), ("gps_vdef_dot", -1.25)] {
            link.write("sim/cockpit/radios/" + name, value)
        }
    }

    private func drive(_ g: Guidance, speed: Double) {
        guard let link else { return }
        if !overriding {
            link.write("sim/operation/override/override_gps", 1)
            overriding = true
        }
        // Full scale is 2.5 dots. Positive dots: the course is to the right.
        let perDot = g.fullScale / 2.5
        let dots = min(max(-g.cross / perDot, -2.5), 2.5)
        let toward = cos((g.bearing - (link.values[.magHeading] ?? g.bearing)).radians)
        let closing = max(speed * toward, 0)
        let heading = link.values[.magHeading] ?? 0
        let radios: [(String, Double)] = [
            ("gps_course_degtm", g.course),
            ("gps_course_degtm2", g.course),
            ("gps_hdef_dot", dots),
            ("gps_hdef_dot2", dots),
            ("gps_hdef_nm_per_dot", perDot),
            ("gps_fromto", g.isFrom ? 2 : 1),
            ("gps_fromto2", g.isFrom ? 2 : 1),
            ("gps_has_glideslope", g.glide == nil ? 0 : 1),
            ("gps_vdef_dot", g.glide ?? 0),
            ("gps_vdef_dot2", g.glide ?? 0),
            ("gps_slope_degt", g.to.leg?.glidepath ?? 3),
            ("gps_has_dme", 1),
            ("gps_dme_dist_m", g.distance),  // nautical miles, despite the name
            ("gps_dme_speed_kts", closing),
            ("gps_dme_time_secs", closing > 30 ? g.distance / closing * 60 : 0),  // minutes
            ("gps_dir_degt", normalized(g.bearing - heading)),
        ]
        for (name, value) in radios {
            link.write("sim/cockpit/radios/" + name, value)
        }
    }
}
