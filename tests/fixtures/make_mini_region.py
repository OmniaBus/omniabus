#!/usr/bin/env python3
"""Writes the synthetic test region tests/fixtures/tiles/mini-region (tile format 0.7,
docs/formats/tile-v0.md): two neighbouring Web-Mercator tiles at zoom 18 (~100 m) near Linz,
each in its own true East-North-Up frame, so the game's frame transforms, terrain clipping,
route stitching and seams are tested on real geodesy with made-up content.

Deterministic, standard library only. Deviations from what the importer writes (the game does
not depend on them): zoom 18 and 33 x 33 height samples instead of zoom 14 and 1025 x 1025; the
`meshes.glb` part holds a text glTF (buffer as data URI); every part is a zstd frame of raw
(stored) blocks (the standard library has no zstd compressor).
Regenerate after a format change: python3 tests/fixtures/make_mini_region.py

The same script writes tests/fixtures/tiles/mini-water (format 0.8): the same two tiles plus the
optional part `water.bin` in both — a river piece south of the road across the shared edge (with
a densified edge vertex and an IN_AREA centreline, flowing east), a pond with an island in W and a
stream north of the road cut at the shared edge.

Content (W = west tile, E = east tile; the shared edge is the meridian between them):
- terrain: ellipsoidal height 300 m + 0.05 m per m east + 0.02 m per m north (a plane in a local
  map projection, so both tiles see the same ground at their shared edge)
- ground cover: "forest" in the northern half of E, "default" elsewhere
- a 6 m road east-west along the centre parallel through both tiles, cut at the shared edge
- one box building in E, one lamp in W 4 m from the edge (it lights the ground in E too), a tree
  per tile, a stop per tile, line T1 both directions (each made of two route pieces)
- placed objects (objects.bin, make_objects.py): a signalised pedestrian crossing in W, signs,
  stop poles, a shelter and street furniture
"""
import hashlib
import json
import math
import struct
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from make_mini_tile import Gltf, f32, zstd_stored  # noqa: E402
import make_objects  # noqa: E402

TILES = Path(__file__).resolve().parent / "tiles"
Z = 18
LON, LAT = 14.2872, 48.3292  # a point in Linz; the west tile is the one containing it
SAMPLES = 33  # per edge; index 16 is the tile origin
STEP = 0.01  # m per int16 unit
GROUND_PALETTE = ["default", "forest", "water"]
SURFACE_PALETTE = ["grass", "paved", "paving", "gravel", "sand", "lava"]
A = 6378137.0
F = 1.0 / 298.257223563
E2 = F * (2.0 - F)


def tile_lon(x: float) -> float:
    return x / 2 ** Z * 360.0 - 180.0


def tile_lat(y: float) -> float:
    return math.degrees(math.atan(math.sinh(math.pi * (1.0 - 2.0 * y / 2 ** Z))))


def ecef(lon, lat, h):
    lo, la = math.radians(lon), math.radians(lat)
    n = A / math.sqrt(1.0 - E2 * math.sin(la) ** 2)
    return ((n + h) * math.cos(la) * math.cos(lo), (n + h) * math.cos(la) * math.sin(lo),
            (n * (1.0 - E2) + h) * math.sin(la))


def geodetic(p):
    x, y, z = p
    lon = math.atan2(y, x)
    r = math.hypot(x, y)
    lat = math.atan2(z, r * (1.0 - E2))
    for _ in range(8):
        n = A / math.sqrt(1.0 - E2 * math.sin(lat) ** 2)
        h = r / math.cos(lat) - n
        lat = math.atan2(z, r * (1.0 - E2 * n / (n + h)))
    n = A / math.sqrt(1.0 - E2 * math.sin(lat) ** 2)
    return math.degrees(lon), math.degrees(lat), r / math.cos(lat) - n


class Frame:
    """True ENU at (lon, lat, 0); Godot coordinates x = E, y = U, z = -N."""

    def __init__(self, lon, lat):
        self.o = ecef(lon, lat, 0.0)
        lo, la = math.radians(lon), math.radians(lat)
        self.e = (-math.sin(lo), math.cos(lo), 0.0)
        self.n = (-math.sin(la) * math.cos(lo), -math.sin(la) * math.sin(lo), math.cos(la))
        self.u = (math.cos(la) * math.cos(lo), math.cos(la) * math.sin(lo), math.sin(la))

    def to_godot(self, lon, lat, h):
        d = [a - b for a, b in zip(ecef(lon, lat, h), self.o)]
        dot = lambda v: sum(a * b for a, b in zip(d, v))  # noqa: E731
        return (dot(self.e), dot(self.u), -dot(self.n))

    def to_ecef(self, x, y, z):
        return tuple(self.o[i] + self.e[i] * x + self.u[i] * y - self.n[i] * z for i in range(3))


