#!/usr/bin/env python3
"""Validates bus packages (format 0.1 to 0.3) against the JSON Schemas in docs/formats/schemas/.

Usage: tools/validate_bus_package.py [--self-test] <package_dir> [...]

Checks package.toml and the vehicle definition against the schemas, then the rules JSON
Schema cannot express (see the schemas' "$comment"), and that the referenced files
(definition, model, scripts.files) exist. Prints "file: path: message" per error; exit code 1
on any error, 0 otherwise ("OK <dir>"). --self-test first runs built-in negative cases on
copies of game/vehicles/default (mirroring tests/sim/test_bus_package.cpp), then validates the
given directories. The authoritative validator is the game's C++ code
(src/package/bus_package.cpp); keep both in step.

Needs Python 3.11+ (tomllib) and the jsonschema package (exit code 2 without it).
"""

from __future__ import annotations

import argparse
import functools
import json
import math
import re
import shutil
import struct
import sys
import tempfile
import tomllib
from pathlib import Path

try:
	import jsonschema
	from jsonschema.exceptions import ValidationError
except ImportError:
	print("validate_bus_package.py needs the Python package 'jsonschema' (pip install jsonschema)", file=sys.stderr)
	sys.exit(2)

REPO = Path(__file__).resolve().parent.parent
SCHEMA_DIR = REPO / "docs" / "formats" / "schemas"
DEFAULT_PACKAGE = REPO / "game" / "vehicles" / "default"
SUPPORTED_FORMATS = ("0.0", "0.1", "0.2", "0.3")
LISTS = {"doors": "door", "lights": "lamp", "displays": "display", "switches": "switch", "sounds": "sound",
		"instruments": "instrument"}


# ---------------------------------------------------------------------------- schema validation

@functools.lru_cache(maxsize=None)
def _regex(pattern: str) -> re.Pattern:
	# ECMA-262 "$" is the end of the input; Python's "$" also matches before a trailing newline.
	return re.compile(re.sub(r"(?<!\\)\$", r"\\Z", pattern))


def _pattern(validator, pattern, instance, schema):
	if validator.is_type(instance, "string") and not _regex(pattern).search(instance):
		yield ValidationError(f"{instance!r} does not match {pattern!r}")


def _max_length(validator, limit, instance, schema):
	# The game counts bytes (UTF-8), JSON Schema counts code points.
	if validator.is_type(instance, "string") and len(instance.encode("utf-8")) > limit:
		yield ValidationError(f"longer than {limit} bytes")


def _is_integer(checker, instance):
	# A TOML integer only: 2.0 is not an integer (the game uses value_exact<int64_t>).
	return isinstance(instance, int) and not isinstance(instance, bool)


Validator = jsonschema.validators.extend(
	jsonschema.Draft202012Validator,
	{"pattern": _pattern, "maxLength": _max_length},
	type_checker=jsonschema.Draft202012Validator.TYPE_CHECKER.redefine("integer", _is_integer),
)


@functools.lru_cache(maxsize=None)
def _schema(name: str) -> dict:
	return json.loads((SCHEMA_DIR / name).read_text(encoding="utf-8"))


@functools.lru_cache(maxsize=None)
def _validator(name: str):
	schema = _schema(name)
	Validator.check_schema(schema)
	return Validator(schema)


def _unsafe_char(c: str) -> bool:
	o = ord(c)
	return ((o < 0x20 and c != "\t") or 0x7f <= o <= 0x9f or o in (0x2028, 0x2029)
			or 0x202a <= o <= 0x202e or 0x2066 <= o <= 0x2069)


def printable(text: str) -> str:
	"""Escapes what could forge log lines, CI workflow commands (::error ...) or control a
	terminal: C0/C1 controls, line separators, bidi overrides (as the game's util/printable.h)."""
	return "".join("".join(f"\\x{b:02x}" for b in c.encode("utf-8")) if _unsafe_char(c) else c for c in text)


MAX_KEY_DEPTH = 32
MAX_BRACKET_DEPTH = 16


