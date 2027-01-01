#!/usr/bin/env python3
"""The headless Godot tests on Windows and macOS (.github/workflows/native.yml): import, smoke
test, unit tests, scripted test drive, check of the default bus. Linux runs more, with
tools/run_tests.sh. The extension must have been built (scons).

  native_tests.py --godot PATH

Runs every step even if an earlier one failed. Writes Godot's user data of this computer.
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


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--godot", required=True)
    godot = p.parse_args().godot
    env = os.environ | {"OMNIABUS_TEST_SCRATCH": "1", "OMNIABUS_BUS": "res://vehicles/default",
                        "XDG_DATA_HOME": tempfile.mkdtemp(prefix="omniabus-tests.")}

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
