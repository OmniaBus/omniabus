"""Shared loading for the unified-ground probes (ADR 0018) on a 0.7 region.

Environment: UG_REGION = region dir (manifest.json), UG_RAW = the same tree with every part
decompressed (`<z>/<x>/<y>/<part>` without .zst, see README), UG_IMPORTER_SRC = importer `src`
(only its pure-Python geo/grid helpers are used), UG_OUT = output dir for the JSON results.
"""
import json
import os
import sys
from functools import lru_cache
from pathlib import Path

import numpy as np
import trimesh

sys.path.insert(0, os.environ["UG_IMPORTER_SRC"])
import types  # noqa: E402
sys.modules.setdefault("zstandard", types.ModuleType("zstandard"))
from omniabus_importer.grid import TileId, apply, godot_transform  # noqa: E402

REG = Path(os.environ["UG_RAW"])
MAN = json.load(open(Path(os.environ["UG_REGION"]) / "manifest.json"))
OUT = Path(os.environ.get("UG_OUT", "."))
TILES = sorted(MAN["tiles"])


@lru_cache(None)
def tile_json(key):
    return json.load(open(REG / key / "tile.json"))


@lru_cache(None)
def frame(key):
    return TileId.parse(key).frame()


def xform(src, dst):
    return godot_transform(frame(src), frame(dst))


class Ground:
    """Heightfield of one tile, sampled like the game's render mesh (two triangles per cell,
    diagonal from (r, c+1) to (r+1, c))."""

    def __init__(self, key):
        t = tile_json(key)["terrain"]
        blob = open(REG / key / "terrain.bin", "rb").read()
        r = np.frombuffer(blob, "<i2").reshape(t["depth"], t["width"]).astype(np.int64)
        q = (np.cumsum(np.cumsum(r, axis=0), axis=1) % 65536).astype(np.uint16).view(np.int16)
        self.h = t["offset"] + q.astype(np.float64) * t["step"]
        self.s, self.x0, self.z0 = t["spacing"], t["min_x"], t["min_z"]
        self.n = t["width"]

    def sample(self, x, z):
        fx = (np.asarray(x, float) - self.x0) / self.s
        fz = (np.asarray(z, float) - self.z0) / self.s
        c = np.clip(np.floor(fx).astype(int), 0, self.n - 2)
        r = np.clip(np.floor(fz).astype(int), 0, self.n - 2)
        tx = np.clip(fx - c, 0, 1)
        tz = np.clip(fz - r, 0, 1)
        h = self.h
        a, b, cc, d = h[r, c], h[r, c + 1], h[r + 1, c], h[r + 1, c + 1]
        upper = tx + tz <= 1.0  # triangle a, b, c
        y_up = a + (b - a) * tx + (cc - a) * tz
        y_lo = d + (cc - d) * (1 - tx) + (b - d) * (1 - tz)
        return np.where(upper, y_up, y_lo)


@lru_cache(None)
def surface_meshes(key):
    """{kind: (verts (n,3), faces (m,3))} for roads / sidewalks / markings of one tile, own frame."""
    s = trimesh.load(REG / key / "meshes.glb")
    out = {}
    for node in s.graph.nodes_geometry:
        tf, gname = s.graph[node]
        kind = gname.split("_")[0]
        if kind not in ("roads", "sidewalks", "markings", "kerbs"):
            continue
        g = s.geometry[gname]
        v = trimesh.transformations.transform_points(g.vertices, tf)
        out.setdefault(kind, []).append((v, np.asarray(g.faces)))
    res = {}
    for kind, parts in out.items():
        vs, fs, off = [], [], 0
        for v, f in parts:
            vs.append(v)
            fs.append(f + off)
            off += len(v)
        res[kind] = (np.vstack(vs), np.vstack(fs))
    return res


def neighbours(key):
    z, x, y = map(int, key.split("/"))
    return [f"{z}/{x + dx}/{y + dy}" for dx in (-1, 0, 1) for dy in (-1, 0, 1) if f"{z}/{x + dx}/{y + dy}" in MAN["tiles"]]


