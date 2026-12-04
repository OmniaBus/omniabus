"""Terrain vs. road/sidewalk surfaces per tile (LOD 0 terrain triangulation, own-tile meshes).

1. Poke-through: terrain grid samples covered by a surface where the terrain is above the
   topmost surface there.
2. Floating edges: open boundary vertices of the surface meshes and their height above the
   terrain (a gap you can see under the slab edge).
3. Sidewalks below a carriageway (overlapping layers, sidewalk under the road).
"""
import json
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from probe_common import TILES, Ground, surface_meshes, lod_sample  # noqa: E402

line_tiles = set()
from probe_common import MAN, OUT  # noqa: E402
for l in MAN["lines"]:
    line_tiles.update(l["tiles"])


def raster(v, f, g):
    """{grid index: topmost surface y} over the grid samples covered by the triangles."""
    tri = v[f]
    xz = tri[:, :, [0, 2]]
    lo = np.floor((xz.min(axis=1) - [g.x0, g.z0]) / g.s).astype(int) + 1
    hi = np.floor((xz.max(axis=1) - [g.x0, g.z0]) / g.s).astype(int)
    top = {}
    span = np.maximum(hi - lo + 1, 0)
    K = 6
    small = (span[:, 0] <= K) & (span[:, 1] <= K)
    oc, orr = np.meshgrid(np.arange(K), np.arange(K))
    oc, orr = oc.ravel(), orr.ravel()

    def bary(idx, cc, rr):
        a, b, c = tri[idx, 0], tri[idx, 1], tri[idx, 2]
        px = g.x0 + cc * g.s
        pz = g.z0 + rr * g.s
        v0x, v0z = b[..., 0] - a[..., 0], b[..., 2] - a[..., 2]
        v1x, v1z = c[..., 0] - a[..., 0], c[..., 2] - a[..., 2]
        v2x, v2z = px - a[..., 0], pz - a[..., 2]
        den = v0x * v1z - v0z * v1x
        ok = np.abs(den) > 1e-12
        den = np.where(ok, den, 1)
        wb = (v2x * v1z - v2z * v1x) / den
        wc = (v0x * v2z - v0z * v2x) / den
        wa = 1 - wb - wc
        ins = ok & (wa >= -1e-9) & (wb >= -1e-9) & (wc >= -1e-9)
        return ins, wa * a[..., 1] + wb * b[..., 1] + wc * c[..., 1]

    idx = np.nonzero(small)[0]
    for ch in range(0, len(idx), 20000):
        ii = idx[ch:ch + 20000]
        cc = lo[ii, 0][:, None] + oc[None]
        rr = lo[ii, 1][:, None] + orr[None]
        valid = (cc <= hi[ii, 0][:, None]) & (rr <= hi[ii, 1][:, None]) & (cc >= 0) & (rr >= 0) & (cc < g.n) & (rr < g.n)
        ins, y = bary(np.broadcast_to(ii[:, None], cc.shape), cc, rr)
        m = valid & ins
        keys = rr[m] * g.n + cc[m]
        ys = y[m]
        order = np.argsort(ys)  # later (higher) wins
        for k, yy in zip(keys[order], ys[order]):
            top[int(k)] = float(yy)
    for i in np.nonzero(~small)[0]:
        cc, rr = np.meshgrid(np.arange(lo[i, 0], hi[i, 0] + 1), np.arange(lo[i, 1], hi[i, 1] + 1))
        cc, rr = cc.ravel(), rr.ravel()
        ok = (cc >= 0) & (rr >= 0) & (cc < g.n) & (rr < g.n)
        cc, rr = cc[ok], rr[ok]
        ins, y = bary(np.full(cc.shape, i), cc, rr)
        for k, yy in zip(rr[ins] * g.n + cc[ins], y[ins]):
            if top.get(int(k), -1e9) < yy:
                top[int(k)] = float(yy)
    return top


def boundary_vertices(f):
    e = np.sort(np.vstack([f[:, [0, 1]], f[:, [1, 2]], f[:, [2, 0]]]), axis=1)
    u, cnt = np.unique(e, axis=0, return_counts=True)
    return np.unique(u[cnt == 1].ravel())


