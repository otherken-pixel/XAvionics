#!/usr/bin/env python3
"""Converts the official FAA Digital Obstacle File (DOF.CSV or DOF.DAT) into
App/NavData/obstacles.txt for 3D obstacle towers in PFD Synthetic Vision (SVT)
and MFD Terrain/TAWS.

Download free DAILY_DOF_CSV.ZIP from https://aeronav.faa.gov/Obst_Data/
Usage: python3 tools/build_obstacles.py path/to/DOF.CSV [min_agl_ft=300]
"""
import csv
import os
import sys

if len(sys.argv) < 2:
    print("Usage: python3 tools/build_obstacles.py path/to/DOF.CSV [min_agl_ft=300]")
    sys.exit(1)

source = os.path.expanduser(sys.argv[1])
min_agl = int(sys.argv[2]) if len(sys.argv) > 2 else 300
target = os.path.join(os.path.dirname(__file__), "..", "App", "NavData", "obstacles.txt")


def parse_dms(text):
    parts = text.strip().split()
    if len(parts) < 3:
        return None
    d = float(parts[0])
    m = float(parts[1])
    hemi = parts[2][-1]
    s = float(parts[2][:-1])
    val = d + m / 60.0 + s / 3600.0
    return -val if hemi in ("S", "W") else val


rows = []
if source.lower().endswith(".csv"):
    with open(source, encoding="latin-1", newline="") as f:
        reader = csv.DictReader(f)
        for rec in reader:
            try:
                if rec.get("COUNTRY", "").strip() not in ("US", ""):
                    continue
                agl = int(rec["AGL"].strip())
                if agl < min_agl:
                    continue
                msl = int(rec["AMSL"].strip())
                lat = float(rec["LATDEC"].strip())
                lon = float(rec["LONDEC"].strip())
                kind = (rec.get("TYPE", "TWR").strip().split()[:1] or ["TWR"])[0][:6]
                rows.append(f"{lat:.5f},{lon:.5f},{agl},{msl},{kind}")
            except (ValueError, KeyError):
                continue
else:
    with open(source, encoding="latin-1", errors="replace") as f:
        for line in f:
            if len(line) < 95 or not line[:2].isdigit():
                continue
            try:
                lat = parse_dms(line[35:47])
                lon = parse_dms(line[48:61])
                kind = line[62:80].strip().split()[0][:6] if line[62:80].strip() else "TWR"
                agl = int(line[83:88].strip())
                msl = int(line[89:94].strip())
                if lat is not None and lon is not None and agl >= min_agl:
                    rows.append(f"{lat:.5f},{lon:.5f},{agl},{msl},{kind}")
            except (ValueError, IndexError):
                continue

os.makedirs(os.path.dirname(target), exist_ok=True)
with open(target, "w") as out:
    out.write("\n".join(rows) + "\n")
print(f"{len(rows)} US obstacles (>= {min_agl} ft AGL) -> {target}")
