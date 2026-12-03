#!/usr/bin/env python3
"""Fetches the official vehicle packages pinned in game/vehicles/official.toml.

Each pin names a GitHub release archive ("<id>-<version>.zip", package.toml at the zip root) and
its sha256. The archive is downloaded, its hash checked BEFORE it is opened, its entries checked
(safe relative paths, regular files, allowed file types, size and compression limits, ADR 0015)
and it is unpacked to game/vehicles/<id>/ (git-ignored). Godot must not import the model there
(the game loads it at runtime), so every importable file gets a "keep" .import file: exports then
ship it unchanged.

Usage:
  tools/fetch_official_packages.py [--dest DIR] [--pins FILE] [--force]
  tools/fetch_official_packages.py --list            # print the installed directories
Exit code 0 on success, 1 on any error. Python 3.11+, standard library only.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import re
import shutil
import stat
import sys
import tomllib
import urllib.request
import zipfile
import zlib
from pathlib import Path, PurePosixPath

REPO = Path(__file__).resolve().parent.parent
PINS = REPO / "game" / "vehicles" / "official.toml"
DEST = REPO / "game" / "vehicles"
STAMP = ".official-sha256"  # in each installed package: the archive hash it came from

MAX_ARCHIVE = 256 * 1024 * 1024
MAX_UNPACKED = 512 * 1024 * 1024
MAX_FILES = 2000
MAX_RATIO = 200  # per-file compression ratio (zip bombs)
ALLOWED_SUFFIXES = {".toml", ".lua", ".glb", ".png", ".jpg", ".jpeg", ".webp", ".ktx2", ".md", ".txt"}
ALLOWED_NAMES = re.compile(r"^(LICENSE|LICENCE|COPYING|CREDITS|README|NOTICE|AUTHORS)([.-][A-Za-z0-9.-]+)?$")
IMPORTABLE = {".glb", ".png", ".jpg", ".jpeg", ".webp", ".ktx2"}
WINDOWS_RESERVED = re.compile(r"^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\..*)?$", re.IGNORECASE)
ID_RE = re.compile(r"^[a-z0-9_-]+(\.[a-z0-9_-]+)+$")
SHA_RE = re.compile(r"^[0-9a-f]{64}$")
TAG_RE = re.compile(r"^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z.-]+)?$")
REPO_RE = re.compile(r"^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")
KEEP_IMPORT = '[remap]\n\nimporter="keep"\n'


class FetchError(Exception):
	pass


def load_pins(path: Path) -> list[dict]:
	"""The [[package]] entries of official.toml, checked."""
	with path.open("rb") as f:
		data = tomllib.load(f)
	if data.get("format") != 1:
		raise FetchError(f"{path}: format must be 1")
	unknown = set(data) - {"format", "package"}
	if unknown:
		raise FetchError(f"{path}: unknown keys {sorted(unknown)}")
	pins = data.get("package", [])
	seen = set()
	for i, p in enumerate(pins):
		where = f"{path.name}: package[{i}]"
		keys = {"id", "repository", "tag", "archive", "sha256"}
		if set(p) != keys:
			raise FetchError(f"{where}: needs exactly the keys {sorted(keys)}")
		if not ID_RE.fullmatch(p["id"]) or p["id"] in seen or p["id"] == "default":
			raise FetchError(f"{where}: id {p['id']!r} is not a unique package id")
		seen.add(p["id"])
		if not REPO_RE.fullmatch(p["repository"]):
			raise FetchError(f"{where}: repository must be https://github.com/<owner>/<repo>")
		if not TAG_RE.fullmatch(p["tag"]):
			raise FetchError(f"{where}: tag must be v<semantic version>")
		if p["archive"] != f"{p['id']}-{p['tag'][1:]}.zip":
			raise FetchError(f"{where}: archive must be \"{p['id']}-{p['tag'][1:]}.zip\"")
		if not SHA_RE.fullmatch(p["sha256"]):
			raise FetchError(f"{where}: sha256 must be 64 lowercase hex digits")
	return pins


def archive_url(pin: dict) -> str:
	return f"{pin['repository']}/releases/download/{pin['tag']}/{pin['archive']}"


def download(url: str) -> bytes:
	req = urllib.request.Request(url, headers={"User-Agent": "omniabus-fetch-official-packages"})
	with urllib.request.urlopen(req, timeout=120) as r:
		data = r.read(MAX_ARCHIVE + 1)
	if len(data) > MAX_ARCHIVE:
		raise FetchError(f"{url}: larger than {MAX_ARCHIVE} bytes")
	return data


def check_entry_name(name: str) -> str | None:
	"""Problem with a zip entry name, or None."""
	if not name or len(name) > 256 or name.startswith("/") or "\\" in name or ":" in name:
		return "must be a relative path with '/' (no '\\', ':' or leading '/')"
	if any(ord(c) < 0x20 or ord(c) == 0x7F for c in name):
		return "contains control characters"
	parts = name.rstrip("/").split("/")
	if any(p in ("", ".", "..") for p in parts):
		return "contains empty, '.' or '..' parts"
	if any(WINDOWS_RESERVED.match(p) or p.endswith((" ", ".")) for p in parts):
		return "contains a name Windows refuses"
	return None


def allowed_file(name: str) -> bool:
	p = PurePosixPath(name)
	return p.suffix.lower() in ALLOWED_SUFFIXES or bool(ALLOWED_NAMES.match(p.name))


def check_archive(data: bytes, pin: dict) -> list[zipfile.ZipInfo]:
	"""Verifies hash, entries and that the manifest matches the pin; returns the file entries."""
	digest = hashlib.sha256(data).hexdigest()
	if digest != pin["sha256"]:
		raise FetchError(f"{pin['archive']}: sha256 {digest} does not match the pin {pin['sha256']}")
	files, manifest = check_entries(data, pin["archive"])
	if manifest.get("id") != pin["id"]:
		raise FetchError(f"{pin['archive']}: package.toml id {manifest.get('id')!r} is not the pinned {pin['id']!r}")
	if "v" + str(manifest.get("version")) != pin["tag"]:
		raise FetchError(f"{pin['archive']}: package.toml version {manifest.get('version')!r} does not match tag {pin['tag']}")
	return files


def check_entries(data: bytes, label: str) -> tuple[list[zipfile.ZipInfo], dict]:
	"""The rules every package archive must meet (ADR 0015); returns file entries and manifest."""
	pin = {"archive": label}
	try:
		zf = zipfile.ZipFile(io.BytesIO(data))
	except zipfile.BadZipFile as e:
		raise FetchError(f"{label}: not a zip archive ({e})") from e
	infos = zf.infolist()
	if len(infos) > MAX_FILES:
		raise FetchError(f"{pin['archive']}: more than {MAX_FILES} entries")
	files, lower, total = [], set(), 0
	for info in infos:
		problem = check_entry_name(info.filename)
		if problem:
			raise FetchError(f"{pin['archive']}: {info.filename!r}: {problem}")
		key = info.filename.rstrip("/").lower()
		if key in lower:
			raise FetchError(f"{pin['archive']}: {info.filename!r}: names differ only in case")
		lower.add(key)
		if info.is_dir():
			continue
		mode = info.external_attr >> 16
		if stat.S_IFMT(mode) and not stat.S_ISREG(mode):  # no type bits (e.g. Windows zips) = a file
			raise FetchError(f"{pin['archive']}: {info.filename!r}: not a regular file")
		if info.flag_bits & 0x1:
			raise FetchError(f"{pin['archive']}: {info.filename!r}: encrypted")
		if info.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED):
			raise FetchError(f"{pin['archive']}: {info.filename!r}: only stored/deflate entries are allowed")
		if not allowed_file(info.filename):
			raise FetchError(f"{pin['archive']}: {info.filename!r}: file type not allowed in a package")
		if info.file_size > MAX_RATIO * max(info.compress_size, 1) and info.file_size > 1024 * 1024:
			raise FetchError(f"{pin['archive']}: {info.filename!r}: compression ratio above {MAX_RATIO}")
		total += info.file_size
		files.append(info)
	if total > MAX_UNPACKED:
		raise FetchError(f"{pin['archive']}: unpacks to more than {MAX_UNPACKED} bytes")
	names = {i.filename for i in files}
	if "package.toml" not in names:
		raise FetchError(f"{pin['archive']}: no package.toml at the archive root")
	return files, tomllib.loads(zf.read("package.toml").decode("utf-8"))


def install(data: bytes, pin: dict, dest: Path) -> Path:
	"""Checks the archive and unpacks it to dest/<id> (replacing an older copy)."""
	return unpack(data, check_archive(data, pin), pin["archive"], dest / pin["id"], pin["sha256"])


def unpack(data: bytes, files: list[zipfile.ZipInfo], label: str, target: Path, stamp: str | None) -> Path:
	"""Unpacks checked entries to target via a temporary sibling directory."""
	pin = {"archive": label, "id": target.name}
	dest = target.parent
	dest.mkdir(parents=True, exist_ok=True)
	zf = zipfile.ZipFile(io.BytesIO(data))
	tmp = dest / (pin["id"] + ".new")
	if tmp.exists():
		shutil.rmtree(tmp)
	tmp.mkdir(parents=True)
	try:
		for info in files:
			out = tmp / info.filename
			out.parent.mkdir(parents=True, exist_ok=True)
			with zf.open(info) as src, out.open("wb") as dst:
				written = 0
				while chunk := src.read(1 << 20):
					written += len(chunk)
					if written > info.file_size:
						raise FetchError(f"{pin['archive']}: {info.filename!r}: larger than declared")
					dst.write(chunk)
			if out.suffix.lower() in IMPORTABLE:
				out.with_name(out.name + ".import").write_text(KEEP_IMPORT)
		if stamp:
			(tmp / STAMP).write_text(stamp + "\n")
		if target.exists():
			shutil.rmtree(target)
		tmp.rename(target)
	finally:
		if tmp.exists():
			shutil.rmtree(tmp)
	return target


def installed_hash(target: Path) -> str | None:
	stamp = target / STAMP
	return stamp.read_text().strip() if stamp.is_file() else None


def main(argv: list[str]) -> int:
	parser = argparse.ArgumentParser(description="Fetch the official vehicle packages pinned in game/vehicles/official.toml.")
	parser.add_argument("--pins", type=Path, default=PINS)
	parser.add_argument("--dest", type=Path, default=DEST)
	parser.add_argument("--force", action="store_true", help="download even if the pinned version is installed")
	parser.add_argument("--list", action="store_true", help="print the package directories and exit")
	parser.add_argument("--unpack", nargs=2, metavar=("ZIP", "DIR"),
			help="check a package archive with the same rules (no pin) and unpack it to DIR (CI)")
	args = parser.parse_args(argv)
	if args.unpack:
		zip_path, target = Path(args.unpack[0]), Path(args.unpack[1])
		try:
			data = zip_path.read_bytes()
			if len(data) > MAX_ARCHIVE:
				raise FetchError(f"{zip_path}: larger than {MAX_ARCHIVE} bytes")
			files, _ = check_entries(data, zip_path.name)
			unpack(data, files, zip_path.name, target, None)
		except (FetchError, OSError, zipfile.BadZipFile, tomllib.TOMLDecodeError, UnicodeDecodeError, zlib.error, EOFError) as e:
			print(f"fetch_official_packages: {e}", file=sys.stderr)
			return 1
		print(f"{zip_path}: unpacked to {target}")
		return 0
	try:
		pins = load_pins(args.pins)
	except (FetchError, tomllib.TOMLDecodeError, OSError) as e:
		print(f"fetch_official_packages: {e}", file=sys.stderr)
		return 1
	if args.list:
		for pin in pins:
			print(args.dest / pin["id"])
		return 0
	failed = False
	for pin in pins:
		target = args.dest / pin["id"]
		if not args.force and installed_hash(target) == pin["sha256"]:
			print(f"{pin['id']} {pin['tag']}: up to date")
			continue
		try:
			install(download(archive_url(pin)), pin, args.dest)
			print(f"{pin['id']} {pin['tag']}: installed to {target}")
		except (FetchError, OSError, zipfile.BadZipFile, tomllib.TOMLDecodeError, UnicodeDecodeError, zlib.error, EOFError) as e:
			print(f"fetch_official_packages: {pin['id']}: {e}", file=sys.stderr)
			failed = True
	if not pins:
		print("no official packages pinned")
	return 1 if failed else 0


if __name__ == "__main__":
	sys.exit(main(sys.argv[1:]))
