#!/usr/bin/env python3
"""Writes the synthetic test tile tests/fixtures/tiles/mini (tile format v0, docs/formats/tile-v0.md).

Tiny and made-up (no real map data), deterministic, standard library only. The meshes are a
text glTF (`meshes.gltf`, buffers as data URI) so the fixture needs no Git LFS.
Regenerate after a tile format change: python3 tests/fixtures/make_mini_tile.py

Deviations from what the importer writes (the game does not depend on them): the meshes are
`meshes.gltf` instead of `meshes.glb` (tile.json names the file), and all meshes form one
chunk `*_0_0` with its node at the tile origin, although the tile spans parts of four 256 m
chunks (the importer translates each chunk node to its own centre).

`terrain.bin` is a standard zstd frame made of raw (stored) blocks, which any zstd decoder
reads; the standard library has no zstd compressor.

Layout (tile frame, Godot axes x = east, y = up, z = -north):
- terrain 128 x 128 m, 4 m spacing, height h(x, z) = 0.05 x - 0.02 z (rises to the east and north),
  int16 centimetres
- ground cover (4 m): "forest" in the north-east quarter, "water" in a 16 m square in the
  south-west, "default" elsewhere
- one north-south road along x = 0 (z from +60 to -60), following the terrain
- one box building east of the road, two stops on it, two routes (both directions)
"""
import base64
import hashlib
import json
import struct
from pathlib import Path

OUT = Path(__file__).resolve().parent / "tiles" / "mini"
SPACING = 4.0
MIN_X = MIN_Z = -64.0
WIDTH = DEPTH = 33  # samples: 128 m / 4 m + 1
STEP = 0.01  # m per int16 unit
OFFSET = 0.0
GROUND_PALETTE = ["default", "forest", "water"]


def height(x: float, z: float) -> float:
    return 0.05 * x - 0.02 * z


def f32(values) -> bytes:
    return struct.pack("<%df" % len(values), *values)


def zstd_stored(data: bytes) -> bytes:
    """A zstd frame (RFC 8878) holding `data` in raw blocks, with the content size."""
    out = bytearray(struct.pack("<I", 0xFD2FB528))
    out.append(0b10100000)  # 4-byte content size, single segment, no checksum, no dictionary
    out += struct.pack("<I", len(data))
    blocks = [data[i:i + 128 * 1024] for i in range(0, len(data), 128 * 1024)] or [b""]
    for k, block in enumerate(blocks):
        header = (len(block) << 3) | (0 << 1) | int(k == len(blocks) - 1)  # type 0 = raw
        out += struct.pack("<I", header)[:3] + block
    return bytes(out)


def terrain_bin() -> bytes:
    """int16 heights (offset + q * step), 2-D predicted (W + N - NW, modulo 2^16), zstd."""
    q = [[round((height(MIN_X + c * SPACING, MIN_Z + r * SPACING) - OFFSET) / STEP) for c in range(WIDTH)]
         for r in range(DEPTH)]  # row 0 = northern edge = smallest z
    res = []
    for r in range(DEPTH):
        for c in range(WIDTH):
            w = q[r][c - 1] if c else 0
            n = q[r - 1][c] if r else 0
            nw = q[r - 1][c - 1] if r and c else 0
            res.append((q[r][c] - (w + n - nw)) & 0xFFFF)
    return zstd_stored(struct.pack("<%dH" % len(res), *res))


def ground_class(x: float, z: float) -> int:
    if x >= 0.0 and z <= 0.0:
        return GROUND_PALETTE.index("forest")
    if -48.0 <= x <= -32.0 and 32.0 <= z <= 48.0:
        return GROUND_PALETTE.index("water")
    return 0


def groundcover_bin() -> bytes:
    return bytes(ground_class(MIN_X + c * SPACING, MIN_Z + r * SPACING) for r in range(DEPTH) for c in range(WIDTH))


class Gltf:
    def __init__(self):
        self.data = bytearray()
        self.views, self.accessors, self.meshes, self.nodes = [], [], [], []

    def _accessor(self, values, kind, components):
        while len(self.data) % 4:
            self.data.append(0)
        offset = len(self.data)
        if kind == "SCALAR":
            self.data += struct.pack("<%dH" % len(values), *values)
            ctype, count = 5123, len(values)
        else:
            flat = [v for item in values for v in item]
            self.data += f32(flat)
            ctype, count = 5126, len(values)
        self.views.append({"buffer": 0, "byteOffset": offset, "byteLength": len(self.data) - offset})
        acc = {"bufferView": len(self.views) - 1, "componentType": ctype, "count": count, "type": kind}
        if kind == "VEC3" and components == "position":
            acc["min"] = [min(v[i] for v in values) for i in range(3)]
            acc["max"] = [max(v[i] for v in values) for i in range(3)]
        self.accessors.append(acc)
        return len(self.accessors) - 1

    def add(self, name, centre, positions, indices, colors=None, uvs=None):
        """positions in the tile frame; stored relative to the node at `centre` (chunk centre)."""
        local = [(p[0] - centre[0], p[1] - centre[1], p[2] - centre[2]) for p in positions]
        normals = [(0.0, 1.0, 0.0)] * len(local)
        attrs = {
            "POSITION": self._accessor(local, "VEC3", "position"),
            "NORMAL": self._accessor(normals, "VEC3", "normal"),
        }
        if colors:
            attrs["COLOR_0"] = self._accessor(colors, "VEC4", "color")
        if uvs:
            attrs["TEXCOORD_0"] = self._accessor(uvs, "VEC2", "uv")
        self.meshes.append({"name": name, "primitives": [{"attributes": attrs,
                            "indices": self._accessor(indices, "SCALAR", None)}]})
        self.nodes.append({"name": name, "mesh": len(self.meshes) - 1, "translation": list(centre)})

    def dump(self) -> str:
        uri = "data:application/octet-stream;base64," + base64.b64encode(bytes(self.data)).decode()
        return json.dumps({
            "asset": {"version": "2.0", "generator": "omniabus make_mini_tile.py"},
            "scene": 0, "scenes": [{"nodes": list(range(len(self.nodes)))}],
            "nodes": self.nodes, "meshes": self.meshes, "accessors": self.accessors,
            "bufferViews": self.views, "buffers": [{"byteLength": len(self.data), "uri": uri}],
        }, indent=1) + "\n"