res = {}
spots = []
for key in TILES:
    g = Ground(key)
    m = surface_meshes(key)
    r = {}
    tops = {}
    for kind in ("roads", "sidewalks"):
        if kind in m:
            tops[kind] = raster(*m[kind], g)
    allk = set(tops.get("roads", {})) | set(tops.get("sidewalks", {}))
    keys = np.array(sorted(allk))
    top = np.array([max(tops.get("roads", {}).get(k, -1e9), tops.get("sidewalks", {}).get(k, -1e9)) for k in keys])
    h = g.h.ravel()[keys]
    d = h - top  # > 0: terrain above the topmost surface
    r["covered_samples"] = int(len(keys))
    for th in (0.01, 0.05, 0.10, 0.30):
        r[f"poke>{th}"] = int((d > th).sum())
    rr_, cc_ = np.divmod(keys, g.n)
    xs, zs = g.x0 + cc_ * g.s, g.z0 + rr_ * g.s
    rdk = tops.get("roads", {})
    is_road = np.array([rdk.get(int(k), -1e9) >= t_ for k, t_ in zip(keys, top)])
    gz_, gx_ = np.gradient(g.h, g.s)
    slope = np.hypot(gx_, gz_).ravel()[keys]
    dl0 = lod_sample(g, xs, zs, 3) - top
    pk = (dl0 > 0.05) & (dl0 < 5)
    r["lod0_poke_on_road"] = int((pk & is_road).sum()); r["lod0_poke_on_sidewalk_or_path"] = int((pk & ~is_road).sum())
    for lo_, hi_ in ((0, .05), (.05, .15), (.15, 9)):
        sel = (slope >= lo_) & (slope < hi_)
        r[f"slope{lo_}-{hi_}_samples"] = int(sel.sum()); r[f"slope{lo_}-{hi_}_lod0poke"] = int((sel & pk).sum())
    for lod, st in ((0, 3), (1, 10)):
        dl = lod_sample(g, xs, zs, st) - top
        for th in (0.05, 0.30):
            r[f"lod{lod}_poke>{th}"] = int(((dl > th) & (dl < 5)).sum())
    r["float>1m(bridge?)"] = int((d < -1.0).sum())
    for kk in keys[d > 0.05][:: max(1, int((d > 0.05).sum() // 5))][:5]:
        rr, cc = divmod(int(kk), g.n)
        spots.append((key, round(g.x0 + cc * g.s, 1), round(g.z0 + rr * g.s, 1), round(float(g.h[rr, cc] - top[keys == kk][0]), 2)))
    # sidewalks under the carriageway
    rd, sw = tops.get("roads", {}), tops.get("sidewalks", {})
    both = [k for k in sw if k in rd]
    under = [rd[k] - sw[k] for k in both]
    r["sidewalk_under_road>5cm"] = int(sum(1 for u in under if u > 0.05))
    # floating edges
    for kind in ("roads", "sidewalks"):
        if kind not in m:
            continue
        v, f = m[kind]
        bv = boundary_vertices(f)
        gap = v[bv, 1] - g.sample(v[bv, 0], v[bv, 2])
        r[f"{kind}_edge_vertices"] = int(len(bv))
        r[f"{kind}_edge_gap_p50"] = round(float(np.percentile(gap, 50)), 3)
        r[f"{kind}_edge_gap_p90"] = round(float(np.percentile(gap, 90)), 3)
        r[f"{kind}_edge_gap>0.2"] = int((gap > 0.2).sum())
        r[f"{kind}_edge_gap>0.5"] = int(((gap > 0.5) & (gap < 3)).sum())
        r[f"{kind}_edge_below_terrain>0.02"] = int((gap < -0.02).sum())
    res[key] = r
    print(key, "*" if key in line_tiles else " ", r, flush=True)

tot = {}
for k, r in res.items():
    for a, b in r.items():
        if isinstance(b, int):
            tot[a] = tot.get(a, 0) + b
print("TOTAL", tot)
json.dump({"tiles": res, "spots": spots}, open(OUT / "surface_probe.json", "w"))
