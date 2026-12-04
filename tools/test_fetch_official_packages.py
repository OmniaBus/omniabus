"""Tests for tools/fetch_official_packages.py (run by tools/run_tests.sh, no network)."""

import hashlib
import json
import re
import struct
import tomllib
import zlib
import io
import stat
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import fetch_official_packages as fop  # noqa: E402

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


def pin_for(data: bytes) -> dict:
	return {"id": "omniabus.bus-linz-ag", "repository": "https://github.com/OmniaBus/bus-linz-ag",
			"tag": "v0.1.0", "archive": "omniabus.bus-linz-ag-0.1.0.zip", "sha256": hashlib.sha256(data).hexdigest()}


GOOD = {"package.toml": MANIFEST, "vehicle.toml": "", "model.glb": b"glTF", "scripts/doors.lua": "",
		"LICENSE": "", "LICENSES/MIT.txt": "", "CREDITS.md": "", "README.md": "", "textures/a.png": b"png"}


class FetchTests(unittest.TestCase):
	def setUp(self):
		self.tmp = tempfile.TemporaryDirectory()
		self.dest = Path(self.tmp.name)

	def tearDown(self):
		self.tmp.cleanup()

	def test_installs_a_valid_archive(self):
		data = make_zip(GOOD)
		target = fop.install(data, pin_for(data), self.dest)
		self.assertEqual(target, self.dest / "omniabus.bus-linz-ag")
		self.assertEqual((target / "package.toml").read_text(), MANIFEST)
		self.assertTrue((target / "LICENSES/MIT.txt").is_file())
		self.assertEqual((target / "model.glb.import").read_text(), fop.KEEP_IMPORT, "Godot keeps the model as is")
		self.assertTrue((target / "textures/a.png.import").is_file())
		self.assertFalse((target / "package.toml.import").exists())
		self.assertEqual(fop.installed_hash(target), pin_for(data)["sha256"])
		# Reinstall replaces the old copy, leaves no temp directory.
		(target / "stale.lua").write_text("")
		fop.install(data, pin_for(data), self.dest)
		self.assertFalse((target / "stale.lua").exists())
		self.assertEqual(sorted(p.name for p in self.dest.iterdir()), ["omniabus.bus-linz-ag"])

	def test_hash_is_checked_before_opening(self):
		data = make_zip(GOOD)
		pin = pin_for(data)
		pin["sha256"] = "0" * 64
		with self.assertRaisesRegex(fop.FetchError, "does not match the pin"):
			fop.install(data, pin, self.dest)
		self.assertEqual(list(self.dest.iterdir()), [])

	def refused(self, files, pattern, symlink=None, pin_edit=None):
		data = make_zip(files, symlink)
		pin = pin_for(data)
		if pin_edit:
			pin_edit(pin)
		with self.assertRaisesRegex(fop.FetchError, pattern):
			fop.install(data, pin, self.dest)
		self.assertFalse((self.dest / "omniabus.bus-linz-ag").exists())

	def test_refuses_unsafe_or_wrong_archives(self):
		self.refused({**GOOD, "../evil.lua": ""}, r"'\.\.' parts")
		self.refused({**GOOD, "/abs.lua": ""}, "relative path")
		self.refused({**GOOD, "a\\b.lua": ""}, "relative path")
		self.refused({**GOOD, "run.sh": ""}, "file type not allowed")
		self.refused({**GOOD, "scripts/Doors.lua": ""} | {"scripts/doors.lua": ""}, "differ only in case")
		self.refused({**GOOD, "con.txt": ""}, "Windows refuses")
		self.refused(GOOD, "not a regular file", symlink="link.lua")
		self.refused({k: v for k, v in GOOD.items() if k != "package.toml"} | {"pkg/package.toml": MANIFEST},
				"no package.toml at the archive root")
		self.refused({**GOOD, "package.toml": 'id = "someone.else"\nversion = "0.1.0"\n'}, "not the pinned")
		self.refused({**GOOD, "package.toml": 'id = "omniabus.bus-linz-ag"\nversion = "0.2.0"\n'}, "does not match tag")
		self.refused({**GOOD, "big.txt": "0" * (8 * 1024 * 1024)}, "compression ratio")

	def test_pins_file_is_strict(self):
		pins = self.dest / "official.toml"
		good = ('format = 1\n[[package]]\nid = "omniabus.bus-linz-ag"\nrepository = "https://github.com/OmniaBus/bus-linz-ag"\n'
				'tag = "v0.1.0"\narchive = "omniabus.bus-linz-ag-0.1.0.zip"\nsha256 = "' + "a" * 64 + '"\n')
		pins.write_text(good)
		[pin] = fop.load_pins(pins)
		self.assertEqual(fop.archive_url(pin),
				"https://github.com/OmniaBus/bus-linz-ag/releases/download/v0.1.0/omniabus.bus-linz-ag-0.1.0.zip")
		for bad, pattern in [
			(good.replace('tag = "v0.1.0"', 'tag = "0.1.0"'), "tag"),
			(good.replace("-0.1.0.zip", "-0.2.0.zip"), "archive"),
			(good.replace("a" * 64, "A" * 64), "sha256"),
			(good.replace("https://github.com/", "http://github.com/"), "repository"),
			(good + 'extra = 1\n', "exactly the keys"),
			(good.replace("format = 1", "format = 2"), "format"),
		]:
			pins.write_text(bad)
			with self.assertRaisesRegex(fop.FetchError, pattern):
				fop.load_pins(pins)

	def test_unpack_command_checks_without_a_pin(self):
		zip_path = self.dest / "pkg.zip"
		zip_path.write_bytes(make_zip(GOOD))
		self.assertEqual(fop.main(["--unpack", str(zip_path), str(self.dest / "out")]), 0)
		self.assertTrue((self.dest / "out/package.toml").is_file())
		self.assertFalse((self.dest / "out" / fop.STAMP).exists(), "no pin, no stamp")
		zip_path.write_bytes(make_zip(GOOD, symlink="link.lua"))
		self.assertEqual(fop.main(["--unpack", str(zip_path), str(self.dest / "bad")]), 1)
		self.assertFalse((self.dest / "bad").exists())

	def test_repository_pins_parse(self):
		self.assertIsInstance(fop.load_pins(fop.PINS), list)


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
					files, _ = fop.check_entries(data, "v.zip")
					fop.unpack(data, files, "v.zip", Path(tmp) / "out", None)
				except fop.FetchError as e:
					problem = str(e)
				if case["expect"] == "ok":
					self.assertEqual(problem, "", case["case"])
				else:
					self.assertRegex(problem, re.compile(case["error"], re.IGNORECASE), case["case"])


if __name__ == "__main__":
	unittest.main()
