#!/usr/bin/env python3
"""PROTOTYPE (ADR 0012 measurements) — not part of the game or the importer.

Breaks a tile-v0 directory down by component: bytes, vertices and triangles per mesh
name prefix in meshes.glb, plus the side files, each raw and zstd-compressed. Also
quantises the collision heightfield to int16 (centimetres) and reports size and error.

Usage: python3 tile_size_breakdown.py <tile_dir> [--json out.json]
Needs numpy and the `zstd` command line tool.
"""
import argparse
import json
import struct
import subprocess
import sys
from collections import defaultdict
from pathlib import Path

import numpy as np

COMPONENT_SIZE = {5120: 1, 5121: 1, 5122: 2, 5123: 2, 5125: 4, 5126: 4}
TYPE_COUNT = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT4": 16}


def zstd_size(data: bytes, level: int) -> int:
    args = ["zstd", "-q", "-c", f"-{level}"] + (["--ultra"] if level > 19 else [])
    return len(subprocess.run(args, input=data, capture_output=True, check=True).stdout)


def read_glb(path: Path):
    raw = path.read_bytes()
    magic, _version, _length = struct.unpack_from("<III", raw, 0)
    assert magic == 0x46546C67, "not a glb"
    off, doc, binary = 12, None, b""
    while off < len(raw):
        clen, ctype = struct.unpack_from("<II", raw, off)
        chunk = raw[off + 8:off + 8 + clen]
        if ctype == 0x4E4F534A:
            doc = json.loads(chunk)
        elif ctype == 0x004E4942:
            binary = chunk
        off += 8 + clen
    return doc, binary, len(raw)


def glb_breakdown(path: Path):
    doc, binary, total = read_glb(path)
    views = doc["bufferViews"]
    # Mesh names come from the nodes that reference them (trimesh names nodes after geometry).
    mesh_name = {}
    for n in doc.get("nodes", []):
        if "mesh" in n:
            mesh_name[n["mesh"]] = n.get("name", f"mesh{n['mesh']}")
    per = defaultdict(lambda: {"bytes": 0, "vertices": 0, "triangles": 0, "meshes": 0,
                               "attr_bytes": defaultdict(int), "blob": bytearray()})
    # trimesh shares identical accessors between meshes (e.g. one index buffer for all
    # equally sized terrain chunks): count each accessor's bytes once, for its first user.
    seen = set()
    for mi, mesh in enumerate(doc["meshes"]):
        name = mesh_name.get(mi, mesh.get("name", f"mesh{mi}"))
        prefix = name.split("_")[0]
        if prefix == "terrain":
            prefix = "terrain_" + name.rsplit("_", 1)[-1]  # split by LOD
        p = per[prefix]
        p["meshes"] += 1
        for prim in mesh["primitives"]:
            accs = dict(prim["attributes"])
            if "indices" in prim:
                accs["INDICES"] = prim["indices"]
            for attr, ai in accs.items():
                acc = doc["accessors"][ai]
                if ai not in seen:
                    seen.add(ai)
                    v = views[acc["bufferView"]]
                    start = v.get("byteOffset", 0) + acc.get("byteOffset", 0)
                    n = acc["count"] * COMPONENT_SIZE[acc["componentType"]] * TYPE_COUNT[acc["type"]]
                    p["bytes"] += n
                    p["attr_bytes"][attr] += n
                    p["blob"] += binary[start:start + n]
                if attr == "POSITION":
                    p["vertices"] += acc["count"]
                if attr == "INDICES":
                    p["triangles"] += acc["count"] // 3
    json_bytes = total - len(binary) - 28  # real JSON chunk: file minus header (12) and chunk headers (2 × 8)
    assert sum(p["bytes"] for p in per.values()) <= len(binary), "accessor bytes exceed the BIN chunk"
    return per, total, json_bytes


