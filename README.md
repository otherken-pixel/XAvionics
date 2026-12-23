# xplane-ipad-avionics

iPad flight instruments for X-Plane 12, for home practice.

**Not for flight, navigation or logging training time.** Not affiliated with or
endorsed by Garmin or Laminar Research.

## Status

- PFD: attitude, slip, airspeed, altitude, vertical speed, heading, baro (display only)
- Navigator: not built yet

## Run it

1. Open `XPlaneAvionics.xcodeproj` in Xcode 16 or later.
2. Under Signing & Capabilities, pick your team and set your own bundle identifier.
3. Run on an iPad with iPadOS 17 or later.
4. Put the iPad and the X-Plane computer on the same network.
5. In the app, enter the computer's IP address. Allow local network access when asked.
6. Start a flight.

If the app shows NO DATA, check the IP address, the iPad's Local Network
permission, X-Plane's network settings and the computer's firewall (UDP 49000).