def key_depth_problem(text: str) -> str | None:
	"""Mirror of key_depth_ok in src/package/bus_package.cpp: refuses dotted keys and table
	headers nested deeper than MAX_KEY_DEPTH and arrays/inline tables deeper than
	MAX_BRACKET_DEPTH (the game's TOML parser recurses per level)."""
	line, dots, brackets, quote, header, i, n = 1, 0, 0, "", False, 0, len(text)
	line_start = True
	opened: list[str] = []  # kinds of the open brackets
	if text.startswith("\ufeff"):
		i = 1  # byte order mark, skipped by the game's TOML parser
	while i < n:
		c = text[i]
		if not quote and text[i:i + 3] in ('"""', "'''"):
			delim, q, k = text[i:i + 3], c, i + 3
			while k < n:
				if q == '"' and text[k] == "\\":
					line += text[k + 1:k + 2] == "\n"
					k += 2
					continue
				if text[k:k + 3] == delim:
					k += 3
					extra = 0
					while extra < 2 and k < n and text[k] == q:
						k += 1
						extra += 1
					break
				line += text[k] == "\n"
				k += 1
			i = min(k, n)
			continue
		if quote:
			if c == "\\" and quote == '"':
				i += 2
				continue
			if c in (quote, "\n"):
				quote = ""
		elif c in "\"'":
			quote = c
		elif c == "#":
			end = text.find("\n", i)
			i = n if end < 0 else end
			continue
		elif c == ":" or (c == "-" and i >= 4 and text[i - 4:i].isdigit() and text[i - 4:i].isascii()
				and text[i + 1:i + 2].isdigit()):
			# Mirror of the game: dates and times are not used by the format (toml++ asserts on
			# some malformed ones), so they are refused outside strings.
			return f"line {line}: dates and times are not supported"
		elif c == ".":
			dots += 1
			if dots > MAX_KEY_DEPTH and header:
				return f"line {line}: keys nested deeper than {MAX_KEY_DEPTH} levels"
		elif c == "=":
			if dots > MAX_KEY_DEPTH:
				return f"line {line}: keys nested deeper than {MAX_KEY_DEPTH} levels"
			dots = 0
		elif c == "[" and brackets == 0 and line_start:
			# Table header: the game's TOML parser asserts that a key follows.
			k = i + 2 if text[i + 1:i + 2] == "[" else i + 1
			while k < n and text[k] in " \t":
				k += 1
			nxt = text[k] if k < n else "\n"
			if not (nxt.isascii() and (nxt.isalnum() or nxt in "_-\"'")):
				return f"line {line}: table header without a key"
			brackets, header, dots, opened = 1, True, 0, ["["]
		elif c in "[{":
			brackets += 1
			opened.append(c)
			if brackets > MAX_BRACKET_DEPTH:
				return f"line {line}: arrays or inline tables nested deeper than {MAX_BRACKET_DEPTH} levels"
			header = header or (c == "[" and brackets == 1)
			dots = 0
		elif c in "]}":
			if opened and opened[-1] != ("[" if c == "]" else "{"):
				return f"line {line}: mismatched brackets"
			if opened:
				opened.pop()
			brackets = max(0, brackets - 1)
			dots = 0
			if brackets == 0:
				header = False
		elif c == ",":
			dots = 0
		if c == "\n":
			line, dots, quote, line_start = line + 1, 0, "", True
		elif c not in " \t\r":
			line_start = False
		i += 1
	return None


def format_path(parts) -> str:
	out = ""
	for p in parts:
		out += f"[{p}]" if isinstance(p, int) else (f".{p}" if out else str(p))
	return printable(out)


TYPE_TEXT = {"number": "a number", "integer": "an integer", "string": "a string", "boolean": "true or false",
		"object": "a table", "array": "an array"}


def _describe(e: ValidationError) -> list[tuple[list, str]]:
	path = list(e.absolute_path)
	v = e.validator
	schema = e.schema if isinstance(e.schema, dict) else {}
	if v == "required":
		return [(path + [k], "missing") for k in e.validator_value if isinstance(e.instance, dict) and k not in e.instance]
	if v == "additionalProperties" and e.validator_value is False:
		known = schema.get("properties", {})
		return [(path + [k], "unknown key") for k in e.instance if k not in known]
	if "propertyNames" in e.absolute_schema_path:
		return [(path + [e.instance], "is not a valid package id")]
	custom = schema.get("errorMessage")
	if isinstance(custom, dict):
		custom = custom.get(v)
	if isinstance(custom, str):
		return [(path, custom)]
	if v == "type":
		types = e.validator_value if isinstance(e.validator_value, list) else [e.validator_value]
		return [(path, "must be " + " or ".join(TYPE_TEXT.get(t, t) for t in types))]
	if v in ("minimum", "exclusiveMinimum", "maximum"):
		excl = "exclusiveMinimum" in schema
		text = f"must be {'>' if excl else '>='} {schema.get('exclusiveMinimum', schema.get('minimum'))}"
		if "maximum" in schema:
			text += f" and <= {schema['maximum']}"
		return [(path, f"{text} (got {e.instance})")]
	if v == "enum":
		return [(path, "must be one of " + ", ".join(f'"{x}"' for x in e.validator_value))]
	if v == "const":
		return [(path, f"must be {json.dumps(e.validator_value)}")]
	if v == "minLength":
		return [(path, "must not be empty")]
	if v in ("minItems", "maxItems"):
		lo, hi = schema.get("minItems", 0), schema.get("maxItems")
		return [(path, f"must have {lo}" + (f" to {hi}" if hi != lo else "") + " entries")]
	return [(path, e.message)]


def schema_errors(schema_name: str, data) -> list[tuple[list, str]]:
	out, typed = [], set()
	for e in _validator(schema_name).iter_errors(data):
		described = _describe(e)
		if e.validator == "type":
			typed.update(format_path(p) for p, _ in described)
		out.extend((p, msg, e.validator) for p, msg in described)
	# A value of the wrong type gets only the type error (not also const/enum/range errors).
	return [(p, msg) for p, msg, v in out if v == "type" or format_path(p) not in typed]


# ---------------------------------------------------------------------------- semantic rules

def is_safe_relative_path(path: str) -> bool:
	"""Mirror of omnia::package::is_safe_relative_path (bytes, not code points)."""
	if not path or len(path.encode("utf-8")) > 256 or path[0] == "/" or path[-1] == "/":
		return False
	if any(c in path for c in ("\\", ":")) or "//" in path or any(ord(c) < 0x20 or ord(c) == 0x7f for c in path):
		return False
	return all(part not in (".", "..") for part in path.split("/"))


def _is_number(x) -> bool:
	return isinstance(x, (int, float)) and not isinstance(x, bool)


def _non_finite(node, path, out):
	stack = [(node, path)]  # iterative: hostile files can nest deeply
	while stack:
		node, path = stack.pop()
		if isinstance(node, float) and not math.isfinite(node):
			out.append((path, f"must be a finite number (got {node})"))
		elif isinstance(node, dict):
			stack.extend((v, path + [k]) for k, v in node.items())
		elif isinstance(node, list):
			stack.extend((v, path + [i]) for i, v in enumerate(node))


