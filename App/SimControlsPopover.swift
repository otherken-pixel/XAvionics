import SwiftUI

/// Compact offline flight controls popover: Pause, Sim Rate (1×–8×), Takeoff/Taxi actions,
/// ATC-Synced Phase Repositioning, Throttle / Mixture (EIS Lean Assist) / Flaps, Hand-Fly trim,
/// Assisted Touchdown, and 1-tap ForeFlight/EFB GDL90 Broadcast.
struct SimControlsPopover: View {
    @EnvironmentObject private var simulator: FlightSimulator
    @EnvironmentObject private var link: XPlaneLink
    @EnvironmentObject private var atc: ATCEngine
    @EnvironmentObject private var connext: ConnextBridge

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Header + Pause & Sim Rate
                HStack {
                    Text("OFFLINE SIM CONTROLS")
                        .font(.caption.bold())
                        .foregroundStyle(.cyan)
                    Spacer()
                    Button {
                        simulator.togglePause()
                    } label: {
                        Label(simulator.isPaused ? "Resume" : "Pause", systemImage: simulator.isPaused ? "play.fill" : "pause.fill")
                            .font(.caption.bold())
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(simulator.isPaused ? .green : .orange)
                }

                // Sim Rate selector
                HStack(spacing: 6) {
                    Text("Sim Rate").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    ForEach([1.0, 2.0, 4.0, 8.0], id: \.self) { rate in
                        Button("\(Int(rate))×") { simulator.setSimRate(rate) }
                            .font(.caption.bold().monospacedDigit())
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(simulator.simRate == rate ? Color.cyan : Color(white: 0.22), in: Capsule())
                            .foregroundStyle(simulator.simRate == rate ? .black : .white)
                            .buttonStyle(.plain)
                    }
                }

                Divider()

                // Ground / Takeoff actions & ATC-Synced Phase Reposition
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("GROUND & ATC-SYNCED REPOSITION").font(.caption2.bold()).foregroundStyle(.secondary)
                        Spacer()
                        Button("Restart") { atc.restartCurrentScenario() }
                            .font(.caption2.bold())
                            .foregroundStyle(.orange)
                            .buttonStyle(.plain)
                    }
                    HStack(spacing: 6) {
                        actionChip("Taxi → RWY", lit: simulator.phase == .taxi) { simulator.startTaxi() }
                        actionChip("Hold Short", lit: simulator.phase == .holdShort) { atc.repositionAndSync(to: .holdShort) }
                        actionChip("Takeoff Roll", lit: simulator.phase == .takeoffRoll, tint: .green) { simulator.beginTakeoffRoll() }
                    }
                    HStack(spacing: 6) {
                        actionChip("Cruise", lit: false) { atc.repositionAndSync(to: .enroute) }
                        actionChip("IAF / Approach", lit: false) { atc.repositionAndSync(to: .approach) }
                        actionChip("7 NM Final", lit: false) { atc.repositionAndSync(to: .finalApproach) }
                    }
                }

                Divider()

                // Powerplant: Throttle, Mixture (drives real 6-cyl EIS Lean Assist!), Flaps
                VStack(alignment: .leading, spacing: 8) {
                    Text("POWERPLANT & FLAPS (DRIVES EIS LEAN ASSIST)").font(.caption2.bold()).foregroundStyle(.secondary)

                    HStack {
                        Text("Throttle").font(.caption).frame(width: 58, alignment: .leading)
                        Slider(value: $simulator.throttle, in: 0...1)
                            .tint(.white)
                        Text("\(Int(simulator.throttle * 100))%").font(.caption.monospacedDigit()).frame(width: 38, alignment: .trailing)
                    }

                    HStack {
                        Text("Mixture").font(.caption).frame(width: 58, alignment: .leading)
                        Slider(value: $simulator.mixture, in: 0.45...1.0)
                            .tint(.red)
                        Text("\(Int(simulator.mixture * 100))%").font(.caption.monospacedDigit()).frame(width: 38, alignment: .trailing)
                    }
                    Text("Pull Mixture toward ~68% in cruise with MFD Engine → Lean active to watch all 6 IO-550 cylinders peak.")
                        .font(.system(size: 10)).foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        Text("Flaps").font(.caption).frame(width: 58, alignment: .leading)
                        ForEach([(0, "UP"), (1, "50%"), (2, "100%")], id: \.0) { idx, lbl in
                            actionChip(lbl, lit: simulator.flaps == idx) { simulator.flaps = idx }
                        }
                    }
                }

                Divider()

                // Hand-Fly controls when AP is OFF + Assisted Touchdown toggle
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("HAND-FLY (AP OFF)").font(.caption2.bold()).foregroundStyle(.secondary)
                        Spacer()
                        Text(String(format: "Pitch %+.0f° · Bank %+.0f°", simulator.handFlyPitchDeg, simulator.handFlyRollDeg))
                            .font(.caption2.monospacedDigit()).foregroundStyle(.cyan)
                    }
                    HStack(spacing: 6) {
                        actionChip("← Bank L") { simulator.nudgeHandFly(rollDelta: -5) }
                        actionChip("Pitch −") { simulator.nudgeHandFly(pitchDelta: -1) }
                        actionChip("Center") { simulator.centerHandFly() }
                        actionChip("Pitch +") { simulator.nudgeHandFly(pitchDelta: 1) }
                        actionChip("Bank R →") { simulator.nudgeHandFly(rollDelta: 5) }
                    }
                    Toggle("Assisted Touchdown (AP Off on Final)", isOn: $simulator.assistedTouchdown)
                        .font(.caption2)
                        .tint(.cyan)
                }

                Divider()

                // 1-Tap EFB Companion Sync (drives ForeFlight / Garmin Pilot live from Offline Sim!)
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: $connext.gdl90Enabled) {
                        Label("Broadcast GPS/Traffic to ForeFlight / EFB (GDL90)", systemImage: "antenna.radiowaves.left.and.right")
                            .font(.caption.bold())
                            .foregroundStyle(connext.gdl90Enabled ? .cyan : .primary)
                    }
                    .tint(.cyan)
                    if connext.gdl90Enabled {
                        Text("Streaming live offline ownship, AHRS & traffic over UDP :4000 (\(connext.gdl90PacketsSent) pkts)")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }

                Divider()

                // Engine failure drill toggle for Smart Glide
                Toggle(isOn: Binding(
                    get: { simulator.engineFailureActive },
                    set: { simulator.setEngineFailure($0) }
                )) {
                    Label("Simulate Engine Failure (Smart Glide Drill)", systemImage: "exclamationmark.octagon.fill")
                        .font(.caption.bold())
                        .foregroundStyle(simulator.engineFailureActive ? .red : .primary)
                }
                .tint(.red)
            }
            .padding(14)
        }
        .frame(width: 380)
        .frame(maxHeight: 560)
    }

    private func actionChip(_ title: String, lit: Bool = false, tint: Color = .cyan, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6).padding(.horizontal, 6)
                .background(lit ? tint : Color(white: 0.22), in: RoundedRectangle(cornerRadius: 7))
                .foregroundStyle(lit ? .black : .white)
        }
        .buttonStyle(.plain)
    }
}
