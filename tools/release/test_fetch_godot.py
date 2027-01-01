"""Tests of fetch_godot.py and of the two places that pin the engine (python3 -m unittest)."""

import hashlib
import json
import re
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import fetch_godot  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent.parent


class FetchTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.source = self.dir / "source.zip"
        with zipfile.ZipFile(self.source, "w") as z:
            info = zipfile.ZipInfo("godot")
            info.create_system = 3
            info.external_attr = 0o100755 << 16
            z.writestr(info, "engine")
        self.url = self.source.as_uri()
        self.sha = hashlib.sha512(self.source.read_bytes()).hexdigest()
        self.target = self.dir / "cache" / "godot.zip"

    def test_wrong_hash_is_refused_and_leaves_nothing(self):
        with self.assertRaises(SystemExit):
            fetch_godot.fetch(self.url, "0" * 128, self.target)
        self.assertEqual(list(self.target.parent.iterdir()), [])

    def test_a_changed_cached_archive_is_replaced(self):
        self.target.parent.mkdir()
        self.target.write_bytes(b"something else")
        fetch_godot.fetch(self.url, self.sha, self.target)
        self.assertEqual(self.target.read_bytes(), self.source.read_bytes())

    def test_a_good_cached_archive_needs_no_download(self):
        fetch_godot.fetch(self.url, self.sha, self.target)
        self.source.unlink()
        self.assertEqual(fetch_godot.fetch(self.url, self.sha, self.target), self.target)

    @unittest.skipIf(sys.platform == "win32", "no executable bit")
    def test_programs_stay_executable(self):
        fetch_godot.unpack(self.source, self.dir / "out")
        self.assertTrue((self.dir / "out/godot").stat().st_mode & 0o100)


class PinTest(unittest.TestCase):
    def test_same_engine_as_the_linux_tests(self):
        pins = json.loads((ROOT / "tools/release/godot.json").read_text())
        ci = (ROOT / ".github/workflows/tests.yml").read_text()
        self.assertEqual(re.search(r"GODOT_VERSION: (\S+)", ci)[1], pins["version"])
        self.assertEqual(re.search(r"GODOT_SHA512: (\S+)", ci)[1], pins["editors"]["linux"]["sha512"])


if __name__ == "__main__":
    unittest.main()