def vehicle_rules(d: dict) -> list[tuple[list, str]]:
	out: list[tuple[list, str]] = []
	_non_finite(d, [], out)
	engine = d.get("engine")
	if isinstance(engine, dict):
		curve = engine.get("full_load")
		if isinstance(curve, list):
			last = None
			for i, pair in enumerate(curve):
				if not (isinstance(pair, list) and len(pair) == 2 and _is_number(pair[0])):
					continue
				if last is not None and not pair[0] > last:
					out.append((["engine", "full_load", i], "rpm must increase"))
				else:
					last = pair[0]
		idle, gov = engine.get("idle_rpm"), engine.get("governor_rpm")
		if _is_number(idle) and _is_number(gov) and not gov > idle:
			out.append((["engine", "governor_rpm"], "must be above idle_rpm"))
	shifting = (d.get("transmission") or {}).get("shifting") if isinstance(d.get("transmission"), dict) else None
	if isinstance(shifting, dict):
		up, down = shifting.get("upshift_rpm"), shifting.get("downshift_rpm")
		if (isinstance(up, list) and isinstance(down, list) and len(up) == 2 and len(down) == 2
				and all(_is_number(x) for x in up + down) and not (up[0] > down[0] and up[1] > down[1])):
			out.append((["transmission", "shifting", "upshift_rpm"], "must be above downshift_rpm (at both throttle ends)"))
	axles = d.get("axles")
	if isinstance(axles, list) and len(axles) == 2 and all(isinstance(a, dict) for a in axles):
		z0, z1 = axles[0].get("z"), axles[1].get("z")
		if _is_number(z0) and _is_number(z1) and not z1 - z0 > 0.5:
			out.append((["axles"], "must be listed from front to rear (wheelbase > 0.5 m)"))
		ref, other = axles[0].get("tyre"), axles[1].get("tyre")
		tyres = d.get("tyres")
		if isinstance(ref, str) and ref and isinstance(tyres, dict) and ref not in tyres:
			out.append((["tyres"], f"no [tyres.{ref}] for the axles"))
		if isinstance(ref, str) and isinstance(other, str) and other != ref:
			out.append((["axles", 1, "tyre"], "format 0.1 uses one tyre model for all axles"))
	susp = d.get("suspension")
	if isinstance(susp, dict) and isinstance(susp.get("kneeling"), dict):
		low, nominal = susp["kneeling"].get("lowering"), susp.get("nominal_length")
		if _is_number(low) and _is_number(nominal) and low >= nominal:
			out.append((["suspension", "kneeling", "lowering"], f"must be less than suspension.nominal_length ({nominal} m)"))
	out.extend(_loop_rules(d))
	for key in LISTS:
		items = d.get(key)
		if not isinstance(items, list):
			continue
		seen = set()
		for i, item in enumerate(items):
			if not isinstance(item, dict):
				continue
			name = item.get("name")
			if isinstance(name, str) and name:
				if name in seen:
					out.append(([key, i, "name"], f'"{name}" is used twice'))
				seen.add(name)
			if key == "doors":
				angles, nodes = item.get("open_angles"), item.get("nodes")
				if isinstance(angles, list) and len(angles) != (len(nodes) if isinstance(nodes, list) else 0):
					out.append(([key, i, "open_angles"], "needs one angle per entry of nodes"))
			if key == "instruments":
				r = item.get("input_range")
				if isinstance(r, list) and len(r) == 2 and r[0] == r[1]:
					out.append(([key, i, "input_range"], "needs two different values"))
	return out


def _tables(node, *path):
	"""The tables of the array of tables at `path` with their index ([] if the schema refuses it)."""
	for p in path:
		node = node.get(p) if isinstance(node, dict) else None
	return [(i, t) for i, t in enumerate(node) if isinstance(t, dict)] if isinstance(node, list) else []


def _loop_rules(d: dict) -> list[tuple[list, str]]:
	"""[[sound.engine.loops]]: no two alike, one for the outside."""
	out, seen = [], set()
	where = ["sound", "engine", "loops"]
	loops = _tables(d, *where)
	for i, loop in loops:
		key = tuple(repr(float(x) if _is_number(x) else x) for x in (loop.get("rpm"), loop.get("load"), loop.get("view")))
		if key in seen:
			out.append((where + [i, "rpm"], "another loop has the same rpm, load and view"))
		seen.add(key)
	if loops and all(loop.get("view") == "inside" for _, loop in loops):
		out.append((where, 'needs a loop for the outside too (one without view = "inside")'))
	return out


# ---------------------------------------------------------------------------- sound files

# The same limits as src/audio/sample_file.h and game/bus/package_sounds.gd.
MAX_SOUND_BYTES = 8 << 20
MAX_DECODED_BYTES = 64 << 20
SOUND_RATES = (22050, 48000)
LOOP_SECONDS, SHOT_SECONDS = (0.5, 20.0), (0.0, 10.0)
LOOP_EFFECTS = ("air_flow", "reverse_beep")


class SoundError(ValueError):
	pass


def _wav_info(b: bytes) -> tuple[int, int, int]:
	pos, form = 12, None
	while len(b) - pos >= 8:
		tag, length = b[pos:pos + 4], struct.unpack_from("<I", b, pos + 4)[0]
		pos += 8
		if length > len(b) - pos:
			raise SoundError("WAV: cut off (a chunk is longer than the file)")
		if tag == b"fmt ":
			if length < 16:
				raise SoundError("WAV: broken format chunk")
			kind, channels, rate, _, align, bits = struct.unpack_from("<HHIIHH", b, pos)
			if kind == 0xFFFE and length >= 40:
				kind = struct.unpack_from("<H", b, pos + 24)[0]
			if kind != 1 or bits not in (16, 24):
				raise SoundError("WAV: only PCM with 16 or 24 bit is supported")
			if align != channels * bits // 8:
				raise SoundError("WAV: broken format chunk")
			form = (channels, rate, align)
		elif tag == b"data":
			if form is None:
				raise SoundError("WAV: no format before the data")
			return form[0], form[1], length // form[2] if form[2] else 0
		pos += length
		pos += 1 if length & 1 and pos < len(b) else 0
	raise SoundError("WAV: no sound data")


