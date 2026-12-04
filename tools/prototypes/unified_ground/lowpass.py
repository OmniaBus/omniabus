"""Quick-win check for ADR 0018: low-pass the felt profile (route_probe.py output) with a
Gaussian and report the remaining grade changes and how far the road would move; plus the
share of each line within 15 m of a drivable junction node (osmctx.py output)."""
import json
import os

import numpy as np
from scipy.ndimage import gaussian_filter1d

OUT = os.environ.get("UG_OUT", ".")
prof = json.load(open(os.path.join(OUT, "route_profile.json")))
ctx = json.load(open(os.path.join(OUT, "osmctx.json")))
for rel, rows in prof.items():
    a = np.array([r[:4] for r in rows], float)
    y = a[:, 3]
    J = np.array(ctx[rel]["junctions"])
    near = np.array([np.linalg.norm(J - p, axis=1).min() for p in a[:, 1:3]]) < 15
    print(f"{rel}: {near.mean() * 100:.0f} % of the route within 15 m of a drivable junction node")
    for sigma in (0, 5, 10, 20):  # m (samples are 1 m apart)
        ys = gaussian_filter1d(y, sigma, mode="nearest") if sigma else y
        g = (ys[5:] - ys[:-5]) / 5
        dg = g[5:] - g[:-5]
        dev = np.abs(ys - y)
        print(f"  sigma {sigma:2d} m: max grade change {np.abs(dg).max() * 100:5.1f} % per 5 m, "
              f"> 2 %: {(np.abs(dg) > 0.02).sum():3d} m, > 4 %: {(np.abs(dg) > 0.04).sum():3d} m, "
              f"height change max {dev.max() * 100:3.0f} cm, p99 {np.percentile(dev, 99) * 100:3.0f} cm")
