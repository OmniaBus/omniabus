#!/usr/bin/env python3
"""Writes the synthetic test region tests/fixtures/tiles/structures-region (tile format 0.7 plus
the optional part structures.bin, docs/formats/tile-v0.md): two neighbouring Web-Mercator tiles
at zoom 17 (~200 m) near Linz with a road bridge over a valley and a road tunnel through a hill,
in each tile's true East-North-Up frame (helpers from make_mini_region.py).

Deterministic, standard library only; the same deviations from the importer as the mini region
(text glTF, raw zstd blocks, 65 x 65 height samples).
Regenerate after a format change: python3 tests/fixtures/make_structures_region.py

Layout along the road (an east-west line on the centre parallel at 300 m ellipsoidal height;
`de` = metres east of the shared tile edge, W = west tile, E = east tile):
- a valley 12 m deep centred at de = -10 (north-south); the bridge spans de = -30 .. +10, so its
  deck is cut at the shared edge (W piece END_OPEN, E piece START_OPEN); abutments at both ends,
  a wall pier at the valley floor, a steel railing on the left (north) and a concrete parapet on
  the right; road embankments on both approaches
- a ridge 25 m high centred at de = +75; an arched tunnel (9 m wide, 6 m high) from de = +55 to
  +95 with portals, approach cuttings and terrain holes at both portals
- line T1 (both directions) from W to E over the bridge and through the tunnel, a stop per tile
"""
import json
import math
import struct
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import make_mini_region as mr  # noqa: E402
from make_mini_tile import Gltf, f32  # noqa: E402

OUT = Path(__file__).resolve().parent / "tiles" / "structures-region"
mr.Z = 17
mr.SAMPLES = 65
ROAD_H = 300.0  # ellipsoidal height of the road surface
BRIDGE = (-30.0, 10.0)  # de of the abutments
TUNNEL = (55.0, 95.0)  # de of the portals
TUNNEL_W, TUNNEL_H = 9.0, 6.0
VALLEY_DE, RIDGE_DE = -10.0, 75.0
GROUND_PALETTE = ["default", "forest", "water"]


def natural(de, dn):
    return ROAD_H - 0.4 - 12.0 * math.exp(-((de - VALLEY_DE) / 13.0) ** 2) \
        + 25.0 * math.exp(-((de - RIDGE_DE) / 22.0) ** 2) + 0.002 * dn


def ground(de, dn):
    """Terrain: natural ground, shaped along the road corridor (|dn| < 6 m at the road, 1:1
    slopes beside it) except below the bridge and above the tunnel."""
    h = natural(de, dn)
    if BRIDGE[0] + 1.0 < de < BRIDGE[1] - 1.0 or TUNNEL[0] < de < TUNNEL[1]:
        return h
    target = ROAD_H - 0.05
    slope = max(0.0, abs(dn) - 6.0)
    return min(max(h, target - slope), target + slope)


def terrain_h(lon, lat):
    de = (lon - mr.REF_LON) * math.cos(math.radians(mr.REF_LAT)) * 111320.0
    dn = (lat - mr.REF_LAT) * 110540.0
    return ground(de, dn)


mr.terrain_h = terrain_h


def lon_at(de):
    return mr.REF_LON + de / (math.cos(math.radians(mr.REF_LAT)) * 111320.0)


def lat_at(dn):
    return mr.REF_LAT + dn / 110540.0


def at(tile, de, dn, h):
    return list(tile.frame.to_godot(lon_at(de), lat_at(dn), h))


def add_road(tile, des, half_width=3.0):
    pos, idx = [], []
    for de in des:
        pos.append(tuple(round(v, 4) for v in at(tile, de, half_width, ROAD_H)))  # north edge
        pos.append(tuple(round(v, 4) for v in at(tile, de, -half_width, ROAD_H)))  # south edge
    for i in range(len(des) - 1):
        a, b, c, d = 2 * i, 2 * i + 1, 2 * i + 2, 2 * i + 3
        idx += [a, b, c, b, d, c]  # counter-clockwise seen from above: glTF front faces up
    tile.gltf.add("roads_0_0", (0.0, 0.0, 0.0), pos, idx, colors=[(1.0, 1.0, 1.0, 0.0)] * len(pos))


