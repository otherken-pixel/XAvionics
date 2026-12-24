#!/usr/bin/env python3
"""Builds the navigator's waypoint list from your own copy of X-Plane 12.

Usage: python3 tools/build_navdata.py "~/X-Plane 12/Resources/default data"

Writes App/NavData/navpoints.txt (ident,type,lat,lon,region,runway). The data is
licensed to you by X-Plane's suppliers, so it is ignored by git. Don't publish it.
"""
import os
import sys

source = os.path.expanduser(sys.argv[1])
target = os.path.join(os.path.dirname(__file__), "..", "App", "NavData", "navpoints.txt")
points = {}


def rows(name):
    with open(os.path.join(source, name), encoding="utf-8", errors="replace") as file:
        for number, line in enumerate(file):
            fields = line.split()
            if number > 1 and len(fields) > 3:  # two header lines
                yield fields


def add(ident, kind, lat, lon, region, runway=""):
    key = (ident, kind, round(float(lat), 4), round(float(lon), 4))
    points[key] = f"{ident},{kind},{float(lat):.6f},{float(lon):.6f},{region},{runway}"


# ICAO region lat lon elevation class longest-runway-ft ...
for f in rows("earth_aptmeta.dat"):
    add(f[0], "A", f[2], f[3], f[1], f[6] if len(f) > 6 else "")
# code lat lon elevation frequency range variation ident area region name
for f in rows("earth_nav.dat"):
    if f[0] == "2" and len(f) > 9:
        add(f[7], "N", f[1], f[2], f[9], f[4])
    elif f[0] == "3" and len(f) > 9:  # VORs, with their frequency (tens of kHz)
        add(f[7], "V", f[1], f[2], f[9], f[4])
    elif f[0] in ("4", "5") and len(f) > 9:  # localizers, with their frequency
        add(f[7], "L", f[1], f[2], f[9], f[4])
# lat lon ident airport-or-ENRT region ...
for f in rows("earth_fix.dat"):
    if len(f) > 4:
        add(f[2], "F", f[0], f[1], f[4])

# from region type to region type direction class base top name(s)
airways = []
for f in rows("earth_awy.dat"):
    if len(f) > 10:
        for name in f[10].split("-"):
            airways.append(f"{name},{f[0]},{f[1]},{f[3]},{f[4]},{f[6]},{f[7]}")

# The map's airway lines, US only: class (1 low, 2 high) and both ends.
where = {}
for key, line in points.items():
    f = line.split(",")
    if f[1] != "A" and f[1] != "L":
        where.setdefault((f[0], f[4]), (f[2], f[3]))
airmap = []
for line in airways:
    f = line.split(",")
    if f[2].startswith(("K", "P")):
        a, b = where.get((f[1], f[2])), where.get((f[3], f[4]))
        if a and b:
            airmap.append(f"{f[6]},{a[0]},{a[1]},{b[0]},{b[1]},{f[0]}")


def degrees(text, half):
    d, m, s = (float(x) for x in text.split(":"))
    value = d + m / 60 + s / 3600
    return -value if half in "SW" else value


def airspaces():
    """US class B, C, D, restricted and prohibited areas from the OpenAir file, with AL/AH altitudes."""
    path = os.path.join(source, "airspaces", "airspace.txt")
    kind, label, floor, ceiling, corners = None, "", "", "", []

    def done():
        if kind in ("B", "C", "D", "R", "P") and len(corners) > 2:
            lat, lon = corners[0]
            if 15 < lat < 72 and -180 < lon < -60:
                pts = " ".join(f"{a:.4f}:{b:.4f}" for a, b in corners)
                yield f"{kind},{label},{floor},{ceiling},{pts}"

    if not os.path.exists(path):
        return
    with open(path, encoding="utf-8", errors="replace") as file:
        for line in file:
            f = line.split()
            if not f:
                continue
            if f[0] == "AC":
                yield from done()
                kind, label, floor, ceiling, corners = f[1], "", "", "", []
            elif f[0] == "AN":
                label = " ".join(f[1:]).replace(",", " ")
            elif f[0] == "AL":
                floor = " ".join(f[1:]).replace(",", " ")
            elif f[0] == "AH":
                ceiling = " ".join(f[1:]).replace(",", " ")
            elif f[0] == "DP" and len(f) >= 5:
                corners.append((degrees(f[1], f[2]), degrees(f[3], f[4])))
    yield from done()

os.makedirs(os.path.dirname(target), exist_ok=True)

# Which approaches have LPV or LP minima (row 14 of earth_nav.dat), and the data cycle.
with open(os.path.join(os.path.dirname(target), "sbas.txt"), "w") as out:
    for f in rows("earth_nav.dat"):
        if f[0] == "14" and len(f) > 11 and f[-1] in ("LPV", "LP"):
            out.write(f"{f[8]},{f[7]},{f[-1]}\n")
with open(os.path.join(source, "earth_nav.dat"), encoding="utf-8", errors="replace") as file:
    header = [next(file, "") for _ in range(2)][1]
cycle = header.split("data cycle")[-1].split(",")[0].strip() if "data cycle" in header else ""
with open(os.path.join(os.path.dirname(target), "cycle.txt"), "w") as out:
    out.write(cycle + "\n")
with open(os.path.join(os.path.dirname(target), "airways.txt"), "w") as out:
    out.write("\n".join(airways) + "\n")
with open(os.path.join(os.path.dirname(target), "airmap.txt"), "w") as out:
    out.write("\n".join(airmap) + "\n")
with open(os.path.join(os.path.dirname(target), "airspaces.txt"), "w") as out:
    out.write("\n".join(airspaces()) + "\n")
with open(target, "w", encoding="utf-8") as file:
    file.write("\n".join(points.values()) + "\n")
# US procedures (FAA CIFP), in one file with an index of where each airport starts.
folder = os.path.join(source, "CIFP")
index, offset = [], 0
with open(os.path.join(os.path.dirname(target), "procedures.txt"), "wb") as out:
    for name in sorted(os.listdir(folder)):
        if not name.startswith(("K", "P")) or not name.endswith(".dat"):
            continue
        with open(os.path.join(folder, name), "rb") as file:
            data = file.read()
        if not any(line.startswith((b"SID:", b"STAR:", b"APPCH:")) for line in data.splitlines()):
            continue
        out.write(data)
        index.append(f"{name[:-4]},{offset},{len(data)}")
        offset += len(data)
with open(os.path.join(os.path.dirname(target), "procindex.txt"), "w") as out:
    out.write("\n".join(index) + "\n")
print(f"procedures for {len(index)} airports")

print(f"{len(points)} points -> {os.path.normpath(target)}")
