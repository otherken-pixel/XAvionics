# xplane-ipad-avionics

iPad flight instruments for X-Plane 12, for home practice.

**Not for flight, navigation or logging training time.** Not affiliated with or
endorsed by Garmin or Laminar Research.

## Status

Built and run on an iPad. Not yet tested in flight.

- PFD: air data, HSI and CDI, glidepath, two bearing pointers, speed and VS bugs,
  VNAV deviation, V-speeds, minimums, timer
- MFD: moving map, engine gauges, flight plan, nearest airports, traffic, FAA charts
- GFC 500-style autopilot with VNAV and annunciations, PMA1000BT-style audio panel,
  transponder
- Two GTNs: Direct-To, flight plan, holds, airways, OBS, parallel track, US
  departures, arrivals and approaches, missed approach, messages, FAA charts.
  They drive X-Plane's GPS needles
- One window per instrument, combined layouts and keyboard control
- Not yet: GI 275, visual approaches, checklists, weather, terrain and airspace alerts

The multiple windows and keyboard control have not been tried yet.

## Navigation data

Make the waypoint list from your own X-Plane folder, before building:

    python3 tools/build_navdata.py "/path/to/X-Plane 12/Resources/default data"

For airport names and frequencies:

    python3 tools/build_airports.py "/path/to/X-Plane 12/Global Scenery/Global Airports/Earth nav data/apt.dat"

The output is ignored by git. Don't publish it.

The GTN takes over X-Plane's GPS while it navigates. Press Stop nav to hand it
back. If the app is force-quit while navigating, restart the flight.

## Run it

1. Open `XPlaneAvionics.xcodeproj` in Xcode 16 or later.
2. Create `Local.xcconfig` next to `Config.xcconfig` with your own team and app ID.
   Git ignores it. Don't set these in Xcode's Signing tab, which writes them to a tracked file.

       DEVELOPMENT_TEAM = YOURTEAMID
       PRODUCT_BUNDLE_IDENTIFIER = com.yourname.XPlaneAvionics

3. Run on an iPad with iPadOS 17 or later.
4. Put the iPad and the X-Plane computer on the same network.
5. In the app, enter the computer's IP address. Allow local network access when asked.
6. Start a flight.

If the app shows NO DATA, check the IP address, the iPad's Local Network
permission, X-Plane's network settings and the computer's firewall (UDP 49000).

## Windows and keyboard

The grid button changes what a window shows and opens more windows. On an Apple
silicon Mac, choose "My Mac (Designed for iPad)" as the run destination.

Every shortcut uses Option. The Knobs and Autopilot menus list them. A hardware
knob box works if it can send those keystrokes.

Charts come from the FAA's d-TPP and are downloaded by the app.
