#!/usr/bin/env python3
"""Copies the live world data (ADR 0019 layout) into a CDN-shaped directory, once.

The copy is a developer world source: OMNIABUS_WORLD_SOURCE=file://<dir> runs the game on
exactly that generation, offline, as often as needed (measurements stay comparable while the
CDN moves on). Everything is checked by size + sha256, like the game does.

    tools/cdn_mirror.py <empty or earlier dir> [--base https://cdn.omniabus.org/] [--tiles all|none]

Stdlib + the `zstd` command only. One HTTPS connection (the host is resolved once: mass DNS
lookups knocked out the LAN resolver before). Files already present with the right hash are kept.
"""
import argparse
import hashlib
import http.client
import json
import os
import re
import subprocess
import sys
import urllib.parse

HEAD = "latest/index-1.json"
# Every name from the head, index or catalogue becomes part of a local path: checked strictly
# (and the result must stay inside the output directory).
SHA = re.compile(r"[0-9a-f]{64}")
TILE = re.compile(r"\d{1,2}/\d{1,7}/\d{1,7}")
PART = re.compile(r"[a-z][a-z0-9_]{0,31}\.[a-z]{2,4}")
COUNTRY_FILE = re.compile(r"[0-9a-f]{64}\.[A-Z]{2}\.json\.zst")


def check(pattern: re.Pattern, value) -> str:
    if not isinstance(value, str) or not pattern.fullmatch(value):
        sys.exit("refused name from the CDN: %r" % (value,))
    return value


class Cdn:
    def __init__(self, base: str):
        u = urllib.parse.urlsplit(base)
        if u.scheme != "https":
            sys.exit("only https bases")
        self.host = u.netloc
        self.prefix = u.path.rstrip("/") + "/"
        self.conn = None
        self.fetched = 0

    def get(self, rel: str) -> bytes:
        for attempt in range(3):
            if self.conn is None:
                self.conn = http.client.HTTPSConnection(self.host, timeout=60)
            try:
                self.conn.request("GET", self.prefix + rel, headers={"User-Agent": "OmniaBus-tools/cdn_mirror"})
                r = self.conn.getresponse()
                body = r.read()
                if r.status != 200:
                    raise RuntimeError("%s: HTTP %d" % (rel, r.status))
                self.fetched += len(body)
                return body
            except (http.client.HTTPException, OSError):
                self.conn.close()
                self.conn = None
                if attempt == 2:
                    raise
        raise AssertionError


def sha(b: bytes) -> str:
    return hashlib.sha256(b).hexdigest()


def ensure(cdn: Cdn, out: str, rel: str, ref: dict) -> bytes:
    check(SHA, ref.get("sha256"))
    root = os.path.realpath(out)
    path = os.path.realpath(os.path.join(out, rel))
    if os.path.commonpath([root, path]) != root:
        sys.exit("refused path outside %s: %s" % (out, rel))
    if os.path.exists(path):
        with open(path, "rb") as f:
            b = f.read()
        if sha(b) == ref["sha256"]:
            return b
    b = cdn.get(rel)
    if sha(b) != ref["sha256"] or ("size" in ref and len(b) != int(ref["size"])):
        sys.exit("%s: hash or size mismatch" % rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".tmp", "wb") as f:
        f.write(b)
    os.replace(path + ".tmp", path)
    return b


def unzstd(b: bytes) -> bytes:
    return subprocess.run(["zstd", "-dc"], input=b, capture_output=True, check=True).stdout


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("out")
    ap.add_argument("--base", default="https://cdn.omniabus.org/")
    ap.add_argument("--tiles", default="all", choices=["all", "none"])
    a = ap.parse_args()
    cdn = Cdn(a.base)
    head_bytes = cdn.get(HEAD)
    head = json.loads(head_bytes)
    if "shards" in head:
        sys.exit("sharded index: not supported by this tool yet")
    index = json.loads(unzstd(ensure(cdn, a.out, "index/1/%s.tiles.json.zst" % head["tiles"]["sha256"], head["tiles"])))
    ensure(cdn, a.out, "attribution/%s.json" % head["attribution"]["sha256"], head["attribution"])
    if "catalogue" in head:
        cat = json.loads(ensure(cdn, a.out, "catalogue/0/%s.index.json" % head["catalogue"]["sha256"], head["catalogue"]))
        for c in cat.get("countries", []):
            ensure(cdn, a.out, "catalogue/0/" + check(COUNTRY_FILE, c.get("file")), c)
    if "overview" in head:
        ov = json.loads(ensure(cdn, a.out, "overview/1/%s.index.json" % head["overview"]["sha256"], head["overview"]))
        for level in ov.get("levels", {}).values():
            for key, ref in level.items():
                ensure(cdn, a.out, "overview/1/%s/%s.webp" % (check(TILE, key), ref["sha256"]), ref)
    n = 0
    if a.tiles == "all":
        for tid, e in sorted(index["tiles"].items()):
            check(TILE, tid)
            for name, p in e["parts"].items():
                ensure(cdn, a.out, "tiles/1/%s/%s.%s.zst" % (tid, p["sha256"], check(PART, name)), p)
            n += 1
    # The head last (as on the CDN): a broken copy has no head and is not used.
    os.makedirs(os.path.join(a.out, "latest"), exist_ok=True)
    with open(os.path.join(a.out, HEAD), "wb") as f:
        f.write(head_bytes)
    print("generation %s: %d tiles, %.1f MB fetched -> %s" % (head["generation"], n, cdn.fetched / 1e6, a.out))


if __name__ == "__main__":
    main()
