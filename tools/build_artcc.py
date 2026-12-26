#!/usr/bin/env python3
"""Import FAA NASR / X-Plane ARTCC boundary polygons & VHF sector frequencies into App/NavData/artcc.txt.

Usage:
    python3 tools/build_artcc.py <artcc_boundaries_geojson_or_openair> [nasr_aff_or_freqs_csv]

Output format (App/NavData/artcc.txt):
    ID|Name|centerLat:centerLon|lowKhz1,lowKhz2,...|highKhz1,highKhz2,...|lat1:lon1 lat2:lon2 ...

Ignored by git like the rest of NavData. Run on the Mac when updating FAA AIRAC cycles (Spec Phase 5).
"""
import json
import os
import sys


def load_geojson_boundaries(path):
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
    sectors = []
    for feat in data.get("features", []):
        props = feat.get("properties", {})
        ident = (props.get("IDENT") or props.get("id") or props.get("ARTCC_ID") or "").strip().upper()
        name = (props.get("NAME") or props.get("name") or f"{ident} Center").strip()
        geom = feat.get("geometry", {})
        gtype = geom.get("type")
        rings = []
        if gtype == "Polygon":
            rings = [geom["coordinates"][0]]
        elif gtype == "MultiPolygon":
            rings = [poly[0] for poly in geom["coordinates"] if poly]
        if not ident or not rings:
            continue
        # Pick the primary boundary ring (largest vertex count)
        ring = max(rings, key=len)
        pts = [(lat, lon) for lon, lat in ring]
        clat = sum(p[0] for p in pts) / len(pts)
        clon = sum(p[1] for p in pts) / len(pts)
        low_freqs = props.get("lowSectorFreqKhz") or []
        high_freqs = props.get("highSectorFreqKhz") or []
        sectors.append({
            "id": ident,
            "name": name,
            "center": (clat, clon),
            "low": [int(x) for x in low_freqs if 118000 <= int(x) <= 136995],
            "high": [int(x) for x in high_freqs if 118000 <= int(x) <= 136995],
            "poly": pts,
        })
    return sectors


def main():
    if len(sys.argv) < 2:
        print("Usage: python3 tools/build_artcc.py <artcc_boundaries.geojson>", file=sys.stderr)
        sys.exit(2)
    source = os.path.expanduser(sys.argv[1])
    target = os.path.join(os.path.dirname(__file__), "..", "App", "NavData", "artcc.txt")
    sectors = load_geojson_boundaries(source)
    os.makedirs(os.path.dirname(target), exist_ok=True)
    lines = []
    for s in sectors:
        low_s = ",".join(str(x) for x in s["low"])
        high_s = ",".join(str(x) for x in s["high"])
        poly_s = " ".join(f"{lat:.4f}:{lon:.4f}" for lat, lon in s["poly"])
        lines.append(f"{s['id']}|{s['name']}|{s['center'][0]:.4f}:{s['center'][1]:.4f}|{low_s}|{high_s}|{poly_s}")
    with open(target, "w", encoding="utf-8") as out:
        out.write("\n".join(lines) + "\n")
    print(f"Wrote {len(lines)} ARTCC sectors -> {target}")


if __name__ == "__main__":
    main()
