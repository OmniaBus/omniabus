#!/usr/bin/env python3
"""Writes the synthetic test region tests/fixtures/tiles/rail-region: the two tiles of
mini-region (make_mini_region.py, copied unchanged) plus the optional part `rail.bin`
(docs/formats/tile-v0.md, "rail.bin") in each, so the game's rail loader, mesher and tile seams
are tested on real geodesy with made-up tracks.

Deterministic, standard library only. Run make_mini_region.py first, then:
    python3 tests/fixtures/make_rail_region.py

Content, in metres east (de) / north (dn) of the middle of the shared tile edge (W = west tile,
E = east tile; the road runs east-west along dn = 0, 6 m wide):
- tram: embedded track (bed 1, 900 mm) along the road at dn = +1.5 through both tiles, cut at the
  shared edge; a trolley wire on span poles north of the road and a wall anchor on E's building
- rail: a ballasted, electrified standard-gauge line from (-60, -40) to (40, 40): crosses the
  road in W on a level crossing (half barriers, lights; a short bed-1 piece there, like the
  importer writes it) and the shared edge at dn = +8; catenary on masts 3 m to its right, wires
  split at the supports (the span across the edge belongs to W)
- a wooden-sleepered siding branching off the line in E at a switch
- a grass track (bed 2, 900 mm) south of the road in W with a trolley wire on masts
"""
import hashlib
import json
import math
import shutil
import struct
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import make_mini_region as mm  # noqa: E402
from make_mini_tile import zstd_stored  # noqa: E402

SRC = mm.OUT
OUT = Path(__file__).resolve().parent / "tiles" / "rail-region"

# Track kinds, beds, flags (contract: docs/formats/tile-v0.md)
RAIL, TRAM = 0, 2
BALLAST, EMBEDDED, GRASS = 0, 1, 2
ELECTRIFIED, SERVICE, WOODEN = 1, 8, 16
MAST, SPAN_POLE, WALL_ANCHOR = 0, 1, 2
CONTACT_WIRE, CATENARY = 0, 1


class Geo:
    """Metres east/north of the reference point <-> lon/lat (small area, planar)."""

    def __init__(self, lon, lat):
        self.lon, self.lat = lon, lat
        self.mx = math.cos(math.radians(lat)) * 111320.0
        self.my = 110540.0

    def ll(self, de, dn):
        return self.lon + de / self.mx, self.lat + dn / self.my


class Part:
    def __init__(self):
        self.tracks, self.switches, self.crossings, self.supports, self.wires = [], [], [], [], []

    def encode(self) -> bytes:
        out = bytearray(b"OBRL")
        out += struct.pack("<6I", 1, len(self.tracks), len(self.switches), len(self.crossings),
                           len(self.supports), len(self.wires))
        for kind, bed, flags, gauge, osm, road, start, pts in self.tracks:
            out += struct.pack("<BBBBHHIQQf", kind, bed, flags, 0, gauge, 0, len(pts), osm, road, start)
            out += b"".join(struct.pack("<3f", *p) for p in pts)
        for kind, flags, gauge, osm, pos, heading in self.switches:
            out += struct.pack("<BBHIQ3ff", kind, flags, gauge, 0, osm, *pos, heading)
        for kind, flags, gauge, osm, pos, th, rh, width in self.crossings:
            out += struct.pack("<BBHIQ3fffff", kind, flags, gauge, 0, osm, *pos, th, rh, width, 0.0)
        for kind, flags, osm, foot, height, attach in self.supports:
            out += struct.pack("<BBHQ3ff3f", kind, flags, 0, osm, *foot, height, *attach)
        for kind, flags, osm, sys_h, pts in self.wires:
            out += struct.pack("<BBHIQff", kind, flags, 0, len(pts), osm, sys_h, 0.0)
            out += b"".join(struct.pack("<3f", *p) for p in pts)
        return bytes(out)


def heading(dx, dn):
    """Heading (rad about +y, 0 = north) of a direction given in metres east/north."""
    # Godot direction (x, z) = (dx, -dn); heading h has direction (-sin h, -cos h).
    return math.atan2(-dx, dn)


def densify(pts, step):
    """Points (de, dn, lift) every <= `step` m along a polyline."""
    out = [pts[0]]
    for a, b in zip(pts, pts[1:]):
        n = max(1, math.ceil(math.dist(a[:2], b[:2]) / step))
        out += [tuple(a[k] + (b[k] - a[k]) * i / n for k in range(3)) for i in range(1, n + 1)]
    return out