def deck_bytes(tile, de0, de1, flags, supports):
    """One deck from de0 to de1 (points <= 2 m apart) and its supports (de, kind)."""
    n = max(1, math.ceil((de1 - de0) / 2.0))
    out = struct.pack("<8BIQfff", 0, 0, 0, flags, 1, 2, 1, 0, n + 1, 5001, 0.0, 0.0, 0.0)
    for i in range(n + 1):
        de = de0 + (de1 - de0) * i / n
        out += struct.pack("<6f", *at(tile, de, 0.0, ROAD_H), 5.0, 5.0, 1.4)
    out += struct.pack("<I", len(supports))
    for de, kind in supports:
        x, y, z = at(tile, de, 0.0, ROAD_H - 1.4)
        bottom = at(tile, de, 0.0, natural(de, 0.0) - 0.5)[1]
        # Long axis across the deck: north-south, i.e. heading 90 degrees (towards -z).
        length, width = (10.0, 2.0) if kind == 2 else (8.0, 1.6)
        out += struct.pack("<BBH7f", kind, 0, 0, x, y, z, bottom, math.pi / 2, length, width)
    return out


def tunnel_bytes(tile):
    pts = [TUNNEL[0] + (TUNNEL[1] - TUNNEL[0]) * i / 8 for i in range(9)]  # every 5 m
    out = struct.pack("<4BIQffI", 1, 0, 0, 1, len(pts), 6001, TUNNEL_W, TUNNEL_H, 0)
    for de in pts:
        out += struct.pack("<3f", *at(tile, de, 0.0, ROAD_H))
    return out


def hole_bytes(tile):
    """At each portal: the tube footprint (+1 m) from the portal into the hill until the ground is
    1.5 m above the crown, plus 3 m out over the cutting."""
    holes = []
    half = TUNNEL_W / 2 + 0.5 + 1.0
    for portal, inward in ((TUNNEL[0], 1.0), (TUNNEL[1], -1.0)):
        depth = 0.0
        while natural(portal + inward * depth, 0.0) < ROAD_H + TUNNEL_H + 1.5 and depth < 20.0:
            depth += 0.5
        a, b = portal - inward * 3.0, portal + inward * depth
        ring = [at(tile, a, half, ROAD_H), at(tile, b, half, ROAD_H), at(tile, b, -half, ROAD_H),
                at(tile, a, -half, ROAD_H)]
        holes.append(struct.pack("<I", 4) + b"".join(struct.pack("<2f", p[0], p[2]) for p in ring))
    return holes


