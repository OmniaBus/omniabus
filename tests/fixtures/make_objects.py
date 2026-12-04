"""Reference writer of the tile part `objects.bin` (encoding omniabus-objects-v1,
docs/formats/tile-v0.md, ADR 0014 §2) and the placed objects of the synthetic fixture region
(used by make_mini_region.py). Standard library only.

A record is {"class": str, "pos": (x, y, z) m in the tile frame (y = foot), "heading": rad,
"scale": float, "params": {key: value}} where a value is a float (f32), int (i32, or i64 if it
does not fit), str, or {"link": record index}.
"""
import json
import math
import struct

NO_PARAMS = 0xFFFFFFFF
F32, I32, STRING, LINK, I64 = 1, 2, 3, 4, 5


def encode(records, controllers=()):
    strings, index = [], {}

    def intern(s):
        if s not in index:
            index[s] = len(strings)
            strings.append(s)
        return index[s]

    blob = bytearray()
    offsets = []
    for r in records:
        intern(r["class"])
        params = r.get("params") or {}
        if not params:
            offsets.append(NO_PARAMS)
            continue
        offsets.append(len(blob))
        blob.append(len(params))
        for key, v in params.items():
            k = intern(key)
            if isinstance(v, dict):
                blob += struct.pack("<HBI", k, LINK, v["link"])
            elif isinstance(v, float):
                blob += struct.pack("<HBf", k, F32, v)
            elif isinstance(v, int) and -2**31 <= v < 2**31:
                blob += struct.pack("<HBi", k, I32, v)
            elif isinstance(v, int):
                blob += struct.pack("<HBq", k, I64, v)
            else:
                blob += struct.pack("<HBH", k, STRING, intern(str(v)))
    table = b"".join(struct.pack("<H", len(s.encode())) + s.encode() for s in strings)
    n = len(records)
    cols = bytearray()
    cols += struct.pack("<%dH" % n, *(index[r["class"]] for r in records))
    for axis in range(3):
        cols += struct.pack("<%di" % n, *(round(r["pos"][axis] * 100.0) for r in records))
    cols += struct.pack("<%dh" % n, *(round(r.get("heading", 0.0) * 1e4) for r in records))
    cols += struct.pack("<%dH" % n, *(round(r.get("scale", 1.0) * 1e3) for r in records))
    cols += struct.pack("<%dI" % n, *offsets)
    ctrl = json.dumps(list(controllers), separators=(",", ":")).encode() if controllers else b""
    header = b"OBOB" + struct.pack("<7I", 1, n, len(strings), len(table), len(blob), len(ctrl), 0)
    return header + table + bytes(cols) + bytes(blob) + ctrl


EAST, WEST, NORTH, SOUTH = -math.pi / 2, math.pi / 2, 0.0, math.pi  # headings: where the front faces


def fixture(tile, west: bool, road_lons, lat, m_per_deg_lon):
    """Objects + controllers of one fixture tile; `tile.godot(lon, lat)` gives ground points."""
    dlon = 1.0 / m_per_deg_lon
    dlat = 1.0 / 110540.0
    at = lambda lon, north_m: tile.godot(lon, lat + north_m * dlat)  # noqa: E731
    recs, ctrls = [], []
    if west:
        # A signalised pedestrian crossing (controller c1) mid-tile, the stop 1001 west of it.
        x = road_lons[8]
        recs += [
            {"class": "traffic_light.vehicle.3aspect", "pos": at(x - 2 * dlon, -4.0), "heading": WEST,
             "params": {"height": 3.0, "signal_group": "c1.g1"}},  # for eastbound traffic
            {"class": "traffic_light.vehicle.3aspect", "pos": at(x + 2 * dlon, 4.0), "heading": EAST,
             "params": {"mounting": "mast_arm", "arm_length": 3.0, "signal_group": "c1.g2"}},  # westbound
            {"class": "traffic_light.pedestrian", "pos": at(x - 1 * dlon, -4.0), "heading": NORTH,
             "params": {"signal_group": "c1.p1"}},
            {"class": "traffic_light.pedestrian", "pos": at(x + 1 * dlon, 4.0), "heading": SOUTH,
             "params": {"signal_group": "c1.p1"}},
            {"class": "traffic_light.pedestrian", "pos": at(x, -6.0), "heading": NORTH,
             "params": {"signal_group": "c9.p1"}},  # links a controller that does not exist: stays dark
        ]
        ctrls.append({"id": "c1", "kind": "crossing", "position": at(x, 0.0), "offset_s": 0,
                      "groups": {"g1": {"kind": "vehicle", "heading": EAST},
                                 "g2": {"kind": "vehicle", "heading": WEST},
                                 "p1": {"kind": "pedestrian", "heading": EAST}}})
        s = road_lons[2]
        recs += [
            {"class": "sign.prohibition.speed_limit", "pos": at(s, -4.2), "heading": WEST,
             "params": {"value": 50, "stack": 0, "code": "AT:52a.10a"}},
            {"class": "sign.priority.give_way", "pos": at(s, -4.2), "heading": WEST,
             "params": {"stack": 1, "panel": "Mo-Fr"}},
            {"class": "sign.prohibition.speed_limit.variable", "pos": at(s, 4.2), "heading": EAST,
             "params": {"value": 30}},
            {"class": "spaceship.mothership", "pos": at(s, 8.0), "heading": 0.0},
            {"class": "bus_stop.pole.linz_ag", "pos": at(road_lons[3], -4.5), "heading": NORTH,
             "params": {"name": "Testhausen West", "lines": "T1", "mode": "bus", "stop": 1001}},
            {"class": "bus_stop.shelter", "pos": at(road_lons[3] - 5 * dlon, -6.0), "heading": NORTH,
             "params": {"length": 4.0, "depth": 1.5}},
            {"class": "bench", "pos": at(road_lons[3] + 4 * dlon, -5.5), "heading": NORTH},
            {"class": "waste_basket", "pos": at(road_lons[3] + 6 * dlon, -4.8), "heading": NORTH},
            {"class": "bollard", "pos": at(road_lons[5], -3.6), "heading": 0.0},
            {"class": "bollard", "pos": at(road_lons[5] + 1.5 * dlon, -3.6), "heading": 0.0},
            {"class": "post_box", "pos": at(road_lons[6], -5.0), "heading": NORTH},
            {"class": "bicycle_parking", "pos": at(road_lons[6] + 5 * dlon, -6.0), "heading": NORTH,
             "params": {"capacity": 6}},
        ]
    else:
        recs += [
            {"class": "bus_stop.pole", "pos": at(road_lons[-4], 4.5), "heading": SOUTH,
             "params": {"name": "Testhausen Ost", "lines": "T1", "stop": 1002}},
            {"class": "sign.info.city_limit", "pos": at(road_lons[-2], -4.5), "heading": WEST,
             "params": {"name": "Testhausen"}},
            {"class": "sign.info.street_name", "pos": at(road_lons[4], 4.5), "heading": SOUTH,
             "params": {"name": "Teststraße", "height": 2.6}},
        ]
    return recs, ctrls
