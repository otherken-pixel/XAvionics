# XAVIONICS

Garmin-faithful iPadOS & Apple Silicon Mac IFR avionics suite for X-Plane 12, modeled on a **Cirrus SR22 G1** panel (**G500 TXi PFD + MFD, Dual GTN 650Xi, GFC 500, PMA1000BT, GTX 345, and GI 275 standby**).

**Not for flight, navigation, or logging training time.** Not affiliated with or endorsed by Garmin, ForeFlight, Cirrus, or Laminar Research.

## Features

- **G500 TXi PFD + Metal Synthetic Vision (SVT)**:
  - GPU-accelerated 3D terrain (disk-cached AWS Mapzen Terrarium DEM tiles) with hypsometric coloring, hill-shading, water, atmospheric haze, and live GPU TAWS amber/red hazard shading
  - Conformal **Flight Path Marker (FPM)**, **3D Runways & Extended Centerline**, **3D Airport Signposts**, **3D Magenta Pathways (Highway-in-the-Sky)**, **3D TCAS Traffic Targets**, **3D FAA Obstacle Towers**, dashed zero-pitch line, and horizon heading marks
  - Sky/Ground pointer, 1-cue/2-cue FD, 6s trend vectors, Altitude Alerter + C-chord, **Minimums Tape Bug** + voice callouts, HSI (360°/120° Arc/HSI Map), PFD Inset Mini-Map, cyan preview ghost localizer CDI, GFC 500 `TRIM UP`/`TRIM DN` & `MINSPD`/`MAXSPD` FMA badges, direct-touch keypads, dual-concentric knobs, X-Plane Red-X failure flags, and Reversionary EIS strip
- **G500 TXi MFD**:
  - Moving Map with live **NOAA/IEM NEXRAD precipitation radar**, **AviationWeather.gov METAR flight-category dots**, relative **TERRAIN (TAWS)** overlay, **Garmin Smart Glide** wind-compensated range ring, traffic, TOD/BOD, extended runway centerlines, Auto Zoom, and airspace altitudes
  - Dedicated **Terrain / TAWS** page (`120° ARC` / `360° VIEW`, `TERRAIN`/`PULL UP` alerts, FAA obstacle triangles, `Cache FPL` pre-downloader)
  - **SR22 G1 IO-550-N EIS** (81 gal usable, 6-cyl CHT/EGT, **Lean Assist Peak EGT ROP/LOP deltas** & first-to-peak `★` highlight, EGT spread, cooling arrows)
  - FAA d-TPP **FliteCharts** (Night Mode & auto-suggest), Traffic, live METAR/TAF Weather, SR22 G1 Checklists, Flight Plan, Nearest, Waypoint Info
- **GTN 650Xi + Flight Stream 510 / Connext**:
  - **ForeFlight → Panel sync** via Universal Clipboard auto-detect, built-in local Wi-Fi/Bonjour Flight Stream Bridge (`:8765`, off until you turn it on in **Connext Setup**; QR mobile page & iOS Shortcut POST `/fpl?k=CODE`, with the code from the QR address), and AirDrop `.fpl`/`.gpx` files—fed into an authentic GTN `MSG` → `Preview` → `Activate` / `Store` / `Delete` workflow
  - Reverse **Panel → ForeFlight** QR code (`foreflightmobile://maps/search?q=...`) + optional **GDL90 + ForeFlight AHRS/Traffic** UDP `:4000` broadcaster
  - FastFind autocomplete, Direct-To, airways, wind-compensated holds with entry preview, HILPT prompts, OBS, parallel track, US SIDs/STARs/approaches, Visual approaches, angular LPV/LP scaling, VNAV/ALTV/VNAV Direct, Cold Temp Comp, auto VLOC→GPS missed approach, Radial/Distance user waypoints
