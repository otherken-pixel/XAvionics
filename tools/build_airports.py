#!/usr/bin/env python3
"""Airport names, radio frequencies, and runways for the navigator, from X-Plane's apt.dat.

Usage: python3 tools/build_airports.py "~/X-Plane 12/Global Scenery/Global Airports/Earth nav data/apt.dat"

Writes App/NavData/airports.txt and App/NavData/runways.txt, US airports only:
  airports.txt: ident|name|CODE:kHz[:label],...|ENDS:lenFt:widFt:surface:lighted,...|TAXIWAY,...
  runways.txt:  ident|elevFt|end1:lat1:lon1:end2:lat2:lon2:widFt,...
Ignored by git like the rest of NavData. Don't publish it.
"""
import math
import os
import sys

source = os.path.expanduser(sys.argv[1])
target = os.path.join(os.path.dirname(__file__), "..", "App", "NavData", "airports.txt")
runways_target = os.path.join(os.path.dirname(__file__), "..", "App", "NavData", "runways.txt")
taxiways_target = os.path.join(os.path.dirname(__file__), "..", "App", "NavData", "taxiways.txt")
CODES = {"50": "ATIS", "51": "UNICOM", "52": "CLNC", "53": "GND", "54": "TWR", "55": "APP", "56": "DEP",
         "1050": "ATIS", "1051": "UNICOM", "1052": "CLNC", "1053": "GND", "1054": "TWR",
         "1055": "APP", "1056": "DEP"}
SURFACES = {"1": "Asphalt", "2": "Concrete", "3": "Turf", "4": "Dirt", "5": "Gravel",
            "12": "Dry Lake", "13": "Water", "14": "Snow", "15": "Transparent"}
airports = []
runways_geo = []
taxi_graphs = []
current = None


def dist_ft(lat1, lon1, lat2, lon2):
    r = 20902231.0  # earth radius in feet
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp, dl = math.radians(lat2 - lat1), math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return int(round(2 * r * math.asin(min(1.0, math.sqrt(a)))))


def clean_taxiway_name(raw):
    name = raw.replace("|", " ").replace(",", " ").replace(":", " ").strip().upper()
    if not name or len(name) > 12:
        return None
    if name in ("TAXIWAY", "TWY", "RAMP", "APRON", "SERVICE", "GROUND", "NONE", "UNNAMED"):
        return None
    if not any(ch.isalpha() for ch in name):
        return None
    return name


def keep():
    if current and current["ident"][:1] in ("K", "P"):
        radios = ",".join(dict.fromkeys(current["radios"]))
        runways = ",".join(current["runways"])
        # Sort taxiways by frequency of edges (main parallel taxiways first), cap at 24
        twy_counts = current["taxiways"]
        sorted_twys = [k for k, _ in sorted(twy_counts.items(), key=lambda kv: (-kv[1], kv[0]))[:24]]
        taxiways = ",".join(sorted_twys)
        airports.append(f"{current['ident']}|{current['name']}|{radios}|{runways}|{taxiways}")
        if current["runways_geo"]:
            geo = ",".join(current["runways_geo"])
            runways_geo.append(f"{current['ident']}|{current['elev']}|{geo}")
        if current["taxi_nodes"] and current["taxi_edges"]:
            nodes_str = ",".join(current["taxi_nodes"])
            edges_str = ",".join(current["taxi_edges"])
            taxi_graphs.append(f"{current['ident']}|{nodes_str}|{edges_str}")


with open(source, encoding="utf-8", errors="replace") as file:
    for line in file:
        f = line.split()
        if not f:
            continue
        if f[0] in ("1", "16", "17") and len(f) > 5:
            keep()
            try:
                elev = int(round(float(f[1])))
            except ValueError:
                elev = 0
            current = {"ident": f[4], "elev": elev, "name": " ".join(f[5:]).replace("|", " "),
                       "radios": [], "runways": [], "runways_geo": [], "taxiways": {},
                       "taxi_nodes": [], "taxi_edges": []}
        elif current and f[0] == "1302" and len(f) > 2 and f[1] == "icao_code":
            current["ident"] = f[2]
        elif current and f[0] == "100" and len(f) >= 20:
            try:
                wid_ft = int(round(float(f[1]) * 3.28084))
                surface = SURFACES.get(f[2], "Paved" if f[2].isdigit() and int(f[2]) >= 20 else "Other")
                lighted = "1" if (f[7] != "0" or f[14] != "0") else "0"
                end1, lat1, lon1 = f[8], float(f[9]), float(f[10])
                end2, lat2, lon2 = f[17], float(f[18]), float(f[19])
                len_ft = dist_ft(lat1, lon1, lat2, lon2)
                current["runways"].append(f"{end1}/{end2}:{len_ft}:{wid_ft}:{surface}:{lighted}")
                current["runways_geo"].append(f"{end1}:{lat1:.6f}:{lon1:.6f}:{end2}:{lat2:.6f}:{lon2:.6f}:{wid_ft}")
            except (ValueError, IndexError):
                pass
        elif current and f[0] == "1202" and len(f) >= 6:
            # 1202 <start> <end> <dir> <taxiway_class|runway> <name...>
            is_rwy = "1" if f[4].lower().startswith("runway") else "0"
            one_way = "1" if f[3].lower() == "oneway" else "0"
            raw_edge_name = " ".join(f[5:]).replace("|", " ").replace(",", " ").replace(":", " ").strip().upper()
            if f[4].lower().startswith("taxiway"):
                twy = clean_taxiway_name(raw_edge_name)
                if twy:
                    current["taxiways"][twy] = current["taxiways"].get(twy, 0) + 1
                    current["taxi_edges"].append(f"{f[1]}:{f[2]}:0:{twy}:{one_way}")
                else:
                    current["taxi_edges"].append(f"{f[1]}:{f[2]}:0::{one_way}")
            elif is_rwy == "1":
                current["taxi_edges"].append(f"{f[1]}:{f[2]}:1:{raw_edge_name}:{one_way}")
        elif current and f[0] == "1201" and len(f) >= 5:
            # 1201 <lat> <lon> <usage> <id> [name...]
            try:
                nlat, nlon = float(f[1]), float(f[2])
                nid = int(f[4])
                current["taxi_nodes"].append(f"{nid}:{nlat:.6f}:{nlon:.6f}")
            except ValueError:
                pass
            if len(f) >= 6 and f[3].lower() in ("both", "init", "dest", "junc"):
                twy = clean_taxiway_name(" ".join(f[5:]))
                if twy and twy not in current["taxiways"]:
                    current["taxiways"][twy] = 1
        elif current and f[0] in CODES and len(f) > 1 and f[1].isdigit():
            khz = int(f[1])
            if len(f[0]) == 2:
                khz *= 10
            label = " ".join(f[2:]).replace("|", " ").replace(",", " ").replace(":", " ").strip()
            entry = f"{CODES[f[0]]}:{khz}:{label}" if label else f"{CODES[f[0]]}:{khz}"
            current["radios"].append(entry)
keep()

os.makedirs(os.path.dirname(target), exist_ok=True)
with open(target, "w") as out:
    out.write("\n".join(airports) + "\n")
with open(runways_target, "w") as out:
    out.write("\n".join(runways_geo) + "\n")
with open(taxiways_target, "w") as out:
    out.write("\n".join(taxi_graphs) + "\n")
print(len(airports), "airports ->", target)
print(len(runways_geo), "runway sets ->", runways_target)
print(len(taxi_graphs), "taxi networks ->", taxiways_target)