def main():
    n = 2 ** mr.Z
    x0 = int((mr.LON + 180.0) / 360.0 * n)
    y0 = int((1.0 - math.log(math.tan(math.radians(mr.LAT)) + 1.0 / math.cos(math.radians(mr.LAT))) / math.pi)
             / 2.0 * n)
    west, east = mr.Tile(x0, y0), mr.Tile(x0 + 1, y0)
    mr.REF_LON, mr.REF_LAT = west.lon1, west.origin[1]
    edge_w = -(west.lon1 - west.lon0) * math.cos(math.radians(mr.REF_LAT)) * 111320.0
    edge_e = (east.lon1 - east.lon0) * math.cos(math.radians(mr.REF_LAT)) * 111320.0
    road_w = [edge_w + 15.0 + (-15.0 - edge_w) * i / 40 for i in range(41)] + [-10.0, -5.0, 0.0]
    road_w = sorted(set(round(v, 6) for v in road_w))
    road_e = [5.0 * i for i in range(int((edge_e - 15.0) / 5.0) + 1)]
    add_road(west, road_w)
    add_road(east, road_e)

    lane = 1.5  # m right of the centre line
    stop_w = {"osm_id": 1101, "name": "Brückendorf", "position": [round(v, 4) for v in at(west, -120.0, -lane, ROAD_H)]}
    stop_e = {"osm_id": 1102, "name": "Tunnelberg", "position": [round(v, 4) for v in at(east, 150.0, lane, ROAD_H)]}
    west.stops.append(stop_w)
    east.stops.append(stop_e)
    eastbound = (3101, "Bus T2: Brückendorf => Tunnelberg")
    westbound = (3102, "Bus T2: Tunnelberg => Brückendorf")
    for (rel, name), k, tile, des in ((eastbound, 0, west, road_w), (eastbound, 1, east, road_e),
                                      (westbound, 0, east, road_e[::-1]), (westbound, 1, west, road_w[::-1])):
        tile.routes.append({"osm_relation": rel, "ref": "T2", "name": name, "piece": k,
                            "points": [[round(v, 4) for v in at(tile, de, 0.0, ROAD_H)] for de in des],
                            "lane_offsets": [lane] * len(des)})

    structures = {
        west: (deck_bytes(west, BRIDGE[0], 0.0, 2, [(BRIDGE[0], 2), (VALLEY_DE, 1)]), b"", []),
        east: (deck_bytes(east, 0.0, BRIDGE[1], 1, [(BRIDGE[1], 2)]), tunnel_bytes(east), hole_bytes(east)),
    }
    mr.OUT = OUT
    OUT.mkdir(parents=True, exist_ok=True)
    manifest_tiles = {}
    for tile in (west, east):
        deck, tunnel, holes = structures[tile]
        part_raw = struct.pack("<4sIIII", b"OBST", 1, 1, 1 if tunnel else 0, len(holes)) + deck + tunnel + b"".join(holes)
        span = (mr.SAMPLES - 1) * tile.spacing
        gc_n = math.ceil(span / 4.0 - 1e-6) + 1
        xs = [c[0] for c in tile.corners]
        zs = [c[1] for c in tile.corners]
        meta = {
            "format": "omniabus-tile", "format_version": "0.7", "id": tile.id, "name": "Brückendorf",
            "frame": "enu-v1", "origin": {"lon": tile.origin[0], "lat": tile.origin[1], "h": 0.0},
            "bounds": {"min_x": min(xs), "max_x": max(xs), "min_z": min(zs), "max_z": max(zs)},
            "corners": tile.corners,
            "terrain": {"encoding": "int16-le-pred2d", "width": mr.SAMPLES, "depth": mr.SAMPLES,
                        "spacing": tile.spacing, "min_x": tile.min, "min_z": tile.min, "offset": 0.0, "step": mr.STEP},
            "groundcover": {"encoding": "uint8", "width": gc_n, "depth": gc_n, "spacing": 4.0,
                            "min_x": tile.min, "min_z": tile.min, "palette": GROUND_PALETTE},
            "structures": {"encoding": "omniabus-structures-v1", "decks": 1, "tunnels": 1 if tunnel else 0,
                           "holes": len(holes)},
            "roads": [{"osm_id": 2101, "highway": "secondary", "name": "Brückenstraße", "width": 6.0, "lanes": 2,
                       "oneway": False, "bridge": False}],
            "stops": tile.stops, "routes": tile.routes,
        }
        terrain = tile.terrain_bin()  # sets tile.offset
        meta["terrain"]["offset"] = tile.offset
        data = {
            "tile.json": (json.dumps(meta, indent=1, ensure_ascii=False) + "\n").encode("utf-8"),
            "terrain.bin": terrain,
            "groundcover.bin": bytes(gc_n * gc_n),
            "meshes.glb": tile.gltf.dump().encode("utf-8"),
            "structures.bin": part_raw,
        }
        tile_dir = OUT / str(mr.Z) / str(tile.x) / str(tile.y)
        tile_dir.mkdir(parents=True, exist_ok=True)
        for old in tile_dir.glob("*.zst"):
            old.unlink()
        parts = {}
        for key, raw in data.items():
            stored, entry = mr.part(raw)
            (tile_dir / (key + ".zst")).write_bytes(stored)
            parts[key] = {"file": key + ".zst", **entry}
        parts["structures.bin"]["part_version"] = 1
        manifest_tiles[tile.id] = {"format_version": "0.7", "min_mesher": 1,
                                   "origin": {"lon": tile.origin[0], "lat": tile.origin[1]},
                                   "bounds_lonlat": [tile.lon0, tile.lat1, tile.lon1, tile.lat0], "parts": parts}
    manifest = {
        "format": "omniabus-tile-manifest", "format_version": "0.7", "id": "structures-region",
        "name": "Brückendorf", "grid": {"scheme": "web-mercator-xyz", "z": mr.Z}, "frame": "enu-v1",
        "attribution": ["Synthetic test data", "No real map data"],
        "spawn": {"tile": west.id, "position": [round(v, 4) for v in at(west, -150.0, -lane, ROAD_H)],
                  "heading_deg": -90.0},
        "lines": [
            {"osm_relation": eastbound[0], "ref": "T2", "name": eastbound[1], "stops": [1101, 1102],
             "tiles": [west.id, east.id]},
            {"osm_relation": westbound[0], "ref": "T2", "name": westbound[1], "stops": [1102, 1101],
             "tiles": [east.id, west.id]},
        ],
        "tiles": manifest_tiles,
    }
    (OUT / "manifest.json").write_text(json.dumps(manifest, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
