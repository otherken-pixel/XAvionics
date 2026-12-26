import Foundation
import AudioToolbox

struct Guidance: Equatable {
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
    if leg?.service == "VISUAL" { return "VISUAL" }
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
@MainActor
final class Navigator: ObservableObject {
    @Published var plan: [Waypoint] = []
    /// Index in `plan` of the waypoint being flown to.
    @Published var active: Int?
    /// A Direct-To waypoint that is not in the flight plan.
    @Published var offPlan: Waypoint?
    @Published var obsCourse: Double?  // magnetic; sequencing is suspended
    @Published private(set) var guidance: Guidance?
    @Published private(set) var database = NavDatabase.none
    @Published private(set) var runwayElevations: [String: Double] = [:]
    @Published private(set) var isLoading = true
    private var lastDestinationIdent = ""

    /// Sequencing is held: at the missed approach point, a hold or vectors.
    @Published var suspended = false
    /// What the pilot needs to do next.
    @Published var message: String?

    /// Vectors to final is active ("vtf").
    @Published var isVectored = false
    /// The pop-up shown on reaching the missed approach point.
    @Published var missedPrompt = false
    /// Pop-up asking whether to fly a published Hold-in-Lieu of Procedure Turn (HILPT).
    @Published var hilptPrompt = false
    var hilptDeclinedIndex: Int?
    /// Missed approach was activated early: sequence through the missed approach
    /// point without suspending.
    var missedArmed = false
    /// The hold or procedure turn being flown.
    @Published var pattern: Pattern?
    /// The CDI switches to the localizer by itself once per approach.
    var switchedToVLOC = false
    /// Garmin GTN System -> CDI Setup -> Auto-Switch GPS to VLOC.
    @Published var cdiAutoSwitch: Bool {
        didSet { UserDefaults.standard.set(cdiAutoSwitch, forKey: "cdiAutoSwitch") }
    }
    /// Parallel track: nautical miles right (+) or left (-) of the flight plan.
    @Published var offsetMiles = 0.0
    /// Every advisory that applies now, and whether any is unread.
    @Published var advisories: [String] = []
    @Published var unread = false
    /// The GFC 500's VNAV: armed by the key, coupled once it is flying the path.
    @Published var vnavArmed = false
    @Published var vnavCoupled = false
    /// Set when leveling off at an intermediate VNAV constraint above ALT SEL (`ALTV`).
    @Published var vnavAltCaptured: Double?
    var vnavDirectTargetIndex: Int?
    var vnavDirectAngle: Double?
    var coupledAt = Date.distantPast
    /// Cold Temperature Compensation (Flight Plan Menu -> Temperature COMP).
    @Published var tempCompEnabled = false
    @Published var destTempC: Double?
    /// Recently viewed/selected waypoints for FastFind "Recent" tab.
    @Published private(set) var recentWaypoints: [Waypoint] = []
    /// Flight plans received from ForeFlight / Flight Stream awaiting pilot review.
    @Published private(set) var pendingImports: [ImportedFlightPlan] = {
        guard let data = UserDefaults.standard.data(forKey: "pendingImports"),
              let saved = try? JSONDecoder().decode([ImportedFlightPlan].self, from: data) else { return [] }
        return saved
    }()
    /// True when this device is a Companion synced to a Master device (suppresses X-Plane GPS override).
    var isCompanionSlave = false
    /// True when `XPlaneFMSBridge` is connected to X-Plane's G1000/FMS so native G1000 GPS can drive the AP
    /// without fighting `override_gps = 1` during normal en-route legs.
    var fmsBridgeConnected = false
    /// Where the active leg starts after a Direct-To.
    var origin: GeoPoint?
    weak var link: XPlaneLink?
    private var timer: Timer?
    var overriding = false
    private var lastSlewedCourse: Double?
    private var lastDriveWriteAt: Date = .distantPast
    var lastDrivenRadios: [String: Double] = [:]
    private var lastFullDriveAt = Date.distantPast

    init() {
        if UserDefaults.standard.object(forKey: "cdiAutoSwitch") == nil {
            cdiAutoSwitch = true
        } else {
            cdiAutoSwitch = UserDefaults.standard.bool(forKey: "cdiAutoSwitch")
        }
        if let data = UserDefaults.standard.data(forKey: "plan"),
           let saved = try? JSONDecoder().decode([Waypoint].self, from: data) {
            plan = saved
        }
        Task {
            async let dbTask = Task.detached { NavDatabase.load() }.value
            async let rwyTask = NavLibrary.runways()
            database = await dbTask
            runwayElevations = await rwyTask.elevations
            isLoading = false
        }
    }

    func attach(_ link: XPlaneLink) {
        self.link = link
        link.onGoAround = { [weak self] in self?.handleGoAround() }
        link.onPitchWheel = { [weak self] in self?.cancelVNAVForPitchWheel() }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
    }

    func noteRecent(_ waypoint: Waypoint) {
        recentWaypoints = Array(([waypoint] + recentWaypoints.filter { $0.ident != waypoint.ident }).prefix(20))
    }

    // MARK: - Aircraft