REF_LON, REF_LAT = None, None  # set in main(): the middle of the shared edge


def terrain_h(lon, lat):
    """Ellipsoidal ground height (m) at a geodetic point."""
    de = (lon - REF_LON) * math.cos(math.radians(REF_LAT)) * 111320.0
    dn = (lat - REF_LAT) * 110540.0
    return 300.0 + 0.05 * de + 0.02 * dn


def ground_y(frame: Frame, x, z):
    """Up coordinate of the ground below (x, z) in `frame` (incl. the curvature drop)."""
    y = 0.0
    for _ in range(4):
        lon, lat, h = geodetic(frame.to_ecef(x, y, z))
        y += terrain_h(lon, lat) - h
    return y


def surface(frame: Frame, lon, lat, lift=0.0):
    """Point on the ground (plus `lift` m) at a geodetic position, in `frame`."""
    return frame.to_godot(lon, lat, terrain_h(lon, lat) + lift)


class Tile:
    def __init__(self, x, y):
        self.x, self.y = x, y
        self.id = "%d/%d/%d" % (Z, x, y)
        self.lon0, self.lon1 = tile_lon(x), tile_lon(x + 1)
        self.lat0, self.lat1 = tile_lat(y), tile_lat(y + 1)  # north, south
        self.origin = (tile_lon(x + 0.5), tile_lat(y + 0.5))
        self.frame = Frame(*self.origin)
        geo_corners = [(self.lon0, self.lat0), (self.lon1, self.lat0), (self.lon1, self.lat1), (self.lon0, self.lat1)]
        self.corners = [[round(c[0], 4), round(c[2], 4)] for c in (self.frame.to_godot(lo, la, 0.0)
                                                                   for lo, la in geo_corners)]
        e = max(abs(v) for c in self.corners for v in c)
        half = SAMPLES // 2
        self.spacing = math.ceil(e / (half - 1) * 1e4) / 1e4  # covers the quad + one sample
        self.min = -half * self.spacing
        self.stops, self.routes, self.lamps, self.trees = [], [], [], []
        self.water_areas, self.water_lines = [], []
        self.gltf = Gltf()

    def godot(self, lon, lat, lift=0.0):
        return [round(v, 4) for v in surface(self.frame, lon, lat, lift)]

    def heights(self):
        h = [[ground_y(self.frame, self.min + c * self.spacing, self.min + r * self.spacing)
              for c in range(SAMPLES)] for r in range(SAMPLES)]
        lo, hi = min(min(row) for row in h), max(max(row) for row in h)
        self.offset = round((lo + hi) / 2.0 / STEP) * STEP
        return h

    def terrain_bin(self) -> bytes:
        q = [[round((v - self.offset) / STEP) for v in row] for row in self.heights()]
        res = []
        for r in range(SAMPLES):
            for c in range(SAMPLES):
                w = q[r][c - 1] if c else 0
                n = q[r - 1][c] if r else 0
                nw = q[r - 1][c - 1] if r and c else 0
                res.append((q[r][c] - (w + n - nw)) & 0xFFFF)
        return b"".join(v.to_bytes(2, "little") for v in res)


def road_lons(lon_a, lon_b, n):
    return [lon_a + (lon_b - lon_a) * i / n for i in range(n + 1)]


def add_road(tile: Tile, lons, lat, half_width_m=3.0):
    """A strip along the parallel `lat` through the given longitudes (west to east)."""
    dlat = half_width_m / 110540.0
    pos, idx = [], []
    for lon in lons:
        pos.append(tile.godot(lon, lat + dlat, 0.05))  # north edge
        pos.append(tile.godot(lon, lat - dlat, 0.05))  # south edge
    for i in range(len(lons) - 1):
        a, b, c, d = 2 * i, 2 * i + 1, 2 * i + 2, 2 * i + 3
        idx += [a, c, b, b, c, d]  # counter-clockwise seen from above (+y)
    tile.gltf.add("roads_0_0", (0.0, 0.0, 0.0), [tuple(p) for p in pos], idx,
                  colors=[(1.0, 1.0, 1.0, 0.5)] * len(pos))


