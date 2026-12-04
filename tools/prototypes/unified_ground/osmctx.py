"""OSM context near the manifest lines: drivable junction nodes, way ends, bridges, tunnels
(in each line's anchor frame). Usage: osmctx.py <extract.osm.pbf>"""
import json, os, sys, numpy as np, osmium
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from probe_common import MAN, OUT, frame
from omniabus_importer.road_profile import road_profile
W, S, E, N = 14.25, 48.28, 14.33, 48.34
uses, ends, special = {}, set(), []
loc = {}
for o in osmium.FileProcessor(sys.argv[1], osmium.osm.NODE | osmium.osm.WAY).with_locations():
    if not o.is_way(): continue
    t = o.tags
    if "highway" not in t: continue
    nodes = [(n.ref, n.lon, n.lat) for n in o.nodes if n.location.valid()]
    if not nodes or not any(W < lo < E and S < la < N for _, lo, la in nodes): continue
    drv = road_profile(t) is not None
    kind = None
    if t.get("bridge") not in (None, "no"): kind = "bridge"
    if t.get("tunnel") in ("yes", "building_passage"): kind = "tunnel:" + t.get("tunnel")
    if t.get("area") == "yes": kind = "area"
    if kind: special.append((kind, o.id, t.get("highway"), [(lo, la) for _, lo, la in nodes]))
    if not drv or kind in ("area",) or (kind or "").startswith("tunnel"): continue
    for i, (nid, lo, la) in enumerate(nodes):
        uses[nid] = uses.get(nid, 0) + (1 if i in (0, len(nodes) - 1) else 2)
        loc[nid] = (lo, la)
    ends.add(nodes[0][0]); ends.add(nodes[-1][0])
junc = [loc[n] for n, u in uses.items() if u >= 3]
joins = [loc[n] for n in ends if uses[n] == 2]
out = {}
for line in MAN["lines"]:
    f = frame(line["tiles"][0])
    tg = lambda ll: f.to_godot(np.array([p[0] for p in ll]), np.array([p[1] for p in ll]), 300.0)
    out[line["osm_relation"]] = {"junctions": tg(junc)[:, [0, 2]].tolist(), "joins": tg(joins)[:, [0, 2]].tolist(),
        "special": [(k, i, h, tg(ll)[:, [0, 2]].tolist()) for k, i, h, ll in special]}
json.dump(out, open(OUT / "osmctx.json", "w"))
print(len(junc), "junction nodes,", len(joins), "joins,", len(special), "special ways")