def grid(x0, x1, z0, z1, step, lift=0.0):
    xs = [x0 + i * step for i in range(int(round((x1 - x0) / step)) + 1)]
    zs = [z0 + i * step for i in range(int(round((z1 - z0) / step)) + 1)]
    pos = [(x, height(x, z) + lift, z) for z in zs for x in xs]
    idx = []
    n = len(xs)
    for j in range(len(zs) - 1):
        for i in range(n - 1):
            a, b, c, d = j * n + i, j * n + i + 1, (j + 1) * n + i, (j + 1) * n + i + 1
            idx += [a, c, b, b, c, d]  # counter-clockwise seen from above (+y)
    return pos, idx


def meshes_gltf() -> str:
    g = Gltf()
    centre = (0.0, 0.0, 0.0)  # the single 256 m chunk
    pos, idx = grid(-3.0, 3.0, -60.0, 60.0, 6.0, lift=0.05)
    g.add("roads_0_0", centre, pos, idx, colors=[(1.0, 1.0, 1.0, 0.5)] * len(pos))
    # Box building 10 x 8 m, 3 storeys (9 m eaves), walls only plus a flat roof.
    x0, x1, z0, z1 = 20.0, 30.0, -4.0, 4.0
    base = height(x0, z1)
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
    g.add("buildings_0_0", centre, pos, idx, colors=[(0.8, 0.75, 0.7, 1.0)] * len(pos), uvs=[uv] * len(pos))
    return g.dump()


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    stops = [
        {"osm_id": 1001, "name": "Testhausen Süd", "position": [0.0, height(0.0, 30.0), 30.0]},
        {"osm_id": 1002, "name": "Testhausen Nord", "position": [0.0, height(0.0, -30.0), -30.0]},
    ]
    north = [[0.0, height(0.0, z), z] for z in range(56, -57, -8)]  # driving north (-z)
    trees = [(40.0, height(40.0, 40.0), 40.0, 12.0, 0), (-40.0, height(-40.0, -40.0), -40.0, 18.0, 1),
             (44.0, height(44.0, -20.0), -20.0, 9.0, 0)]
    lamps = [
        # mast east of the road: head, heading, kind 0, foot (anchor A), unused anchor B
        (3.5, height(3.5, 10.0) + 8.0, 10.0, 3.1416, 0, 4.5, height(4.5, 10.0), 10.0, 1, 0, 0, 0, 0),
        # cable-suspended over the road between a wall (A) and a pole (B)
        (0.0, height(0.0, -10.0) + 7.0, -10.0, 1.5708, 1,
         -8.0, height(-8.0, -10.0) + 7.5, -10.0, 0, 8.0, height(8.0, -10.0) + 7.5, -10.0, 1),
    ]
    tile = {
        "format": "omniabus-tile", "format_version": "0.4",
        "id": "mini-test", "name": "Testhausen",
        "origin": {"lon": 14.0, "lat": 48.0, "orthometric_height": 300.0},
        "frame": "flat-enu-v0",
        "bounds": {"min_x": -64, "max_x": 64, "min_z": -64, "max_z": 64},
        "terrain": {"file": "terrain.bin", "encoding": "int16-le-pred2d-zstd", "width": WIDTH, "depth": DEPTH,
                    "spacing": SPACING, "min_x": MIN_X, "min_z": MIN_Z, "offset": OFFSET, "step": STEP},
        "groundcover": {"file": "groundcover.bin", "encoding": "uint8", "width": WIDTH, "depth": DEPTH,
                        "spacing": SPACING, "min_x": MIN_X, "min_z": MIN_Z, "palette": GROUND_PALETTE},
        "meshes": {"file": "meshes.gltf"},
        "trees": {"file": "trees.bin", "count": len(trees)},
        "lamps": {"file": "lamps.bin", "count": len(lamps), "record_floats": 13},
        "roads": [{"osm_id": 2001, "highway": "secondary", "name": "Teststraße", "width": 6.0,
                   "lanes": 2, "oneway": False, "bridge": False}],
        "stops": stops,
        "routes": [
            {"osm_relation": 3001, "ref": "T1", "name": "Bus T1: Testhausen Süd => Testhausen Nord",
             "points": north, "stops": [0, 1], "lane_offsets": [1.5] * len(north)},
            {"osm_relation": 3002, "ref": "T1", "name": "Bus T1: Testhausen Nord => Testhausen Süd",
             "points": north[::-1], "stops": [1, 0], "lane_offsets": [1.5] * len(north)},
        ],
        "spawn": {"position": [1.5, height(1.5, 40.0), 40.0], "heading_deg": 0.0},
        "attribution": ["Synthetic test data", "No real map data"],
    }
    parts = {
        "terrain": terrain_bin(),
        "groundcover": groundcover_bin(),
        "trees": f32([v for t in trees for v in t]),
        "lamps": f32([v for l in lamps for v in l]),
        "meshes": meshes_gltf().encode("utf-8"),
    }
    for key, data in parts.items():
        (OUT / tile[key]["file"]).write_bytes(data)
        tile[key]["sha256"] = hashlib.sha256(data).hexdigest()
    (OUT / "tile.json").write_text(json.dumps(tile, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
