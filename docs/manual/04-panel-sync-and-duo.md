# Panel Sync and Duo

XAVIONICS can run as one cockpit across Mac, iPad, and iPhone Duo. This chapter covers PanelSync pairing, cover and standby layouts, and the default panel each device opens.

## PanelSync roles

Settings → **Multi-Device Sync**:

- **Off** — this device talks to X-Plane or Bench Mode by itself
- **Master** — usually the Mac; owns X-Plane, waypoint sequencing, and the pairing code
- **Companion** — iPad or Duo; sends panel edits and receives telemetry from the Master

The service is advertised as `_xavionics._tcp`. Pairing is encrypted and needs the Master's code once.

## Pairing steps

1. Put both devices on the same Wi-Fi.
2. On the Mac, set Sync Role to **Master**. Note the pairing code.
3. On the iPad or Duo, set Sync Role to **Companion**.
4. Enter the Mac pairing code. Optionally type the Mac IP if Bonjour discovery is blocked.
5. Confirm Status shows a connected peer.

**New Code** on the Master disconnects currently paired devices.

While Companion Mode is active, X-Plane telemetry and autopilot commands route through the Mac Master. The Mac remains the sequencing authority; the companion sends flight-plan edits.

## What stays in sync

- Flight plan, Direct-To origin, holds, OBS, VNAV
- Telemetry and GFC 500 state
- Transponder and radio edits
- ATC transcript items
- Optional active AI provider key and ElevenLabs key, when you tap Send Key

Both devices need the same app version after a PanelSync protocol change.

## Cover screen and standby layouts

iPhone Duo folded / cover uses a compact tab strip:

- **GI 275** standby
- **GFC** compact autopilot
- **FPL** flight plan
- **PFD** portrait primary flight display
- **MFD** compact map

Unfolded Duo:

- **Duo Stack (GTN + AP)** — default when no screen has been saved
- **Duo Split (PFD | MFD)** — vertical hinge
- Flex tabletop / desk-stand — PFD and MFD above GTN and compact GFC 500 when Auto Desk-Stand Flex Pose is on

GI 275 remains the standby instrument if a primary display fails or when the physical RealSimGear GFC 500 replaces the on-screen autopilot.

## Per-device default panel on open

Each device remembers **This window shows** (`screen`). Defaults when nothing is saved:

- **Mac** — Quad cockpit
- **iPad** — PFD
- **iPhone Duo unfolded** — Duo Stack (GTN + AP)
- **iPhone Duo cover** — last cover tab, GI 275 if none

Change the default in Settings → This window shows, or with the cockpit screen switcher. Multi-window Mac can open a second screen without changing the main Quad.

## Local Network permission

PanelSync, BECN discovery, and Bonjour all need Local Network permission. If pairing never finds the Master, allow Local Network, confirm both devices share a subnet, then try the optional Mac IP field.

## Context help

The cockpit **?** button on a Duo layout opens this chapter. Cover GI 275 or GFC tabs open the Garmin Panel Reference at that instrument.