def _ogg_info(b: bytes) -> tuple[int, int, int]:
	pos, end, channels, rate, serial, last = 0, 0, 0, 0, None, False
	while pos < len(b):
		if len(b) - pos < 27 or b[pos:pos + 5] != b"OggS\0":
			raise SoundError("Ogg: broken page")
		segments = b[pos + 26]
		body = pos + 27 + segments
		size = sum(b[pos + 27:body])
		if len(b) < body + size:
			raise SoundError("Ogg: cut off")
		number = b[pos + 14:pos + 18]
		if serial is None:
			if size < 30 or b[body:body + 11] != b"\x01vorbis\0\0\0\0":
				raise SoundError("Ogg: not Vorbis (Opus, FLAC and others are not supported)")
			serial, channels, rate = number, b[body + 11], struct.unpack_from("<I", b, body + 12)[0]
		elif last or number != serial:
			raise SoundError("Ogg: more than one stream in the file")
		granule = struct.unpack_from("<Q", b, pos + 6)[0]
		if granule != 0xFFFFFFFFFFFFFFFF:
			if granule < end:
				raise SoundError("Ogg: broken time stamps")
			end = granule
		last = bool(b[pos + 5] & 4)
		pos = body + size
	if not last:
		raise SoundError("Ogg: cut off")
	return channels, rate, end


def sound_frames(b: bytes, loop: bool) -> int:
	"""Header check of a recording (the game decodes it as well); frames, or SoundError."""
	if b[:4] == b"RIFF" and b[8:12] == b"WAVE":
		channels, rate, frames = _wav_info(b)
	elif b[:4] == b"OggS":
		channels, rate, frames = _ogg_info(b)
	else:
		raise SoundError("neither WAV nor Ogg Vorbis")
	if channels not in (1, 2):
		raise SoundError(f"{channels} channels (mono or stereo only)")
	if not SOUND_RATES[0] <= rate <= SOUND_RATES[1]:
		raise SoundError(f"sample rate {rate} Hz ({SOUND_RATES[0]} to {SOUND_RATES[1]} Hz)")
	low, high = LOOP_SECONDS if loop else SHOT_SECONDS
	if frames == 0 or not low <= frames / rate <= high:
		raise SoundError(f"{frames / rate:.2f} s long ({f'loops: {low} to' if loop else 'at most'} {high} s)")
	return frames


def _sound_files(root: Path, d: dict, out: list):
	"""Every recording the definition names: exists, format, limits."""
	used = [(["sound", "engine", "loops", i, "file"], t.get("file"), True) for i, t in _tables(d, "sound", "engine", "loops")]
	files = d["sound"].get("files") if isinstance(d.get("sound"), dict) else None
	if isinstance(files, dict):
		used += [(["sound", "files", k], v, k in LOOP_EFFECTS) for k, v in files.items()]
	used += [(["sounds", i, "file"], t.get("file"), t.get("kind") == "buzzer") for i, t in _tables(d, "sounds")]
	decoded, seen = 0, set()
	for path, rel, loop in used:
		if not (isinstance(rel, str) and is_safe_relative_path(rel) and rel.startswith("sounds/") and rel.endswith((".wav", ".ogg"))):
			continue  # the schema says so
		problem = package_file_problem(root, rel)
		if problem is None:
			try:
				frames = sound_frames((root / rel).read_bytes(), loop)
				if (rel, loop) not in seen:
					seen.add((rel, loop))
					decoded += frames * 4
				if decoded > MAX_DECODED_BYTES:
					raise SoundError("all sounds of the package together are too long (64 MiB decoded, about 6 minutes at 48 kHz)")
			except (SoundError, OSError) as e:
				problem = f"{rel}: {e}"
		if problem:
			out.append((path, problem))


# Size limits of the game (src/bus_package_resource.cpp, src/script/lua_sandbox.h); None = no limit.
MAX_BYTES = {".toml": 1024 * 1024, ".lua": 256 * 1024, ".glb": None, ".wav": MAX_SOUND_BYTES, ".ogg": MAX_SOUND_BYTES}


def package_file_problem(root: Path, rel: str) -> str | None:
	"""Like the game: a referenced file must be a regular file whose real path (symlinks
	resolved) stays inside the package, within the size limit. Returns a message or None."""
	try:
		real = (root / rel).resolve(strict=True)
	except (OSError, RuntimeError):
		return f'"{rel}" does not exist in the package'
	if not real.is_relative_to(root.resolve()) or not real.is_file():
		return f'"{rel}" is not a regular file inside the package'
	limit = MAX_BYTES.get(Path(rel).suffix)
	if limit is not None and real.stat().st_size > limit:
		return f'"{rel}" is larger than {limit} bytes'
	return None


def _file_exists(root: Path, data: dict, path: list, ext: str, out: list):
	"""Reports a missing or unusable referenced file; skips values the schema already rejects."""
	value = data
	for p in path:
		value = value[p]
	if isinstance(value, str) and is_safe_relative_path(value) and value.endswith(ext) and len(value) > len(ext):
		problem = package_file_problem(root, value)
		if problem:
			out.append((path, problem))


