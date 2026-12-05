#!/usr/bin/env python3
"""Writes the synthetic test region tests/fixtures/tiles/ground-region: the two tiles of
mini-region (make_mini_region.py, copied unchanged) plus the optional part `ground.bin`
(constrained ground, ADR 0018; docs/formats/tile-v0.md "ground.bin") in the WEST tile only, so
the game's ground mesher, its collision and the seam to a tile without the part are tested.

Deterministic, standard library only. Run make_mini_region.py first, then:
    python3 tests/fixtures/make_ground_region.py

The west tile's arrangement (tile frame, x east, z south; the chunk lines x = 0 and z = 0 cross
the tile, so every face lies in one quadrant):
- road: z = -3 .. 3 m from 10 m inside the west edge to the shared (east) edge, 5 cm above the
  ground like mini-region's road mesh, in four pieces (split at x = 0 and z = 0);
- sidewalk: z = 3 .. 5 m along the road's south side, 12 cm above the road (a kerb), two pieces;
- ground: the rest of each quadrant; ring vertices on a road or sidewalk are pinned to the highest
  decided height there, the others follow the heightfield.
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

SRC = mm.TILES / "mini-region"
OUT = Path(__file__).resolve().parent / "tiles" / "ground-region"
CLASSES = ["ground", "road", "sidewalk", "path", "paved", "paving", "gravel", "sand", "rail", "water", "hole"]
HEIGHTFIELD = -(2 ** 31)
ROAD_LIFT = 0.05
KERB = 0.12


def mm_(v):
    return int(round(v * 1000.0))


def on_edge(a, b, axis, value):
    """The point of segment a-b (x, z) where coordinate `axis` equals `value`."""
    t = (value - a[axis]) / (b[axis] - a[axis])
    return (a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1]))


def area(ring):
    return sum(ring[i][0] * ring[(i + 1) % len(ring)][1] - ring[(i + 1) % len(ring)][0] * ring[i][1]
               for i in range(len(ring)))


def main():
    if not (SRC / "manifest.json").exists():
        sys.exit("run make_mini_region.py first")
    n = 2 ** mm.Z
    x0 = int((mm.LON + 180.0) / 360.0 * n)
    y0 = int((1.0 - math.log(math.tan(math.radians(mm.LAT)) + 1.0 / math.cos(math.radians(mm.LAT))) / math.pi)
             / 2.0 * n)
    west = mm.Tile(x0, y0)
    mm.REF_LON, mm.REF_LAT = west.lon1, west.origin[1]
    nw, ne, se, sw = [tuple(c) for c in west.corners]
    xr = on_edge(sw, nw, 1, 0.0)[0] + 10.0  # the road starts 10 m inside the west edge
    pts = {
        "NW": nw, "NE": ne, "SE": se, "SW": sw,
        "N0": on_edge(nw, ne, 0, 0.0), "S0": on_edge(sw, se, 0, 0.0), "W0": on_edge(sw, nw, 1, 0.0),
        "Em3": on_edge(ne, se, 1, -3.0), "E0": on_edge(ne, se, 1, 0.0), "E3": on_edge(ne, se, 1, 3.0),
        "E5": on_edge(ne, se, 1, 5.0),
        "O": (0.0, 0.0), "Om3": (0.0, -3.0), "O3": (0.0, 3.0), "O5": (0.0, 5.0),
        "Rm3": (xr, -3.0), "R0": (xr, 0.0), "R3": (xr, 3.0), "R5": (xr, 5.0),
    }
    # Vertices sorted by their millimetre (x, z), as the importer writes them.
    keys = sorted(pts, key=lambda k: (mm_(pts[k][0]), mm_(pts[k][1])))
    index = {k: i for i, k in enumerate(keys)}

    def ground_h(k):
        return mm.ground_y(west.frame, *pts[k])

    road = {"Rm3", "Om3", "O", "R0", "Em3", "E0", "E3", "O3", "R3"}
    walk = {"O3", "R3", "E3", "O5", "R5", "E5"}

    def decided(k, cls):
        h = ground_h(k) + ROAD_LIFT
        if cls == "sidewalk":
            # Its inner edge sits on the road's height + kerb; the outer edge on the ground + the same.
            h += KERB
        return mm_(h)

    def pinned(k):
        if k in walk:
            return decided(k, "sidewalk")
        if k in road:
            return decided(k, "road")
        return HEIGHTFIELD

    faces = [
        ("ground", ["NW", "N0", "Om3", "Rm3", "R0", "W0"]),
        ("road", ["Rm3", "Om3", "O", "R0"]),
        ("ground", ["N0", "NE", "Em3", "Om3"]),
        ("road", ["Om3", "Em3", "E0", "O"]),
        ("road", ["O", "E0", "E3", "O3"]),
        ("sidewalk", ["O3", "E3", "E5", "O5"]),
        ("ground", ["O5", "E5", "SE", "S0"]),
        ("road", ["R0", "O", "O3", "R3"]),
        ("sidewalk", ["R3", "O3", "O5", "R5"]),
        ("ground", ["W0", "R0", "R3", "R5", "O5", "S0", "SW"]),
    ]
    records = []
    for cls, ring in faces:
        if area([pts[k] for k in ring]) < 0:  # outer rings: positive x/z shoelace area
            ring = ring[::-1]
        start = min(range(len(ring)), key=lambda i: index[ring[i]])  # start at the smallest index
        ring = ring[start:] + ring[:start]
        if cls == "ground":
            heights = [pinned(k) for k in ring]
        elif cls == "road":
            heights = [decided(k, "road") for k in ring]
        else:
            heights = [decided(k, "sidewalk") for k in ring]
        records.append((index[ring[0]], CLASSES.index(cls), [index[k] for k in ring], heights))
    records.sort(key=lambda r: r[0])
    out = bytearray(b"OBGD")
    out += struct.pack("<III", 1, len(keys), len(records))
    for k in keys:
        out += struct.pack("<ii", mm_(pts[k][0]), mm_(pts[k][1]))
    for _, cls, ring, heights in records:
        out += struct.pack("<BBH", cls, 0, 1)
        out += struct.pack("<I", len(ring))
        out += struct.pack("<%dI" % len(ring), *ring)
        out += struct.pack("<%di" % len(ring), *heights)
    raw = bytes(out)

    if OUT.exists():
        shutil.rmtree(OUT)
    shutil.copytree(SRC, OUT)
    manifest = json.loads((OUT / "manifest.json").read_text(encoding="utf-8"))
    manifest["id"] = "ground-region"
    manifest["name"] = "Testhausen (Boden)"
    tile_dir = OUT / west.id
    entry = manifest["tiles"][west.id]["parts"]
    meta_raw = (tile_dir / "tile.json.zst").read_bytes()
    meta = json.loads(_unstored(meta_raw))
    meta["ground"] = {"encoding": "ground-v1", "classes": CLASSES, "chunk": 256.0, "faces": len(records),
                      "vertices": len(keys)}
    meta_bytes = (json.dumps(meta, indent=1, ensure_ascii=False) + "\n").encode("utf-8")
    for name, data in (("tile.json", meta_bytes), ("ground.bin", raw)):
        stored = zstd_stored(data)
        (tile_dir / (name + ".zst")).write_bytes(stored)
        entry[name] = {**entry.get(name, {}), "file": name + ".zst", "sha256": hashlib.sha256(stored).hexdigest(),
                       "size": len(stored), "raw_size": len(data)}
    entry["ground.bin"]["part_version"] = 1
    (OUT / "manifest.json").write_text(json.dumps(manifest, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")


def _unstored(stored: bytes) -> bytes:
    """The content of a zstd frame made of raw blocks (as zstd_stored writes it)."""
    assert struct.unpack("<I", stored[:4])[0] == 0xFD2FB528 and stored[4] == 0b10100000
    size = struct.unpack("<I", stored[5:9])[0]
    out, off = bytearray(), 9
    while True:
        header = int.from_bytes(stored[off:off + 3], "little")
        off += 3
        length, last = header >> 3, header & 1
        assert (header >> 1) & 3 == 0, "only raw blocks"
        out += stored[off:off + length]
        off += length
        if last:
            break
    assert len(out) == size
    return bytes(out)


if __name__ == "__main__":
    main()