def add_building(tile: Tile, lon, lat):
    """Box 10 x 8 m, 3 storeys (9 m eaves), walls and a flat roof, around a geodetic point."""
    cx, _, cz = surface(tile.frame, lon, lat)
    x0, x1, z0, z1 = cx - 5.0, cx + 5.0, cz - 4.0, cz + 4.0
    base = min(ground_y(tile.frame, x, z) for x in (x0, x1) for z in (z0, z1))
    top = base + 9.0
    corners = [(x0, z0), (x1, z0), (x1, z1), (x0, z1)]
    pos, idx = [], []
    for k in range(4):
        (ax, az), (bx, bz) = corners[k], corners[(k + 1) % 4]
        s = len(pos)
        pos += [(ax, base, az), (bx, base, bz), (bx, top, bz), (ax, top, az)]
        idx += [s, s + 2, s + 1, s, s + 3, s + 2]
    s = len(pos)
    pos += [(x, top, z) for x, z in corners]
    idx += [s, s + 2, s + 1, s, s + 3, s + 2]
    uv = (3 * 1000 + (base + 500.0), 9.0)  # facade data: storeys * 1000 + ground + 500, eaves
    tile.gltf.add("buildings_0_0", (0.0, 0.0, 0.0), pos, idx, colors=[(0.8, 0.75, 0.7, 1.0)] * len(pos),
                  uvs=[uv] * len(pos))


# water.bin (format 0.8, docs/formats/tile-v0.md): kinds and flags.
AREA_POND, AREA_RIVER = 1, 2
LINE_RIVER, LINE_STREAM = 0, 1
IN_AREA = 2


def water_bin(areas, lines) -> bytes:
    """areas: (kind, flags, osm_id, [ring of (x, y, z)]); lines: (kind, flags, osm_id, width, points)."""
    out = bytearray(b"OBWT" + struct.pack("<III", 1, len(areas), len(lines)))
    for kind, flags, osm_id, rings in areas:
        out += struct.pack("<BBBBIQ", kind, flags, 1, 0, len(rings), osm_id)
        for ring in rings:
            out += struct.pack("<I", len(ring)) + f32([v for p in ring for v in p])
    for kind, flags, osm_id, width, points in lines:
        out += struct.pack("<BBBBIQf", kind, flags, 1, 0, len(points), osm_id, width) + f32([v for p in points for v in p])
    return bytes(out)


def add_water(west: "Tile", east: "Tile", edge: float, lat: float, m_per_deg_lon: float):
    """Fills tile.water (areas, lines) of both tiles; see the module docstring."""
    dlon = lambda m: m / m_per_deg_lon  # noqa: E731
    dlat = lambda m: m / 110540.0  # noqa: E731
    level = terrain_h(edge, lat - dlat(30.0)) + 0.2  # river surface (ellipsoidal), above the plane there
    north, mid, south = lat - dlat(12.0), lat - dlat(27.0), lat - dlat(42.0)
    pieces = {  # river polygon pieces as geodetic rings, the shared edge densified at `mid`
        west: [(edge - dlon(40.0), north), (edge - dlon(40.0), south), (edge, south), (edge, mid), (edge, north)],
        east: [(edge, north), (edge, mid), (edge, south), (edge + dlon(40.0), south), (edge + dlon(40.0), north)],
    }
    centre = lat - dlat(27.0)
    for tile, ring in pieces.items():
        pts = [tile.frame.to_godot(lo, la, level) for lo, la in ring]
        tile.water_areas.append((AREA_RIVER, 0, 5001, [pts]))
        a, b = (edge - dlon(40.0), edge) if tile is west else (edge, edge + dlon(40.0))
        tile.water_lines.append((LINE_RIVER, IN_AREA, 5002, 30.0,
                                 [tile.frame.to_godot(lo, centre, level) for lo in road_lons(a, b, 4)]))
    # Pond 16 x 10 m with a 4 x 4 m island in the west tile, north-west of the river.
    pond = terrain_h(edge - dlon(30.0), lat + dlat(25.0)) + 0.1
    outer = [(-38.0, 20.0), (-22.0, 20.0), (-22.0, 30.0), (-38.0, 30.0)]
    island = [(-32.0, 23.0), (-28.0, 23.0), (-28.0, 27.0), (-32.0, 27.0)]
    west.water_areas.append((AREA_POND, 0, 5003, [
        [west.frame.to_godot(edge + dlon(x), lat + dlat(z), pond) for x, z in ring] for ring in (outer, island)]))
    # Stream north of the road from 35 m west to 35 m east of the edge, cut at the edge.
    a, b = (edge - dlon(35.0), lat + dlat(8.0)), (edge + dlon(35.0), lat + dlat(16.0))
    cut = (edge, (a[1] + b[1]) / 2.0)
    for tile, pts in ((west, [a, cut]), (east, [cut, b])):
        tile.water_lines.append((LINE_STREAM, 0, 5004, 2.0,
                                 [tile.frame.to_godot(lo, la, terrain_h(lo, la) - 0.3) for lo, la in pts]))