# ---------------------------------------------------------------------------- package check

def _load_toml(path: Path, errors: list[str]):
	problem = package_file_problem(path.parent, path.name) if path.name == "package.toml" else None
	if problem or not path.is_file():
		errors.append(f"{path}: {problem or 'file not found'}")
		return None
	try:
		raw = path.read_bytes()
		problem = key_depth_problem(raw.decode("utf-8"))
		if problem:
			errors.append(f"{path}: {problem}")
			return None
		return tomllib.loads(raw.decode("utf-8"))
	except tomllib.TOMLDecodeError as e:
		errors.append(f"{path}: {e}")
		return None
	except RecursionError:
		errors.append(f"{path}: nesting too deep")
		return None
	except (ValueError, UnicodeDecodeError) as e:  # e.g. integers > 4300 digits, invalid UTF-8
		errors.append(f"{path}: {e}")
		return None


def _report(file: Path, schema_errs, rule_errs, errors: list[str]):
	seen_paths = {format_path(p) for p, _ in schema_errs}
	lines = []
	for p, msg in schema_errs:
		lines.append(f"{file}: {format_path(p)}: {msg}")
	for p, msg in rule_errs:
		if format_path(p) not in seen_paths:  # one problem, one message
			lines.append(f"{file}: {format_path(p)}: {msg}")
	errors.extend(dict.fromkeys(lines))


def check_package(root: Path) -> list[str]:
	errors: list[str] = []
	manifest_file = root / "package.toml"
	m = _load_toml(manifest_file, errors)
	if m is None:
		return errors
	# format_version comes first: a different format cannot be checked against these rules.
	fv = m.get("format_version")
	if fv is None:
		return errors + [f"{manifest_file}: format_version: missing"]
	if not isinstance(fv, str) or not re.fullmatch(r"[0-9]+\.[0-9]+", fv):
		return errors + [f'{manifest_file}: format_version: must be "MAJOR.MINOR"']
	if fv not in SUPPORTED_FORMATS:
		return errors + [f"{manifest_file}: format_version: package format {fv} is not supported "
				f"(supported: {SUPPORTED_FORMATS[0]} to {SUPPORTED_FORMATS[-1]})"]

	schema_errs = schema_errors("bus-package-manifest-v0.schema.json", m)
	rule_errs: list[tuple[list, str]] = []
	_non_finite(m, [], rule_errs)
	if "definition" in m:
		_file_exists(root, m, ["definition"], ".toml", rule_errs)
	if "model" in m:
		_file_exists(root, m, ["model"], ".glb", rule_errs)
	_report(manifest_file, schema_errs, rule_errs, errors)

	definition = m.get("definition")
	if not (isinstance(definition, str) and is_safe_relative_path(definition)
			and package_file_problem(root, definition) is None):
		return errors
	vehicle_file = root / definition
	d = _load_toml(vehicle_file, errors)
	if d is None:
		return errors
	schema_errs = schema_errors("bus-vehicle-v0.schema.json", d)
	rule_errs = vehicle_rules(d)
	if "sounds" in d and fv in ("0.0", "0.1"):
		rule_errs.append((["sounds"], 'needs format_version "0.2" in package.toml'))
	if "sound" in d and fv in ("0.0", "0.1", "0.2"):
		rule_errs.append((["sound"], 'needs format_version "0.3" in package.toml'))
	if fv in ("0.0", "0.1", "0.2"):
		rule_errs.extend((["sounds", i, "file"], 'needs format_version "0.3" in package.toml')
				for i, t in _tables(d, "sounds") if "file" in t)
	_sound_files(root, d, rule_errs)
	scripts = d.get("scripts")
	if isinstance(scripts, dict) and isinstance(scripts.get("files"), list):
		for i in range(len(scripts["files"])):
			_file_exists(root, d, ["scripts", "files", i], ".lua", rule_errs)
	_report(vehicle_file, schema_errs, rule_errs, errors)
	return errors


# ---------------------------------------------------------------------------- self-test

_THIRD_AXLE = ('[[axles]]\nname = "mid"\nz = 0.0\ntrack = 1.8\nwheel_radius = 0.478\nwheel_inertia = 25.0\n'
		'steered = false\ndriven = true\nbrake_torque = 1.0\nparking_brake_torque = 0.0\n'
		'anti_roll = 1.0\ntyre = "default"\n[[axles]]\nname = "rear"')

