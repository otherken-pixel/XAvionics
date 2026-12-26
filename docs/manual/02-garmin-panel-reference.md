# Garmin Panel Reference

This chapter matches the XAVIONICS faceplates: G500 / G600 / G700 TXi style PFD and MFD, GTN 650Xi, GI 275 standby, GFC 500 / GMC 507, PMA audio, and GTX 345. Button names below are the labels drawn in the app.

## G500 TXi PFD

The PFD is the primary flight display with optional synthetic vision (SVT), flight path marker, 3D runways, pathways, traffic, and obstacles.

### Dual-concentric PFD knob

The PFD dual-concentric knob works like the TXi bezel knob:

- **Outer** knob steps the Knob Function Indicator: **HDG**, **ALT**, **VS**, **BARO**, **CRS**, **IAS**
- **Inner** knob changes the selected value (heading bug, altitude, vertical speed, baro, course, or IAS bug)
- Outer coarse steps are 10° / 1000 ft / 0.10 inHg
- Push **syncs** the active function, or toggles **STD BARO** when BARO is selected

Touch keypads are also available for HDG, CRS, ALT, BARO, and MIN.

### PFD cues and annunciators

- Airspeed tape with V-speed bugs, low-speed awareness, and barber pole
- Altitude tape, selected altitude box, altitude alerter, and minimums bug
- HSI: 360°, 120° arc, or HSI map; GPS / VLOC source; preview localizer in gray
- Flight director 1-cue or 2-cue
- GFC 500 flight mode annunciator: lateral and vertical modes, **LVL**, **TRIM UP** / **TRIM DN**, **MINSPD** / **MAXSPD**
- Red-X failure flags when X-Plane reports a failed sensor

## G500 TXi MFD

The MFD moving map includes NEXRAD, METAR flight-category dots, relative terrain, Smart Glide range ring, traffic, TOD/BOD, and airspace.

Dedicated pages: Terrain / TAWS, EIS with Lean Assist, FliteCharts, Traffic, Weather, Checklists, Flight Plan, Nearest, and Waypoint Info.

Terrain and NEXRAD overlays are mutually exclusive. Smart Glide can be started from the GTN **D→** hold.

G600 TXi and G700 TXi pilots will recognize the same PFD/MFD split, HSI modes, and EIS workflow. XAVIONICS currently ships the SR22 G1 G500 TXi presentation.

## GTN 650Xi

Two GTN 650Xi units can be shown. Unit **#1** is COM1/NAV1. Unit **#2** is COM2/NAV2 and toggles GPS ↔ VLOC2 independently.

### Bezel keys

- **HOME** — tap for the Home page; hold for Default Nav
- **D→** — tap for Direct-To; hold 2 seconds for Smart Glide
- **VOL / SQ** (top-left knob) — tap toggles COM open squelch or NAV ident; hold about 2 seconds to tune **121.500**

### Dual-concentric FMS knob

The lower-right knob is dual-concentric with a 3-way push cycle:

1. **PAGE** — outer knob changes page groups; inner knob scrolls or sets map range
2. **COM** — outer MHz, inner kHz on COM standby
3. **NAV** — outer MHz, inner kHz on NAV standby

Push cycles PAGE → COM STBY → NAV STBY → PAGE.

### Flight plan, Direct-To, OBS

- Build or edit the active flight plan from the Flight Plan page
- Direct-To accepts a waypoint ident, a plan waypoint, nearest, or a map tap
- OBS holds a selected course to the active waypoint
- Procedures: SIDs, STARs, approaches, holds, VNAV, and parallel track
- MSG / Preview / Activate / Store / Delete for ForeFlight or Connext imports

Standby COM/NAV frequencies are cyan until flipped active.

## GI 275 standby

The GI 275 is the round standby ADI / HSI.

- Four corner buttons: **IAS**, **ALT**, **HDG**, **BARO**
- Dual-concentric lower-left knob adjusts the selected bug or baro
- Swipe up for the Page Menu: Messages, Backlight, Options, System, **ESP**
- ADI and HSI pages
- Backup battery countdown (60 minutes) when aircraft power is lost
- Red / Yellow X flags on primary failure; auto-revert to ADI

