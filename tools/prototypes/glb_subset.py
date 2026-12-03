#!/usr/bin/env python3
"""PROTOTYPE (ADR 0012 measurements) — not part of the game or the importer.

Writes a glb that keeps only the mesh nodes whose name starts with one of the given
prefixes (e.g. only `terrain`), repacking just the accessors they use. Lets
terrain_mesh_bench.gd compare loading baked terrain with meshing it, like for like.

Usage: python3 glb_subset.py <in.glb> <out.glb> <prefix>[,<prefix>…] [--exclude]
"""
import json
import struct
import sys
from pathlib import Path

from tile_size_breakdown import read_glb


def main():
    src, dst, prefixes = sys.argv[1], sys.argv[2], tuple(sys.argv[3].split(","))
    exclude = "--exclude" in sys.argv
    doc, binary, _ = read_glb(Path(src))
    keep = [n for n in doc["nodes"] if "mesh" in n and n.get("name", "").startswith(prefixes) != exclude]
    meshes, accessors, views, blob = [], [], [], bytearray()
    mesh_map, acc_map = {}, {}

    def copy_accessor(ai):
        if ai not in acc_map:
            acc = dict(doc["accessors"][ai])
            v = doc["bufferViews"][acc["bufferView"]]
            data = binary[v.get("byteOffset", 0):v.get("byteOffset", 0) + v["byteLength"]]
            blob.extend(b"\0" * (-len(blob) % 4))
            view = {"buffer": 0, "byteOffset": len(blob), "byteLength": len(data)}
            if "target" in v:
                view["target"] = v["target"]
            if "byteStride" in v:
                view["byteStride"] = v["byteStride"]
            blob.extend(data)
            views.append(view)
            acc["bufferView"] = len(views) - 1
            accessors.append(acc)
            acc_map[ai] = len(accessors) - 1
        return acc_map[ai]

    nodes = []
    for n in keep:
        if n["mesh"] not in mesh_map:
            m = json.loads(json.dumps(doc["meshes"][n["mesh"]]))
            for prim in m["primitives"]:
                prim["attributes"] = {k: copy_accessor(a) for k, a in prim["attributes"].items()}
                if "indices" in prim:
                    prim["indices"] = copy_accessor(prim["indices"])
            meshes.append(m)
            mesh_map[n["mesh"]] = len(meshes) - 1
        nodes.append({**n, "mesh": mesh_map[n["mesh"]]})
    out = {k: v for k, v in doc.items() if k not in ("nodes", "meshes", "accessors", "bufferViews", "buffers",
                                                       "scenes", "scene")}
    out.update(nodes=nodes, meshes=meshes, accessors=accessors, bufferViews=views,
               buffers=[{"byteLength": len(blob)}], scenes=[{"nodes": list(range(len(nodes)))}], scene=0)
    js = json.dumps(out).encode()
    js += b" " * (-len(js) % 4)
    blob.extend(b"\0" * (-len(blob) % 4))
    with open(dst, "wb") as f:
        f.write(struct.pack("<III", 0x46546C67, 2, 12 + 8 + len(js) + 8 + len(blob)))
        f.write(struct.pack("<II", len(js), 0x4E4F534A) + js)
        f.write(struct.pack("<II", len(blob), 0x004E4942) + bytes(blob))
    print(f"{dst}: {len(nodes)} nodes, {len(meshes)} meshes, {len(blob) / 1e6:.2f} MB binary")


if __name__ == "__main__":
    main()