# (name, file, from, to, expected error fragment or None = must pass)
SELF_TEST_CASES = [
	# vehicle.toml (test_validation in tests/sim/test_bus_package.cpp)
	("typo key", "vehicle.toml", "mass = 13000.0", "mas = 13000.0", "body.mas: unknown key"),
	("missing key", "vehicle.toml", "mass = 13000.0", "# no mass", "body.mass: missing"),
	("out of range", "vehicle.toml", "track = 1.80", "track = -1.80", "axles[1].track: must be > 0"),
	("wrong type", "vehicle.toml", "mass = 13000.0", 'mass = "heavy"', "body.mass: must be a number"),
	("bool strictness", "vehicle.toml", "steered = true", "steered = 1", "axles[0].steered: must be true or false"),
	("integer strictness", "vehicle.toml", "lockup_min_gear = 2", "lockup_min_gear = 2.5", "lockup_min_gear: must be an integer"),
	("integer strictness 2.0", "vehicle.toml", "lockup_min_gear = 2", "lockup_min_gear = 2.0", "lockup_min_gear: must be an integer"),
	("non-finite number", "vehicle.toml", "mass = 13000.0", "mass = nan", "body.mass: must be a finite number"),
	("rpm order", "vehicle.toml", "[1200.0, 1200.0], [1600.0", "[1200.0, 1200.0], [1100.0", "full_load[3]: rpm must increase"),
	("shift points", "vehicle.toml", "upshift_rpm = [1300.0, 1900.0]", "upshift_rpm = [600.0, 900.0]", "must be above downshift_rpm"),
	("empty instrument node", "vehicle.toml", "[scripts]", '[[instruments]]\nname = "speedometer"\nnode = ""\nsource = "speed"\ninput_range = [0.0, 30.0]\nangle_range = [0.0, 4.0]\n[scripts]', "node"),
	("empty dependency requirement", "package.toml", "[dependencies]", '[dependencies]\n"someone.sounds" = ""', "someone.sounds"),
	("governor above idle", "vehicle.toml", "governor_rpm = 2300.0", "governor_rpm = 500.0", "must be above idle_rpm"),
	("tyre mismatch", "vehicle.toml", 'tyre = "default"\ntwin_tyres', 'tyre = "winter"\ntwin_tyres', "one tyre model"),
	("tyre missing", "vehicle.toml", "[tyres.default]", "[tyres.summer]", "no [tyres.default]"),
	("door angles", "vehicle.toml", "close_time = 3.0\n\n[[doors]]\nname = \"middle\"", 'close_time = 3.0\nnodes = ["Door1_Front", "Door1_Rear"]\nopen_angles = [1.5]\n\n[[doors]]\nname = "middle"', "one angle per entry of nodes"),
	("duplicate names", "vehicle.toml", 'name = "middle"', 'name = "front"', '"front" is used twice'),
	("bad name", "vehicle.toml", 'name = "middle"', 'name = "Middle Door"', "a-z, 0-9 or _"),
	("../ script path", "vehicle.toml", 'files = ["scripts/doors.lua"]', 'files = ["../../evil.lua"]', "relative path inside"),
	("missing script", "vehicle.toml", 'files = ["scripts/doors.lua"]', 'files = ["scripts/gone.lua"]', "does not exist"),
	("three axles", "vehicle.toml", '[[axles]]\nname = "rear"', _THIRD_AXLE, "exactly two axles"),
	("axle order", "vehicle.toml", "z = -3.2625", "z = 9.0", "front to rear"),
	("TOML syntax", "vehicle.toml", "[body]", "[body\n", "line 12"),
	("reserved section valid", "vehicle.toml", "[scripts]",
			"[electrics]\nvoltage = 24.0\nbattery_capacity = 806400.0\n[scripts]", None),
	("reserved section strictness", "vehicle.toml", "[scripts]", "[electrics]\nvoltag = 24.0\n[scripts]",
			"electrics.voltag: unknown key"),
	# package.toml (test_manifest_validation)
	("format_version major", "package.toml", 'format_version = "0.2"', 'format_version = "1.0"', "not supported"),
	("format_version minor", "package.toml", 'format_version = "0.2"', 'format_version = "0.9"', "not supported"),
	("format_version syntax", "package.toml", 'format_version = "0.2"', 'format_version = "zero"', "MAJOR.MINOR"),
	("bad id", "package.toml", 'id = "omniabus.default-bus"', 'id = "Default Bus"', "publisher.name"),
	("bad semver", "package.toml", 'version = "0.2.0"', 'version = "latest"', "semantic version"),
	("absolute definition path", "package.toml", 'definition = "vehicle.toml"', 'definition = "/etc/passwd.toml"',
			"relative path"),
	("missing definition file", "package.toml", 'definition = "vehicle.toml"', 'definition = "other.toml"', "does not exist"),
	("bad dependency id", "package.toml", "[dependencies]", '[dependencies]\n"Bad Id" = "1.0"', "not a valid package id"),
	("kind required", "package.toml", 'kind = "bus"', "# no kind", "kind"),
	("empty display node", "vehicle.toml", 'text = ""', 'text = ""\nnode = ""', "node"),
	("empty switch key", "vehicle.toml", 'key = "O"', 'key = ""', "key"),
	("control characters in keys", "vehicle.toml", "[body]", '[body]\n"x\\n::error file=README.md::forged" = 1', "\\x0a::error"),
	("deep nesting", "vehicle.toml", "[body]", "deep = " + "[" * 600 + "]" * 600 + "\n[body]", "nested deeper than 16"),
	("deep dotted key", "vehicle.toml", "[body]", "[body]\nx" + ".a" * 3000 + " = 1", "nested deeper than 32"),
	("huge integer", "vehicle.toml", "mass = 13000.0", "mass = " + "9" * 5000, "vehicle.toml"),
	("switch key name", "vehicle.toml", 'key = "O"', 'key = "\\n::error::x"', "key"),
	("path with control character", "vehicle.toml", 'files = ["scripts/doors.lua"]', 'files = ["scripts/do\\nors.lua"]', "files"),
	('ml string escape', "vehicle.toml", "[body]", '[body]\nnote = """a\\""""\nx.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a = 1', "nested deeper than 32"),
	('ml string extra quotes', "vehicle.toml", "[body]", '[body]\nnote = """a"""""\nx.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a = 1', "nested deeper than 32"),
	('ml literal extra quote', "vehicle.toml", "[body]", "[body]\nnote = '''a''''\nx.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a.a = 1", "nested deeper than 32"),
	("deep inline tables", "vehicle.toml", "[body]", '[body]\nx = { a = { a = { a = { a = { a = { a = { a = { a = { a = { a = { a = { a = { a = { a = { a = { a = { a = { a = { a = { a = 1', "nested deeper than 16"),
	("header without key", "vehicle.toml", "[body]", "[\n[body]", "table header without a key"),
	("header after BOM", "vehicle.toml", "# Vehicle definition", "\ufeff[\n# Vehicle definition", "table header without a key"),
	("mismatched brackets 0", "vehicle.toml", "[body]", 'x = [}\n[body]', "mismatched brackets"),
	("mismatched brackets 1", "vehicle.toml", "[body]", 'x = [1,}\n[body]', "mismatched brackets"),
	("mismatched brackets 2", "vehicle.toml", "[body]", 'x = {a = [}]}\n[body]', "mismatched brackets"),
	("bare date 0", "vehicle.toml", "[body]", 'x = 1979-05-27t:\n[body]', "dates and times are not supported"),
	("bare date 1", "vehicle.toml", "[body]", 'x = 1979-05-27 2\n[body]', "dates and times are not supported"),
	("bare date 2", "vehicle.toml", "[body]", 'x = 07:32:00\n[body]', "dates and times are not supported"),
	("repository url", "package.toml", 'repository = "https://github.com/OmniaBus/omniabus"', 'repository = "git@github.com:x/y"', "repository"),
	("dependency", "package.toml", "[dependencies]", '[dependencies]\n"someone.sound-pack" = ">=1.2"', None),
	("bad dependency requirement", "package.toml", "[dependencies]", '[dependencies]\n"someone.sound-pack" = "newest"',
			"not a version requirement"),
	("requirement pre-release leading zero", "package.toml", 'game_version = ">=0.1"', 'game_version = ">=0.1.0-beta.01"',
			"not a version requirement"),
	("requirement trailing newline", "package.toml", 'game_version = ">=0.1"', 'game_version = ">=0.1\\n"',
			"not a version requirement"),
	("bad game_version", "package.toml", 'game_version = ">=0.1"', 'game_version = ">= zero"', "not a version requirement"),
	("game_version range", "package.toml", 'game_version = ">=0.1"', 'game_version = ">=0.1, <0.3"', None),
	("no +build", "package.toml", 'version = "0.2.0"', 'version = "0.1.0+build.5"', "semantic version"),
	("sounds need 0.2", "package.toml", 'format_version = "0.2"', 'format_version = "0.1"', 'needs format_version "0.2"'),
	("kneeling travel", "vehicle.toml", "nominal_length = 0.35",
			'nominal_length = 0.1\n[suspension.kneeling]\nside = "right"\nlowering = 0.15\nlower_time = 1.0\nraise_time = 1.0',
			"must be less than suspension.nominal_length"),
	("sound kind", "vehicle.toml", "[scripts]", '[[sounds]]\nname = "b"\nkind = "siren"\n[scripts]', "kind"),
	("format 0.3", "package.toml", 'format_version = "0.2"', 'format_version = "0.3"', None),
	("sound needs 0.3", "vehicle.toml", "[scripts]", '[sound.engine]\ncylinders = 8\n[scripts]',
			'needs format_version "0.3"'),
	("sound cylinders", "vehicle.toml", "[scripts]", '[sound.engine]\ncylinders = 20\n[scripts]', "cylinders"),
	("sound character range", "vehicle.toml", "[scripts]", '[sound.engine]\ngrowl = 5.0\n[scripts]', "growl"),
	("sound unknown table", "vehicle.toml", "[scripts]", '[sound.horn]\nvolume = 1.0\n[scripts]', "horn"),
]