    /// Departure and destination airports of the plan, for the charts.
    var planAirports: [String] {
        var seen: [String] = []
        let fields = plan.filter { $0.type == "A" && $0.leg == nil }.map(\.ident)
        let destination = UserDefaults.standard.string(forKey: SettingKey.destination) ?? ""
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

    /// Localizer info for the loaded approach, used for the PFD Cyan Preview (Ghost) CDI needle.
    var loadedLocalizer: (frequency: Int, ident: String?, course: Double?)? {
        guard let leg = plan.first(where: { $0.leg?.localizer != nil })?.leg,
              let freq = leg.localizer else { return nil }
        let finalLeg = plan.first(where: { $0.leg?.role == .map })?.leg
            ?? plan.first(where: { $0.leg?.role == .faf })?.leg
        return (freq, leg.localizerIdent, finalLeg?.course)
    }

    /// Active loaded approach name (e.g. "RNAV 02" or "ILS 18C") for automatic chart selection.
    var loadedProcedureName: String? {
        plan.first(where: { $0.leg?.kind == .approach })?.leg?.name
            ?? plan.first(where: { $0.leg?.kind == .arrival })?.leg?.name
            ?? plan.first(where: { $0.leg?.kind == .departure })?.leg?.name
    }

    // MARK: - Editing

    func insert(_ waypoint: Waypoint, at index: Int) {
        noteRecent(waypoint)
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

    /// Replaces the active flight plan (used by Offline Training Scenarios).
    func loadScenarioPlan(_ waypoints: [Waypoint], destination: String?) {
        stop()
        plan = waypoints
        if let destination, !destination.isEmpty {
            UserDefaults.standard.set(destination, forKey: SettingKey.destination)
        }
        save()
        if plan.count > 1 {
            activateLeg(1)
        }
    }

    // MARK: - Keeping the real plan out of the Offline Trainer

    private struct LivePlan: Codable {
        var plan: [Waypoint]
        var destination: String
        var flying: NavigatorSyncSnapshot.Flying?
    }

    /// Puts the pilot's own plan aside before a training scenario loads its route. Kept on disk, because
    /// the app may be closed while training. A plan already put aside is left alone.
    func setAsideLivePlan() {
        let defaults = UserDefaults.standard
        guard defaults.data(forKey: "livePlan") == nil else { return }
        let live = LivePlan(plan: plan, destination: defaults.string(forKey: SettingKey.destination) ?? "",
                            flying: flying)
        defaults.set(try? JSONEncoder().encode(live), forKey: "livePlan")
    }

    /// Brings the pilot's own plan back after training.
    func restoreLivePlan() {
        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey: "livePlan"),
              let live = try? JSONDecoder().decode(LivePlan.self, from: data) else { return }
        defaults.removeObject(forKey: "livePlan")
        stop()
        plan = live.plan
        if let saved = live.flying, saved.active.map(plan.indices.contains) ?? true { flying = saved }
        defaults.set(live.destination, forKey: SettingKey.destination)
        tempCompEnabled = false
        destTempC = nil
        save()
    }

    func directTo(_ waypoint: Waypoint, course: Double? = nil) {
        noteRecent(waypoint)
        guard let position else { return }
        suspended = false
        isVectored = false
        pattern = nil
        offsetMiles = 0
        hilptPrompt = false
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
        hilptPrompt = false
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
        hilptPrompt = false
        hilptDeclinedIndex = nil
        missedArmed = false
        pattern = nil
        message = nil
        guidance = nil
        offsetMiles = 0
        vnavArmed = false
        vnavCoupled = false
        vnavAltCaptured = nil
        vnavDirectTargetIndex = nil
        vnavDirectAngle = nil
        lastSlewedCourse = nil
        // Release even if this run never took over: an earlier one may have.
        overriding = true
        release()
    }

    /// GTN 1 toggles GPS (2) <-> VLOC1 (0); GTN 2 toggles GPS (2) <-> VLOC2 (1).
    func toggleCDI(unit: Int = 1) {
        let vlocValue: Double = unit == 2 ? 1 : 0
        let current = liveValues[.source] ?? 2
        command(.source, Int(current) == 2 ? vlocValue : 2)
    }

    func toggleOBS() {
        if obsCourse == nil {
            let initial = (guidance?.course ?? liveValues[.course] ?? 0).rounded()
            obsCourse = normalized(initial)
            pattern = nil
            command(.course, normalized(initial))
        } else {
            obsCourse = nil
        }
        update()
    }

    func turnOBS(_ degrees: Double) {
        if let obsCourse {
            let next = normalized(obsCourse + degrees)
            self.obsCourse = next
            command(.course, next)
        }
    }

    /// Called when the pilot turns the PFD CRS knob while in GPS OBS mode.
    func setOBSCourse(_ degrees: Double) {
        guard obsCourse != nil else { return }
        obsCourse = normalized(degrees)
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
            if vertical != nil { vertical = nil }
            return
        }
        let next = verticalPath(altitude: altitude, speed: speed, angle: vnavAngle)
        if vertical != next { vertical = next }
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
        addUserWaypoint(name: nil, point: position)
    }

    /// Creates a user waypoint at an explicit coordinate (e.g. Radial/Distance or Lat/Lon).
    func addUserWaypoint(name: String?, point: GeoPoint) {
        let ident: String
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty {
            ident = name.trimmingCharacters(in: .whitespaces).uppercased()
        } else {
            var number = 1
            while userWaypoints.contains(where: { $0.ident == String(format: "USR%02d", number) }) { number += 1 }
            ident = String(format: "USR%02d", number)
        }
        let wp = Waypoint(ident: ident, type: "U", lat: point.lat, lon: point.lon, region: "")
        userWaypoints.removeAll { $0.ident == ident }
        userWaypoints.append(wp)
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
        let upper = ident.uppercased()
        return userWaypoints.filter { $0.ident == upper } + database.find(upper, near: position)
    }