def part(data: bytes) -> tuple:
    stored = zstd_stored(data)
    return stored, {"sha256": hashlib.sha256(stored).hexdigest(), "size": len(stored), "raw_size": len(data)}


def main():
    write_region(TILES / "mini-region", "mini-region", water=False)
    write_region(TILES / "mini-water", "mini-water", water=True)


def write_region(out: Path, region_id: str, water: bool):
    global REF_LON, REF_LAT
    fmt = "0.8" if water else "0.7"
    n = 2 ** Z
    x0 = int((LON + 180.0) / 360.0 * n)
    y0 = int((1.0 - math.log(math.tan(math.radians(LAT)) + 1.0 / math.cos(math.radians(LAT))) / math.pi) / 2.0 * n)
    west, east = Tile(x0, y0), Tile(x0 + 1, y0)
    edge = west.lon1
    REF_LON, REF_LAT = edge, west.origin[1]
    lat = west.origin[1]  # the road follows the centre parallel
    m_per_deg_lon = math.cos(math.radians(lat)) * 111320.0
    road_w = road_lons(west.lon0 + 10.0 / m_per_deg_lon, edge, 12)
    road_e = road_lons(edge, east.lon1 - 10.0 / m_per_deg_lon, 12)
    add_road(west, road_w, lat)
    add_road(east, road_e, lat)
    add_building(east, edge + 30.0 / m_per_deg_lon, lat + 15.0 / 110540.0)
    if water:
        add_water(west, east, edge, lat, m_per_deg_lon)

    lane = 1.5 / 110540.0  # right-hand lane: south of the centre line driving east, north driving west
    stop_w = {"osm_id": 1001, "name": "Testhausen West", "position": west.godot(road_w[3], lat - lane)}
    stop_e = {"osm_id": 1002, "name": "Testhausen Ost", "position": east.godot(road_e[-4], lat + lane)}
    west.stops.append(stop_w)
    east.stops.append(stop_e)
    eastbound = (3001, "Bus T1: Testhausen West => Testhausen Ost")
    westbound = (3002, "Bus T1: Testhausen Ost => Testhausen West")
    pieces = [  # relation, name, piece, tile, longitudes in travel order
        (eastbound, 0, west, road_w), (eastbound, 1, east, road_e),
        (westbound, 0, east, road_e[::-1]), (westbound, 1, west, road_w[::-1]),
    ]
    for (rel, name), k, tile, lons in pieces:
        tile.routes.append({"osm_relation": rel, "ref": "T1", "name": name, "piece": k,
                            "points": [tile.godot(lo, lat) for lo in lons], "lane_offsets": [1.5] * len(lons)})

    # Mast 4 m west of the shared edge, south of the road, head 8 m up over the road edge.
    lamp_lon = edge - 4.0 / m_per_deg_lon
    head = west.godot(lamp_lon, lat - 3.0 / 110540.0, 8.0)
    foot = west.godot(lamp_lon, lat - 4.0 / 110540.0)
    west.lamps.append((*head, 0.0, 0, *foot, 1, 0, 0, 0, 0))
    for tile, (dx, dz, h, kind) in ((west, (-25.0, 25.0, 12.0, 0)), (east, (25.0, -25.0, 18.0, 1))):
        tx, tz = dx, dz
        tile.trees.append((tx, ground_y(tile.frame, tx, tz), tz, h, kind))

    out.mkdir(parents=True, exist_ok=True)
    manifest_tiles = {}
    for tile, forest in ((west, False), (east, True)):
        objects, controllers = make_objects.fixture(tile, tile is west, road_w if tile is west else road_e, lat,
                                                    m_per_deg_lon)
        terrain = tile.terrain_bin()
        gc_spacing = 4.0
        span = (SAMPLES - 1) * tile.spacing
        gc_n = math.ceil(span / gc_spacing - 1e-6) + 1
        gc = bytearray()
        for r in range(gc_n):
            z = min(tile.min + r * gc_spacing, tile.min + span)
            for _ in range(gc_n):
                gc.append(GROUND_PALETTE.index("forest") if forest and z < 0.0 else 0)
        # Surface raster (contract/ground, part surface.bin): 2 m cells, checkerboard of 16 m squares
        # over every palette entry (the last name is unknown to the game: grass).
        sf_n = math.ceil(span / 2.0 - 1e-6)
        sf = bytes((c // 8 + r // 8) % len(SURFACE_PALETTE) for r in range(sf_n) for c in range(sf_n))
        xs = [c[0] for c in tile.corners]
        zs = [c[1] for c in tile.corners]
        meta = {
            "format": "omniabus-tile", "format_version": fmt, "id": tile.id, "name": "Testhausen",
            "frame": "enu-v1", "origin": {"lon": tile.origin[0], "lat": tile.origin[1], "h": 0.0},
            "bounds": {"min_x": min(xs), "max_x": max(xs), "min_z": min(zs), "max_z": max(zs)},
            "corners": tile.corners,
            "terrain": {"encoding": "int16-le-pred2d", "width": SAMPLES, "depth": SAMPLES, "spacing": tile.spacing,
                        "min_x": tile.min, "min_z": tile.min, "offset": tile.offset, "step": STEP},
            "groundcover": {"encoding": "uint8", "width": gc_n, "depth": gc_n, "spacing": gc_spacing,
                            "min_x": tile.min, "min_z": tile.min, "palette": GROUND_PALETTE},
            "surface": {"encoding": "uint8", "width": sf_n, "depth": sf_n, "spacing": 2.0,
                        "min_x": tile.min, "min_z": tile.min, "palette": SURFACE_PALETTE},
            "lamps": {"count": len(tile.lamps), "record_floats": 13},
            "trees": {"count": len(tile.trees)},
            "roads": [{"osm_id": 2001, "highway": "secondary", "name": "Teststraße", "width": 6.0, "lanes": 2,
                       "oneway": False, "bridge": False}],
            "stops": tile.stops, "routes": tile.routes,
            "region_keys": ["at", "at.ooe", "at.ooe.linz"],
            "objects": {"encoding": "omniabus-objects-v1", "count": len(objects), "controllers": len(controllers)},
        }
        data = {
            "tile.json": (json.dumps(meta, indent=1, ensure_ascii=False) + "\n").encode("utf-8"),
            "terrain.bin": terrain,
            "groundcover.bin": bytes(gc),
            "meshes.glb": tile.gltf.dump().encode("utf-8"),
            "surface.bin": sf,
            "trees.bin": f32([v for t in tile.trees for v in t]),
            "objects.bin": make_objects.encode(objects, controllers),
        }
        if tile.lamps:
            data["lamps.bin"] = f32([v for lamp in tile.lamps for v in lamp])
        if tile.water_areas or tile.water_lines:
            meta["water"] = {"encoding": "omniabus-water-v1", "areas": len(tile.water_areas),
                             "lines": len(tile.water_lines)}
            data["tile.json"] = (json.dumps(meta, indent=1, ensure_ascii=False) + "\n").encode("utf-8")
            data["water.bin"] = water_bin(tile.water_areas, tile.water_lines)
        tile_dir = out / str(Z) / str(tile.x) / str(tile.y)
        tile_dir.mkdir(parents=True, exist_ok=True)
        for old in tile_dir.glob("*.zst"):
            old.unlink()
        parts = {}
        for key, raw in data.items():
            stored, entry = part(raw)
            (tile_dir / (key + ".zst")).write_bytes(stored)
            parts[key] = {"file": key + ".zst", **entry}
            if key in ("water.bin", "objects.bin"):
                parts[key]["part_version"] = 1
            if key == "surface.bin":
                parts[key]["part_version"] = 1
        manifest_tiles[tile.id] = {"format_version": fmt, "min_mesher": 1,
                                   "origin": {"lon": tile.origin[0], "lat": tile.origin[1]},
                                   "bounds_lonlat": [tile.lon0, tile.lat1, tile.lon1, tile.lat0], "parts": parts}
    spawn_lon = road_w[1]
    manifest = {
        "format": "omniabus-tile-manifest", "format_version": fmt, "id": region_id, "name": "Testhausen",
        "grid": {"scheme": "web-mercator-xyz", "z": Z}, "frame": "enu-v1",
        "attribution": ["Synthetic test data", "No real map data"],
        "spawn": {"tile": west.id, "position": west.godot(spawn_lon, lat - lane), "heading_deg": -90.0},
        "lines": [
            {"osm_relation": eastbound[0], "ref": "T1", "name": eastbound[1], "stops": [1001, 1002],
             "tiles": [west.id, east.id]},
            {"osm_relation": westbound[0], "ref": "T1", "name": westbound[1], "stops": [1002, 1001],
             "tiles": [east.id, west.id]},
        ],
        "tiles": manifest_tiles,
    }
    (out / "manifest.json").write_text(json.dumps(manifest, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