SAFE_PATHS = ["vehicle.toml", "scripts/doors.lua", "a/b/c.lua", "..x/y.lua"]
UNSAFE_PATHS = ["", "/etc/passwd", "../x.lua", "a/../b.lua", "a/./b", "C:\\x", "c:x", "a\\b", "a//b", "a/"]


def _wav(seconds=1.0, rate=22050, channels=1, bits=16, tag=1) -> bytes:
	align = channels * bits // 8
	data = bytes(int(seconds * rate) * align)
	return (b"RIFF" + struct.pack("<I", 36 + len(data)) + b"WAVEfmt " + struct.pack("<IHHIIHH", 16, tag, channels, rate,
			rate * align, align, bits) + b"data" + struct.pack("<I", len(data)) + data)


def _self_test_sounds(pkg: Path, result) -> int:
	"""Recordings (format 0.3): (name, definition, sounds/a.wav, expected error or None)."""
	loop = '[[sound.engine.loops]]\nfile = "sounds/a.wav"\nrpm = 600\n'
	shot = '[sound.files]\ndoor_open = "sounds/a.wav"\n'
	ogg = (REPO / "tests/fixtures/sounds/tone.ogg").read_bytes()
	cases = [
		("engine loop", loop, _wav(), None),
		("engine loop with every key", loop + 'load = 1.0\nview = "outside"\nvolume = 0.5\n', _wav(bits=24, channels=2), None),
		("Ogg Vorbis (told by its content)", loop, ogg, None),
		("single sound", shot, _wav(0.1), None),
		("warning sound file", '[[sounds]]\nname = "b"\nkind = "buzzer"\nfile = "sounds/a.wav"\n', _wav(), None),
		("missing sound file", shot.replace("a.wav", "b.wav"), _wav(), "does not exist"),
		("sound outside sounds/", shot.replace("sounds/a.wav", "scripts/a.wav"), _wav(), "sounds/ folder"),
		("sound path leaves the package", shot.replace("sounds/a.wav", "sounds/../../a.wav"), _wav(), "files.door_open"),
		("sound suffix", shot.replace("a.wav", "a.mp3"), _wav(), "must end in .wav or .ogg"),
		("unknown sound name", shot.replace("door_open", "horn"), _wav(), "unknown key"),
		("short loop", loop, _wav(0.3), "0.30 s long"),
		("long loop", loop, _wav(20.5), "20.50 s long"),
		("long single sound", shot, _wav(10.5), "at most"),
		("sound rate", loop, _wav(rate=11025), "sample rate"),
		("sound channels", loop, _wav(channels=6), "6 channels"),
		("float WAV", loop, _wav(tag=3, bits=16), "only PCM"),
		("cut-off WAV", loop, _wav()[:-10], "cut off"),
		("cut-off Ogg", loop, ogg[:-10], "cut off"),
		("not a sound", loop, b"hello world, this is text", "neither WAV"),
		("empty sound", loop, b"", "neither WAV"),
		("loop load", loop + "load = 0.5\n", _wav(), "must be 0.0 (no load)"),
		("loop without rpm", loop.replace("rpm = 600\n", ""), _wav(), "rpm: missing"),
		("same loop twice", loop + loop, _wav(), "another loop has the same"),
		("only cab loops", loop + 'view = "inside"\n', _wav(), "for the outside too"),
	]
	for name, extra, data, expected in cases:
		shutil.rmtree(pkg, ignore_errors=True)
		shutil.copytree(DEFAULT_PACKAGE, pkg)
		(pkg / "sounds").mkdir()
		(pkg / "sounds" / "a.wav").write_bytes(data)
		for file, old, new in (("package.toml", 'format_version = "0.2"', 'format_version = "0.3"'), ("vehicle.toml", "[scripts]", extra + "[scripts]")):
			text = (pkg / file).read_text(encoding="utf-8")
			(pkg / file).write_text(text.replace(old, new, 1), encoding="utf-8")
		errors = check_package(pkg)
		result(name, not errors if expected is None else any(expected in e for e in errors), errors or ["(no errors)"])
	return len(cases)


