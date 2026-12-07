"""Tests for tools/package_archive.py (run by tools/run_tests.sh, no network)."""

import json
import re
import struct
import zlib
import io
import stat
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import package_archive as pa  # noqa: E402

MANIFEST = 'id = "omniabus.bus-linz-ag"\nversion = "0.1.0"\n'


def make_zip(files: dict, symlink: str | None = None) -> bytes:
	buf = io.BytesIO()
	with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as z:
		for name, data in files.items():
			z.writestr(name, data)
		if symlink:
			info = zipfile.ZipInfo(symlink)
			info.external_attr = (stat.S_IFLNK | 0o777) << 16
			z.writestr(info, "/etc/passwd")
	return buf.getvalue()


GOOD = {"package.toml": MANIFEST, "vehicle.toml": "", "model.glb": b"glTF", "scripts/doors.lua": "",
		"LICENSE": "", "LICENSES/MIT.txt": "", "CREDITS.md": "", "README.md": "", "textures/a.png": b"png"}


class UnpackTests(unittest.TestCase):
	def setUp(self):
		self.tmp = tempfile.TemporaryDirectory()
		self.dest = Path(self.tmp.name)

	def tearDown(self):
		self.tmp.cleanup()

	def unpack(self, files, symlink=None) -> int:
		zip_path = self.dest / "pkg.zip"
		zip_path.write_bytes(make_zip(files, symlink))
		return pa.main(["--unpack", str(zip_path), str(self.dest / "out")])

	def test_unpacks_a_valid_archive(self):
		self.assertEqual(self.unpack(GOOD), 0)
		target = self.dest / "out"
		self.assertEqual((target / "package.toml").read_text(), MANIFEST)
		self.assertTrue((target / "LICENSES/MIT.txt").is_file())
		self.assertEqual((target / "model.glb.import").read_text(), pa.KEEP_IMPORT, "Godot keeps the model as is")
		self.assertTrue((target / "textures/a.png.import").is_file())
		self.assertFalse((target / "package.toml.import").exists())
		# Unpacking again replaces the old copy and leaves no temp directory.
		(target / "stale.lua").write_text("")
		self.assertEqual(self.unpack(GOOD), 0)
		self.assertFalse((target / "stale.lua").exists())
		self.assertEqual(sorted(p.name for p in self.dest.iterdir()), ["out", "pkg.zip"])

	def refused(self, files, pattern, symlink=None):
		data = make_zip(files, symlink)
		with self.assertRaisesRegex(pa.ArchiveError, pattern):
			pa.check_entries(data, "pkg.zip")
		self.assertEqual(self.unpack(files, symlink), 1)
		self.assertFalse((self.dest / "out").exists())

	def test_refuses_unsafe_archives(self):
		self.refused({**GOOD, "../evil.lua": ""}, r"'\.\.' parts")
		self.refused({**GOOD, "/abs.lua": ""}, "relative path")
		self.refused({**GOOD, "a\\b.lua": ""}, "relative path")
		self.refused({**GOOD, "run.sh": ""}, "file type not allowed")
		self.refused({**GOOD, "scripts/Doors.lua": ""} | {"scripts/doors.lua": ""}, "differ only in case")
		self.refused({**GOOD, "con.txt": ""}, "Windows refuses")
		self.refused(GOOD, "not a regular file", symlink="link.lua")
		self.refused({k: v for k, v in GOOD.items() if k != "package.toml"} | {"pkg/package.toml": MANIFEST},
				"no package.toml at the archive root")
		self.refused({**GOOD, "big.txt": "0" * (8 * 1024 * 1024)}, "compression ratio")


VECTORS = Path(__file__).resolve().parent.parent / "tests" / "fixtures" / "archives" / "vectors.json"


def write_vector_zip(entries: list) -> bytes:
	"""The minimal stored-entry writer of game/tests/framework/zip_fixture.gd (same bytes)."""
	out, central = bytearray(), bytearray()
	for e in entries:
		data = bytes.fromhex(e["data_hex"]) if "data_hex" in e else e.get("data", "").encode()
		name = bytes.fromhex(e["name_hex"]) if "name_hex" in e else e["name"].encode()
		extra = bytes.fromhex(e.get("extra_hex", ""))
		crc = zlib.crc32(data)
		csize, usize = e.get("csize", len(data)), e.get("usize", len(data))
		flags, method = e.get("flags", 0x800), e.get("method", 0)
		offset = len(out)
		out += struct.pack("<IHHHHHIIIHH", 0x04034B50, 20, flags, method, 0, 0x21, crc, csize, usize, len(name), len(extra))
		out += name + extra + data
		central += struct.pack("<IHHHHHHIIIHHHHHII", 0x02014B50, e.get("made_by", 0x031E), 20, flags, method, 0, 0x21,
				crc, csize, usize, len(name), len(extra), 0, 0, 0, e.get("attr", 0x81A40000), offset)
		central += name + extra
	cd_offset = len(out)
	out += central
	out += struct.pack("<IHHHHIIH", 0x06054B50, 0, 0, len(entries), len(entries), len(central), cd_offset, 0)
	return bytes(out)


def mutate(data: bytes, how: str) -> bytes:
	eocd, body = data[-22:], data[:-22]
	if how == "comment":
		return body + eocd[:20] + struct.pack("<H", 4) + b"note"
	if how == "count":
		n = struct.unpack("<H", eocd[10:12])[0] - 1
		return body + eocd[:8] + struct.pack("<HH", n, n) + eocd[12:]
	if how == "disk":
		return body + eocd[:4] + struct.pack("<H", 1) + eocd[6:]
	if how == "gap":
		return body + b"\0\0\0\0" + eocd
	if how == "local_method":
		return data[:8] + struct.pack("<H", 8) + data[10:]
	raise ValueError(how)


class SharedVectorTests(unittest.TestCase):
	def test_shared_vectors(self):
		"""The same cases as the game installer (game/tests/unit/test_package_archive.gd)."""
		cases = json.loads(VECTORS.read_text())["cases"]
		self.assertGreater(len(cases), 40)
		for case in cases:
			data = write_vector_zip(case["entries"])
			if "mutate" in case:
				data = mutate(data, case["mutate"])
			with self.subTest(case=case["case"]), tempfile.TemporaryDirectory() as tmp:
				problem = ""
				try:
					files, _ = pa.check_entries(data, "v.zip")
					pa.unpack(data, files, "v.zip", Path(tmp) / "out")
				except pa.ArchiveError as e:
					problem = str(e)
				if case["expect"] == "ok":
					self.assertEqual(problem, "", case["case"])
				else:
					self.assertRegex(problem, re.compile(case["error"], re.IGNORECASE), case["case"])


if __name__ == "__main__":
	unittest.main()