def split_at_edge(pts):
    """Splits a polyline at de = 0 (the shared edge): (west part, east part), the cut point in both."""
    for i, (a, b) in enumerate(zip(pts, pts[1:])):
        if (a[0] < 0.0) != (b[0] < 0.0):
            t = -a[0] / (b[0] - a[0])
            cut = (0.0, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t)
            west, east = pts[:i + 1] + [cut], [cut] + pts[i + 1:]
            return (west, east) if a[0] < 0.0 else (east, west)
    return (pts, []) if pts[0][0] < 0.0 else ([], pts)


def main():
    if not (SRC / "manifest.json").exists():
        sys.exit("run make_mini_region.py first")
    n = 2 ** mm.Z
    x0 = int((mm.LON + 180.0) / 360.0 * n)
    y0 = int((1.0 - math.log(math.tan(math.radians(mm.LAT)) + 1.0 / math.cos(math.radians(mm.LAT))) / math.pi)
             / 2.0 * n)
    west, east = mm.Tile(x0, y0), mm.Tile(x0 + 1, y0)
    mm.REF_LON, mm.REF_LAT = west.lon1, west.origin[1]
    geo = Geo(mm.REF_LON, mm.REF_LAT)
    parts = {west.id: Part(), east.id: Part()}
    tiles = {west.id: west, east.id: east}

    def owner(de):
        return west.id if de < 0.0 else east.id

    def pt(tile_id, de, dn, lift):
        lon, lat = geo.ll(de, dn)
        return tuple(round(v, 4) for v in mm.surface(tiles[tile_id].frame, lon, lat, lift))

    def add_track(kind, bed, flags, gauge, osm, road, start, pts):
        """Adds a way piece (de, dn, lift points) to the tile(s) it lies in, cut at the shared edge.
        `start` = chainage of its first point (3D length along the way, as the importer writes it);
        returns the chainage of its last point."""
        w, e = split_at_edge(pts)
        chainage = start
        for piece in ((w, e) if pts[0][0] < 0.0 else (e, w)):
            if len(piece) < 2:
                continue
            tile_id = west.id if piece is w else east.id
            points = [pt(tile_id, *p) for p in piece]
            parts[tile_id].tracks.append((kind, bed, flags, gauge, osm, road, chainage, points))
            chainage += sum(math.dist(a, b) for a, b in zip(points, points[1:]))
        return chainage

    # Tram: embedded along the road, west to east, rail top = road surface (+0.05 like the road mesh).
    tram = densify([(-91.0, 1.5, 0.05), (91.0, 1.5, 0.05)], 2.0)
    add_track(TRAM, EMBEDDED, ELECTRIFIED, 900, 7001, 2001, 0.0, tram)
    # Trolley wire 5.8 m above the road, supports every 30 m: span poles 4 m north of the track,
    # a wall anchor on E's building (south wall at dn = 11).
    tram_supports = [(-85.0, SPAN_POLE), (-55.0, SPAN_POLE), (-25.0, SPAN_POLE), (5.0, SPAN_POLE),
                     (30.0, WALL_ANCHOR), (60.0, SPAN_POLE), (88.0, SPAN_POLE)]
    add_wires(parts, pt, owner, 7001, CONTACT_WIRE, 0.0, tram_supports,
              lambda de, i: (de, 1.5 + (0.2 if i % 2 else -0.2), 0.05 + 5.8),
              lambda de, kind: ((de, 11.0, 0.0), 6.5) if kind == WALL_ANCHOR else ((de, 5.5, 0.0), 7.5),
              free_ends=((-91.0, 1.5), (91.0, 1.5)))

    # Rail line: lift 0.65 (terrain = formation) except near the level crossing at dn = 0.
    a, b = (-60.0, -40.0), (40.0, 40.0)
    line_len = math.dist(a, b)
    ux, uy = (b[0] - a[0]) / line_len, (b[1] - a[1]) / line_len
    s_cross = 40.0 / uy  # chainage where dn = 0

    def rail_pt(s):  # flush with the road on the crossing, ramps up to the ballast level
        lift = 0.05 + 0.6 * min(1.0, max(0.0, abs(s - s_cross) - 4.0) / 11.0)
        return (a[0] + ux * s, a[1] + uy * s, lift)

    def rail_piece(s_a, s_b):
        k = max(1, math.ceil((s_b - s_a) / 2.0))
        return [rail_pt(s_a + (s_b - s_a) * i / k) for i in range(k + 1)]

    way_m = 0.0  # the way is split where its bed changes; each piece continues the chainage
    for s_a, s_b, bed in ((0.0, s_cross - 4.0, BALLAST), (s_cross - 4.0, s_cross + 4.0, EMBEDDED),
                          (s_cross + 4.0, line_len, BALLAST)):
        way_m = add_track(RAIL, bed, ELECTRIFIED, 1435, 8001, 2001 if bed == EMBEDDED else 0, way_m,
                          rail_piece(s_a, s_b))
    cx, cy, _ = rail_pt(s_cross)
    parts[owner(cx)].crossings.append((0, 2 | 4 | 8, 1435, 8101, pt(owner(cx), cx, cy, 0.05),
                                       heading(ux, uy), heading(1.0, 0.0), 6.0))
    # Catenary: masts 3 m right of the line every 40 m (one span crosses the shared edge).
    rx, ry = uy, -ux  # right of the direction of travel
    rail_supports = [(s, MAST) for s in (5.0, 45.0, 85.0, 125.0)]
    add_wires(parts, pt, owner, 8001, CATENARY, 1.4, rail_supports,
              lambda s, i: (a[0] + ux * s + rx * (0.3 if i % 2 else -0.3), a[1] + uy * s + ry * (0.3 if i % 2 else -0.3),
                            rail_pt(s)[2] + 5.5),
              lambda s, kind: ((a[0] + ux * s + rx * 3.0, a[1] + uy * s + ry * 3.0, 0.0), 7.5))

    # Siding off the line in E: a switch at chainage 95, diverging 3.5 m to the left over 25 m.
    s_sw = 95.0
    sx, sy, slift = rail_pt(s_sw)
    lx, ly = -rx, -ry
    siding = [(sx, sy, slift)]
    for i in range(1, 21):
        t = i * 2.0
        off = 3.5 * (0.5 - 0.5 * math.cos(math.pi * min(t, 25.0) / 25.0))
        siding.append((sx + ux * t + lx * off, sy + uy * t + ly * off, slift))
    add_track(RAIL, BALLAST, SERVICE | WOODEN, 1435, 8002, 0, 0.0, siding)
    parts[owner(sx)].switches.append((0, 2, 1435, 8201, pt(owner(sx), sx, sy, slift), heading(ux, uy)))

    # Grass track south of the road in W, trolley wire on masts 2.5 m south of it.
    grass = densify([(-95.0, -20.0, 0.05), (-20.0, -20.0, 0.05)], 3.0)
    add_track(TRAM, GRASS, ELECTRIFIED | WOODEN, 900, 7002, 0, 12.0, grass)
    add_wires(parts, pt, owner, 7002, CONTACT_WIRE, 0.0, [(-90.0, MAST), (-60.0, MAST), (-30.0, MAST)],
              lambda de, i: (de, -20.0 + (0.2 if i % 2 else -0.2), 0.05 + 5.6),
              lambda de, kind: ((de, -22.5, 0.0), 6.5), free_ends=((-95.0, -20.0), (-20.0, -20.0)))

    if OUT.exists():
        shutil.rmtree(OUT)
    shutil.copytree(SRC, OUT)
    manifest = json.loads((OUT / "manifest.json").read_text(encoding="utf-8"))
    manifest["id"] = "rail-region"
    manifest["name"] = "Testhausen (Bahn)"
    for tile_id, part in parts.items():
        raw = part.encode()
        stored = zstd_stored(raw)
        (OUT / tile_id / "rail.bin.zst").write_bytes(stored)
        manifest["tiles"][tile_id]["parts"]["rail.bin"] = {
            "file": "rail.bin.zst", "sha256": hashlib.sha256(stored).hexdigest(), "size": len(stored),
            "raw_size": len(raw), "part_version": 1}
    (OUT / "manifest.json").write_text(json.dumps(manifest, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")


def add_wires(parts, pt, owner, osm, kind, sys_h, supports, contact, foot, free_ends=None):
    """Supports (owned by their foot's tile) and the wire split at them: the span from support i
    to i + 1 lies in the tile owning support i. `contact(key, i)` -> (de, dn, lift) of the wire,
    `foot(key, kind)` -> ((de, dn, lift), height); `free_ends` = unsupported wire ends (de, dn)."""
    chain, chain_owner = [], []
    for i, (key, k) in enumerate(supports):
        (fd, fn, fl), height = foot(key, k)
        tile_id = owner(fd)
        c = contact(key, i)
        parts[tile_id].supports.append((k, 0, 0, pt(tile_id, fd, fn, fl), height, pt(tile_id, *c)))
        chain.append(c)
        chain_owner.append(tile_id)
    if free_ends:
        lift = chain[0][2]
        chain = [(*free_ends[0], lift)] + chain + [(*free_ends[1], lift)]
        chain_owner = [owner(free_ends[0][0])] + chain_owner + [owner(free_ends[1][0])]
    # Consecutive spans with the same owner form one wire record in that tile.
    run_tile, run = None, None
    for i in range(len(chain) - 1):
        tile_id = chain_owner[i]
        if run_tile != tile_id:
            run_tile, run = tile_id, [pt(tile_id, *chain[i])]
            parts[tile_id].wires.append((kind, 0, osm, sys_h, run))
        run.append(pt(tile_id, *chain[i + 1]))


if __name__ == "__main__":
    main()