def heightfield_report(tile_dir: Path, meta: dict):
    t = meta["terrain"]
    h = np.fromfile(tile_dir / t["file"], dtype="<f4").reshape(t["depth"], t["width"])
    q = np.round(h * 100.0)
    assert q.min() >= -32768 and q.max() <= 32767, "heights exceed int16 cm range"
    q16 = q.astype("<i2")
    err = np.abs(q16.astype(np.float64) / 100.0 - h)
    # Row-wise delta coding (predict from the western neighbour) helps zstd a lot on terrain.
    d = q16.astype(np.int32)
    delta = np.concatenate([d[:, :1], np.diff(d, axis=1)], axis=1)
    assert np.abs(delta).max() < 32768
    delta16 = delta.astype("<i2")
    # 2D predictor (west + north - northwest), as used by PNG "Paeth"-like filters.
    pred = np.zeros_like(d)
    pred[1:, 1:] = d[1:, :-1] + d[:-1, 1:] - d[:-1, :-1]
    pred[0, 1:] = d[0, :-1]
    pred[1:, 0] = d[:-1, 0]
    res2d = (d - pred)
    res2d16 = res2d.astype("<i2") if np.abs(res2d).max() < 32768 else None
    out = {
        "grid": [int(t["depth"]), int(t["width"])], "spacing_m": t["spacing"],
        "range_m": [float(h.min()), float(h.max())],
        "float32_bytes": int(h.nbytes),
        "float32_zstd19": zstd_size(h.astype("<f4").tobytes(), 19),
        "int16cm_bytes": int(q16.nbytes),
        "int16cm_zstd19": zstd_size(q16.tobytes(), 19),
        "int16cm_delta_zstd19": zstd_size(delta16.tobytes(), 19),
        "int16cm_max_error_m": float(err.max()),
        "int16cm_rms_error_m": float(np.sqrt((err ** 2).mean())),
    }
    if res2d16 is not None:
        out["int16cm_pred2d_zstd19"] = zstd_size(res2d16.tobytes(), 19)
    # Render-only resolution (4 m, what terrain LOD 0 uses) for comparison.
    h4 = q16[::2, ::2]
    d4 = h4.astype(np.int32)
    delta4 = np.concatenate([d4[:, :1], np.diff(d4, axis=1)], axis=1).astype("<i2")
    out["int16cm_4m_delta_zstd19"] = zstd_size(delta4.tobytes(), 19)
    p4 = np.zeros_like(d4)
    p4[1:, 1:] = d4[1:, :-1] + d4[:-1, 1:] - d4[:-1, :-1]
    p4[0, 1:] = d4[0, :-1]
    p4[1:, 0] = d4[:-1, 0]
    out["int16cm_4m_pred2d_zstd19"] = zstd_size((d4 - p4).astype("<i2").tobytes(), 19)
    return out


