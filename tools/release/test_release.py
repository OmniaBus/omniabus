"""Tests of the package tools and the launcher (ADR 0021 §2/§7): run by tools/run_tests.sh."""

import json
import os
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest
import zipfile
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import fetch_godot  # noqa: E402
import package  # noqa: E402
import smoke  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent.parent


class Scratch(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)


class Names(unittest.TestCase):
    def test_versions(self):
        self.assertEqual(package.zip_name("0.4.0", "test", 112, "linux-x86_64"), "OmniaBus-0.4.0-test.112-linux-x86_64.zip")
        self.assertEqual(package.zip_name("0.4.0", "stable", 113, "windows-x86_64"), "OmniaBus-0.4.0-windows-x86_64.zip")
        self.assertEqual(package.source_name("0.4.0", "test", 112), "OmniaBus-0.4.0-test.112-source")
        self.assertEqual(package.tag_of("0.4.0", "test", 112), "test-112")
        self.assertEqual(package.tag_of("0.4.0", "stable", 113), "v0.4.0")

    def test_readme(self):
        for platform in package.PLATFORMS.values():
            text = package.readme(platform, "0.4.0", "test", 112)
            self.assertIn("OmniaBus 0.4.0-test.112", text)
            self.assertIn("/releases/tag/test-112", text)
            self.assertNotIn("{", text)


class Licences(unittest.TestCase):
    def test_every_licence_file_is_packed(self):
        """A new vendored library or asset folder must not be forgotten."""
        packed = {ROOT / p for p in package.LICENSES.values()}
        texts = {p.read_bytes() for p in packed if p.exists()}
        for pattern in ("extern/*/LICENSE*", "game/**/LICENSE*", "game/**/CREDITS*", "LICENSE*", "CREDITS*"):
            for path in ROOT.glob(pattern):
                self.assertTrue(path in packed or path.read_bytes() in texts, f"{path} is missing in package.LICENSES")


class Zip(Scratch):
    def test_keeps_programs_executable(self):
        src = self.dir / "src" / "OmniaBus"
        src.mkdir(parents=True)
        (src / "game").write_bytes(b"\x7fELF....")
        (src / "ä.txt").write_text("x")
        os.chmod(src / "game", 0o600)  # by content, not by mode: Windows has no executable bit
        package.make_zip(self.dir / "src", self.dir / "p.zip")
        fetch_godot.unpack(self.dir / "p.zip", self.dir / "out")
        self.assertEqual(stat.S_IMODE((self.dir / "out/OmniaBus/game").stat().st_mode), 0o755)
        self.assertEqual(stat.S_IMODE((self.dir / "out/OmniaBus/ä.txt").stat().st_mode), 0o644)

    def test_install_json_is_last(self):
        for name in ("a/install.json", "a/omniabus-game", "a/z.so", "z.txt"):
            (self.dir / "src" / name).parent.mkdir(parents=True, exist_ok=True)
            (self.dir / "src" / name).write_text("x")
        package.make_zip(self.dir / "src", self.dir / "p.zip")
        self.assertEqual(zipfile.ZipFile(self.dir / "p.zip").namelist()[-1], "a/install.json")

    def test_macos_target(self):
        shown = "lib (architecture x86_64):\nLoad command 9\n      cmd LC_BUILD_VERSION\n platform MACOS\n    minos {}\n      sdk 15.2\n   ntools 1\n     tool LD\n  version 1167.5\n"
        package.check_macos_target(shown.format("11.0"), "11.00")
        for bad in (shown.format("15.0"), shown.format("11.0") + shown.format("15.0"), "nothing"):
            with self.assertRaises(SystemExit):
                package.check_macos_target(bad, "11.00")

    def test_refuses_links(self):
        (self.dir / "src").mkdir()
        (self.dir / "src/link").symlink_to("/etc/passwd")
        with self.assertRaises(SystemExit):
            package.make_zip(self.dir / "src", self.dir / "p.zip")


