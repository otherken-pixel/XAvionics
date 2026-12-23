#!/usr/bin/env python3
"""Airport names and radio frequencies for the navigator, from X-Plane's apt.dat.

Usage: python3 tools/build_airports.py "~/X-Plane 12/Global Scenery/Global Airports/Earth nav data/apt.dat"

Writes App/NavData/airports.txt, US airports only: ident|name|CODE:kHz,CODE:kHz
Ignored by git like the rest of NavData. Don't publish it.
"""
import os
import sys

source = os.path.expanduser(sys.argv[1])
target = os.path.join(os.path.dirname(__file__), "..", "App", "NavData", "airports.txt")
CODES = {"50": "ATIS", "51": "UNICOM", "52": "CLNC", "53": "GND", "54": "TWR", "55": "APP", "56": "DEP",
         "1050": "ATIS", "1051": "UNICOM", "1052": "CLNC", "1053": "GND", "1054": "TWR",
         "1055": "APP", "1056": "DEP"}
airports = []
current = None


def keep():
    if current and current["ident"][:1] in ("K", "P"):
        radios = ",".join(dict.fromkeys(current["radios"]))
        airports.append(f"{current['ident']}|{current['name']}|{radios}")


with open(source, encoding="utf-8", errors="replace") as file:
    for line in file:
        f = line.split()
        if not f:
            continue
        if f[0] in ("1", "16", "17") and len(f) > 5:
            keep()
            current = {"ident": f[4], "name": " ".join(f[5:]).replace("|", " "), "radios": []}
        elif current and f[0] == "1302" and len(f) > 2 and f[1] == "icao_code":
            current["ident"] = f[2]
        elif current and f[0] in CODES and len(f) > 1 and f[1].isdigit():
            khz = int(f[1])
            if len(f[0]) == 2:
                khz *= 10
            current["radios"].append(f"{CODES[f[0]]}:{khz}")
keep()

os.makedirs(os.path.dirname(target), exist_ok=True)
with open(target, "w") as out:
    out.write("\n".join(airports) + "\n")
print(len(airports), "airports ->", target)
