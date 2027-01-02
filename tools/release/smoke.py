#!/usr/bin/env python3
"""Starts an unpacked package the way a player does and lets it prove that it runs (ADR 0021 §3):

  smoke.py PACKAGE.zip

Unpacks into a folder with a space and an umlaut, checks what has to be in it, starts it with
--headless --smoke and an empty user directory. Fails on a wrong exit code, a missing
"smoke: OK", a SCRIPT ERROR in the log, or after TIMEOUT.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import fetch_godot  # noqa: E402  (unpack keeps the executable bits)
import package  # noqa: E402

TIMEOUT = 180


def expected(platform: str, build: int) -> set[str]:
    """Every file of a package."""
    licenses = {f"licenses/{n}" for n in [*package.LICENSES, "godot-engine.txt"]}
    if platform == "macos-universal":
        app = "OmniaBus.app/Contents/"
        return licenses | {"README.txt"} | {app + n for n in (
            "Info.plist", "PkgInfo", "MacOS/OmniaBus", "Resources/OmniaBus.pck", "Resources/icon.icns",
            "Resources/PrivacyInfo.xcprivacy", "Resources/install.json", "_CodeSignature/CodeResources",
            "Frameworks/libomniabus.macos.template_release.dylib")}
    windows = platform.startswith("windows")
    exe = ".exe" if windows else ""
    library = "omniabus.windows.template_release.x86_64.dll" if windows else "libomniabus.linux.template_release.x86_64.so"
    version = {f"versions/{build}/{n}" for n in (f"omniabus-game{exe}", "omniabus-game.pck", library, "install.json")}
    return {f"OmniaBus/{n}" for n in licenses | version | {f"OmniaBus{exe}", "state.json", "README.txt"}}


def check_files(folder: Path) -> tuple[dict, Path]:
    """install.json and the program to start."""
    found = sorted(folder.rglob("install.json"))
    if len(found) != 1:
        raise SystemExit(f"{len(found)} install.json in the package")
    install = json.loads(found[0].read_text())
    have = {p.relative_to(folder).as_posix() for p in folder.rglob("*") if p.is_file()}
    want = expected(install["platform"], install["build"])
    if have != want:
        raise SystemExit(f"package content: missing {sorted(want - have)}, unexpected {sorted(have - want)}")
    if install["platform"] == "macos-universal":
        return install, folder / "OmniaBus.app/Contents/MacOS/OmniaBus"
    return install, folder / "OmniaBus" / ("OmniaBus.exe" if install["platform"].startswith("windows") else "OmniaBus")


def start(program: Path, scratch: Path) -> tuple[int, str]:
    env = {k: v for k, v in os.environ.items() if not k.startswith("OMNIABUS_")}
    env |= {"XDG_DATA_HOME": str(scratch), "APPDATA": str(scratch)}
    if sys.platform == "darwin":
        env["HOME"] = str(scratch)
    command = [str(program), "--headless", "--", "--smoke"]
    # Into a file: a game that hangs keeps a pipe open, and reading it would hang too.
    with tempfile.TemporaryFile() as out:
        p = subprocess.Popen(command, env=env, stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT,
                             start_new_session=sys.platform != "win32")
        try:
            code, note = p.wait(TIMEOUT), ""
        except subprocess.TimeoutExpired:
            code, note = -1, f"\nno end after {TIMEOUT} s"
            end_all(p)
        out.seek(0)
        return code, out.read().decode("utf-8", "replace") + note


def end_all(p: subprocess.Popen) -> None:
    """The launcher and the game it started."""
    if sys.platform == "win32":
        subprocess.run(["taskkill", "/T", "/F", "/PID", str(p.pid)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    else:
        os.killpg(p.pid, signal.SIGKILL)
    p.wait(30)


def verdict(code: int, log: str) -> str:
    """"" if the run was fine."""
    if code != 0:
        return f"exit code {code}"
    if not re.search(r"^smoke: OK \(", log, re.M):
        return "no \"smoke: OK\" in the log"
    for bad in ("SCRIPT ERROR", "Failed loading resource", "Failed to load script"):
        if bad in log:
            return f"{bad} in the log"
    return ""


def main(argv: list[str]) -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("package", type=Path)
    a = p.parse_args(argv)
    with tempfile.TemporaryDirectory(prefix="omniabus-smoke.", ignore_cleanup_errors=True) as tmp:
        folder = Path(tmp) / "Meine Spiele für Busse"
        fetch_godot.unpack(a.package, folder)
        install, program = check_files(folder)
        code, log = start(program, Path(tmp) / "user")
    # A Windows console has an old code page: the log must not stop the check.
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    print(log)
    problem = verdict(code, log)
    print(f"{a.package.name} (build {install['build']}): {problem or 'runs'}")
    return 1 if problem else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
