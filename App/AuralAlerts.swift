import Foundation

/// The altitude alerter and the spoken callouts. There is one for the whole app, so that two PFDs do
/// not both call out, and a panel without a PFD is not silent.
@MainActor
final class AuralAlerts: ObservableObject {
    enum AltitudeState { case far, within1000, within200, captured, deviated }

    @Published private(set) var altitudeState = AltitudeState.far
    private(set) var altitudeFlashUntil = Date.distantPast
    /// PFDs on screen. An iPad companion without one leaves the callouts to the Mac.
    var visiblePFDs = 0

    private weak var link: XPlaneLink?
    private weak var navigator: Navigator?
    private var timer: Timer?
    private var lastSelectedAltitude: Double?
    private var minimumsCalled = false
    private var fiveHundredCalled = false
    private var verticalTrackCalled = false

    func start(link: XPlaneLink, navigator: Navigator) {
        self.link = link
        self.navigator = navigator
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
    }

    /// The minimums the pilot set, adjusted for Cold Temperature Compensation when they are barometric.
    static func effectiveMinimums(_ navigator: Navigator) -> Int {
        let minimums = UserDefaults.standard.integer(forKey: SettingKey.minimums)
        guard minimums > 0 else { return 0 }
        guard !UserDefaults.standard.bool(forKey: SettingKey.minimumsRA), navigator.tempCompEnabled,
              (navigator.destTempC ?? 15) < 0 else { return minimums }
        return Int(navigator.compensatedAltitude(Double(minimums),
                                                 fieldElevation: navigator.destinationElevationFt).rounded())
    }

    func update(now: Date = Date()) {
        guard let link, let navigator, link.isLive, let altitude = link.values[.altitude] else { return }
        let values = link.values
        let speed = values[.groundSpeed] ?? 0
        let descent = -(values[.verticalSpeed] ?? 0)
        let audible = !navigator.isCompanionSlave || visiblePFDs > 0
        let audio = CockpitAudio.shared

        if let selected = values[.selectedAltitude] {
            if selected != lastSelectedAltitude {
                lastSelectedAltitude = selected
                if altitudeState != .far { altitudeState = .far }
            }
            if speed > 40 {
                let (next, flash) = Self.nextAltitudeState(altitudeState, difference: abs(selected - altitude))
                if let flash {
                    altitudeFlashUntil = now.addingTimeInterval(flash)
                    if audible { audio.playAltitudeAlert() }
                }
                if next != altitudeState { altitudeState = next }
            }
        }

        // Pilot's Guide §2.7 (p. 2-27): Minimums arms at > +150 ft above minimums and inhibits on ground.
        let minimums = Double(Self.effectiveMinimums(navigator))
        if minimums > 0, speed > 30 {
            let current = UserDefaults.standard.bool(forKey: SettingKey.minimumsRA) ? (values[.radioAltitude] ?? 9999) : altitude
            if current > minimums + 150 {
                minimumsCalled = false
            } else if current <= minimums, !minimumsCalled, descent > 100 {
                minimumsCalled = true
                if audible { audio.callMinimums() }
            }
        }

        // Garmin "Five hundred" AGL callout on descending approach
        if let agl = values[.radioAltitude], speed > 40 {
            if agl > 600 {
                fiveHundredCalled = false
            } else if (420...505).contains(agl), descent > 150, !fiveHundredCalled {
                fiveHundredCalled = true
                if audible { audio.callFiveHundred() }
            }
        }

        // "Vertical track" one minute before the top of descent
        if navigator.vnavOn, let toTop = navigator.vertical?.toTop, speed > 40 {
            if toTop > 75 {
                verticalTrackCalled = false
            } else if toTop <= 60, !verticalTrackCalled {
                verticalTrackCalled = true
                if audible { audio.callVerticalTrack() }
            }
        }

        // GTX 345 §4.1: fixed-wing aural traffic alerts are inhibited below 500 ft AGL.
        if audible, speed > 40, GTX345Logic.trafficAuralAllowed(radioAltitudeFt: values[.radioAltitude]),
           let ship = navigator.position {
            let ownFt = values[.elevation].map { $0 * 3.28084 } ?? altitude
            for (slot, target) in link.traffic where target.isThere {
                let distance = ship.distance(to: target.point)
                let relative = Int((target.elevation * 3.28084 - ownFt).rounded())
                guard distance <= 2.5, abs(relative) <= 1000 else { continue }
                let bearing = normalized(ship.bearing(to: target.point) - (values[.trueHeading] ?? 0))
                let clock = Int(((bearing + 15) / 30).rounded(.down)) % 12
                audio.callTraffic(slot: slot, clock: clock == 0 ? 12 : clock, relAltFt: relative, distanceNM: distance)
            }
        }
    }

    /// The next state, and how many seconds to flash when it calls for an alert.
    nonisolated static func nextAltitudeState(_ state: AltitudeState, difference: Double) -> (AltitudeState, flash: Double?) {
        if difference <= 100 { return (.captured, nil) }
        if difference <= 200 {
            return state == .far || state == .within1000 ? (.within200, 5) : (state, nil)
        }
        if difference <= 1000 {
            switch state {
            case .far: return (.within1000, 5)
            case .captured: return (.deviated, 6)
            default: return (state, nil)
            }
        }
        return (.far, nil)
    }
}