- **GFC 500, PMA1000BT, GTX 345 & GI 275 Standby**:
  - Authentic GFC 500 layout with blue `LVL` (wings level + 0 FPM), draggable vertical pitch wheel, yoke `AP DISC` (procedural **Cavalry Charge** audio), and yoke `GA`
  - PMA1000BT audio panel with live O/M/I marker lights, GTX 345 (`OFF`/`SBY`/`ON`/`ALT` + 18s `IDENT`, VFR toggle, FUNC menus), and GI 275 round standby ADI/HSI with dual-concentric knob, corner touch buttons, and 60-minute battery countdown
- **Cockpit Ergonomics & IFR Training**:
  - Default **2×2 Quad Cockpit** on Mac (PFD top-left, MFD top-right, Controls bottom-left, GTN 650Xi bottom-right) plus standalone & multi-window layouts
  - **Mac ↔ iPad Live Panel Sync** (`_xavionics._tcp` Master/Companion over Wi-Fi, encrypted and paired with a code) so an iPad can run as a synced touchscreen GTN 650Xi alongside a Mac PFD+MFD
  - **Native RealSimGear GFC 500 USB-Serial Driver** (Apple Silicon / macOS zero-plugin support with bidirectional LED feedback, GTN VNAV button integration, 1-tap Token Learn, and a **Physical GFC 500 Mode** that swaps the on-screen AP for your live GI 275 Standby). Turn it on and choose the USB port in Instructor
  - **CoreMIDI Physical Rotary Knobs** (1-tap MIDI Learn for Behringer X-Touch Mini / encoder boxes) & Option+key Mac shortcuts
  - **IFR Instructor & Approach Debrief Console** (🎓 icon): 1-tap X-Plane failure injection, Surprise Timed Drills, and automatic approach grading against Instrument ACS tolerances with lateral/vertical deviation profile graphs

## Navigation, Runway & Obstacle Data

Generate local databases into gitignored `App/NavData/` before building (do not publish):

```bash
python3 tools/build_navdata.py "/path/to/X-Plane 12/Resources/default data"
python3 tools/build_airports.py "/path/to/X-Plane 12/Global Scenery/Global Airports/Earth nav data/apt.dat"
# Optional: FAA Daily Digital Obstacle File (https://aeronav.faa.gov/Obst_Data/DAILY_DOF_CSV.ZIP)
python3 tools/build_obstacles.py path/to/DOF.CSV 300
```

## Setup & Run (Zero X-Plane Plugins Needed)

1. Open `XAvionics.xcodeproj` in Xcode 16 or later.
2. Create `Local.xcconfig` next to `Config.xcconfig` with your own team and bundle ID (gitignored):
   ```
   DEVELOPMENT_TEAM = YOURTEAMID
   PRODUCT_BUNDLE_IDENTIFIER = com.yourname.XAVIONICS
   ```
3. Choose **My Mac (Designed for iPad)** or an iPad (iPadOS 17+) and press **Run**. First launch shows a three-step setup card over a live Bench Mode PFD. **Explore in Bench Mode** works with no X-Plane.
4. In X-Plane 12 → **Settings → Network**, leave UDP receive port at **`49000`** with incoming connections enabled. On the setup card, tap **Scan** or **Connect** (or leave Host blank later for automatic `BECN` discovery; use `127.0.0.1` on the same Mac).
5. Allow macOS/iPadOS **Local Network** access when the setup card asks — the prompt is deferred until Connect, Scan, or PanelSync pairing.
6. On an iPad, automatic discovery needs Apple's multicast entitlement (`com.apple.developer.networking.multicast`), which Apple grants on request to a paid developer team. Without it, enter the X-Plane computer's IP address as the host.
7. Open **Settings → Pilot's Guide** or the cockpit **?** button for the offline manual. Source chapters live in `docs/manual/`. A static web copy is `docs/manual/web/index.html`; regenerate it with `python3 tools/build_manual_web.py`.

## Panel packs (StoreKit 2)

The current SR22 suite stays free. Future panel packs are non-consumable in-app purchases (`com.xavionics.app.panel.*`) with Family Sharing. The Xcode scheme uses `XAvionics.storekit` for local purchase testing. **Settings → Avionics Store / Upgrades** opens the store sheet; paid packs stay in a Coming Soon preview until those panel views ship.
