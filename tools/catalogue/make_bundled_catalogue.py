#!/usr/bin/env python3
"""Writes the small line catalogue bundled with the game (game/catalogue/bundled/) as a subset of
a real catalogue written by the importer (`omniabus-import catalogue`, format 0.1,
docs/formats/line-catalogue-v0.md): every line listed under one region (default: Linz) of one
country, with only the stops and regions those lines use.

    python3 tools/catalogue/make_bundled_catalogue.py <catalogue dir> [--cc AT] [--region Linz]

Needs the `zstd` command line tool. The output is deterministic for a given input and zstd
version: compact JSON with sorted keys, one level-19 zstd frame with the content size.
OSM-derived data: © OpenStreetMap contributors, ODbL 1.0.
"""
import argparse
import hashlib
import json
import subprocess
import sys
from pathlib import Path

OUT = Path(__file__).resolve().parents[2] / "game" / "catalogue" / "bundled"


def zstd_compress(data: bytes) -> bytes:
    """One zstd frame (level 19) with the content size in its header."""
    cmd = ["zstd", "-19", "-q", "-c", "--no-check", "--stream-size=%d" % len(data)]
    return subprocess.run(cmd, input=data, capture_output=True, check=True).stdout


def dumps(obj) -> bytes:
    return json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode()


def subset(country: dict, region_name: str) -> dict:
    """The lines listed under `region_name` (as region or in also_in), stops and regions renumbered."""
    regions = country["regions"]
    wanted = {i for i, r in enumerate(regions) if r["name"] == region_name}
    if not wanted:
        sys.exit("region %r not found" % region_name)
    lines = [ln for ln in country["lines"] if ln["region"] in wanted or wanted & set(ln["also_in"])]
    # Regions: those the lines name, with their ancestors, in the original order.
    keep_regions = set()
    for ln in lines:
        for r in [ln["region"]] + ln["also_in"]:
            while r >= 0 and r not in keep_regions:
                keep_regions.add(r)
                r = regions[r]["parent"]
    region_map = {old: new for new, old in enumerate(sorted(keep_regions))}
    new_regions = [dict(regions[old], parent=region_map.get(regions[old]["parent"], -1)) for old in sorted(keep_regions)]
    keep_stops = sorted({s for ln in lines for v in ln["variants"] for s in v["stops"]})
    stop_map = {old: new for new, old in enumerate(keep_stops)}
    new_lines = []
    for ln in lines:
        ln = dict(ln, region=region_map.get(ln["region"], -1), also_in=[region_map[r] for r in ln["also_in"]])
        ln["variants"] = [dict(v, stops=[stop_map[s] for s in v["stops"]]) for v in ln["variants"]]
        new_lines.append(ln)
    return dict(country, regions=new_regions, stops=[country["stops"][s] for s in keep_stops], lines=new_lines)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("catalogue", type=Path, help="catalogue directory with index.json")
    ap.add_argument("--cc", default="AT")
    ap.add_argument("--region", default="Linz")
    args = ap.parse_args()
    index = json.loads((args.catalogue / "index.json").read_text(encoding="utf-8"))
    entry = next((c for c in index["countries"] if c["cc"] == args.cc), None)
    if entry is None:
        sys.exit("country %s not in the index" % args.cc)
    stored = (args.catalogue / entry["file"]).read_bytes()
    if hashlib.sha256(stored).hexdigest() != entry["sha256"]:
        sys.exit("sha256 mismatch: %s" % entry["file"])
    raw = subprocess.run(["zstd", "-dc"], input=stored, capture_output=True, check=True).stdout
    country = subset(json.loads(raw), args.region)

    data = dumps(country)
    out_stored = zstd_compress(data)
    sha = hashlib.sha256(out_stored).hexdigest()
    out_entry = {k: v for k, v in entry.items() if k in ("cc", "name", "names")}
    out_entry.update({"lines": len(country["lines"]), "file": "%s.%s.json.zst" % (sha, args.cc), "sha256": sha,
                      "size": len(out_stored), "raw_size": len(data)})
    out_index = dict(index, countries=[out_entry])
    OUT.mkdir(parents=True, exist_ok=True)
    for old in OUT.glob("*.json.zst"):
        old.unlink()
    (OUT / out_entry["file"]).write_bytes(out_stored)
    (OUT / "index.json").write_bytes(dumps(out_index) + b"\n")
    print("wrote %s: %d lines, %d stops, %d bytes" % (OUT, len(country["lines"]), len(country["stops"]), len(out_stored)))


if __name__ == "__main__":
    main()