def self_test() -> bool:
	ok = True
	failed = 0

	def result(name: str, passed: bool, details: list[str] = ()):
		nonlocal ok, failed
		print(f"  {'ok  ' if passed else 'FAIL'} {name}")
		if not passed:
			ok = False
			failed += 1
			for line in details:
				print(f"         {line}")

	print("self-test (game/vehicles/default)")
	base = check_package(DEFAULT_PACKAGE)
	result("unmodified default package passes", not base, base)

	path_schema = {"$ref": "#/$defs/package_path", "$defs": _schema("bus-package-manifest-v0.schema.json")["$defs"]}
	path_validator = Validator(path_schema)
	bad = [p for p in SAFE_PATHS if not is_safe_relative_path(p) or not path_validator.is_valid(p)]
	bad += [p for p in UNSAFE_PATHS if is_safe_relative_path(p) or path_validator.is_valid(p)]
	result("package-relative paths (function and schema pattern)", not bad, [f"wrong verdict for {p!r}" for p in bad])

	with tempfile.TemporaryDirectory(prefix="bus-package-selftest-") as tmp:
		for name, file, old, new, expected in SELF_TEST_CASES:
			pkg = Path(tmp) / "pkg"
			shutil.rmtree(pkg, ignore_errors=True)
			shutil.copytree(DEFAULT_PACKAGE, pkg)
			target = pkg / file
			text = target.read_text(encoding="utf-8")
			if old not in text:
				result(name, False, [f"TEST BUG: {old!r} not found in {file}"])
				continue
			target.write_text(text.replace(old, new, 1), encoding="utf-8")
			errors = check_package(pkg)
			if expected is None:
				result(name, not errors, errors)
			else:
				result(name, any(expected in e for e in errors),
						[f"expected an error containing {expected!r}, got:"] + (errors or ["(no errors)"]))
		# Files the game refuses: a symlink out of the package, a script over the size limit.
		pkg = Path(tmp) / "pkg"
		shutil.rmtree(pkg, ignore_errors=True)
		shutil.copytree(DEFAULT_PACKAGE, pkg)
		outside = Path(tmp) / "outside.lua"
		outside.write_text("x = 1", encoding="utf-8")
		(pkg / "scripts" / "doors.lua").unlink()
		(pkg / "scripts" / "doors.lua").symlink_to(outside)
		errors = check_package(pkg)
		result("symlink out of the package", any("not a regular file inside the package" in e for e in errors), errors)
		(pkg / "scripts" / "doors.lua").unlink()
		(pkg / "scripts" / "doors.lua").write_text("-" * (256 * 1024 + 1), encoding="utf-8")
		errors = check_package(pkg)
		result("script over the size limit", any("larger than" in e for e in errors), errors)
		sounds = _self_test_sounds(Path(tmp) / "pkg", result)
	total = len(SELF_TEST_CASES) + 4 + sounds
	print(f"self-test: {total - failed}/{total} passed")
	return ok


def main(argv: list[str]) -> int:
	parser = argparse.ArgumentParser(description="Validate OmniaBus bus packages (format 0.1 to 0.3).")
	parser.add_argument("--self-test", action="store_true", help="run the built-in negative cases first")
	parser.add_argument("packages", nargs="*", type=Path, help="package directories")
	args = parser.parse_args(argv)
	if not args.packages and not args.self_test:
		parser.error("give at least one package directory (or --self-test)")
	ok = True
	if args.self_test:
		ok = self_test()
	for pkg in args.packages:
		try:
			errors = check_package(pkg)
		except Exception as e:  # one hostile package must not stop the others
			errors = [f"{pkg}: validation failed: {type(e).__name__}: {e}"]
		for line in errors:
			print(printable(line))
		if errors:
			ok = False
		else:
			print(f"OK {pkg}")
	return 0 if ok else 1


if __name__ == "__main__":
	sys.exit(main(sys.argv[1:]))