def ground_cover_report(tile_dir: Path, meta: dict):
    """Ground cover is baked into terrain vertex colours today. A client-meshed terrain needs
    it as data: rebuild it as a uint8 class raster at the LOD 0 spacing (4 m) and measure it."""
    doc, binary, _ = read_glb(tile_dir / meta["meshes"]["file"])
    b = meta["bounds"]
    step = 4.0
    w = int((b["max_x"] - b["min_x"]) / step) + 1
    d = int((b["max_z"] - b["min_z"]) / step) + 1
    grid = np.zeros((d, w), np.uint8)
    palette = {}

    def accessor(ai):
        acc = doc["accessors"][ai]
        v = doc["bufferViews"][acc["bufferView"]]
        dtype = {5121: np.uint8, 5123: np.uint16, 5126: np.float32}[acc["componentType"]]
        start = v.get("byteOffset", 0) + acc.get("byteOffset", 0)
        k = TYPE_COUNT[acc["type"]]
        return np.frombuffer(binary, dtype, acc["count"] * k, start).reshape(-1, k)

    for node in doc["nodes"]:
        if "mesh" not in node or not node.get("name", "").endswith("_lod0"):
            continue
        # trimesh writes node transforms as a column-major matrix, not a translation.
        tx, _, tz = node["matrix"][12:15] if "matrix" in node else node.get("translation", [0, 0, 0])
        prim = doc["meshes"][node["mesh"]]["primitives"][0]
        pos = accessor(prim["attributes"]["POSITION"])
        col = accessor(prim["attributes"]["COLOR_0"])
        if col.dtype != np.uint8:
            col = np.round(col * 255).astype(np.uint8) if col.dtype == np.float32 else (col >> 8).astype(np.uint8)
        c = np.clip(np.round((pos[:, 0] + tx - b["min_x"]) / step).astype(int), 0, w - 1)
        r = np.clip(np.round((pos[:, 2] + tz - b["min_z"]) / step).astype(int), 0, d - 1)
        for (cr, cg, cb), rr, cc in zip(map(tuple, col[:, :3]), r, c):
            grid[rr, cc] = palette.setdefault((cr, cg, cb), len(palette) % 256)
    return {"grid": [d, w], "spacing_m": step, "classes": len(palette), "uint8_bytes": int(grid.nbytes),
            "uint8_zstd19": zstd_size(grid.tobytes(), 19)}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("tile_dir")
    ap.add_argument("--json")
    args = ap.parse_args()
    tile_dir = Path(args.tile_dir)
    meta = json.loads((tile_dir / "tile.json").read_text())
    b = meta["bounds"]
    area_km2 = (b["max_x"] - b["min_x"]) * (b["max_z"] - b["min_z"]) / 1e6

    per, glb_total, json_bytes = glb_breakdown(tile_dir / meta["meshes"]["file"])
    rows = []
    for prefix in sorted(per, key=lambda k: -per[k]["bytes"]):
        p = per[prefix]
        blob = bytes(p["blob"])
        rows.append({"component": f"glb:{prefix}", "bytes": p["bytes"], "zstd3": zstd_size(blob, 3),
                     "zstd19": zstd_size(blob, 19), "vertices": p["vertices"], "triangles": p["triangles"],
                     "meshes": p["meshes"], "attr_bytes": dict(p["attr_bytes"])})
    glb_raw = (tile_dir / meta["meshes"]["file"]).read_bytes()
    rows.append({"component": "glb:json-chunk", "bytes": json_bytes})
    for f in ("terrain.bin", "lamps.bin", "trees.bin", "tile.json"):
        data = (tile_dir / f).read_bytes()
        rows.append({"component": f, "bytes": len(data), "zstd3": zstd_size(data, 3), "zstd19": zstd_size(data, 19)})

    total = sum((tile_dir / f).stat().st_size for f in ("meshes.glb", "terrain.bin", "lamps.bin", "trees.bin", "tile.json"))
    report = {
        "tile": meta["id"], "format_version": meta["format_version"], "area_km2": round(area_km2, 3),
        "total_bytes": total, "glb_bytes": glb_total, "glb_zstd19": zstd_size(glb_raw, 19),
        "components": rows, "heightfield": heightfield_report(tile_dir, meta),
        "ground_cover": ground_cover_report(tile_dir, meta),
    }
    print(f"tile {report['tile']} ({report['format_version']}), {area_km2:.2f} km², total {total / 1e6:.2f} MB, "
          f"glb {glb_total / 1e6:.2f} MB (zstd-19 {report['glb_zstd19'] / 1e6:.2f} MB)")
    print(f"{'component':24} {'MB':>8} {'zstd3':>8} {'zstd19':>8} {'verts':>9} {'tris':>9}")
    for r in rows:
        print(f"{r['component']:24} {r['bytes'] / 1e6:8.2f} {r.get('zstd3', 0) / 1e6:8.2f} "
              f"{r.get('zstd19', 0) / 1e6:8.2f} {r.get('vertices', 0):9d} {r.get('triangles', 0):9d}")
    print("heightfield:", json.dumps(report["heightfield"], indent=1))
    print("ground cover:", json.dumps(report["ground_cover"]))
    if args.json:
        Path(args.json).write_text(json.dumps(report, indent=1))


if __name__ == "__main__":
    sys.exit(main())
