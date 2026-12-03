#!/usr/bin/env python3
"""PROTOTYPE (ADR 0014 measurements) — not part of the game or the importer.

Re-encodes a tile-v0's trees.bin and lamps.bin as generic placed-object instances
(ADR 0014) and reports raw and zstd sizes against the v0 float32 records.

Instance record (column-wise, little endian): class index u16 (into a per-tile string
table), position int32 cm × 3 (tile ENU), heading int16 (1/10000 rad), scale u16 (1/1000),
params offset u32 into a per-tile params blob (0xFFFFFFFF = none). Lamp cable anchors go to
the params blob as int32 cm triples (a link to a wall or pole). The params here are untyped
fixed records; the format in ADR 0014 adds key/type tags, so the result is a lower bound.

Usage: python3 instances_estimate.py <tile_dir>
Needs numpy and the `zstd` command line tool.
"""
import json
import subprocess
import sys
from pathlib import Path

import numpy as np


def zstd_size(data: bytes) -> int:
    return len(subprocess.run(["zstd", "-q", "-c", "-19"], input=data, capture_output=True, check=True).stdout)


def main():
    tile = Path(sys.argv[1])
    meta = json.loads((tile / "tile.json").read_text())
    # Both side files are optional in tile v0.
    trees = (np.fromfile(tile / meta["trees"]["file"], "<f4").reshape(-1, 5) if "trees" in meta
             else np.zeros((0, 5), "<f4"))
    lamps = (np.fromfile(tile / meta["lamps"]["file"], "<f4").reshape(-1, meta["lamps"]["record_floats"])
             if "lamps" in meta else np.zeros((0, 13), "<f4"))
    classes = ["tree.broadleaf", "tree.conifer", "street_light.mast", "street_light.suspended"]
    n = len(trees) + len(lamps)
    cls = np.concatenate([trees[:, 4].astype(int), 2 + lamps[:, 4].astype(int)]).astype("<u2")
    pos = np.concatenate([trees[:, :3], lamps[:, :3]])
    heading = np.concatenate([np.zeros(len(trees)), lamps[:, 3]])
    scale = np.concatenate([trees[:, 3] / 10.0, np.ones(len(lamps))])  # tree height as scale of a 10 m model
    params = lamps[:, 5:13].copy()  # anchor A x,y,z,is_pole, anchor B x,y,z,is_pole
    anchors = np.ascontiguousarray(np.round(params[:, [0, 1, 2, 4, 5, 6]] * 100).astype("<i4"))
    blob = np.concatenate([anchors.view("<u1").reshape(len(lamps), -1), params[:, [3, 7]].astype("<u1")],
                          axis=1).tobytes()
    per_lamp = len(blob) // max(len(lamps), 1)
    poff = np.concatenate([np.full(len(trees), 0xFFFFFFFF), np.arange(len(lamps)) * per_lamp]).astype("<u4")
    cols = [cls.tobytes(), np.round(pos * 100).astype("<i4").tobytes(),
            np.round(heading * 10000).astype("<i2").tobytes(), np.round(scale * 1000).clip(0, 65535).astype("<u2").tobytes(),
            poff.tobytes(), blob, json.dumps(classes).encode()]
    raw = sum(len(c) for c in cols)
    v0 = trees.nbytes + lamps.nbytes
    v0_z = zstd_size(trees.tobytes()) + zstd_size(lamps.tobytes())
    generic_z = zstd_size(b"".join(cols))
    out = {"instances": n, "trees": len(trees), "lamps": len(lamps), "v0_bytes": int(v0), "v0_zstd19": v0_z,
           "generic_bytes": raw, "generic_zstd19": generic_z,
           "bytes_per_instance_zstd": round(generic_z / max(n, 1), 2)}
    print(json.dumps(out, indent=1))


if __name__ == "__main__":
    main()