class EditorLibrary(Scratch):
    def setUp(self):
        super().setUp()
        (self.dir / "bin/windows").mkdir(parents=True)
        shutil.copyfile(package.GAME / "bin/omniabus.gdextension", self.dir / "bin/omniabus.gdextension")
        self.release = self.dir / "bin/windows/omniabus.windows.template_release.x86_64.dll"
        self.debug = self.dir / "bin/windows/omniabus.windows.template_debug.x86_64.dll"
        patch = mock.patch.object(package, "GAME", self.dir)
        patch.start()
        self.addCleanup(patch.stop)

    def test_release_library_stands_in_for_a_missing_one_only(self):
        self.release.write_text("release")
        with package.library_for_editor("windows-x86_64"):
            self.assertEqual(self.debug.read_text(), "release")
        self.assertFalse(self.debug.exists())
        self.debug.write_text("own")
        with package.library_for_editor("windows-x86_64"):
            self.assertEqual(self.debug.read_text(), "own")
        self.assertTrue(self.debug.exists())

    def test_without_a_release_library(self):
        with self.assertRaises(SystemExit), package.library_for_editor("windows-x86_64"):
            pass


class SmokeCheck(Scratch):
    def test_verdict(self):
        ok = "Godot\nsmoke: OK (0.4.0-test.112, linux-x86_64)\n"
        self.assertEqual(smoke.verdict(0, ok), "")
        self.assertIn("exit code", smoke.verdict(1, ok))
        self.assertIn("smoke: OK", smoke.verdict(0, "Godot\n"))
        self.assertIn("SCRIPT ERROR", smoke.verdict(0, "SCRIPT ERROR: x\n" + ok))

    def test_content(self):
        for platform in package.PLATFORMS.values():
            folder = self.dir / platform
            for name in smoke.expected(platform, 112):
                (folder / name).parent.mkdir(parents=True, exist_ok=True)
                (folder / name).write_text(json.dumps({"build": 112, "channel": "test", "platform": platform}))
            install, program = smoke.check_files(folder)
            self.assertEqual(install["platform"], platform)
            self.assertTrue(program.is_file())
            (folder / "stray").write_text("")
            with self.assertRaises(SystemExit):
                smoke.check_files(folder)


