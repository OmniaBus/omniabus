"""Longitudinal profile felt along line 38: road surface under the bus lane, 1 m steps."""
import json
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from probe_common import MAN, OUT, Ground, TriIndex, apply, gathered, tile_json, xform  # noqa: E402

STEP = 1.0
out = {}
for line in MAN["lines"]:
    rel = line["osm_relation"]
    anchor = line["tiles"][0]
    rows = []  # s, x, z (anchor frame), road y (anchor), terrain y, poke, tile, piece, hit
    s0 = 0.0
    for piece, key in enumerate(line["tiles"]):
        t = tile_json(key)
        r = next(r for r in t["routes"] if r["osm_relation"] == rel and r["piece"] == piece)
        p = np.array(r["points"])
        lo = np.array(r["lane_offsets"])
        g = Ground(key)
        v, f = gathered(key)
        idx = TriIndex(v, f)
        to_a = xform(key, anchor)
        seg = np.diff(p[:, [0, 2]], axis=0)
        segl = np.linalg.norm(seg, axis=1)
        cum = np.concatenate([[0], np.cumsum(segl)])
        ss = np.arange(np.ceil(s0 / STEP) * STEP - s0, cum[-1], STEP)
        prev = None
        for sl in ss:
            i = min(np.searchsorted(cum, sl, side="right") - 1, len(seg) - 1)
            u = (sl - cum[i]) / max(segl[i], 1e-9)
            xz = p[i, [0, 2]] + seg[i] * u
            d = seg[i] / max(segl[i], 1e-9)
            right = np.array([-d[1], d[0]])
            off = lo[i] + (lo[i + 1] - lo[i]) * u
            xz = xz + right * off
            ty = float(g.sample(xz[0], xz[1]))
            ry_route = p[i, 1] + (p[i + 1, 1] - p[i, 1]) * u
            hs = idx.heights(xz[0], xz[1])
            ref = prev if prev is not None else ry_route
            hit = False
            if len(hs):
                near = hs[np.abs(hs - ref) < 1.5]
                if len(near):  # wheel rays hit the topmost surface (decks far above are skipped)
                    y, hit = float(near.max()), True
            if not hit:
                y = ty + 0.10  # no road mesh: drive on terrain (+ lift for comparability)
            poke = ty - y
            felt = max(y, ty) if -0.5 < poke < 0.5 else y
            prev = y
            pa = apply(to_a, np.array([xz[0], felt, xz[1]]))
            rows.append((s0 + sl, pa[0], pa[2], pa[1], ty, poke, piece, hit, y))
        s0 += cum[-1]
    out[rel] = rows
    a = np.array([r[:6] for r in rows], float)
    print(rel, "length", round(s0), "m, samples", len(rows), "no-road-hit", sum(1 for r in rows if not r[7]),
          "terrain above road (>2 cm)", int((a[:, 5] > 0.02).sum()))
json.dump({str(k): v for k, v in out.items()}, open(OUT / "route_profile.json", "w"),
          default=lambda o: o.item() if hasattr(o, "item") else bool(o))