class TriIndex:
    """2-D (x, z) bucket index over triangles; query returns all surface heights above a point."""

    def __init__(self, verts, faces, cell=4.0):
        self.v, self.f, self.cell = verts, faces, cell
        tri = verts[faces]
        lo = np.floor(tri[:, :, [0, 2]].min(axis=1) / cell).astype(int)
        hi = np.floor(tri[:, :, [0, 2]].max(axis=1) / cell).astype(int)
        self.b = {}
        for i in range(len(faces)):
            for cx in range(lo[i, 0], hi[i, 0] + 1):
                for cz in range(lo[i, 1], hi[i, 1] + 1):
                    self.b.setdefault((cx, cz), []).append(i)

    def heights(self, x, z):
        ids = self.b.get((int(np.floor(x / self.cell)), int(np.floor(z / self.cell))))
        if not ids:
            return np.zeros(0)
        t = self.v[self.f[ids]]
        a, b, c = t[:, 0], t[:, 1], t[:, 2]
        v0 = b[:, [0, 2]] - a[:, [0, 2]]
        v1 = c[:, [0, 2]] - a[:, [0, 2]]
        v2 = np.array([x, z]) - a[:, [0, 2]]
        den = v0[:, 0] * v1[:, 1] - v0[:, 1] * v1[:, 0]
        ok = np.abs(den) > 1e-12
        den = np.where(ok, den, 1.0)
        wb = (v2[:, 0] * v1[:, 1] - v2[:, 1] * v1[:, 0]) / den
        wc = (v0[:, 0] * v2[:, 1] - v0[:, 1] * v2[:, 0]) / den
        wa = 1 - wb - wc
        inside = ok & (wa >= -1e-6) & (wb >= -1e-6) & (wc >= -1e-6)
        return (wa * a[:, 1] + wb * b[:, 1] + wc * c[:, 1])[inside]


def gathered(key, kinds=("roads", "sidewalks")):
    """Surface meshes of the tile and its neighbours, in the tile's frame."""
    vs, fs, off = [], [], 0
    for nb in neighbours(key):
        m = surface_meshes(nb)
        for k in kinds:
            if k not in m:
                continue
            v, f = m[k]
            if nb != key:
                v = apply(xform(nb, key), v)
            vs.append(v)
            fs.append(f + off)
            off += len(v)
    return np.vstack(vs), np.vstack(fs)


LOD_SPACING = (4.0, 16.0, 64.0)  # m, MeshParams::lod_spacing in src/terrain/terrain_mesher.h
CHUNK_SIZE = 256.0  # m, MeshParams::chunk_size


def samples_for(metres, g):
    """terrain_mesher.cpp samples_for(): metres as a whole number of samples (>= 1)."""
    return int(min(max(round(metres / g.s), 1), g.n))


def lod_sample(g, x, z, lod):
    """Height of the game's terrain render mesh at `lod` (0..2): per chunk of
    samples_for(256 m) samples, vertex lines every samples_for(lod spacing) samples plus the
    chunk end, two triangles per cell with the (r, c+1)-(r+1, c) diagonal."""
    step = samples_for(LOD_SPACING[lod], g)
    chunk = samples_for(CHUNK_SIZE, g)
    def axis(f):
        f = np.clip(f, 0, g.n - 1 - 1e-9)
        i0 = np.minimum((np.floor(f) // chunk) * chunk, g.n - 1 - 1).astype(int)
        i1 = np.minimum(i0 + chunk, g.n - 1)
        lo = i0 + ((np.floor(f) - i0) // step) * step
        lo = np.minimum(lo, i1).astype(int)
        hi = np.minimum(lo + step, i1).astype(int)
        lo = np.where(hi == lo, lo - step, lo)
        t = (f - lo) / (hi - lo)
        return lo, hi, t
    fx = (np.asarray(x, float) - g.x0) / g.s
    fz = (np.asarray(z, float) - g.z0) / g.s
    c0, c1, tx = axis(fx)
    r0, r1, tz = axis(fz)
    h = g.h
    a, b, cc, d = h[r0, c0], h[r0, c1], h[r1, c0], h[r1, c1]
    upper = tx + tz <= 1.0
    return np.where(upper, a + (b - a) * tx + (cc - a) * tz, d + (cc - d) * (1 - tx) + (b - d) * (1 - tz))


@lru_cache(None)
def tri_index(key):
    """TriIndex over the road and sidewalk surfaces of the tile and its neighbours (cached)."""
    return TriIndex(*gathered(key))
