#!/usr/bin/env python3
"""PROTOTYPE (ADR 0012 measurements) — not part of the game or the importer.

Estimates how large "compact descriptions" (decide in the importer, mesh in the client)
would be, compared with the baked meshes of tile v0:

* tile mode: encodes the OSM building footprints and highway centrelines inside a tile's
  bounds as compact binary records (centimetre int32 deltas, per-vertex road height as
  int16 cm, a few attribute bytes, the OSM id) and reports raw and zstd-19 sizes.
* count mode: counts buildings / building nodes / highways / highway nodes in a whole
  extract (no node locations needed), to scale the per-feature sizes to Linz or Austria.

Usage:
  python3 compact_estimate.py tile <tile_dir> <extract.osm.pbf>
  python3 compact_estimate.py count <extract.osm.pbf>
Needs numpy, osmium (pyosmium) and the `zstd` command line tool.
"""
import json
import math
import struct
import subprocess
import sys
from pathlib import Path

import numpy as np
import osmium

EARTH_R = 6378137.0


def zstd_size(data: bytes, level: int = 19) -> int:
    return len(subprocess.run(["zstd", "-q", "-c", f"-{level}"], input=data, capture_output=True, check=True).stdout)


def _num(v):
    try:
        return float(v.split(";")[0].replace(",", ".").rstrip(" m")) if v else None
    except ValueError:
        return None


def _code(v):  # small enum code for a tag value, as a real format would use
    return 0 if v is None else (sum(v.encode()) % 251) + 1


def count(pbf: str) -> dict:
    c = {"buildings": 0, "building_nodes": 0, "highways": 0, "highway_nodes": 0}
    for o in osmium.FileProcessor(pbf, osmium.osm.WAY):
        if "building" in o.tags:
            c["buildings"] += 1
            c["building_nodes"] += len(o.nodes) - 1  # closed ring: last == first
        elif "highway" in o.tags:
            c["highways"] += 1
            c["highway_nodes"] += len(o.nodes)
    return c


def tile(tile_dir: str, pbf: str) -> dict:
    meta = json.loads((Path(tile_dir) / "tile.json").read_text())
    lon0, lat0 = meta["origin"]["lon"], meta["origin"]["lat"]
    b = meta["bounds"]
    t = meta["terrain"]
    h = np.fromfile(Path(tile_dir) / t["file"], dtype="<f4").reshape(t["depth"], t["width"])
    kx = math.radians(1) * EARTH_R * math.cos(math.radians(lat0))
    kz = math.radians(1) * EARTH_R

    def local(lon, lat):  # equirectangular is fine for a size estimate
        return (lon - lon0) * kx, -(lat - lat0) * kz

    def height(x, z):
        c = int(np.clip(round((x - t["min_x"]) / t["spacing"]), 0, t["width"] - 1))
        r = int(np.clip(round((z - t["min_z"]) / t["spacing"]), 0, t["depth"] - 1))
        return float(h[r, c])

    def inside(pts):
        return any(b["min_x"] <= x <= b["max_x"] and b["min_z"] <= z <= b["max_z"] for x, z in pts)

    def ring_bytes(pts, with_height):
        q = np.round(np.array(pts) * 100).astype(np.int64)
        d = np.diff(q, axis=0, prepend=np.zeros((1, 2), np.int64))
        out = d.astype("<i4").tobytes()
        if with_height:
            out += np.array([round(height(x, z) * 100) for x, z in pts], dtype="<i2").tobytes()
        return out

    # Records are written column-wise (ids, attributes, counts, coordinates) — what a real
    # format would do, and what zstd likes.
    cols = {"b_ids": bytearray(), "b_attr": bytearray(), "b_n": bytearray(), "b_xy": bytearray(),
            "r_ids": bytearray(), "r_attr": bytearray(), "r_n": bytearray(), "r_xy": bytearray()}
    n = {"buildings": 0, "building_nodes": 0, "highways": 0, "highway_nodes": 0}
    fp = osmium.FileProcessor(pbf, osmium.osm.NODE | osmium.osm.WAY).with_locations()
    for o in fp:
        if not o.is_way() or ("building" not in o.tags and "highway" not in o.tags):
            continue
        try:
            pts = [local(nd.lon, nd.lat) for nd in o.nodes]
        except osmium.InvalidLocationError:
            continue
        if not inside(pts):
            continue
        if "building" in o.tags:
            pts = pts[:-1] if len(pts) > 1 and pts[0] == pts[-1] else pts
            n["buildings"] += 1
            n["building_nodes"] += len(pts)
            cols["b_ids"] += struct.pack("<q", o.id)
            # levels, roof shape, building type class, colour/style seed byte; height cm, ground cm
            gx, gz = pts[0]
            tg = o.tags
            cols["b_attr"] += struct.pack("<BBBBhh", min(int(_num(tg.get("building:levels")) or 0), 255),
                                          _code(tg.get("roof:shape")), _code(tg.get("building")), o.id & 0xFF,
                                          min(round((_num(tg.get("height")) or 0) * 10), 32767),
                                          round(height(gx, gz) * 100))
            cols["b_n"] += struct.pack("<H", len(pts))
            cols["b_xy"] += ring_bytes(pts, with_height=False)
        else:
            n["highways"] += 1
            n["highway_nodes"] += len(pts)
            cols["r_ids"] += struct.pack("<q", o.id)
            # class, lanes, flags (oneway/bridge/sidewalks/markings), width dm
            tg = o.tags
            flags = sum(1 << i for i, k in enumerate(("oneway", "bridge", "tunnel", "sidewalk", "lit"))
                        if tg.get(k, "no") not in ("no", "none"))
            cols["r_attr"] += struct.pack("<BBBB", _code(tg.get("highway")),
                                          min(int(_num(tg.get("lanes")) or 0), 255), flags,
                                          min(round((_num(tg.get("width")) or 0) * 10), 255))
            cols["r_n"] += struct.pack("<H", len(pts))
            cols["r_xy"] += ring_bytes(pts, with_height=True)
    b_raw = b"".join(bytes(cols[k]) for k in ("b_ids", "b_attr", "b_n", "b_xy"))
    r_raw = b"".join(bytes(cols[k]) for k in ("r_ids", "r_attr", "r_n", "r_xy"))
    return {**n, "buildings_raw": len(b_raw), "buildings_zstd19": zstd_size(b_raw),
            "roads_raw": len(r_raw), "roads_zstd19": zstd_size(r_raw)}


def main():
    if sys.argv[1] == "tile":
        out = tile(sys.argv[2], sys.argv[3])
    else:
        out = count(sys.argv[2])
    print(json.dumps(out, indent=1))


if __name__ == "__main__":
    main()
