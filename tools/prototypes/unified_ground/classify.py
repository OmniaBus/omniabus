"""Classify grade-change events and 1 m steps along line 38 by their likely cause."""
import json
import os
from pathlib import Path

import numpy as np

OUT = Path(os.environ.get("UG_OUT", "."))

prof = json.load(open(OUT / "route_profile.json"))
ctx = json.load(open(OUT / "osmctx.json"))


def seg_dist(p, pts):
    pts = np.asarray(pts)
    if len(pts) == 1:
        return float(np.linalg.norm(pts[0] - p))
    a, b = pts[:-1], pts[1:]
    ab = b - a
    t = np.clip(((p - a) * ab).sum(1) / np.maximum((ab * ab).sum(1), 1e-9), 0, 1)
    return float(np.linalg.norm(a + ab * t[:, None] - p, axis=1).min())


summary = {}
for rel, rows in prof.items():
    c = ctx[rel]
    J = np.array(c["junctions"]); JN = np.array(c["joins"])
    a = np.array([r[:6] for r in rows], float)
    s, x, z, y = a[:, 0], a[:, 1], a[:, 2], a[:, 3]
    piece = np.array([r[6] for r in rows])
    seams = s[1:][np.diff(piece) != 0]
    g = (y[5:] - y[:-5]) / 5.0
    dg = np.zeros(len(y)); dg[5:len(g)] = g[5:] - g[:-5]  # centred at index k (window k-5..k, k..k+5)
    dd = np.zeros(len(y)); dd[1:-1] = y[2:] - 2 * y[1:-1] + y[:-2]

    def cause(k):
        p = np.array([x[k], z[k]])
        tags = []
        if len(seams) and np.abs(seams - s[k]).min() < 10:
            tags.append("tile seam")
        for kind, wid, hw, pts in c["special"]:
            if kind == "area":
                continue
            d_end = min(np.linalg.norm(np.asarray(pts[0]) - p), np.linalg.norm(np.asarray(pts[-1]) - p))
            if d_end < 25 or (kind != "bridge" and seg_dist(p, pts) < 8):
                tags.append(f"{kind} end ({hw} w{wid})" if d_end < 25 else f"{kind} ({hw} w{wid})")
            elif kind == "bridge" and seg_dist(p, pts) < 6:
                tags.append(f"on bridge ({hw} w{wid})")
        dj = np.linalg.norm(J - p, axis=1).min()
        if dj < 15:
            tags.append(f"junction {dj:.0f} m")
        if len(JN) and np.linalg.norm(JN - p, axis=1).min() < 8:
            tags.append("way join (cap)")
        return tags or ["profile only (DTM/smoothing)"]

    print(f"== relation {rel}")
    for name, arr, th in (("grade change per 5 m", dg, 0.04), ("1 m step (2nd diff)", dd, 0.03)):
        m = np.abs(arr) > th
        evs, i = [], 0
        while i < len(m):
            if m[i]:
                j = i
                while j + 1 < len(m) and m[j + 1]:
                    j += 1
                evs.append(i + int(np.argmax(np.abs(arr[i:j + 1]))))
                i = j + 1
            else:
                i += 1
        print(f"  {name} > {th * 100:.0f} {'%' if 'grade' in name else 'cm'}: {len(evs)} events")
        cnt = {}
        for k in sorted(evs, key=lambda k: -abs(arr[k])):
            tags = cause(k)
            key = tags[0].split(" (")[0].split(" 1")[0].split(" 2")[0]
            key = "junction" if key.startswith("junction") else key
            cnt[key] = cnt.get(key, 0) + 1
            print(f"    s={s[k]:6.0f} {arr[k] * (100 if 'grade' in name else 100):+6.1f} "
                  f"pos ({x[k]:.0f},{z[k]:.0f}) y {y[k]:.1f}: {'; '.join(tags)}")
        print("   by cause:", cnt)
        summary[(rel, name)] = cnt