    /// Garmin FastFind prefix autocomplete, nearest first.
    func fastFind(_ prefix: String, typeFilter: String? = nil, limit: Int = 12) -> [Waypoint] {
        let upper = prefix.uppercased()
        guard !upper.isEmpty else { return [] }
        let userMatches = userWaypoints.filter { $0.ident.hasPrefix(upper) && (typeFilter == nil || $0.type == typeFilter) }
        let dbMatches = database.findPrefix(upper, near: position, typeFilter: typeFilter, limit: limit)
        var combined: [Waypoint] = []
        var seen = Set<String>()
        for wp in userMatches + dbMatches {
            let key = "\(wp.ident)-\(wp.region)-\(wp.type)"
            if seen.insert(key).inserted { combined.append(wp) }
            if combined.count >= limit { break }
        }
        return combined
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

    // MARK: - Flight Stream / Connext Import Queue

    /// Parses and queues a flight plan received from ForeFlight (never silently overwrites active plan).
    @discardableResult
    func receiveImportedText(_ text: String, source: String) -> ImportedFlightPlan? {
        guard let imported = FlightPlanImport.parse(text: text, source: source, database: database,
                                                    near: position, variation: variation) else { return nil }
        enqueueImport(imported)
        return imported
    }

    @discardableResult
    func receiveImportedFile(_ url: URL) -> ImportedFlightPlan? {
        guard let imported = FlightPlanImport.parse(fileURL: url, database: database,
                                                    near: position, variation: variation) else { return nil }
        enqueueImport(imported)
        return imported
    }

    /// Parses imported route text off the main actor, then enqueues the result on `@MainActor`.
    @discardableResult
    func receiveImportedTextAsync(_ text: String, source: String) async -> ImportedFlightPlan? {
        let db = database
        let pos = position
        let magVar = variation
        let imported = await Task.detached(priority: .userInitiated) {
            FlightPlanImport.parse(text: text, source: source, database: db, near: pos, variation: magVar)
        }.value
        guard let imported else { return nil }
        enqueueImport(imported)
        return imported
    }

    /// Parses an imported flight plan file off the main actor, then enqueues the result on `@MainActor`.
    @discardableResult
    func receiveImportedFileAsync(_ url: URL) async -> ImportedFlightPlan? {
        let db = database
        let pos = position
        let magVar = variation
        let imported = await Task.detached(priority: .userInitiated) {
            FlightPlanImport.parse(fileURL: url, database: db, near: pos, variation: magVar)
        }.value
        guard let imported else { return nil }
        enqueueImport(imported)
        return imported
    }

    private func enqueueImport(_ imported: ImportedFlightPlan) {
        pendingImports.removeAll { $0.rawRoute == imported.rawRoute && $0.waypoints == imported.waypoints }
        pendingImports.insert(imported, at: 0)
        if pendingImports.count > 10 { pendingImports = Array(pendingImports.prefix(10)) }
        savePendingImports()
        CockpitAudio.shared.playChime()
        unread = true
        refreshAdvisories()
    }

    func activateImport(_ id: UUID) {
        guard let idx = pendingImports.firstIndex(where: { $0.id == id }) else { return }
        let imported = pendingImports.remove(at: idx)
        savePendingImports()
        stop()
        plan = imported.waypoints
        if let lastAirport = plan.last(where: { $0.type == "A" }) {
            UserDefaults.standard.set(lastAirport.ident, forKey: SettingKey.destination)
        }
        save()
        activatePlan()
        refreshAdvisories()
    }

    func storeImport(_ id: UUID) {
        guard let idx = pendingImports.firstIndex(where: { $0.id == id }) else { return }
        let imported = pendingImports.remove(at: idx)
        savePendingImports()
        if !imported.waypoints.isEmpty && catalog.count < 99 && !catalog.contains(imported.waypoints) {
            catalog.insert(imported.waypoints, at: 0)
            saveCatalog()
        }
        refreshAdvisories()
    }

    func discardImport(_ id: UUID) {
        pendingImports.removeAll { $0.id == id }
        savePendingImports()
        refreshAdvisories()
    }

    private func savePendingImports() {
        UserDefaults.standard.set(try? JSONEncoder().encode(pendingImports), forKey: "pendingImports")
    }

    // MARK: - Multi-Device Sync (Mac Master <-> iPad Companion)

    /// What is being flown: the active leg and how it is flown.
    private var flying: NavigatorSyncSnapshot.Flying {
        get {
            .init(active: active, offPlan: offPlan, origin: origin, obsCourse: obsCourse,
                  suspended: suspended, isVectored: isVectored, pattern: pattern,
                  missedArmed: missedArmed, missedPrompt: missedPrompt, hilptPrompt: hilptPrompt,
                  hilptDeclinedIndex: hilptDeclinedIndex, switchedToVLOC: switchedToVLOC)
        }
        set(new) {
            active = new.active
            offPlan = new.offPlan
            origin = new.origin
            obsCourse = new.obsCourse
            suspended = new.suspended
            isVectored = new.isVectored
            pattern = new.pattern
            missedArmed = new.missedArmed
            // Only on a change: publishing would present the alert again.
            if missedPrompt != new.missedPrompt { missedPrompt = new.missedPrompt }
            if hilptPrompt != new.hilptPrompt { hilptPrompt = new.hilptPrompt }
            hilptDeclinedIndex = new.hilptDeclinedIndex
            switchedToVLOC = new.switchedToVLOC
        }
    }

    func exportSyncSnapshot() -> NavigatorSyncSnapshot {
        NavigatorSyncSnapshot(
            plan: plan,
            flying: flying,
            vnav: .init(on: vnavOn, angle: vnavAngle, armed: vnavArmed, coupled: vnavCoupled,
                        altCaptured: vnavAltCaptured, directTargetIndex: vnavDirectTargetIndex,
                        directAngle: vnavDirectAngle),
            offsetMiles: offsetMiles,
            tempCompEnabled: tempCompEnabled,
            destTempC: destTempC,
            destination: UserDefaults.standard.string(forKey: SettingKey.destination) ?? "",
            pendingImports: pendingImports
        )
    }

    func applySyncSnapshot(_ snap: NavigatorSyncSnapshot) {
        plan = snap.plan
        flying = snap.flying
        vnavOn = snap.vnav.on
        vnavAngle = snap.vnav.angle
        vnavArmed = snap.vnav.armed
        vnavCoupled = snap.vnav.coupled
        vnavAltCaptured = snap.vnav.altCaptured
        vnavDirectTargetIndex = snap.vnav.directTargetIndex
        vnavDirectAngle = snap.vnav.directAngle
        offsetMiles = snap.offsetMiles
        tempCompEnabled = snap.tempCompEnabled
        destTempC = snap.destTempC
        if !snap.destination.isEmpty {
            UserDefaults.standard.set(snap.destination, forKey: SettingKey.destination)
        }
        pendingImports = snap.pendingImports
        save()
        savePendingImports()
        update()
    }

    // MARK: - Guidance

    private func start(of index: Int) -> GeoPoint? {
        origin ?? (index > 0 ? plan[index - 1].point : nil)
    }

    func update() {
        defer { refreshAdvisories() }
        if selfTest { return driveSelfTest() }
        if let link, (link.values[.gpsFailure] ?? 0) >= 6 {
            if vertical != nil { vertical = nil }
            if guidance != nil { guidance = nil }
            if message != nil { message = nil }
            invalidateGPSOutputs(link: link)
            return
        }
        guard let link, let position, let to = target else {
            if vertical != nil { vertical = nil }
            if guidance != nil { guidance = nil }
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
            if leg?.kind == .approach { if !isCompanionSlave { offsetMiles = 0 } }
            else if offPlan == nil && obsCourse == nil { track.cross -= offsetMiles }
        }
        let distance = position.distance(to: to.point)
        let speed = link.values[.groundSpeed] ?? 0
        let altitude = link.values[.altitude] ?? 0

        // Vectors to final waits while the aircraft is past the FAF.
        // A companion only shows what the Master flies: it never sequences by itself.
        let sequences = !isCompanionSlave
        let established = track.remaining > 0 && abs(track.cross) < 1
        if sequences && isVectored && suspended && established { suspended = false }
        if sequences && isVectored && track.remaining < -0.2 && leg?.role == .faf { suspended = true }

        let spec = hold(for: to)
        let hilptSkipped = active != nil && hilptDeclinedIndex == active
        let reverses = !hilptSkipped && (spec != nil || leg?.reversal != nil)

        // Prompt pilot 3 NM before a published HILPT so they can choose Fly Hold or NoPT.
        if sequences, !hilptSkipped, !hilptPrompt, leg?.holdOnce == true, to.hold == nil,
           obsCourse == nil, !suspended, speed > 40, distance < 3.0, distance > 0.3 {
            hilptPrompt = true
        }

        if sequences, obsCourse == nil, !suspended, speed > 40, track.remaining <= 0.05, reverses {
            hilptPrompt = false
            startPattern(to, spec: spec, speed: speed)
            return update()
        }

        var turnAdvice: String?
        if obsCourse == nil, !suspended, !reverses, let index = active {
            if let targetAlt = leg?.untilAltitude {
                if sequences, altitude >= targetAlt, index + 1 < plan.count {
                    sequence(to: index + 1)
                    return update()
                }
            } else if speed > 40 {
                if leg?.role == .map || leg?.vectors == true {
                    if sequences, track.remaining <= 0.05 {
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
                    if sequences, track.remaining <= early && (!isVectored || abs(track.cross) < 1) {
                        sequence(to: index + 1)
                        return update()
                    }
                }
            }
        }

        // The final approach: the runway (missed approach point) is next.
        let onFinal = leg?.role == .map && !suspended
        let airports = [plan.first, plan.last, offPlan].compactMap { $0 }.filter { $0.type == "A" }
        let minAirportDist = airports.map { position.distance(to: $0.point) }.min() ?? 999
        let nearProcedure = leg != nil || minAirportDist < 30
        // Pilot's Guide §3: ENR (2.0 NM) ramps linearly to TERM (1.0 NM) between 31 NM and 30 NM.
        var fullScale: Double
        if nearProcedure {
            fullScale = 1.0
        } else if minAirportDist < 31 {
            fullScale = 1.0 + (minAirportDist - 30.0)
        } else {
            fullScale = 2.0
        }
        var phase = nearProcedure ? "TERM" : "ENR"
        if onFinal {
            phase = approachMode(leg)
            if obsCourse == nil && ["LPV", "LP", "LP+V", "VISUAL"].contains(phase) {
                // True SBAS angular lateral scaling: narrows to ±350 ft (0.0576 NM) at threshold, capped at 0.3 NM.
                let angular = 0.0576 + max(distance, 0) * tan(2.0.radians)
                fullScale = min(max(angular, 0.0576), 0.3)
            } else {
                fullScale = 0.3
            }
        } else if leg?.kind == .departure {
            phase = "DPRT"
            // Pilot's Guide §3 (p. 3-138): Departure full-scale CDI deflection is 0.30 NM.
            fullScale = 0.3
        } else if leg?.missed == true {
            phase = "MAPR"
            // Pilot's Guide §3 (p. 3-139): Missed Approach full-scale CDI deflection is 0.30 NM.
            fullScale = 0.3
        } else if leg?.kind == .approach && leg?.role == .faf && distance < 2 && track.remaining > 0 {
            // The needle tightens over the last 2 NM to the final approach fix.
            fullScale = 0.3 + 0.7 * distance / 2
            let end = active.flatMap { index in plan[index...].first { $0.leg?.role == .map }?.leg }
            phase = approachMode(end ?? leg)
        }
        if obsCourse != nil {
            fullScale = min(fullScale, 1.0)
        }

        let magCourse = normalized(track.course - variation)
        var new = Guidance(to: to, course: magCourse,
                           bearing: normalized(position.bearing(to: to.point) - variation),
                           distance: distance, cross: track.cross, isFrom: track.remaining < 0,
                           fullScale: fullScale, phase: phase)

        // Glidepath (LPV / LNAV+V / LP+V / VISUAL), from 3 NM before FAF through runway (suppressed in OBS).
        if obsCourse == nil, !suspended, let index = active,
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
        if sequences { switchToLocalizer(leg, course: magCourse, cross: track.cross, distance: distance, link: link) }
        if guidance != new { guidance = new }
        let nextMessage = new.lowAltitude ? "LOW ALT" : advice(leg, link: link)
        if message != nextMessage { message = nextMessage }
        updateVNAV()
        // Reset Cold Temperature Compensation if the destination airport changed (Pilot's Guide p. 3-94).
        let currentDest = destinationIdent
        if !currentDest.isEmpty && !lastDestinationIdent.isEmpty && currentDest != lastDestinationIdent {
            if tempCompEnabled && sequences {
                tempCompEnabled = false
                destTempC = nil
            }
        }
        if !currentDest.isEmpty { lastDestinationIdent = currentDest }
        if sequences { flyVNAV() }
        drive(new, speed: speed)
    }

    private func startPattern(_ to: Waypoint, spec: HoldSpec?, speed: Double) {
        let variation = variation
        let windFrom = link?.values[.windFrom].map { normalized($0 + variation) }
        let windSpeed = link?.values[.windSpeed] ?? 0
        let tas = max(link?.values[.trueAirspeed] ?? speed, 80)
        let altitude = link?.values[.altitude] ?? 0
        if let spec {
            let heading = link?.values[.trueHeading] ?? 0
            let once = to.hold == nil && to.leg?.holdOnce == true
            // FAA standard timing: 1.0 min at or below 14,000 ft MSL, 1.5 min above.
            let minutes = to.hold == nil ? (altitude > 14000 ? 1.5 : 1.0) : spec.minutes
            pattern = .hold(fix: to.point, inbound: normalized(spec.course + variation), right: spec.right,
                            length: spec.miles ?? max(speed * minutes / 60, 1.5),
                            width: max(speed / 188.5, 1.0), heading: heading, once: once,
                            windFrom: windFrom, windSpeed: windSpeed, airspeed: tas)
            suspended = !once
        } else if let leg = to.leg?.reversal {
            let inboundMag = to.leg?.reversalInbound ?? normalized(leg + (to.leg?.holdTurn == "L" ? -135 : 135))
            pattern = .procedureTurn(fix: to.point, leg: normalized(leg + variation),
                                     inbound: normalized(inboundMag + variation),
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
        if !isCompanionSlave, speed > 40, track.remaining <= early {
            if atFix && !suspended {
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
        let leg = fix.leg
        let airports = [plan.first, plan.last, offPlan].compactMap { $0 }.filter { $0.type == "A" }
        let minAirportDist = airports.map { position.distance(to: $0.point) }.min() ?? 999
        let patternPhase: String
        let patternScale: Double
        if leg?.missed == true {
            patternPhase = "MAPR"
            patternScale = 0.3
        } else if leg != nil || minAirportDist < 30 {
            patternPhase = "TERM"
            patternScale = 1.0
        } else {
            patternPhase = "ENR"
            patternScale = 2.0
        }
        let new = Guidance(to: fix, course: normalized(track.course - variation),
                           bearing: normalized(position.bearing(to: flying.end) - variation),
                           distance: position.distance(to: fix.point), cross: track.cross,
                           isFrom: false, fullScale: patternScale, phase: patternPhase)
        if guidance != new { guidance = new }
        let nextMessage: String
        if flying.loop == nil {
            nextMessage = "\(flying.name): sequences on by itself"
        } else {
            nextMessage = suspended ? "\(flying.name): tap UNSUSP to leave at the fix" : "Leaving the hold at the fix"
        }
        if message != nextMessage { message = nextMessage }
        drive(new, speed: speed)
    }

    private func invalidateGPSOutputs(link: XPlaneLink) {
        guard !isCompanionSlave else { return }
        if link.isBench {
            if Int(link.values[.source] ?? 2) == 2 {
                link.setOfflineValue(.hasLateral, 0)
                link.setOfflineValue(.lateralDots, 0)
                link.setOfflineValue(.hasVertical, 0)
                link.setOfflineValue(.verticalDots, 0)
                link.setOfflineValue(.hasDistance, 0)
                link.setOfflineValue(.distance, 0)
                link.setOfflineValue(.minutes, 0)
                link.setOfflineValue(.fromTo, 0)
            }
            return
        }
        if overriding {
            for (name, value) in [("gps_has_glideslope", 0.0), ("gps_has_dme", 0.0), ("gps_fromto", 0.0),
                                  ("gps_fromto2", 0.0), ("gps_hdef_dot", 0.0), ("gps_hdef_dot2", 0.0),
                                  ("gps_vdef_dot", 0.0), ("gps_vdef_dot2", 0.0)] {
                link.write("sim/cockpit/radios/" + name, value)
            }
            release()
        }
    }

    /// GTN pilot guide (p. 3-137): auto-switches CDI from GPS to VLOC when:
    /// - CDI Auto-Switch is enabled
    /// - Active NAV1 is tuned to the localizer AND signal is received
    /// - Within 1.2 NM of final approach course, 2.0 to 15.0 NM from FAF
    /// - Aircraft heading is within 90° of the final approach course.
    private func switchToLocalizer(_ leg: LegInfo?, course: Double, cross: Double,
                                   distance: Double, link: XPlaneLink) {
        guard cdiAutoSwitch, !switchedToVLOC, !suspended, leg?.role == .faf,
              let frequency = leg?.localizer,
              Int(link.values[.source] ?? -1) == 2,
              link.values[.nav1Active] == Double(frequency),
              (link.values[.nav1Received] ?? 0) >= 1,
              abs(cross) < 1.2, distance > 2.0, distance < 15 else { return }
        let heading = link.values[.heading] ?? course
        let angleDiff = abs(normalized(heading - course + 180) - 180)
        guard angleDiff < 90 else { return }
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
        let course = link.values[.course] ?? 0
        if link.isBench {
            link.setOfflineValue(.hasLateral, 1)
            link.setOfflineValue(.lateralDots, -1.25)
            link.setOfflineValue(.fromTo, 1)
            link.setOfflineValue(.hasVertical, 1)
            link.setOfflineValue(.verticalDots, -1.25)
            link.syncOfflineNow()
            return
        }
        link.write("sim/operation/override/override_gps", 1)
        overriding = true
        for (name, value) in [("gps_course_degtm", course), ("gps_hdef_dot", -1.25), ("gps_fromto", 1),
                              ("gps_has_glideslope", 1), ("gps_vdef_dot", -1.25)] {
            link.write("sim/cockpit/radios/" + name, value)
        }
    }

    /// Applies a flight plan edited in X-Plane's G1000, received via `XPlaneFMSBridge`. X-Plane only
    /// knows names and positions, so waypoints we already have keep their procedure, airway, hold
    /// and constraint details.
    func applySyncedXPlanePlan(_ items: [XPlaneFMSWaypoint], activeIndex: Int?) {
        let flying = target
        let merged = mergeXPlanePlan(items)
        let index = activeIndex.flatMap { items.indices.contains($0) ? $0 : nil }.map { max($0, 1) }
        let unchangedLeg = flying != nil && offPlan == nil
            && index.map { merged.indices.contains($0) && merged[$0].point == flying?.point } ?? false
        plan = merged
        if unchangedLeg {
            active = index
        } else {
            offPlan = nil
            origin = nil
            obsCourse = nil
            pattern = nil
            suspended = false
            isVectored = false
            active = merged.count > 1 ? index.map { min($0, merged.count - 1) } ?? 1 : (merged.isEmpty ? nil : 0)
        }
        if let lastAirport = merged.last(where: { $0.type == "A" && $0.leg == nil }) {
            UserDefaults.standard.set(lastAirport.ident, forKey: SettingKey.destination)
        }
        save()
        update()
    }

    /// X-Plane moved on to another leg of the same route. Ignored while this navigator is flying
    /// something X-Plane does not know about.
    func followXPlaneLeg(sentIndex: Int) {
        let sent = plan.indices.filter { plan[$0].leg?.missed != true }
        guard sentIndex > 0, sent.indices.contains(sentIndex) else { return }
        let index = sent[sentIndex]
        guard index != active, offPlan == nil, obsCourse == nil, pattern == nil, !suspended,
              target?.leg == nil, plan[index].leg == nil else { return }
        activateLeg(index)
    }

    /// Keeps a conflicting X-Plane plan for the pilot to look at, instead of replacing the active one.
    func queueXPlanePlanForReview(_ items: [XPlaneFMSWaypoint]) {
        let waypoints = items.map(waypoint(fromXPlane:))
        let source = "X-Plane FMS Bridge"
        // X-Plane reports every keystroke of a plan being entered: keep only the latest, quietly.
        if let index = pendingImports.firstIndex(where: { $0.source == source }) {
            let old = pendingImports[index]
            pendingImports[index] = ImportedFlightPlan(id: old.id, name: old.name, source: source,
                                                       rawRoute: waypoints.map(\.ident).joined(separator: " "),
                                                       waypoints: waypoints)
            savePendingImports()
            return
        }
        enqueueImport(ImportedFlightPlan(name: "X-Plane FMS", source: source,
                                         rawRoute: waypoints.map(\.ident).joined(separator: " "),
                                         waypoints: waypoints))
    }

    private func mergeXPlanePlan(_ items: [XPlaneFMSWaypoint]) -> [Waypoint] {
        var from = 0
        var merged: [Waypoint] = items.map { item in
            guard let match = plan.indices.first(where: {
                $0 >= from && plan[$0].leg?.missed != true && item.isSamePlace(as: plan[$0].lat, plan[$0].lon)
            }) else { return waypoint(fromXPlane: item) }
            from = match + 1
            var known = plan[match]
            // X-Plane rounds altitudes to whole feet.
            if item.alt > 0, abs(item.alt - (known.target ?? known.leg?.altitude ?? 0)) > 1 {
                known.target = item.alt
                known.targetKind = nil
                known.floor = nil
            }
            return known
        }
        // The missed approach is never sent to X-Plane: keep it for as long as its approach is there.
        if let map = plan.last(where: { $0.leg?.role == .map }), merged.contains(map) {
            merged += plan.filter { $0.leg?.missed == true }
        }
        return merged
    }

    private func waypoint(fromXPlane item: XPlaneFMSWaypoint) -> Waypoint {
        let point = GeoPoint(lat: item.lat, lon: item.lon)
        var waypoint: Waypoint
        if !item.ident.isEmpty, let match = database.find(item.ident, near: point).first,
           match.point.distance(to: point) < 5 {
            waypoint = match
        } else {
            let type = switch item.type {
            case 1: "A"
            case 2: "N"
            case 3: "V"
            case 11: "F"
            default: "U"
            }
            waypoint = Waypoint(ident: item.ident, type: type, lat: item.lat, lon: item.lon, region: "")
        }
        if item.alt > 0 { waypoint.target = item.alt }
        return waypoint
    }

    private func drive(_ g: Guidance, speed: Double) {
        guard !isCompanionSlave, let link else { return }
        // When the 2-way G1000 FMS bridge is live and we're flying a normal route (no custom GTN hold/OBS/offset),
        // let X-Plane's native G1000 drive the GPS needles & AP without fighting override_gps.
        let needsDirectOverride = !fmsBridgeConnected || pattern != nil || obsCourse != nil
            || offsetMiles != 0 || offPlan != nil || g.to.leg != nil
        if !link.isBench {
            if !needsDirectOverride {
                if overriding { release() }
                return
            }
            if !overriding {
                link.write("sim/operation/override/override_gps", 1)
                overriding = true
            }
        }
        // Auto-slew the PFD HSI course pointer to active GPS DTK when on GPS (non-OBS).
        if Int(link.values[.source] ?? 2) == 2 && obsCourse == nil {
            let rounded = g.course.rounded()
            if lastSlewedCourse == nil || abs(normalized(rounded - (lastSlewedCourse ?? rounded) + 180) - 180) >= 1 {
                lastSlewedCourse = rounded
                link.set(.course, to: rounded)
            }
        }
        // Full scale is 2.5 dots. Positive dots: the course is to the right.
        let perDot = g.fullScale / 2.5
        let dots = min(max(-g.cross / perDot, -2.5), 2.5)
        let toward = cos((g.bearing - (link.values[.magHeading] ?? g.bearing)).radians)
        let closing = max(speed * toward, 0)
        let heading = link.values[.magHeading] ?? 0
        let minutes = closing > 30 ? g.distance / closing * 60 : 0

        if link.isBench {
            link.setOfflineValue(.gpsBearing, g.bearing)
            if Int(link.values[.source] ?? 2) == 2 {
                link.setOfflineValue(.hasLateral, 1)
                link.setOfflineValue(.lateralDots, dots)
                link.setOfflineValue(.fromTo, g.isFrom ? 2 : 1)
                link.setOfflineValue(.hasVertical, g.glide == nil ? 0 : 1)
                link.setOfflineValue(.verticalDots, g.glide ?? 0)
                link.setOfflineValue(.hasDistance, 1)
                link.setOfflineValue(.distance, g.distance)
                link.setOfflineValue(.minutes, minutes)
            }
            return
        }

        // Throttle outbound GPS DREF writes to 5 Hz & skip unchanged values so X-Plane's UDP queue stays clear for AP/radio commands.
        let now = Date()
        guard now.timeIntervalSince(lastDriveWriteAt) >= 0.20 else { return }
        lastDriveWriteAt = now
        // UDP packets get lost and X-Plane may have been restarted, so send everything now and then.
        if now.timeIntervalSince(lastFullDriveAt) >= 5 {
            lastFullDriveAt = now
            lastDrivenRadios.removeAll()
            link.write("sim/operation/override/override_gps", 1)
        }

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
            ("gps_dme_time_secs", minutes),  // minutes
            ("gps_dir_degt", normalized(g.bearing - heading)),
        ]
        for (name, value) in radios {
            if let prev = lastDrivenRadios[name], abs(prev - value) < 0.005 { continue }
            lastDrivenRadios[name] = value
            link.write("sim/cockpit/radios/" + name, value)
        }
    }

    // MARK: - Shared Garmin Nav Distance, ETE & ETA Calculations

    /// Distance in NM to the active waypoint.
    var activeDistanceNM: Double? { guidance?.distance }

    /// Cumulative remaining distance in NM from current position to the destination
    /// (excludes missed-approach legs unless currently flying a missed leg).
    var remainingDistanceNM: Double? {
        guard let g = guidance else { return nil }
        if offPlan != nil { return g.distance }
        guard let idx = active, plan.indices.contains(idx) else { return g.distance }
        let inMissed = plan[idx].leg?.missed == true
        var total = g.distance
        var i = idx
        while i + 1 < plan.count {
            let next = plan[i + 1]
            if !inMissed && next.leg?.missed == true { break }
            total += plan[i].point.distance(to: next.point)
            i += 1
        }
        return total
    }

    /// Cumulative distance in NM to each waypoint in `plan` (from current position along the active leg
    /// when navigating a plan leg, or from the start of the plan otherwise).
    func cumulativeDistances() -> [Double] {
        guard !plan.isEmpty else { return [] }
        var result = Array(repeating: 0.0, count: plan.count)
        if let active, offPlan == nil, plan.indices.contains(active), let dist = guidance?.distance {
            var total = dist
            result[active] = total
            if active + 1 < plan.count {
                for index in (active + 1)..<plan.count {
                    total += plan[index - 1].point.distance(to: plan[index].point)
                    result[index] = total
                }
            }
            return result
        }
        var total = 0.0
        for index in 1..<plan.count {
            total += plan[index - 1].point.distance(to: plan[index].point)
            result[index] = total
        }
        return result
    }

    /// Whether the flight plan row at `index` should be hidden because its airway is collapsed.
    func isAirwayCollapsedRow(at index: Int, collapsedAirways: Set<String>) -> Bool {
        guard plan.indices.contains(index),
              let name = plan[index].airway,
              collapsedAirways.contains(name) else { return false }
        if let active, plan.indices.contains(active), plan[active].airway == name {
            return false
        }
        return plan.indices.contains(index + 1) && plan[index + 1].airway == name
    }

    /// Active destination ident for summary displays (prefers Direct-To target or last non-missed plan waypoint).
    var navDestinationIdent: String? {
        if let off = offPlan { return off.ident }
        if let last = plan.last(where: { $0.leg?.missed != true }) { return last.ident }
        return plan.last?.ident
    }

    /// ETE in seconds to active waypoint (requires GS >= 25 kt).
    func activeETESeconds(gsKt: Double?) -> Double? {
        guard let d = activeDistanceNM, let gs = gsKt, gs >= 25 else { return nil }
        return d / gs * 3600.0
    }

    /// Cumulative ETE in seconds to destination (requires GS >= 25 kt).
    func destETESeconds(gsKt: Double?) -> Double? {
        guard let d = remainingDistanceNM, let gs = gsKt, gs >= 25 else { return nil }
        return d / gs * 3600.0
    }

    /// Garmin-authentic ETE formatter: `MM:SS` under 1 hour, `HH+MM` (`HH:MM`) at or above 1 hour.
    static func formatETE(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "--:--" }
        let totalSec = min(Int(seconds.rounded()), 99 * 3600 + 59 * 60)
        let hours = totalSec / 3600
        let mins = (totalSec % 3600) / 60
        let secs = totalSec % 60
        if hours > 0 {
            return String(format: "%02d+%02d", hours, mins)
        }
        return String(format: "%02d:%02d", mins, secs)
    }

    /// Garmin-authentic ETA formatter in UTC (`HH:MMZ`) or Local (`HH:MM`).
    static func formatETA(_ secondsFromNow: Double?, useUTC: Bool) -> String {
        guard let secondsFromNow, secondsFromNow.isFinite, secondsFromNow >= 0 else { return "--:--" }
        let arrival = Date().addingTimeInterval(secondsFromNow)
        return (useUTC ? utcETA : localETA).string(from: arrival)
    }

    /// Making a formatter is slow, and the ETA is drawn several times a second.
    private static let utcETA = etaFormatter("HH:mm'Z'", TimeZone(secondsFromGMT: 0))
    private static let localETA = etaFormatter("HH:mm", .autoupdatingCurrent)

    private static func etaFormatter(_ format: String, _ zone: TimeZone?) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        formatter.timeZone = zone
        return formatter
    }
}

extension VerticalPath: Equatable {
    static func == (lhs: VerticalPath, rhs: VerticalPath) -> Bool {
        lhs.ident == rhs.ident
            && lhs.waypointIndex == rhs.waypointIndex
            && lhs.altitude == rhs.altitude
            && lhs.kind == rhs.kind
            && lhs.distance == rhs.distance
            && lhs.toTop == rhs.toTop
            && lhs.deviation == rhs.deviation
            && lhs.required == rhs.required
            && lhs.target == rhs.target
            && lhs.todPoint == rhs.todPoint
            && lhs.bodPoint == rhs.bodPoint
    }
}
