# Quick Start

Get XAVIONICS flying in about five minutes. This chapter covers Bench Mode, X-Plane 12 UDP and BECN discovery, manual IP entry, the firewall and subnet checklist, and the iPad / Mac / iPhone Duo layout overview.

> Not for flight, navigation, or logging training time. Not affiliated with Garmin, ForeFlight, Cirrus, or Laminar Research.

## Five-minute path

1. Launch XAVIONICS on iPad, Mac (Designed for iPad), or iPhone Duo.
2. If you want to practice with no simulator, turn on **Bench Mode** (Offline Flight Trainer).
3. If you want live flight, start X-Plane 12, enable the network UDP port, then leave Host blank for **BECN** discovery or type the computer's IP.
4. Allow **Local Network** when the system prompt appears.
5. Pick a panel: PFD, MFD, GTN 650Xi, Controls, GI 275, or a combined layout.

The cockpit **?** button opens this guide at the chapter for the panel you are looking at. Settings also has **Pilot's Guide**.

## Bench Mode

**Bench Mode** (Settings → Standalone Offline Flight Trainer) runs every instrument with no X-Plane connection:

- G500 TXi PFD with synthetic vision
- G500 TXi MFD (map, EIS, charts, terrain)
- Dual GTN 650Xi
- GFC 500 / GMC 507, PMA audio, GTX 345
- GI 275 standby
- 22 IFR/VFR scenarios, live ATIS, virtual ATC, and readback coaching

When X-Plane is disconnected, the cockpit also shows **No X-Plane Connected — Practice Offline**. Tap it to enter Bench Mode immediately.

Turn Bench Mode off in Settings when you want to return to the live X-Plane flight plan.

## X-Plane 12 UDP and BECN discovery

XAVIONICS talks to X-Plane 12 over UDP. No plugin is required for basic flight data.

In X-Plane 12:

1. Open **Settings → Network**.
2. Leave the UDP receive port at **49000**.
3. Enable incoming connections.

In XAVIONICS Settings → **X-Plane 12 Host**:

- Leave Host **blank** for automatic **BECN** discovery.
- X-Plane advertises itself on multicast **239.255.1.1:49707** with a `BECN` packet. XAVIONICS listens for that beacon and offers **Use discovered X-Plane at …**.
- On the same Mac, you can also type **127.0.0.1**.

Automatic BECN discovery on a physical iPad needs Apple's multicast entitlement. Without it, enter the X-Plane computer's IP address.

## Manual IP

Type the X-Plane computer address in Host, for example:

- `127.0.0.1` when XAVIONICS and X-Plane run on the same Mac
- `192.168.1.20` for another computer on the same LAN
- `192.168.1.20:49000` if you need to include the UDP port

If a companion iPad is paired, X-Plane telemetry routes through the Mac Master. The companion Host field is unused while Companion Mode is active.

## Firewall and subnet checklist

Work through this list when BECN or UDP never connects:

1. iPad / Mac and the X-Plane computer are on the **same Wi-Fi subnet** (same router, not a guest network).
2. macOS or Windows firewall allows **X-Plane** and UDP **49000**.
3. X-Plane Network settings still show UDP **49000** and incoming connections enabled.
4. iPadOS / macOS **Local Network** permission is allowed for XAVIONICS.
5. VPN, client isolation, or AP isolation is off.
6. If multicast is blocked, skip BECN and enter the X-Plane IP manually.

See the Troubleshooting chapter for the full decision tree.

## iPad layout

On iPad the default window is a single instrument (PFD on first launch unless you saved another screen). Use the screen switcher to open:

- Instruments: PFD, MFD, GI 275, GTN, 2 GTN, Controls, ATC Coach
- Layouts: PFD + MFD, PFD + GTN, Quad cockpit, Full panel

Portrait PFD is used when the iPad is tall and narrow. Dual-concentric knobs, touch keypads, and the floating PTT button stay available.

## Mac layout

On Mac (Designed for iPad) the default window is the **2×2 Quad Cockpit**:

- Top-left: G500 TXi PFD
- Top-right: G500 TXi MFD
- Bottom-left: Controls (GFC 500, PMA, radios, GTX 345)
- Bottom-right: GTN 650Xi

You can also open standalone windows per screen. Keyboard shortcuts use **Option**. Hold **Spacebar** for default PTT.

## iPhone Duo layout

On iPhone Duo:

- Unfolded default: **Duo Stack (GTN + AP)** unless you already saved a screen
- **Duo Split (PFD | MFD)** uses the vertical hinge
- Cover / folded: compact GI 275, GFC, FPL, PFD, or MFD tabs
- Desk-stand flex pose can put PFD/MFD above GTN and the compact GFC 500

Haptic detents, the floating PTT button, and PanelSync pairing all work on Duo. See Panel Sync & Duo for pairing and cover-screen details.

## Where to go next

- Garmin Panel Reference — exact buttons, knobs, and annunciators
- AI ATC & Coaching — optional Bring Your Own Key controllers
- Panel Sync & Duo — Mac ↔ iPad ↔ Duo pairing
- Troubleshooting — BECN, Local Network, audio, keys, restore
- Cheat Sheets — one-page GFC 500, GTN Xi, GTX 345, and ATC readbacks
