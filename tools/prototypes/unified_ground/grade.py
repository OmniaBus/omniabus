"""Grade changes per 5 m along the felt profile (route_probe.py output)."""
import json, os, numpy as np
OUT = os.environ.get("UG_OUT", ".")
d = json.load(open(os.path.join(OUT, "route_profile.json")))
res = {}
for rel, rows in d.items():
    a = np.array([r[:6] for r in rows], float); s, y = a[:, 0], a[:, 3]
    piece = np.array([r[6] for r in rows])
    g = (y[5:] - y[:-5]) / 5.0           # grade over 5 m starting at s
    dg = g[5:] - g[:-5]                   # change between consecutive 5 m windows (centre at s+5)
    sc = s[5:len(dg) + 5]
    dd = y[2:] - 2 * y[1:-1] + y[:-2]     # 1 m second difference (m)
    print(f"== {rel}: {s[-1]:.0f} m, grade range {g.min()*100:.1f}..{g.max()*100:.1f} %, total climb {np.clip(np.diff(y),0,None).sum():.1f} m")
    for th in (0.02, 0.04, 0.06, 0.10):
        m = np.abs(dg) > th
        # count events = runs of consecutive samples
        ev = np.sum(m[1:] & ~m[:-1]) + int(m[0])
        print(f"  |Δgrade per 5 m| > {th*100:.0f} %: {m.sum()} m of route ({m.mean()*100:.1f} %), {ev} events")
    print(f"  1 m second difference: p50 {np.percentile(abs(dd),50)*100:.1f} cm, p99 {np.percentile(abs(dd),99)*100:.1f} cm, max {abs(dd).max()*100:.1f} cm; >3 cm: {(abs(dd)>0.03).sum()}")
    # events list with peak
    m = np.abs(dg) > 0.04
    evs = []
    i = 0
    while i < len(m):
        if m[i]:
            j = i
            while j + 1 < len(m) and m[j + 1]: j += 1
            k = i + np.argmax(np.abs(dg[i:j + 1]))
            evs.append((float(sc[k]), float(dg[k]), float(g[k]), float(g[k + 5]), int(piece[k + 5])))
            i = j + 1
        else:
            i += 1
    res[rel] = evs
    evs.sort(key=lambda e: -abs(e[1]))
    for e in evs[:15]:
        print(f"   s={e[0]:7.0f} Δg={e[1]*100:+6.1f} %  ({e[2]*100:+.1f} -> {e[3]*100:+.1f} %) piece {e[4]}")
json.dump(res, open(os.path.join(OUT, "events.json"), "w"))