@unittest.skipUnless(sys.platform == "linux" and shutil.which("g++"), "needs g++ on Linux")
class Launcher(Scratch):
    """The real launcher with a shell script as the game. Windows: smoke.py on the package."""

    @classmethod
    def setUpClass(cls):
        cls.build = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.build.cleanup)
        cls.binary = Path(cls.build.name) / "OmniaBus"
        subprocess.run(["g++", "-std=c++17", str(ROOT / "launcher/launcher.cpp"), "-o", str(cls.binary)], check=True)

    def setUp(self):
        super().setUp()
        self.root = self.dir / "Meine Spiele für Busse"
        self.root.mkdir()
        shutil.copy(self.binary, self.root / "OmniaBus")

    def add(self, name, body='echo "$0"; for a in "$@"; do echo "[$a]"; done', complete=True):
        folder = self.root / "versions" / name
        folder.mkdir(parents=True)
        (folder / "omniabus-game").write_text("#!/bin/sh\n" + body + "\n")
        (folder / "omniabus-game").chmod(0o755)
        (folder / "omniabus-game.pck").touch()
        (folder / "libomniabus.so").touch()
        if complete:
            (folder / "install.json").write_text("{}")

    def state(self, text):
        (self.root / "state.json").write_text(text)

    def run_it(self, *args):
        return subprocess.run([self.root / "OmniaBus", *args], capture_output=True, text=True, timeout=20, cwd="/",
                              env={k: v for k, v in os.environ.items() if k not in ("DISPLAY", "WAYLAND_DISPLAY")})

    def version(self, *args):
        r = self.run_it(*args)
        self.assertEqual(r.returncode, 0, r.stderr)
        return Path(r.stdout.splitlines()[0]).parent.name

    def test_starts_current_with_arguments(self):
        self.add("112")
        self.add("113")
        self.state('{"schema":1,"current":112}')
        r = self.run_it("--headless", "--", "a b", "", 'q"x')
        self.assertEqual(r.stdout.splitlines()[1:], ["[--headless]", "[--]", "[a b]", "[]", '[q"x]'])
        self.assertEqual(self.version(), "112")

    def test_falls_back_to_newest_complete(self):
        self.add("99")
        self.add("112")
        self.add("113", complete=False)
        self.add("114.part")
        for text in (None, "", "garbage", '{"current":500}', '{"current":113}', '{"current":"112"}'):
            if text is not None:
                self.state(text)
            self.assertEqual(self.version(), "112", text)

    def test_damaged_version_gives_way_to_an_intact_one(self):
        for missing in ("omniabus-game.pck", "libomniabus.so", "omniabus-game"):
            with self.subTest(missing):
                shutil.rmtree(self.root / "versions", ignore_errors=True)
                self.add("112")
                self.add("113")
                self.state('{"current":113}')
                (self.root / "versions/113" / missing).unlink()
                self.assertEqual(self.version(), "112")

    def test_not_executable(self):
        self.add("112")
        (self.root / "versions/112/omniabus-game").chmod(0o644)
        r = self.run_it()
        self.assertEqual(r.returncode, 70)
        self.assertIn("nicht ausführbar", r.stderr)

    def test_message_box(self):
        """Started without a terminal on a desktop: the first tool that exists shows the text."""
        bin_dir = self.dir / "bin"
        bin_dir.mkdir()
        (bin_dir / "kdialog").write_text(f'#!/bin/sh\necho "$2" > "{self.dir}/shown"\n')
        (bin_dir / "kdialog").chmod(0o755)
        r = subprocess.run([self.root / "OmniaBus"], stderr=subprocess.DEVNULL, env={"DISPLAY": ":99", "PATH": str(bin_dir)}, timeout=20)
        self.assertEqual(r.returncode, 70)
        self.assertIn("neu entpacken", (self.dir / "shown").read_text())

    def test_smoke_ends_a_game_that_hangs(self):
        self.add("112", f"echo started; echo $$ > '{self.dir}/pid'; sleep 30")
        with mock.patch.object(smoke, "TIMEOUT", 1):
            code, log = smoke.start(self.root / "OmniaBus", self.dir)
        self.assertEqual(code, -1)
        self.assertIn("started", log)
        self.assertIn("no end after", log)
        stat = Path("/proc", (self.dir / "pid").read_text().strip(), "stat")
        for _ in range(100):  # killed, but init may take a moment to collect it
            try:
                if stat.read_text().rsplit(")", 1)[1].split()[0] == "Z":
                    return
            except (FileNotFoundError, ProcessLookupError):
                return
            time.sleep(0.05)
        self.fail("the game is still running")

    def test_nothing_to_start(self):
        r = self.run_it()
        self.assertEqual(r.returncode, 70)
        self.assertIn("neu entpacken", r.stderr)

    def test_exit_code(self):
        self.add("112", "exit 3")
        self.assertEqual(self.run_it().returncode, 3)
        shutil.rmtree(self.root / "versions")
        self.add("112", "kill -SEGV $$")
        self.assertEqual(self.run_it().returncode, 128 + signal.SIGSEGV)

    def test_terminate_reaches_the_game(self):
        self.add("112", "trap 'exit 5' TERM; echo up; i=0; while [ $i -lt 200 ]; do sleep 0.05; i=$((i+1)); done")
        p = subprocess.Popen([self.root / "OmniaBus"], stdout=subprocess.PIPE, text=True)
        self.addCleanup(p.stdout.close)
        p.stdout.readline()
        p.terminate()
        self.assertEqual(p.wait(10), 5)

    def test_terminate_at_once_leaves_no_game_behind(self):
        """The signal comes before the launcher has looked at its new child (seen on a busy machine)."""
        self.add("112", "trap 'exit 5' TERM; kill -TERM $PPID; i=0; while [ $i -lt 200 ]; do sleep 0.05; i=$((i+1)); done")
        for _ in range(20):
            self.assertEqual(subprocess.run([self.root / "OmniaBus"]).returncode, 5)

    def test_writes_nothing(self):
        self.add("112")
        self.state('{"schema":1,"current":112}')
        before = sorted((p, p.stat().st_mtime_ns) for p in self.root.rglob("*"))
        self.version()
        self.assertEqual(before, sorted((p, p.stat().st_mtime_ns) for p in self.root.rglob("*")))


if __name__ == "__main__":
    unittest.main()
