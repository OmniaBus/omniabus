#!/usr/bin/env python3
"""The headless Godot tests on Windows and macOS (.github/workflows/native.yml): import, smoke
test, unit tests, scripted test drive, check of the default bus. Linux runs more, with
tools/run_tests.sh. The extension must have been built (scons).

  native_tests.py --godot PATH

Runs every step even if an earlier one failed. Godot's user data goes to a scratch directory.
"""

from __future__ import annotations

import argparse
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
STEPS = {
    "smoke": ["--script", "res://tests/smoke_test.gd"],
    "unit": ["--script", "res://tests/run_unit_tests.gd"],
    "drive": ["--fixed-fps", "120", "--script", "res://tests/drive_test.gd"],
    "check-package": ["--", "--check-package", str(ROOT / "game/vehicles/default")],
}


def user_dir_is_in(godot: str, env: dict[str, str], scratch: str) -> bool:
    script = Path(scratch) / "user_dir.gd"
    script.write_text('extends SceneTree\n\nfunc _init() -> void:\n\tprint("USER_DIR=" + OS.get_user_data_dir())\n\tquit()\n')
    out = subprocess.run([godot, "--headless", "--script", str(script)], env=env, cwd=scratch, timeout=120,
                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace").stdout
    found = [line[len("USER_DIR="):].strip() for line in out.splitlines() if line.startswith("USER_DIR=")]
    return bool(found) and Path(scratch).resolve() in Path(found[-1]).resolve().parents


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--godot", required=True)
    godot = p.parse_args().godot
    with tempfile.TemporaryDirectory(prefix="omniabus-tests.", ignore_cleanup_errors=True) as scratch:
        return run_steps(godot, scratch)


def run_steps(godot: str, scratch: str) -> int:
    # The tests delete in user://, so it must never be the player's own. Where Godot looks for it
    # depends on the platform; XDG_DATA_HOME also satisfies the guard of run_unit_tests.gd.
    env = os.environ | {"OMNIABUS_TEST_SCRATCH": "1", "OMNIABUS_BUS": "res://vehicles/default",
                        "XDG_DATA_HOME": scratch} | {"win32": {"APPDATA": scratch}, "darwin": {"HOME": scratch}}.get(sys.platform, {})
    if not user_dir_is_in(godot, env, scratch):
        print(f"Godot does not keep its user data in {scratch}: refusing to run tests that delete there")
        return 1

    def run(name: str, args: list[str]) -> bool:
        print(f"=== {name}", flush=True)
        start = time.monotonic()
        try:
            code: int | str = subprocess.run([godot, "--headless", "--path", str(ROOT / "game"), *args],
                                             env=env, timeout=900).returncode
        except subprocess.TimeoutExpired:
            code = "timeout"
        print(f"--- {name}: {'ok' if code == 0 else f'FAILED ({code})'} ({time.monotonic() - start:.0f} s)", flush=True)
        return code == 0

    # A cold import may crash at exit after its work is done (upstream #111645): the second counts.
    if not run("import", ["--import"]) and not run("import again", ["--import"]):
        return 1
    failed = [name for name, args in STEPS.items() if not run(name, args)]
    print("FAILED: " + " ".join(failed) if failed else "ALL TESTS PASSED")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