ESP enable/disable is also on the GI 275 Page Menu.

## GFC 500 / GMC 507

The Controls screen shows **GARMIN GFC 500 · GMC 507**.

### Mode keys

| Key | Role |
| --- | --- |
| **HDG** | Heading hold |
| **TRK** | Track hold (uses the HDG/TRK bug) |
| **NAV** | Arm / capture GPS or VLOC course |
| **APR** | Arm / capture approach, including glideslope |
| **AP** | Engage / disengage autopilot servos |
| **LVL** | Blue LVL — wings level and 0 FPM vertical speed |
| **FD** | Flight director (ignored while AP servos are engaged) |
| **YD** | Yaw damper |
| **IAS** | Indicated airspeed hold |
| **VNAV** | Couple GTN VNAV / ALTV |
| **VS** | Vertical speed; initializes near current VS |
| **ALT** | Altitude hold; selected altitude can arm a capture |

Green triangles mark active modes. White triangles mark armed modes.

### Knobs and pitch wheel

- **HDG / TRK** dual-concentric: outer coarse 10°, inner 1°, **PUSH SYNC** to heading or track
- **ALT SEL** dual-concentric: outer 1000 ft, inner 100 ft, **PUSH SYNC** to current altitude
- Pitch wheel: drag **down** for nose up, drag **up** for nose down; **DN ▲** / **UP ▼** buttons nudge pitch

### Yoke strip

- **AP DISC (Yoke)** — disconnect; hold 5 seconds to toggle **ESP**
- **TO** on the ground / **GA** in the air — go-around / takeoff pitch
- **CWS** — control-wheel steering
- **PTT** — tap to talk, tap again to send
- **ESP ON** / **ESP OFF** — Electronic Stability and Protection

LVL lights from the LVL annunciator (wings level + 0 FPM), not from altitude hold.

## PMA audio panel

The audio panel selects COM1 / COM2, NAV audio, and shows outer / middle / inner marker lights. Radio volume and squelch also live on the GTN VOL/SQ knob.

## GTX 345 transponder

The GTX 345 faceplate uses octal squawk entry. Digits **0–7** only. **8** and **9** are never valid squawk digits.

### Digit pad and function keys

- Digits **0 1 2 3** and **4 5 6 7**
- **FUNC** — open XPDR / TMR / ALT / SYS menus
- **CRSR** — move the menu cursor
- **ENT** — enter / confirm
- **START** — start or stop the selected timer (**START/STOP**)
- **8▲** / **9▼** — step FUNC menus when not entering a squawk; ignored as squawk digits during code entry
- **CLR** — short press backspaces; at digit 1 cancels and keeps the last code; press-and-hold returns the cursor to digit 1
- **VFR** — two-code toggle between **1200** and the previously entered code
- **IDNT** — ident; **IDENT** annunciates for 18 seconds

### Modes

Pilot-selectable modes: **OFF**, **SBY**, **ON**, **ALT**.

**GND** is automatic. It is not a pilot key. On takeoff, SBY or GND becomes ALT. On landing, ALT becomes GND.

The reply lamp **R** flashes with replies. Failure shows **NO TX** / **FAIL**.

## Dual-concentric knob summary

| Panel | Outer | Inner | Push |
| --- | --- | --- | --- |
| G500 TXi PFD | HDG/ALT/VS/BARO/CRS/IAS function | Fine adjust | Sync or STD BARO |
| GTN 650Xi | Page / MHz | Scroll, range, or kHz | PAGE → COM → NAV |
| GMC 507 HDG/TRK | 10° | 1° | Sync heading or track |
| GMC 507 ALT SEL | 1000 ft | 100 ft | Sync altitude |
| GI 275 | Coarse bug / baro | Fine bug / baro | Select or confirm field |

## Paid panel slots

G1000 NXi, G3X Touch, Classic Six-Pack, Avidyne IFD, and Aspen EFD are reserved registry panels. Their interactive views ship later. Context help for those panels still opens this Garmin reference until dedicated chapters exist.
