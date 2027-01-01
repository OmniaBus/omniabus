#!/usr/bin/env python3
"""Downloads the pinned Godot editor for this platform (tools/release/godot.json), checks its
SHA-512 before unpacking and prints the path of the executable.

  fetch_godot.py editor --dir DIR

DIR may come from a cache: an archive that is already there is checked again, never trusted.
Python standard library only. Keep godot.json in step with tests.yml (ADR 0008).
"""

from __future__ import annotations

import argparse
import hashlib
import json
import shutil
import sys
import urllib.request
import zipfile
from pathlib import Path

PINS = Path(__file__).with_name("godot.json")
PLATFORMS = {"linux": "linux", "win32": "windows", "darwin": "macos"}


def sha512(path: Path) -> str:
    h = hashlib.sha512()
    with path.open("rb") as f:
        while chunk := f.read(1 << 20):
            h.update(chunk)
    return h.hexdigest()


def fetch(url: str, want: str, target: Path) -> Path:
    """The file at `target` with SHA-512 `want`, downloaded if it is missing or different."""
    if target.exists() and sha512(target) == want:
        return target
    target.parent.mkdir(parents=True, exist_ok=True)
    part = target.with_name(target.name + ".part")
    with urllib.request.urlopen(url, timeout=120) as r, part.open("wb") as f:
        shutil.copyfileobj(r, f, 1 << 20)
    got = sha512(part)
    if got != want:
        part.unlink()
        raise SystemExit(f"{url}: SHA-512 is {got}, expected {want}")
    part.replace(target)
    return target


def unpack(archive: Path, target: Path) -> None:
    """Unpacks a (hash-checked) zip with its Unix permissions, which zipfile drops."""
    shutil.rmtree(target, ignore_errors=True)
    with zipfile.ZipFile(archive) as z:
        for info in z.infolist():
            out = Path(z.extract(info, target))
            mode = info.external_attr >> 16
            if mode and not info.is_dir():
                out.chmod(mode & 0o777)


def editor(cache: Path, platform: str) -> Path:
    pins = json.loads(PINS.read_text())
    pin = pins["editors"][platform]
    archive = fetch(pins["base_url"] + pin["file"], pin["sha512"], cache / pin["file"])
    unpack(archive, cache / "editor")
    return cache / "editor" / pin["run"]


def main(argv: list[str]) -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("what", choices=["editor"])
    p.add_argument("--dir", type=Path, required=True)
    a = p.parse_args(argv)
    print(editor(a.dir.resolve(), PLATFORMS[sys.platform]))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
