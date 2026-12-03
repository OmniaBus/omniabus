#!/usr/bin/env python3
# SPDX-License-Identifier: CC0-1.0
"""OmniaBus mod-index helper (ADR 0015, docs/formats/mod-index-v0/).

Standard library only (Python >= 3.11), so the same file runs in the mod-index CI, in the
reusable package action and on a modder's machine. It never executes package content: it
reads the archive as data (zip metadata, package.toml, the JSON chunk of glTF files) and, if a
Lua compiler is given, only *parses* scripts (`luac -p`).

Commands (see --help of each):
  pack DIR --out-dir OUT [--tag T]   deterministic package archive <id>-<version>.zip
  check-archive ZIP [--luac L]       archive safety, manifest, licence (exit 1 on errors)
  unpack ZIP DIR                     extract a checked archive (for type-specific validators)
  parse-issue --out request.json     listing-request issue body (env ISSUE_BODY) -> request
  fetch --repo URL --tag T           resolve the tag, download the release asset (size-capped)
  entry ZIP --source S --root R      generate the entry for a fetched release
  place-entry E --source S --root R  re-validate an entry and write it to its index path
  verify-entry E --download DIR      fetch the release again, regenerate the entry, compare
  verify-changed --root --base       pull-request check of all new/changed entries
  check-entries --root R [--base B]  validate all entries (+ immutability against the base)
  build-index --root R --out F       compact index for the in-game browser
  mirror --root R --out-dir D        download + verify new archives by hash (publish, mirrors)
  check-requester --request R --user listing-request issue author owns the repository
  poll --root R                      new releases of listed repositories
"""

from __future__ import annotations

import argparse
import datetime as _dt
import hashlib
import http.client
import json
import os
import re
import shutil
import stat
import struct
import subprocess
import sys
import tomllib
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from dataclasses import dataclass, field
from pathlib import Path, PurePosixPath

ENTRY_VERSION = "0.1"
INDEX_VERSION = "0.1"
# Package format MAJOR versions whose common manifest this tool understands.
SUPPORTED_FORMAT_MAJORS = {0}

ID_RE = re.compile(r"^[a-z0-9_-]+(?:\.[a-z0-9_-]+)+$")
# SemVer 2.0 without build metadata (two versions differing only in "+build" would collide
# in the index, SemVer gives them the same precedence).
SEMVER_RE = re.compile(
    r"^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)"
    r"(?:-((?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)"
    r"(?:\.(?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*))*))?$"
)
FORMAT_VERSION_RE = re.compile(r"^(0|[1-9][0-9]{0,3})\.(0|[1-9][0-9]{0,3})$")
REPO_RE = re.compile(r"^https://github\.com/([A-Za-z0-9](?:[A-Za-z0-9-]{0,38}))/([A-Za-z0-9._-]{1,100})$")
TAG_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._/+-]{0,127}$")
SHA1_RE = re.compile(r"^[0-9a-f]{40}$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
HTTPS_URL_RE = re.compile(r"^https://[^\s\x00-\x1f\x7f]{1,492}$")  # 500 chars in total
TIMESTAMP_RE = re.compile(r"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")

DEFAULT_LIMITS = {
    "max_archive_bytes": 256 * 2**20,
    "max_unpacked_bytes": 512 * 2**20,
    "max_file_bytes": 256 * 2**20,
    "max_files": 4096,
    "max_ratio": 200,
    "max_manifest_bytes": 64 * 2**10,
    "max_script_bytes": 256 * 2**10,
    "max_gltf_json_bytes": 16 * 2**20,
}
# Files a package may contain, by lowercase extension. Everything else is refused: in
# particular Godot resources (.tscn/.tres/.res/.scn/.gd/.pck) can embed GDScript and would
# turn "load a model" into "run code", and native libraries need no explanation.
DEFAULT_EXTENSIONS = {
    ".toml", ".lua", ".glb", ".gltf", ".bin", ".png", ".jpg", ".jpeg", ".webp", ".ktx2",
    ".ogg", ".wav", ".md", ".txt", ".json",
}
# Extension-less files allowed at any level (licence and credit texts).
TEXT_BASENAMES = {"license", "licence", "copying", "notice", "authors", "credits", "readme"}
# LICENSE, LICENSE.md, LICENSE-MIT.txt, COPYING, … (text only; not e.g. license_plate.png).
LICENSE_FILE_RE = re.compile(r"(?i)(?:license|licence|copying)(?:[-.][a-z0-9.-]*)?")
LICENSE_TEXT_SUFFIXES = ("", ".txt", ".md")


def _licence_text_name(name: str) -> bool:
    """A licence text file: LICENSE*/LICENCE*/COPYING* at the root or any file in LICENSES/,
    without extension, as .txt/.md, or ending in an SPDX version (LICENSE-CC-BY-SA-4.0,
    LICENSES/Apache-2.0)."""
    base = PurePosixPath(name).name
    if "/" not in name:
        if not LICENSE_FILE_RE.fullmatch(base):
            return False
    elif not (name.startswith("LICENSES/") and name.count("/") == 1):
        return False
    suffix = PurePosixPath(base).suffix.lower()
    return suffix in LICENSE_TEXT_SUFFIXES or bool(re.fullmatch(r"\.[0-9]+", suffix))
# Magic numbers of executables, nested archives and Lua bytecode.
FORBIDDEN_MAGIC = {
    b"\x7fELF": "ELF executable",
    b"MZ": "Windows executable",
    b"\xfe\xed\xfa\xce": "Mach-O executable",
    b"\xfe\xed\xfa\xcf": "Mach-O executable",
    b"\xce\xfa\xed\xfe": "Mach-O executable",
    b"\xcf\xfa\xed\xfe": "Mach-O executable",
    b"\xca\xfe\xba\xbe": "Mach-O universal binary",
    b"#!": "script with an interpreter line",
    b"\x1bLua": "Lua bytecode",
    b"GDPC": "Godot pack",
    b"PK\x03\x04": "nested zip archive",
    b"\x1f\x8b": "gzip archive",
    b"7z\xbc\xaf": "7-Zip archive",
    b"Rar!": "RAR archive",
}
# Package types the index accepts (ADR 0015). The type-specific validator (e.g. the game's
# tools/validate_bus_package.py for type "vehicle", kind "bus") runs in addition to the
# common checks here. Types listed in DEFAULT_KINDS require a `kind` from that list; all
# other types must not have one.
DEFAULT_TYPES = {"vehicle"}
DEFAULT_KINDS = {"vehicle": {"bus"}}
KIND_RE = re.compile(r"[a-z][a-z0-9-]{0,31}")

# Lua globals a script may read (bus package format 0.1, API 0), besides its own globals.
LUA_ALLOWED_GLOBALS = {
    "assert", "error", "getmetatable", "ipairs", "next", "pairs", "pcall", "print", "rawequal",
    "rawget", "rawlen", "rawset", "select", "setmetatable", "tonumber", "tostring", "type",
    "xpcall", "_G", "_VERSION", "math", "utf8", "table", "string", "vehicle", "timer", "omnia",
}


class Problems:
    """Collects errors and warnings with a location prefix."""

    def __init__(self) -> None:
        self.errors: list[str] = []
        self.warnings: list[str] = []

    def error(self, where: str, msg: str) -> None:
        self.errors.append(f"{where}: {msg}")

    def warn(self, where: str, msg: str) -> None:
        self.warnings.append(f"{where}: {msg}")

    def extend(self, other: "Problems") -> None:
        self.errors += other.errors
        self.warnings += other.warnings

    def report(self, out=None) -> None:
        out = out or sys.stderr
        for w in self.warnings:
            print(f"warning: {w}", file=out)
        for e in self.errors:
            print(f"error: {e}", file=out)


# --------------------------------------------------------------------------------------
# Policy (licence allow-list, limits) — policy/*.toml in the mod-index repo


@dataclass
class Policy:
    code_licenses: set[str] = field(default_factory=set)
    asset_licenses: set[str] = field(default_factory=set)
    data_licenses: set[str] = field(default_factory=set)
    exceptions: set[str] = field(default_factory=set)
    limits: dict[str, int] = field(default_factory=lambda: dict(DEFAULT_LIMITS))
    extensions: set[str] = field(default_factory=lambda: set(DEFAULT_EXTENSIONS))
    types: set[str] = field(default_factory=lambda: set(DEFAULT_TYPES))
    kinds: dict[str, set[str]] = field(default_factory=lambda: {t: set(k) for t, k in DEFAULT_KINDS.items()})

    @property
    def all_licenses(self) -> set[str]:
        return self.code_licenses | self.asset_licenses | self.data_licenses

    @classmethod
    def load(cls, policy_dir: Path) -> "Policy":
        lic = tomllib.loads((policy_dir / "licenses.toml").read_text("utf-8"))
        p = cls(
            code_licenses=set(lic["code"]["allowed"]),
            asset_licenses=set(lic["assets"]["allowed"]),
            data_licenses=set(lic["data"]["allowed"]),
            exceptions=set(lic.get("exceptions", {}).get("allowed", [])),
        )
        limits_file = policy_dir / "limits.toml"
        if limits_file.exists():
            lim = tomllib.loads(limits_file.read_text("utf-8"))
            for key, value in lim.get("limits", {}).items():
                if key not in DEFAULT_LIMITS or not isinstance(value, int) or value <= 0:
                    raise ValueError(f"limits.toml: bad limit {key!r}")
                p.limits[key] = value
            if "extensions" in lim:
                p.extensions = {e.lower() for e in lim["extensions"]["allowed"]}
            if "types" in lim:
                p.types = set(lim["types"]["allowed"])
                p.kinds = {t: set(k) for t, k in lim["types"].get("kinds", {}).items()}
                if not all(KIND_RE.fullmatch(k) for ks in p.kinds.values() for k in ks):
                    raise ValueError("limits.toml: bad kind name")
        return p


# --------------------------------------------------------------------------------------
# SPDX licence expressions (subset: ids, AND, OR, WITH, parentheses)


class SpdxError(ValueError):
    pass


_SPDX_TOKEN = re.compile(r"\s*(\(|\)|[A-Za-z0-9.+-]+)")


def _spdx_tokens(expr: str) -> list[str]:
    tokens, pos = [], 0
    expr = expr.strip()
    while pos < len(expr):
        m = _SPDX_TOKEN.match(expr, pos)
        if not m:
            raise SpdxError(f"unexpected character {expr[pos]!r}")
        tokens.append(m.group(1))
        pos = m.end()
        while pos < len(expr) and expr[pos].isspace():
            pos += 1
    if not tokens:
        raise SpdxError("empty expression")
    return tokens


def parse_spdx(expr: str):
    """Parses an SPDX expression into nested tuples: ("id", x) | ("with", id, exc) |
    ("and", a, b) | ("or", a, b). OR binds weaker than AND, as in the SPDX spec."""
    if len(expr) > 512:
        raise SpdxError("expression too long")
    tokens = _spdx_tokens(expr)
    pos = 0

    def peek():
        return tokens[pos] if pos < len(tokens) else None

    def op(tok, name):
        return tok is not None and tok in (name, name.lower())

    def take():
        nonlocal pos
        tok = peek()
        if tok is None:
            raise SpdxError("unexpected end")
        pos += 1
        return tok

    def primary(depth):
        if depth > 16:
            raise SpdxError("nesting too deep")
        tok = take()
        if tok == "(":
            node = disjunction(depth + 1)
            if take() != ")":
                raise SpdxError("missing ')'")
            return node
        if tok == ")" or op(tok, "AND") or op(tok, "OR") or op(tok, "WITH"):
            raise SpdxError(f"unexpected {tok!r}")
        if tok.startswith(("LicenseRef-", "DocumentRef-")):
            raise SpdxError(f"{tok}: custom licence references are not accepted by the index")
        node = ("id", tok)
        if op(peek(), "WITH"):
            take()
            exc = take()
            if exc in ("(", ")"):
                raise SpdxError("WITH needs an exception id")
            node = ("with", tok, exc)
        return node

    def conjunction(depth):
        node = primary(depth)
        while op(peek(), "AND"):
            take()
            node = ("and", node, primary(depth))
        return node

    def disjunction(depth):
        node = conjunction(depth)
        while op(peek(), "OR"):
            take()
            node = ("or", node, conjunction(depth))
        return node

    tree = disjunction(0)
    if pos != len(tokens):
        raise SpdxError(f"unexpected {tokens[pos]!r}")
    return tree


def spdx_leaves(tree) -> list[str]:
    if tree[0] == "id":
        return [tree[1]]
    if tree[0] == "with":
        return [tree[1]]
    return spdx_leaves(tree[1]) + spdx_leaves(tree[2])


def spdx_eval(tree, policy: Policy) -> tuple[bool, bool]:
    """(acceptable, acceptable with a code licence): is there a choice of OR branches that
    the index accepts, and one that also contains a code licence (for packages with Lua)."""
    kind = tree[0]
    if kind == "id":
        acc = tree[1] in policy.all_licenses
        return acc, acc and tree[1] in policy.code_licenses
    if kind == "with":
        acc = tree[1] in policy.all_licenses and tree[2] in policy.exceptions
        return acc, acc and tree[1] in policy.code_licenses
    a, b = spdx_eval(tree[1], policy), spdx_eval(tree[2], policy)
    if kind == "and":
        return a[0] and b[0], (a[1] and b[0]) or (a[0] and b[1])
    return a[0] or b[0], a[1] or b[1]


def check_license(expr: object, has_scripts: bool, policy: Policy, where: str, p: Problems) -> None:
    if not isinstance(expr, str) or not expr.strip():
        p.error(where, "license must be a non-empty SPDX expression")
        return
    try:
        tree = parse_spdx(expr)
    except SpdxError as e:
        p.error(where, f"license {expr!r} is not a valid SPDX expression: {e}")
        return
    acceptable, with_code = spdx_eval(tree, policy)
    if not acceptable:
        bad = sorted(set(x for x in spdx_leaves(tree) if x not in policy.all_licenses))
        p.error(where, f"license {expr!r} is not on the allow-list (ADR 0010: no NC/ND, "
                       f"redistribution and modification required){': ' + ', '.join(bad) if bad else ''}")
        return
    if has_scripts and not with_code:
        p.error(where, "the package contains Lua scripts but the licence names no code licence "
                       "(OSI-approved or CC0-1.0, ADR 0010)")


# --------------------------------------------------------------------------------------
# Versions and version requirements


def parse_semver(v: str) -> tuple:
    m = SEMVER_RE.fullmatch(v)
    if not m:
        raise ValueError(f"{v!r} is not a semantic version MAJOR.MINOR.PATCH[-pre]")
    pre = m.group(4)
    pre_key: tuple = ()
    if pre:
        pre_key = tuple((0, int(x), "") if x.isdigit() else (1, 0, x) for x in pre.split("."))
    # A release sorts after all its pre-releases.
    return (int(m.group(1)), int(m.group(2)), int(m.group(3)), 0 if pre else 1, pre_key)


_REQ_RE = re.compile(r"^(>=|<=|=|>|<|\^|~)?\s*([0-9]+)(?:\.([0-9]+)(?:\.([0-9]+)(-[0-9A-Za-z.-]+)?)?)?$")


def parse_requirement(req: str) -> list[tuple[str, tuple]]:
    """Comma-separated comparators, all must hold: ">=1.2, <2", "^1.4", "~1.4.2", "=2.0.0",
    "1.2" (same as ^1.2) or "*". Partial versions are filled with zeros."""
    if not isinstance(req, str) or not req.strip() or len(req) > 64:
        raise ValueError("requirement must be a non-empty string (max 64 characters)")
    if req == "*":
        return []
    out = []
    for part in req.split(","):
        m = _REQ_RE.fullmatch(part.strip())
        if not m:
            raise ValueError(f"bad version requirement {part.strip()!r}")
        op_, major, minor, patch, pre = m.groups()
        op_ = op_ or "^"
        if pre and patch is None:
            raise ValueError(f"bad version requirement {part.strip()!r}")
        parts = [major, minor, patch]
        given = sum(x is not None for x in parts)
        ver = f"{major}.{minor or 0}.{patch or 0}{pre or ''}"
        if any(len(x) > 1 and x.startswith("0") for x in parts if x is not None):
            raise ValueError(f"bad version requirement {part.strip()!r} (leading zero)")
        lo = parse_semver(ver)
        mj, mn, pt = int(major), int(minor or 0), int(patch or 0)
        if op_ == "^":
            # ^1.2.3 → <2.0.0; ^0.2.3 → <0.3.0; ^0.0.3 → <0.0.4; ^0 → <1; ^0.0 → <0.1
            if mj > 0 or given == 1:
                hi = (mj + 1, 0, 0)
            elif mn > 0 or given == 2:
                hi = (0, mn + 1, 0)
            else:
                hi = (0, 0, pt + 1)
            out += [(">=", lo), ("<", parse_semver("%d.%d.%d-0" % hi))]
        elif op_ == "~":
            hi = (mj + 1, 0, 0) if given == 1 else (mj, mn + 1, 0)
            out += [(">=", lo), ("<", parse_semver("%d.%d.%d-0" % hi))]
        elif op_ == "=" and given < 3:
            hi = (mj + 1, 0, 0) if given == 1 else (mj, mn + 1, 0)
            out += [(">=", lo), ("<", parse_semver("%d.%d.%d-0" % hi))]
        elif op_ in ("<=", ">") and given < 3:
            # As in Cargo/npm: "<=1.2" means "<1.3.0", ">1.2" means ">=1.3.0".
            hi = (mj + 1, 0, 0) if given == 1 else (mj, mn + 1, 0)
            out.append(("<", parse_semver("%d.%d.%d-0" % hi)) if op_ == "<=" else
                       (">=", parse_semver("%d.%d.%d" % hi)))
        elif op_ == "<" and given < 3:
            out.append(("<", parse_semver(ver + "-0")))
        else:
            out.append((op_, lo))
    return out


def requirement_matches(req: str, version: str) -> bool:
    """Pre-releases only match a requirement that names a pre-release of the same
    MAJOR.MINOR.PATCH (as in npm/Cargo), so "^1.2" never pulls in 1.3.0-beta."""
    v = parse_semver(version)
    comps = parse_requirement(req)
    if v[3] == 0:  # pre-release
        if not any(c[1][3] == 0 and c[1][:3] == v[:3] for c in comps):
            return False
    for op_, bound in comps:
        ok = {"=": v == bound, ">": v > bound, ">=": v >= bound, "<": v < bound,
              "<=": v <= bound}[op_]
        if not ok:
            return False
    return True


# --------------------------------------------------------------------------------------
# Common package manifest (package.toml, ADR 0013 + ADR 0015)


def check_manifest(m: dict, policy: Policy, has_scripts: bool, where: str = "package.toml") -> Problems:
    """Checks the keys every package type shares. Type-specific keys (e.g. `definition` and
    `model` of a bus) are left to the type's own validator."""
    p = Problems()
    fv = m.get("format_version")
    if not isinstance(fv, str) or not FORMAT_VERSION_RE.fullmatch(fv):
        p.error(where, "format_version must be \"MAJOR.MINOR\"")
        return p
    if int(fv.split(".")[0]) not in SUPPORTED_FORMAT_MAJORS:
        p.error(where, f"package format {fv} is not supported by this index tool")
        return p
    for key in ("id", "name", "version", "type", "license", "authors"):
        if key not in m:
            p.error(where, f"missing required key {key!r}")
    pid = m.get("id")
    if pid is not None and (not isinstance(pid, str) or not ID_RE.fullmatch(pid) or not 3 <= len(pid) <= 128):
        p.error(where, "id must look like \"publisher.name\" (lowercase, digits, '-', '_')")
    name = m.get("name")
    if name is not None and (not isinstance(name, str) or not 1 <= len(name.encode()) <= 128
                             or _has_control(name)):
        p.error(where, "name must be 1-128 bytes without control characters")
    ver = m.get("version")
    if ver is not None:
        if not isinstance(ver, str) or len(ver) > 64 or not SEMVER_RE.fullmatch(ver):
            p.error(where, "version must be a semantic version without build metadata, e.g. \"1.2.0\"")
    typ = m.get("type")
    if typ is not None and (not isinstance(typ, str) or typ not in policy.types):
        p.error(where, f"type {str(typ)[:40]!r} is not accepted by the index (accepted: {', '.join(sorted(policy.types))})")
    elif typ is not None:
        kind = m.get("kind")
        kinds = policy.kinds.get(typ)
        if kinds is None:
            if kind is not None:
                p.error(where, f"type {typ!r} has no kind")
        elif not isinstance(kind, str) or kind not in kinds:
            p.error(where, f"type {typ!r} needs a kind, one of: {', '.join(sorted(kinds))}")
    if "license" in m:
        check_license(m["license"], has_scripts, policy, where, p)
    authors = m.get("authors")
    if authors is not None:
        if (not isinstance(authors, list) or not 1 <= len(authors) <= 64 or
                not all(isinstance(a, str) and 1 <= len(a.encode()) <= 256 and not _has_control(a)
                        for a in authors)):
            p.error(where, "authors must be 1-64 non-empty strings (max 256 bytes, no control characters)")
    desc = m.get("description")
    if desc is not None and (not isinstance(desc, str) or len(desc.encode()) > 4096
                             or _has_control(desc, allow_newline=True)):
        p.error(where, "description must be a string of at most 4096 bytes")
    for key in ("homepage", "repository"):
        url = m.get(key)
        if url is not None and (not isinstance(url, str) or not HTTPS_URL_RE.fullmatch(url)):
            p.error(where, f"{key} must be an https:// URL")
    gv = m.get("game_version")
    if gv is not None:
        try:
            parse_requirement(gv)
        except ValueError as e:
            p.error(where, f"game_version: {e}")
    deps = m.get("dependencies", {})
    if not isinstance(deps, dict):
        p.error(where, "dependencies must be a table: \"<package id>\" = \"<version requirement>\"")
    else:
        if len(deps) > 64:
            p.error(where, "at most 64 dependencies")
        for dep_id, req in deps.items():
            if not ID_RE.fullmatch(dep_id) or len(dep_id) > 128:
                p.error(where, f"dependencies: {dep_id!r} is not a valid package id")
            elif dep_id == pid:
                p.error(where, "dependencies: a package cannot depend on itself")
            try:
                parse_requirement(req)
            except ValueError as e:
                p.error(where, f"dependencies.{dep_id}: {e}")
    return p


def _has_control(s: str, allow_newline: bool = False) -> bool:
    for ch in s:
        if allow_newline and ch in "\n\t":
            continue
        cat = unicodedata.category(ch)
        # Cc control, Cf format (bidi overrides could disguise a name), Cs/Co/Cn
        if cat in ("Cc", "Cf", "Cs", "Co", "Cn"):
            return True
    return False


# --------------------------------------------------------------------------------------
# Archive inspection


@dataclass
class ArchiveInfo:
    sha256: str
    size: int
    manifest: dict | None
    manifest_sha256: str | None
    files: list[str]
    problems: Problems


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def _path_ok(name: str) -> str | None:
    """Returns a reason if `name` is not a safe package-relative path, else None."""
    if not name or len(name.encode()) > 256:
        return "empty or longer than 256 bytes"
    if name.startswith("/") or "\\" in name or ":" in name or "\x00" in name:
        return "must be relative with '/' separators, no '\\', ':' or NUL"
    parts = name.split("/")
    if any(part in ("", ".", "..") for part in parts):
        return "no empty, '.' or '..' segments"
    if _has_control(name):
        return "no control or format characters"
    if any(part.endswith((" ", ".")) for part in parts):
        return "no segment may end in a space or '.' (Windows)"
    if any(ch in name for ch in '<>"|?*'):
        return "no characters Windows refuses (< > \" | ? *)"
    for part in parts:
        stem = part.split(".")[0].upper()
        if stem in {"CON", "PRN", "AUX", "NUL"} or re.fullmatch(r"(COM|LPT)[0-9\u00b9\u00b2\u00b3]", stem):
            return "reserved Windows file name"
    return None


def _unicode_path_extra(extra: bytes) -> bool:
    """True if a zip extra field holds an Info-ZIP Unicode Path/Comment record (0x7075,
    0x6375). Tools disagree on whether they use it or the raw name, so the name the index
    checks could differ from the one the game extracts."""
    i = 0
    while i + 4 <= len(extra):
        tag, size = struct.unpack_from("<HH", extra, i)
        if tag in (0x7075, 0x6375):
            return True
        i += 4 + size
    return False


def _ext_allowed(name: str, policy: Policy) -> bool:
    base = PurePosixPath(name).name
    suffix = PurePosixPath(base).suffix.lower()
    if suffix in policy.extensions:
        return True
    if suffix == "" and base.lower() in TEXT_BASENAMES:
        return True
    if _licence_text_name(name):
        return True
    return False


def inspect_archive(path: Path, policy: Policy, luac: str | None = None) -> ArchiveInfo:
    p = Problems()
    where = path.name
    size = path.stat().st_size
    digest = sha256_file(path)
    info = ArchiveInfo(digest, size, None, None, [], p)
    lim = policy.limits
    if size > lim["max_archive_bytes"]:
        p.error(where, f"archive is {size} bytes, limit {lim['max_archive_bytes']}")
        return info
    try:
        zf = zipfile.ZipFile(path)
    except (zipfile.BadZipFile, OSError) as e:
        p.error(where, f"not a valid zip archive: {e}")
        return info
    with zf:
        entries = zf.infolist()
        if len(entries) > lim["max_files"]:
            p.error(where, f"{len(entries)} entries, limit {lim['max_files']}")
            return info
        seen: dict[str, str] = {}
        dir_keys: set[str] = set()
        total = 0
        files: list[zipfile.ZipInfo] = []
        for zi in entries:
            name = zi.filename
            loc = f"{where}:{name}"
            if zi.orig_filename != name or _unicode_path_extra(zi.extra):
                p.error(loc, "the stored name differs from the Unicode path record; store names as "
                             "UTF-8 (general purpose flag 11) without a 0x7075 extra field")
                continue
            if zi.is_dir():
                reason = _path_ok(name.rstrip("/"))
                if reason:
                    p.error(loc, f"bad directory name: {reason}")
                continue
            reason = _path_ok(name)
            if reason:
                p.error(loc, f"bad path: {reason}")
                continue
            key = unicodedata.normalize("NFC", name).casefold()
            if key in seen:
                p.error(loc, f"collides with {seen[key]!r} on case-insensitive file systems")
                continue
            parents = ["/".join(key.split("/")[:i]) for i in range(1, key.count("/") + 1)]
            if key in dir_keys or any(par in seen for par in parents):
                p.error(loc, "a file and a directory have the same name")
                continue
            seen[key] = name
            dir_keys.update(parents)
            # Unix mode bits are honoured by unzip whatever create_system claims, so the file
            # type is checked for every host system.
            mode = zi.external_attr >> 16
            if stat.S_IFMT(mode) not in (0, stat.S_IFREG):
                p.error(loc, "only regular files (no symlinks, devices, …)")
                continue
            if zi.flag_bits & 0x1:
                p.error(loc, "encrypted entries are not allowed")
                continue
            if zi.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED):
                p.error(loc, "only stored or deflated entries")
                continue
            if zi.file_size > lim["max_file_bytes"]:
                p.error(loc, f"{zi.file_size} bytes, limit {lim['max_file_bytes']}")
                continue
            if zi.file_size > 2**20 and zi.file_size > lim["max_ratio"] * max(zi.compress_size, 1):
                p.error(loc, f"compression ratio above {lim['max_ratio']} (zip bomb?)")
                continue
            total += zi.file_size
            if not _ext_allowed(name, policy):
                p.error(loc, "file type not allowed in packages (see policy/limits.toml)")
                continue
            files.append(zi)
        if total > lim["max_unpacked_bytes"]:
            p.error(where, f"unpacked size {total} bytes, limit {lim['max_unpacked_bytes']}")
        if p.errors:
            return info
        info.files = sorted(zi.filename for zi in files)

        for zi in files:
            # Read every file completely once: checks the CRC and the declared sizes, so a
            # corrupt archive cannot pass here and fail later when the game unpacks it.
            try:
                head = _read_verified(zf, zi)
            except (zipfile.BadZipFile, OSError, ValueError, EOFError) as e:
                p.error(f"{where}:{zi.filename}", f"cannot read: {e}")
                continue
            for magic, what in FORBIDDEN_MAGIC.items():
                if head.startswith(magic):
                    p.error(f"{where}:{zi.filename}", f"{what} not allowed in packages")
                    break
        if p.errors:
            return info

        names = set(info.files)
        if "package.toml" not in names:
            p.error(where, "package.toml must be at the archive root")
            return info
        mzi = zf.getinfo("package.toml")
        if mzi.file_size > lim["max_manifest_bytes"]:
            p.error(f"{where}:package.toml", f"larger than {lim['max_manifest_bytes']} bytes")
            return info
        raw = _read_limited(zf, mzi, lim["max_manifest_bytes"])
        info.manifest_sha256 = hashlib.sha256(raw).hexdigest()
        try:
            manifest = tomllib.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, tomllib.TOMLDecodeError, RecursionError) as e:
            p.error(f"{where}:package.toml", f"not valid UTF-8 TOML: {e}")
            return info
        info.manifest = manifest
        scripts = [n for n in info.files if n.lower().endswith(".lua")]
        p.extend(check_manifest(manifest, policy, bool(scripts), f"{where}:package.toml"))

        if not any(_licence_text_name(n) for n in names):
            p.error(where, "a licence text is required at the root (LICENSE, LICENSE.md, "
                           "COPYING or a LICENSES/ directory)")

        for n in scripts:
            _check_script(zf, zf.getinfo(n), policy, luac, f"{where}:{n}", p)
        for n in info.files:
            low = n.lower()
            if low.endswith((".glb", ".gltf")):
                _check_gltf(zf, zf.getinfo(n), names, policy, f"{where}:{n}", p)
    return info


def _read_verified(zf: zipfile.ZipFile, zi: zipfile.ZipInfo) -> bytes:
    """Reads a whole entry (CRC-checked by zipfile) and returns its first 8 bytes."""
    got = 0
    head = b""
    with zf.open(zi) as f:
        while True:
            chunk = f.read(1 << 20)
            if not chunk:
                break
            if got < 8:
                head = (head + chunk)[:8]
            got += len(chunk)
            if got > zi.file_size:
                raise ValueError("longer than its declared size")
    if got != zi.file_size:
        raise ValueError("shorter than its declared size")
    return head


def _read_limited(zf: zipfile.ZipFile, zi: zipfile.ZipInfo, limit: int) -> bytes:
    with zf.open(zi) as f:
        return f.read(limit)


def _check_script(zf, zi, policy: Policy, luac: str | None, where: str, p: Problems) -> None:
    if zi.file_size > policy.limits["max_script_bytes"]:
        p.error(where, f"script larger than {policy.limits['max_script_bytes']} bytes")
        return
    src = _read_limited(zf, zi, policy.limits["max_script_bytes"])
    try:
        text = src.decode("utf-8")
    except UnicodeDecodeError:
        p.error(where, "scripts must be UTF-8 text")
        return
    # Bidi overrides and other invisible format/control characters make code read differently
    # than it runs ("Trojan Source"); reviewers read the scripts in the review summary.
    bad = sorted({f"U+{ord(ch):04X}" for ch in text
                  if ch not in "\n\r\t" and unicodedata.category(ch) in ("Cc", "Cf", "Cs", "Co", "Cn")})
    if bad:
        p.error(where, f"invisible control/format characters are not allowed in scripts: {', '.join(bad[:8])}")
        return
    if luac:
        globals_read, globals_written, err = lua_globals(src, luac)
        if err:
            p.error(where, f"does not compile: {err}")
            return
        for g in sorted(globals_read - LUA_ALLOWED_GLOBALS - globals_written):
            p.error(where, f"reads global {g!r}, which the script API (ADR 0003, API 0) does not provide")


def lua_globals(src: bytes, luac: str) -> tuple[set[str], set[str], str | None]:
    """Parses (never runs) a Lua chunk with `luac -p -l -l` and returns the global names it
    reads and writes. A static check is a review aid only — `_ENV[x]` or `_G[x]` escape it;
    the sandbox in the game is the security boundary (ADR 0003)."""
    try:
        res = subprocess.run([luac, "-p", "-l", "-l", "-"], input=src, capture_output=True,
                             timeout=30, env={"PATH": os.environ.get("PATH", "")})
    except (OSError, subprocess.TimeoutExpired) as e:
        return set(), set(), f"luac failed: {e}"
    if res.returncode != 0:
        return set(), set(), res.stderr.decode("utf-8", "replace").strip()[:500]
    read, written = parse_luac_listing(res.stdout.decode("utf-8", "replace"))
    return read, written, None


# Anchored to luac's instruction layout (n [line] OP args ; _ENV "name"), with [^;] so
# matching stays linear even on very long listing lines.
_LUAC_GLOBAL = re.compile(r'\s*\d+\s+\[\d+\]\s+(GETTABUP|SETTABUP)\s[^;]*;\s*_ENV\s+"((?:[^"\\]|\\.)*)"')


def parse_luac_listing(listing: str) -> tuple[set[str], set[str]]:
    read, written = set(), set()
    for line in listing.splitlines():
        m = _LUAC_GLOBAL.match(line)
        if m:
            (read if m.group(1) == "GETTABUP" else written).add(m.group(2))
    return read, written


def _check_gltf(zf, zi, names: set[str], policy: Policy, where: str, p: Problems) -> None:
    """External references of a glTF must stay inside the package (no URLs, no '..')."""
    limit = policy.limits["max_gltf_json_bytes"]
    try:
        if zi.filename.lower().endswith(".glb"):
            with zf.open(zi) as f:
                header = f.read(20)
                if len(header) < 20:
                    p.error(where, "truncated glb")
                    return
                magic, version, _length, chunk_len, chunk_type = struct.unpack("<4sIIII", header)
                if magic != b"glTF" or version != 2 or chunk_type != 0x4E4F534A:
                    p.error(where, "not a glTF 2.0 binary with a JSON chunk first")
                    return
                if chunk_len > limit:
                    p.error(where, f"glTF JSON chunk larger than {limit} bytes")
                    return
                raw = f.read(chunk_len)
        else:
            if zi.file_size > limit:
                p.error(where, f"glTF JSON larger than {limit} bytes")
                return
            raw = _read_limited(zf, zi, limit)
        doc = json.loads(raw.decode("utf-8"))
    except (ValueError, UnicodeDecodeError, struct.error, zipfile.BadZipFile, RecursionError) as e:
        p.error(where, f"not valid glTF JSON: {e}")
        return
    if not isinstance(doc, dict):
        p.error(where, "glTF JSON must be an object")
        return
    base = PurePosixPath(zi.filename).parent
    for section in ("buffers", "images"):
        items = doc.get(section)
        if items is None:
            continue
        if not isinstance(items, list):
            p.error(where, f"{section} must be a list")
            continue
        for item in items:
            uri = item.get("uri") if isinstance(item, dict) else None
            if uri is None or not isinstance(uri, str):
                continue
            if uri.startswith("data:"):
                continue
            if "://" in uri or uri.startswith("//"):
                p.error(where, f"{section}: external URL {uri[:80]!r} not allowed")
                continue
            target = urllib.parse.unquote(uri)
            joined = str(base / target) if str(base) != "." else target
            reason = _path_ok(joined)
            if reason or joined not in names:
                p.error(where, f"{section}: {uri[:80]!r} must name a file inside the package")


# --------------------------------------------------------------------------------------
# Deterministic packing (reusable action for modder repos)

_FIXED_TIME = (1980, 1, 1, 0, 0, 0)


def pack(src: Path, out_dir: Path, policy: Policy) -> Path:
    """Zips a package directory reproducibly: sorted entries, fixed timestamps and modes.
    Skips dot-files/-directories (.git, .github, …). Errors on files the index would refuse."""
    manifest = tomllib.loads((src / "package.toml").read_text("utf-8"))
    pid, ver = manifest.get("id"), manifest.get("version")
    if not (isinstance(pid, str) and ID_RE.fullmatch(pid) and isinstance(ver, str) and SEMVER_RE.fullmatch(ver)):
        raise ValueError("package.toml needs a valid id and version before packing")
    files = []
    for root, dirs, names in os.walk(src):
        dirs[:] = sorted(d for d in dirs if not d.startswith("."))
        for d in dirs:
            if (Path(root) / d).is_symlink():
                raise ValueError(f"{(Path(root) / d).relative_to(src).as_posix()}: symlinked directories cannot be packed")
        for n in names:
            if n.startswith("."):
                continue
            full = Path(root) / n
            rel = full.relative_to(src).as_posix()
            if full.is_symlink() or not full.is_file():
                raise ValueError(f"{rel}: only regular files can be packed")
            if not _ext_allowed(rel, policy):
                raise ValueError(f"{rel}: file type not allowed in packages")
            files.append(rel)
    out_dir.mkdir(parents=True, exist_ok=True)
    out = out_dir / f"{pid}-{ver}.zip"
    tmp = out.with_suffix(".zip.tmp")
    with zipfile.ZipFile(tmp, "w") as zf:
        for rel in sorted(files):
            zi = zipfile.ZipInfo(rel, date_time=_FIXED_TIME)
            zi.compress_type = zipfile.ZIP_DEFLATED
            zi.create_system = 3
            zi.external_attr = (stat.S_IFREG | 0o644) << 16
            zf.writestr(zi, (src / rel).read_bytes(), compresslevel=9)
    os.replace(tmp, out)
    return out


# --------------------------------------------------------------------------------------
# Index entries


def entry_path(root: Path, pid: str, version: str) -> Path:
    return root / "packages" / pid.split(".")[0] / pid / f"{version}.json"


def make_entry(info: ArchiveInfo, repo: str, tag: str, commit: str, asset_url: str,
               added: str) -> dict:
    m = info.manifest or {}
    entry = {
        "entry_version": ENTRY_VERSION,
        "id": m["id"],
        "version": m["version"],
        "type": m["type"],
        "name": m["name"],
        "license": m["license"],
        "authors": list(m["authors"]),
        "format_version": m["format_version"],
        "dependencies": dict(sorted((m.get("dependencies") or {}).items())),
        "source": {"repository": repo, "tag": tag, "commit": commit, "asset_url": asset_url},
        "archive": {"sha256": info.sha256, "size": info.size, "format": "zip"},
        "manifest_sha256": info.manifest_sha256,
        "added": added,
    }
    for key in ("kind", "description", "homepage", "game_version"):
        if key in m:
            entry[key] = m[key]
    return entry


ENTRY_KEYS_REQUIRED = {"entry_version", "id", "version", "type", "name", "license", "authors",
                       "format_version", "dependencies", "source", "archive", "manifest_sha256",
                       "added"}
ENTRY_KEYS_OPTIONAL = {"kind", "description", "homepage", "game_version", "yanked"}
# Keys a pull request may change in an existing entry; everything else is immutable.
# Withdrawals are not an entry key: they live in withdrawals/<publisher>/<id>/<version>.json,
# a path only maintainers own (CODEOWNERS), because a withdrawal deletes the archive.
ENTRY_KEYS_MUTABLE = {"yanked"}


def notice_ok(v: object) -> bool:
    return (isinstance(v, dict) and set(v) == {"reason", "date"}
            and isinstance(v["reason"], str) and 1 <= len(v["reason"]) <= 500
            and not _has_control(v["reason"])
            and isinstance(v["date"], str) and bool(TIMESTAMP_RE.fullmatch(v["date"])))


def _json_files(root: Path, top: str) -> list[Path]:
    d = root / top
    # Same file set as check_entries: dot-files are never entries (check_entries rejects them).
    return sorted(f for f in d.rglob("*.json") if f.is_file() and not f.name.startswith(".")) \
        if d.is_dir() else []


def load_entries(root: Path) -> dict[tuple[str, str], dict]:
    """All entries with their withdrawal merged in as "withdrawn" (for index, mirror, poll).
    Callers ran check_entries first."""
    out = {}
    for f in _json_files(root, "packages"):
        e = json.loads(f.read_text("utf-8"))
        out[(e["id"], e["version"])] = e
    for f in _json_files(root, "withdrawals"):
        _, _pub, pid, fname = f.relative_to(root).as_posix().split("/")
        key = (pid, fname[: -len(".json")])
        if key in out:
            out[key] = dict(out[key], withdrawn=json.loads(f.read_text("utf-8")))
    return out


def _entry_usable(e: object) -> bool:
    """The structure build_index, mirror and poll rely on (independent of the policy)."""
    if not isinstance(e, dict) or not ENTRY_KEYS_REQUIRED <= e.keys():
        return False
    src, arc = e["source"], e["archive"]
    return (isinstance(e["id"], str) and bool(ID_RE.fullmatch(e["id"]))
            and isinstance(e["version"], str) and bool(SEMVER_RE.fullmatch(e["version"]))
            and isinstance(src, dict) and isinstance(src.get("repository"), str)
            and bool(REPO_RE.fullmatch(src["repository"])) and isinstance(src.get("tag"), str)
            and isinstance(src.get("asset_url"), str) and src["asset_url"].startswith("https://")
            and isinstance(arc, dict) and isinstance(arc.get("sha256"), str)
            and bool(SHA256_RE.fullmatch(arc["sha256"])) and isinstance(arc.get("size"), int)
            and isinstance(e["dependencies"], dict)
            and all(isinstance(k, str) and isinstance(v, str) for k, v in e["dependencies"].items())
            and isinstance(e["name"], str) and isinstance(e["license"], str)
            and isinstance(e["authors"], list) and isinstance(e["manifest_sha256"], str)
            and isinstance(e["format_version"], str) and isinstance(e["type"], str))


def check_entry(e: object, policy: Policy, where: str) -> Problems:
    """Validates one entry (mirrors docs/formats/mod-index-v0/entry.schema.json)."""
    p = Problems()
    if not isinstance(e, dict):
        p.error(where, "entry must be a JSON object")
        return p
    missing = ENTRY_KEYS_REQUIRED - e.keys()
    unknown = e.keys() - ENTRY_KEYS_REQUIRED - ENTRY_KEYS_OPTIONAL
    if missing:
        p.error(where, f"missing keys: {', '.join(sorted(missing))}")
    if unknown:
        p.error(where, f"unknown keys: {', '.join(sorted(unknown))}")
    if p.errors:
        return p
    if e["entry_version"] != ENTRY_VERSION:
        p.error(where, f"entry_version must be {ENTRY_VERSION!r}")
    # The manifest-derived keys get the same checks as package.toml. Scripts are unknown
    # here, so the code-licence rule is enforced by check-archive only.
    pseudo = {k: e[k] for k in ("format_version", "id", "name", "version", "type", "license",
                                "authors", "dependencies") if k in e}
    for k in ("kind", "description", "homepage", "game_version"):
        if k in e:
            pseudo[k] = e[k]
    p.extend(check_manifest(pseudo, policy, False, where))
    src = e["source"]
    if not isinstance(src, dict) or set(src) != {"repository", "tag", "commit", "asset_url"}:
        p.error(where, "source must have exactly repository, tag, commit, asset_url")
    else:
        if not isinstance(src["repository"], str) or not REPO_RE.fullmatch(src["repository"]):
            p.error(where, "source.repository must be https://github.com/<owner>/<repo>")
        if not isinstance(src["tag"], str) or not TAG_RE.fullmatch(src["tag"]) or ".." in src["tag"]:
            p.error(where, "source.tag is not a valid tag name")
        if not isinstance(src["commit"], str) or not SHA1_RE.fullmatch(src["commit"]):
            p.error(where, "source.commit must be a 40-hex commit id")
        url = src["asset_url"]
        if (isinstance(src["repository"], str) and isinstance(src["tag"], str) and isinstance(url, str)):
            prefix = f"{src['repository']}/releases/download/{urllib.parse.quote(src['tag'], safe='')}/"
            if not url.startswith(prefix) or "/" in url[len(prefix):] or not url.endswith(".zip"):
                p.error(where, "source.asset_url must be a .zip asset of the tagged release")
        else:
            p.error(where, "source.asset_url must be a string")
    arc = e["archive"]
    if (not isinstance(arc, dict) or set(arc) != {"sha256", "size", "format"}
            or not isinstance(arc["sha256"], str) or not SHA256_RE.fullmatch(arc["sha256"])
            or not isinstance(arc["size"], int) or isinstance(arc["size"], bool)
            or not 0 < arc["size"] <= policy.limits["max_archive_bytes"] or arc["format"] != "zip"):
        p.error(where, "archive must be {sha256: 64 hex, size: bytes within the limit, format: \"zip\"}")
    if not isinstance(e["manifest_sha256"], str) or not SHA256_RE.fullmatch(e["manifest_sha256"]):
        p.error(where, "manifest_sha256 must be 64 hex characters")
    if not isinstance(e["added"], str) or not TIMESTAMP_RE.fullmatch(e["added"]):
        p.error(where, "added must be a UTC timestamp YYYY-MM-DDTHH:MM:SSZ")
    if "yanked" in e and not notice_ok(e["yanked"]):
        p.error(where, "yanked must be {reason: 1-500 characters, date: UTC timestamp}")
    if "asset_url" in (src if isinstance(src, dict) else {}) and isinstance(e.get("id"), str) \
            and isinstance(e.get("version"), str) and isinstance(src.get("asset_url"), str):
        expected = f"{e['id']}-{e['version']}.zip"
        if not src["asset_url"].endswith("/" + expected):
            p.error(where, f"release asset must be named {expected}")
    return p


def load_namespaces(root: Path) -> dict[str, dict]:
    out = {}
    nsdir = root / "namespaces"
    if nsdir.is_dir():
        for f in sorted(nsdir.glob("*.toml")):
            out[f.stem] = tomllib.loads(f.read_text("utf-8"))
    return out


def repo_owner(repo: str) -> str | None:
    m = REPO_RE.fullmatch(repo)
    return m.group(1) if m else None


def check_entries(root: Path, policy: Policy, base: Path | None = None,
                  new_entries: set[tuple[str, str]] | None = None) -> Problems:
    """Validates every entry. Unresolvable dependencies are errors only for entries that are
    being added or changed (given by `base` or `new_entries`); otherwise (published entries,
    full checks without either) they are warnings, so yanking or withdrawing a dependency
    (e.g. malware) never blocks a merge or publishing."""
    p = Problems()
    if new_entries is None and base is not None:
        # New entries and entries whose immutable keys differ from base get the strict checks
        # (keyed by path, which must match id and version). A yank-only edit is not "new":
        # yanking must stay possible after a policy change or namespace transfer; the yank
        # notice itself is still checked strictly below.
        new_entries = {(f.parent.name, f.name[: -len(".json")]) for f in changed_entries(root, base)}
        # Lifting a yank re-offers the version for new installs: it must pass today's rules.
        for f in _json_files(root, "packages"):
            old = base / f.relative_to(root)
            try:
                was = json.loads(old.read_text("utf-8")) if old.exists() else None
                now = json.loads(f.read_text("utf-8"))
            except (ValueError, UnicodeDecodeError, RecursionError):
                continue
            if isinstance(was, dict) and "yanked" in was and not (isinstance(now, dict) and "yanked" in now):
                new_entries.add((f.parent.name, f.name[: -len(".json")]))
    namespaces = load_namespaces(root)
    for pub, ns in namespaces.items():
        where = f"namespaces/{pub}.toml"
        if not re.fullmatch(r"[a-z0-9_-]+", pub):
            p.error(where, "file name must be a lowercase publisher name")
        owners = ns.get("github")
        if (not isinstance(owners, list) or not owners
                or not all(isinstance(o, str) and re.fullmatch(r"[A-Za-z0-9-]{1,39}", o) for o in owners)):
            p.error(where, "github must be a non-empty list of GitHub account names")
        ids = ns.get("github_ids")
        if ids is not None and (not isinstance(ids, list) or not isinstance(owners, list)
                                or len(ids) != len(owners)
                                or not all(isinstance(i, int) and not isinstance(i, bool) and i > 0
                                           for i in ids)):
            p.error(where, "github_ids must list the numeric account id of every github owner")
    entries: dict[tuple[str, str], dict] = {}
    pkg_root = root / "packages"
    for f in sorted(pkg_root.rglob("*")) if pkg_root.is_dir() else []:
        if f.is_dir() or f == pkg_root / ".gitkeep":
            continue
        if f.name.startswith("."):
            p.error(f.relative_to(root).as_posix(), "hidden files are not allowed here")
            continue
        rel = f.relative_to(root).as_posix()
        parts = rel.split("/")
        if len(parts) != 4 or not parts[3].endswith(".json"):
            p.error(rel, "entries live at packages/<publisher>/<id>/<version>.json")
            continue
        _, pub, pid, fname = parts
        version = fname[: -len(".json")]
        try:
            e = json.loads(f.read_text("utf-8"))
        except (ValueError, UnicodeDecodeError, RecursionError) as exc:
            p.error(rel, f"not valid JSON: {exc}")
            continue
        # Entries being added or changed must pass today's policy and namespace owners. A
        # published entry was validated when it was merged (and is immutable since): a later
        # policy change or namespace transfer only warns, so it never blocks publishing,
        # new listings or a withdrawal of that very entry.
        is_new = new_entries is not None and (pid, version) in new_entries
        sub = check_entry(e, policy, rel)
        if not is_new and isinstance(e, dict) and "yanked" in e and not notice_ok(e["yanked"]):
            p.error(rel, "yanked must be {reason: 1-500 characters, date: UTC timestamp}")
            continue
        if sub.errors and not is_new and _entry_usable(e):
            p.warnings.extend(f"{x} (published entry; policy changed since)" for x in sub.errors)
            p.warnings.extend(sub.warnings)
        else:
            p.extend(sub)
            if sub.errors:
                continue
        if e["id"] != pid or pid.split(".")[0] != pub or e["version"] != version:
            p.error(rel, "path does not match id and version")
            continue
        report = p.error if is_new else p.warn
        ns = namespaces.get(pub)
        if ns is None:
            report(rel, f"publisher {pub!r} has no namespaces/{pub}.toml")
        else:
            owner = repo_owner(e["source"]["repository"])
            owners = ns.get("github")
            allowed = {o.lower() for o in owners if isinstance(o, str)} if isinstance(owners, list) else set()
            if owner is None or owner.lower() not in allowed:
                report(rel, f"repository owner {owner!r} may not publish under {pub!r}")
        entries[(pid, version)] = e

    withdrawn: set[tuple[str, str]] = set()
    wd_root = root / "withdrawals"
    for f in sorted(wd_root.rglob("*")) if wd_root.is_dir() else []:
        if f.is_dir() or f == wd_root / ".gitkeep":
            continue
        if f.name.startswith("."):
            p.error(f.relative_to(root).as_posix(), "hidden files are not allowed here")
            continue
        rel = f.relative_to(root).as_posix()
        parts = rel.split("/")
        if len(parts) != 4 or not parts[3].endswith(".json"):
            p.error(rel, "withdrawals live at withdrawals/<publisher>/<id>/<version>.json")
            continue
        key = (parts[2], parts[3][: -len(".json")])
        try:
            notice = json.loads(f.read_text("utf-8"))
        except (ValueError, UnicodeDecodeError, RecursionError) as exc:
            p.error(rel, f"not valid JSON: {exc}")
            continue
        if not notice_ok(notice):
            p.error(rel, "a withdrawal is {reason: 1-500 characters, date: UTC timestamp}")
        elif key not in entries or parts[1] != parts[2].split(".")[0]:
            p.error(rel, "withdraws a version that is not listed")
        else:
            withdrawn.add(key)

    # Dependencies must be resolvable inside the index (not yanked/withdrawn).
    available: dict[str, list[str]] = {}
    for (pid, ver), e in entries.items():
        if "yanked" not in e and (pid, ver) not in withdrawn:
            available.setdefault(pid, []).append(ver)
    for (pid, ver), e in sorted(entries.items()):
        if (pid, ver) in withdrawn or "yanked" in e:
            continue
        for dep, req in e["dependencies"].items():
            try:
                ok = any(requirement_matches(req, v) for v in available.get(dep, []))
            except ValueError:
                ok = False  # reported by check_entry (an error for new entries)
            if not ok:
                # Errors only for entries being added/changed (PR validation, place-entry). In
                # a full check (publish, build-index) a published entry whose dependency was
                # yanked or withdrawn is a warning: it must never block a withdrawal.
                report = p.error if new_entries is not None and (pid, ver) in new_entries else p.warn
                report(entry_path(Path(""), pid, ver).as_posix(),
                       f"dependency {dep} {req!r} has no listed, non-yanked version")

    if base is not None:
        for f in _json_files(base, "packages"):
            rel = f.relative_to(base).as_posix()
            new = root / rel
            if not new.exists():
                p.error(rel, "entries are never deleted; yank or withdraw the version instead")
                continue
            try:
                old_e = json.loads(f.read_text("utf-8"))
                new_e = json.loads(new.read_text("utf-8"))
            except (ValueError, UnicodeDecodeError):
                continue  # reported above / base was valid when merged
            if not isinstance(old_e, dict) or not isinstance(new_e, dict):
                continue
            for key in (old_e.keys() | new_e.keys()) - ENTRY_KEYS_MUTABLE:
                if old_e.get(key) != new_e.get(key):
                    p.error(rel, f"{key!r} of a published entry is immutable (publish a new version)")
        for f in _json_files(base, "withdrawals"):
            rel = f.relative_to(base).as_posix()
            new = root / rel
            if not new.exists() or new.read_bytes() != f.read_bytes():
                p.error(rel, "withdrawals are final (publish a new version instead)")
    return p


def build_index(root: Path, policy: Policy, release: int, generated: str,
                skip_digests: frozenset[str] = frozenset()) -> dict:
    """The compact index the game downloads (docs/formats/mod-index-v0/index.schema.json).
    Callers run check_entries first and write canonical_json() (phase 2 signs those bytes).
    Versions whose archive could not be mirrored (skip_digests) are left out."""
    packages: dict[str, dict] = {}
    for (_pid, _ver), e in sorted(load_entries(root).items()):
        if e["archive"]["sha256"] in skip_digests and "withdrawn" not in e:
            continue
        pkg = packages.setdefault(e["id"], {"versions": {}})
        v: dict = {
            "sha256": e["archive"]["sha256"],
            "size": e["archive"]["size"],
            "manifest_sha256": e["manifest_sha256"],
            "format_version": e["format_version"],
        }
        if "withdrawn" in e:
            v["withdrawn"] = True
            v["withdrawn_reason"] = e["withdrawn"]["reason"]
        else:
            v.update({"name": e["name"], "type": e["type"], "license": e["license"],
                      "authors": e["authors"], "dependencies": e["dependencies"]})
            for key in ("kind", "description", "homepage", "game_version"):
                if key in e:
                    v[key] = e[key]
            if "yanked" in e:
                v["yanked"] = True
        pkg["versions"][e["version"]] = v
    return {"index_version": INDEX_VERSION, "release": release, "generated": generated,
            "packages": packages}


def canonical_json(obj) -> bytes:
    return json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


# --------------------------------------------------------------------------------------
# Fetching a release (GitHub only in v0)


def _http_get(url: str, token: str | None, accept: str = "application/vnd.github+json") -> urllib.request.Request:
    req = urllib.request.Request(url, headers={"Accept": accept, "User-Agent": "omniabus-mod-index"})
    # Only ever send the token to the GitHub API, never to wherever a redirect points.
    if token and url.startswith("https://api.github.com/"):
        req.add_unredirected_header("Authorization", f"Bearer {token}")
    return req


def _api_json(url: str, token: str | None):
    with urllib.request.urlopen(_http_get(url, token), timeout=60) as r:
        if r.length is not None and r.length > 4 * 2**20:
            raise ValueError("API response too large")
        return json.loads(r.read(4 * 2**20))


def fetch_release(repo: str, tag: str, out_dir: Path, max_bytes: int,
                  token: str | None = None) -> dict:
    """Resolves tag → commit and downloads the release's package archive (exactly one
    `<id>-<version>.zip` asset) with a hard size cap. Returns the source fields."""
    m = REPO_RE.fullmatch(repo)
    if not m or not TAG_RE.fullmatch(tag) or ".." in tag:
        raise ValueError("repository must be https://github.com/<owner>/<repo> and tag a valid tag")
    owner, name = m.group(1), m.group(2)
    api = f"https://api.github.com/repos/{owner}/{name}"
    qtag = urllib.parse.quote(tag, safe="")
    ref = _api_json(f"{api}/git/ref/tags/{qtag}", token)
    obj = ref["object"]
    for _ in range(4):  # annotated tags point to a tag object
        if obj["type"] == "commit":
            break
        if obj["type"] != "tag":
            raise ValueError(f"tag {tag} does not point to a commit")
        obj = _api_json(f"{api}/git/tags/{obj['sha']}", token)["object"]
    else:
        raise ValueError("tag chain too long")
    commit = obj["sha"]
    rel = _api_json(f"{api}/releases/tags/{qtag}", token)
    if rel.get("draft"):
        raise ValueError("release is a draft")
    assets = [a for a in rel.get("assets", [])
              if re.fullmatch(r"[a-z0-9_.-]+-[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?\.zip", a["name"])]
    if len(assets) != 1:
        raise ValueError(f"release must have exactly one <id>-<version>.zip asset, found {len(assets)}")
    asset = assets[0]
    if asset["size"] > max_bytes:
        raise ValueError(f"asset is {asset['size']} bytes, limit {max_bytes}")
    asset_url = f"{repo}/releases/download/{qtag}/{asset['name']}"
    out_dir.mkdir(parents=True, exist_ok=True)
    dest = out_dir / asset["name"]
    download(asset_url, dest, max_bytes)
    owner_id = _api_json(f"{api}", token)["owner"]["id"]
    return {"repository": repo, "tag": tag, "commit": commit, "asset_url": asset_url,
            "archive": str(dest), "owner_id": owner_id}


def download(url: str, dest: Path, max_bytes: int) -> None:
    if not url.startswith("https://"):
        raise ValueError("only https downloads")
    tmp = dest.with_suffix(dest.suffix + ".part")
    got = 0
    try:
        with urllib.request.urlopen(_http_get(url, None, "application/octet-stream"), timeout=120) as r, \
                open(tmp, "wb") as f:
            while True:
                chunk = r.read(1 << 20)
                if not chunk:
                    break
                got += len(chunk)
                if got > max_bytes:
                    raise ValueError(f"download exceeds {max_bytes} bytes")
                f.write(chunk)
    except BaseException:
        # Never leave a partial file behind: publish uploads the whole output directory.
        tmp.unlink(missing_ok=True)
        raise
    os.replace(tmp, dest)


# --------------------------------------------------------------------------------------
# Workflow helpers


def verify_entry(entry_file: Path, root: Path, policy: Policy, archive: Path | None = None,
                 download_dir: Path | None = None, luac: str | None = None,
                 token: str | None = None) -> Problems:
    """Regenerates an entry from its release archive and compares every immutable key.
    With download_dir the release is fetched again, so a moved tag, a replaced asset or a
    re-registered owner account is detected."""
    where = str(entry_file)
    try:
        entry = json.loads(entry_file.read_text("utf-8"))
    except (ValueError, UnicodeDecodeError, OSError) as e:
        p = Problems()
        p.error(where, f"cannot read entry: {e}")
        return p
    p = check_entry(entry, policy, where)
    if p.errors:
        return p
    s = entry["source"]
    if download_dir is not None:
        try:
            src = fetch_release(s["repository"], s["tag"], download_dir,
                                policy.limits["max_archive_bytes"], token)
        except (OSError, ValueError, KeyError) as e:
            p.error(where, f"cannot fetch the release: {e}")
            return p
        for key in ("commit", "asset_url"):
            if src[key] != s[key]:
                p.error(where, f"source.{key} does not match the release (tag moved or asset replaced?)")
        ns = load_namespaces(root).get(entry["id"].split(".")[0])
        if ns and "github_ids" in ns and src["owner_id"] not in ns["github_ids"]:
            p.error(where, "repository owner account id does not match the namespace")
        archive = Path(src["archive"])
    if p.errors or archive is None:
        return p
    info = inspect_archive(archive, policy, luac)
    p.extend(info.problems)
    if info.problems.errors:
        return p
    regenerated = make_entry(info, s["repository"], s["tag"], s["commit"], s["asset_url"], entry["added"])
    for key in sorted(regenerated.keys() | entry.keys()):
        if key not in ENTRY_KEYS_MUTABLE and regenerated.get(key) != entry.get(key):
            p.error(where, f"{key!r} does not match the archive")
    return p


def changed_entries(root: Path, base: Path) -> list[Path]:
    """Entry files of `root` that are new or differ from `base` in an immutable key (those
    must be verified against their release; yank/withdraw-only edits need no download)."""
    out = []
    for f in _json_files(root, "packages"):
        old = base / f.relative_to(root)
        if not old.exists():
            out.append(f)
            continue
        try:
            a, b = json.loads(f.read_text("utf-8")), json.loads(old.read_text("utf-8"))
        except (ValueError, UnicodeDecodeError):
            out.append(f)
            continue
        if not (isinstance(a, dict) and isinstance(b, dict)) or any(
                a.get(k) != b.get(k) for k in (a.keys() | b.keys()) - ENTRY_KEYS_MUTABLE):
            out.append(f)
    return out


ISSUE_FIELD_RE = re.compile(r"^###\s+(Repository|Release tag)\s*$\n+^(.*?)\s*$", re.M)


def parse_issue(body: str) -> tuple[str, str]:
    """Reads repository and tag from a listing-request issue (issue form rendering:
    '### Repository' / '### Release tag' headings followed by the value)."""
    if not isinstance(body, str) or len(body) > 20000:
        raise ValueError("issue body missing or too long")
    fields = {m.group(1): m.group(2).strip() for m in ISSUE_FIELD_RE.finditer(body)}
    repo, tag = fields.get("Repository", ""), fields.get("Release tag", "")
    repo = repo.removesuffix("/").removesuffix(".git")
    if not REPO_RE.fullmatch(repo):
        raise ValueError("Repository must be https://github.com/<owner>/<repo>")
    if not TAG_RE.fullmatch(tag) or ".." in tag:
        raise ValueError("Release tag is not a valid tag name")
    return repo, tag


def branch_name(repo: str, tag: str) -> str:
    m = REPO_RE.fullmatch(repo)
    if not m:
        raise ValueError("bad repository")
    safe_tag = re.sub(r"[^A-Za-z0-9._-]", "_", tag)
    return f"index/{m.group(1).lower()}/{m.group(2).lower()}/{safe_tag}"


def place_entry(entry_file: Path, source_file: Path, root: Path, policy: Policy) -> tuple[Path, bool]:
    """Second, privileged helper job: takes the entry produced by the unprivileged job as
    untrusted data, re-validates it and writes it to its canonical path. A first listing of
    a new publisher also gets a namespace file for the repository owner (maintainer review)."""
    entry = json.loads(entry_file.read_text("utf-8"))
    src = json.loads(source_file.read_text("utf-8"))
    p = check_entry(entry, policy, "entry")
    if p.errors:
        raise ValueError("; ".join(p.errors))
    owner_id = src.get("owner_id") if isinstance(src, dict) else None
    if (not isinstance(owner_id, int) or isinstance(owner_id, bool) or owner_id <= 0
            or any(src.get(k) != entry["source"][k] for k in ("repository", "tag", "commit", "asset_url"))):
        raise ValueError("source.json does not match the entry")
    pub = entry["id"].split(".")[0]
    new_namespace = False
    ns_file = root / "namespaces" / f"{pub}.toml"
    if ns_file.exists():
        ns = tomllib.loads(ns_file.read_text("utf-8"))
        owners, ids = ns.get("github") or [], ns.get("github_ids")
        owner = (repo_owner(entry["source"]["repository"]) or "").lower()
        if isinstance(ids, list) and isinstance(owners, list) and len(ids) == len(owners):
            pinned = {o.lower(): i for o, i in zip(owners, ids) if isinstance(o, str)}
            if owner in pinned and pinned[owner] != owner_id:
                raise ValueError(f"account {owner!r} has id {owner_id}, the namespace pins "
                                 f"{pinned[owner]} (renamed or re-registered account?)")
    else:
        owner = repo_owner(entry["source"]["repository"])
        ns_file.parent.mkdir(parents=True, exist_ok=True)
        ns_file.write_text(
            f"# Publisher namespace \"{pub}\" (first listing, created by the index helper).\n"
            f"github = [\"{owner}\"]\ngithub_ids = [{src['owner_id']}]\n", "utf-8")
        new_namespace = True
    dest = entry_path(root, entry["id"], entry["version"])
    if dest.exists():
        if new_namespace:
            ns_file.unlink()
        raise ValueError(f"{dest.relative_to(root)} already exists; published versions are immutable")
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_text(json.dumps(entry, indent=2, ensure_ascii=False) + "\n", "utf-8")
    p = check_entries(root, policy, new_entries={(entry["id"], entry["version"])})
    if p.errors:
        dest.unlink()
        if new_namespace:
            ns_file.unlink()
        raise ValueError("; ".join(p.errors))
    return dest, new_namespace


def mirror(root: Path, policy: Policy, out_dir: Path, have: frozenset[str] = frozenset()) -> list[tuple[str, str]]:
    """Downloads every listed, non-withdrawn archive that the CDN does not have yet (`have`:
    digests already stored) into out_dir/<sha256>.zip and verifies size and sha256 (publish
    job; also what a community mirror runs). Returns (digest, problem) for archives that
    could not be fetched; those versions are left out of the index instead of blocking it —
    one deleted package repository must not stop publishing for everybody."""
    failed = []
    out_dir.mkdir(parents=True, exist_ok=True)
    for (pid, ver), e in sorted(load_entries(root).items()):
        if "withdrawn" in e:
            continue
        digest, size = e["archive"]["sha256"], e["archive"]["size"]
        if digest in have:
            continue
        dest = out_dir / f"{digest}.zip"
        if dest.exists() and sha256_file(dest) == digest:
            continue
        try:
            download(e["source"]["asset_url"], dest, size)
        except (OSError, ValueError, http.client.HTTPException) as exc:
            failed.append((digest, f"{pid} {ver}: download failed: {exc}"))
            dest.unlink(missing_ok=True)
            continue
        if dest.stat().st_size != size or sha256_file(dest) != digest:
            failed.append((digest, f"{pid} {ver}: archive changed since listing (hash mismatch)"))
            dest.unlink()
    return failed


def unpack(archive: Path, dest: Path, policy: Policy) -> Problems:
    """Extracts a package after inspect_archive accepted it (for type-specific validators);
    writes only the checked regular files, never through zipfile.extractall."""
    info = inspect_archive(archive, policy)
    if info.problems.errors:
        return info.problems
    if dest.exists():
        info.problems.error(str(dest), "destination exists")
        return info.problems
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_name(dest.name + ".part")
    shutil.rmtree(tmp, ignore_errors=True)
    tmp.mkdir()
    try:
        with zipfile.ZipFile(archive) as zf:
            for name in info.files:
                target = tmp.joinpath(*name.split("/"))
                target.parent.mkdir(parents=True, exist_ok=True)
                with zf.open(name) as src, open(target, "xb") as out:
                    shutil.copyfileobj(src, out, 1 << 20)
    except (zipfile.BadZipFile, OSError, EOFError) as e:
        shutil.rmtree(tmp, ignore_errors=True)
        info.problems.error(str(archive), f"cannot unpack: {e}")
        return info.problems
    os.replace(tmp, dest)
    return info.problems


def poll(root: Path, token: str | None, skip_branches: set[str], limit: int,
         per_repo: int = 2, max_age_days: int = 14, now: _dt.datetime | None = None,
         skip_failed: set[str] = frozenset()) -> list[dict]:
    """New releases of already listed repositories (scheduled job). First listings go
    through the issue form or a manual dispatch. A release is tried while it is younger
    than max_age_days and no index/<owner>/<repo>/<tag> branch exists (a branch stays after
    its PR is closed, so a rejected release is not retried; delete the branch to retry) and
    no failed attempt is recorded (skip_failed: "<repo> <tag>" from listing-failed issues;
    close-and-relabel or delete the issue to retry). Candidates of all repositories are
    taken newest first, so no repository can starve the others.
    A repository that fails (deleted, 404, rate limit) is skipped with a warning."""
    now = now or _dt.datetime.now(_dt.timezone.utc)
    known: dict[str, set[str]] = {}
    for e in load_entries(root).values():
        known.setdefault(e["source"]["repository"], set()).add(e["source"]["tag"])
    # Start at a different repository every hour: if the API rate limit runs out part-way,
    # a different tail is skipped each time instead of always the same one.
    repos = sorted(known.items())
    start = int(now.timestamp() // 3600) % len(repos) if repos else 0
    candidates = []
    for repo, tags in repos[start:] + repos[:start]:
        owner, name = REPO_RE.fullmatch(repo).groups()
        try:
            releases = _api_json(f"https://api.github.com/repos/{owner}/{name}/releases?per_page=10", token)
        except (OSError, ValueError, http.client.HTTPException) as exc:
            print(f"warning: {repo}: {exc}", file=sys.stderr)
            continue
        taken = 0
        for rel in releases if isinstance(releases, list) else []:
            tag = rel.get("tag_name", "") if isinstance(rel, dict) else ""
            if (not isinstance(tag, str) or rel.get("draft") or tag in tags
                    or not TAG_RE.fullmatch(tag) or ".." in tag):
                continue
            published = rel.get("published_at")
            try:
                age = now - _dt.datetime.strptime(published, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=_dt.timezone.utc)
            except (TypeError, ValueError):
                continue
            if (age > _dt.timedelta(days=max_age_days) or branch_name(repo, tag) in skip_branches
                    or f"{repo} {tag}" in skip_failed):
                continue
            candidates.append((published, repo, tag))
            taken += 1
            if taken >= per_repo:
                break
    candidates.sort(key=lambda c: c[0], reverse=True)
    return [{"repository": r, "tag": t} for _, r, t in candidates[:limit]]


def requester_allowed(repo: str, login: str, token: str | None) -> bool:
    """A listing request from an issue must come from the repository owner or, for an
    organisation, one of its public members; anyone else asks a maintainer to dispatch."""
    m = REPO_RE.fullmatch(repo)
    if not m or not isinstance(login, str) or not re.fullmatch(r"[A-Za-z0-9-]{1,39}", login):
        return False
    owner = m.group(1)
    if owner.lower() == login.lower():
        return True
    info = _api_json(f"https://api.github.com/users/{owner}", token)
    if info.get("type") != "Organization":
        return False
    try:
        with urllib.request.urlopen(_http_get(
                f"https://api.github.com/orgs/{owner}/public_members/{login}", token), timeout=60) as r:
            return r.status == 204
    except urllib.error.HTTPError:
        return False


def review_summary(entry: dict, archive: Path, policy: Policy) -> str:
    """Markdown for the reviewer: the files of the archive with sizes and sha256, and every
    Lua script in full — so the review covers what ships, not what the repository shows."""
    lines = [f"### {entry['id']} {entry['version']}", "",
             f"Archive sha256 `{entry['archive']['sha256']}`, {entry['archive']['size']} bytes, "
             f"from {entry['source']['repository']} at `{entry['source']['commit']}`.", "",
             "| File | Bytes | sha256 |", "|---|---|---|"]
    scripts = []
    with zipfile.ZipFile(archive) as zf:
        for name in inspect_archive(archive, policy).files:
            data = zf.read(name)
            lines.append(f"| `{name}` | {len(data)} | `{hashlib.sha256(data).hexdigest()[:16]}…` |")
            if name.lower().endswith(".lua"):
                scripts.append((name, data.decode("utf-8", "replace")))
    for name, src in scripts:
        fence = "`" * max(3, max((len(r) for r in re.findall(r"`+", src)), default=0) + 1)
        lines += ["", f"`{name}`:", "", f"{fence}lua", src.rstrip("\n"), fence]
    return "\n".join(lines) + "\n"


# --------------------------------------------------------------------------------------
# Command line


def _utc_now() -> str:
    return _dt.datetime.now(_dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _token() -> str | None:
    return os.environ.get("GITHUB_TOKEN") or None


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="omnia_index", description=__doc__.split("\n")[0])
    ap.add_argument("--policy", type=Path, default=Path(__file__).resolve().parent.parent / "policy",
                    help="directory with licenses.toml and limits.toml")
    sub = ap.add_subparsers(dest="cmd", required=True)

    s = sub.add_parser("pack", help="deterministic package archive")
    s.add_argument("src", type=Path)
    s.add_argument("--out-dir", type=Path, required=True)
    s.add_argument("--tag", help="release tag; must be VERSION or vVERSION of the manifest")

    s = sub.add_parser("check-archive")
    s.add_argument("archive", type=Path)
    s.add_argument("--luac", help="Lua 5.4 compiler for the static script check (parse only)")

    s = sub.add_parser("unpack")
    s.add_argument("archive", type=Path)
    s.add_argument("dest", type=Path)

    s = sub.add_parser("parse-issue", help="issue body (env ISSUE_BODY) -> request.json")
    s.add_argument("--out", type=Path, required=True)

    s = sub.add_parser("fetch")
    s.add_argument("--request", type=Path, help="request.json from parse-issue")
    s.add_argument("--repo")
    s.add_argument("--tag")
    s.add_argument("--out-dir", type=Path, required=True)

    s = sub.add_parser("entry")
    s.add_argument("archive", type=Path)
    s.add_argument("--source", type=Path, required=True, help="source.json written by fetch")
    s.add_argument("--root", type=Path, required=True, help="mod-index checkout to write into")
    s.add_argument("--out", type=Path, help="write the entry here instead of its index path")
    s.add_argument("--luac")
    s.add_argument("--added", default=None)

    s = sub.add_parser("place-entry")
    s.add_argument("entry", type=Path)
    s.add_argument("--source", type=Path, required=True)
    s.add_argument("--root", type=Path, required=True)

    s = sub.add_parser("verify-entry")
    s.add_argument("entry", type=Path)
    s.add_argument("--root", type=Path, required=True, help="mod-index checkout (namespaces)")
    g = s.add_mutually_exclusive_group(required=True)
    g.add_argument("--archive", type=Path, help="local archive (tests)")
    g.add_argument("--download", type=Path, metavar="DIR",
                   help="download the release again and check tag, commit and owner")
    s.add_argument("--luac")

    s = sub.add_parser("verify-changed", help="pull request check: all entries + changed ones against their releases")
    s.add_argument("--root", type=Path, required=True)
    s.add_argument("--base", type=Path, required=True)
    s.add_argument("--download", type=Path, required=True, metavar="DIR")
    s.add_argument("--luac")
    s.add_argument("--unpack", type=Path, metavar="DIR", help="also unpack each changed package here")
    s.add_argument("--summary", type=Path, help="append a review summary (files, Lua sources) here")

    s = sub.add_parser("check-entries")
    s.add_argument("--root", type=Path, required=True)
    s.add_argument("--base", type=Path, help="checkout of the target branch (immutability check)")

    s = sub.add_parser("build-index")
    s.add_argument("--root", type=Path, required=True)
    s.add_argument("--skip-digests", type=Path, help="archives that could not be mirrored (left out)")
    s.add_argument("--out", type=Path, required=True)

    s = sub.add_parser("mirror")
    s.add_argument("--root", type=Path, required=True)
    s.add_argument("--out-dir", type=Path, required=True)
    s.add_argument("--have", type=Path, help="names/digests already on the CDN (skipped)")
    s.add_argument("--failed", type=Path, help="write the digests that could not be fetched here")

    s = sub.add_parser("check-requester")
    s.add_argument("--request", type=Path, required=True)
    s.add_argument("--user", required=True)

    s = sub.add_parser("list-withdrawn", help="sha256 of every withdrawn archive (to delete from the CDN)")
    s.add_argument("--root", type=Path, required=True)

    s = sub.add_parser("poll")
    s.add_argument("--root", type=Path, required=True)
    s.add_argument("--skip-branches", type=Path, help="file with existing index/* branch names")
    s.add_argument("--skip-failed", type=Path, help="file with \"<repo> <tag>\" lines of failed attempts")
    s.add_argument("--limit", type=int, default=10)

    s = sub.add_parser("branch-name")
    s.add_argument("--source", type=Path, required=True)

    a = ap.parse_args(argv)
    policy = Policy.load(a.policy)
    try:
        return _run(a, policy)
    except (OSError, ValueError, KeyError, RecursionError, zipfile.BadZipFile) as e:
        print(f"error: {e}", file=sys.stderr)
        return 1


def _finish(p: Problems, ok_message: str) -> int:
    p.report()
    if not p.errors:
        print(ok_message)
    return 1 if p.errors else 0


def _run(a, policy: Policy) -> int:
    if a.cmd == "pack":
        out = pack(a.src, a.out_dir, policy)
        if a.tag is not None:
            version = tomllib.loads((a.src / "package.toml").read_text("utf-8"))["version"]
            if a.tag not in (version, f"v{version}"):
                out.unlink()
                raise ValueError(f"tag {a.tag!r} does not match package version {version!r}")
        info = inspect_archive(out, policy)
        if info.problems.errors:
            info.problems.report()
            return 1
        print(out)
        return 0
    if a.cmd == "check-archive":
        info = inspect_archive(a.archive, policy, a.luac)
        return _finish(info.problems, f"ok {info.sha256} {info.size}")
    if a.cmd == "unpack":
        return _finish(unpack(a.archive, a.dest, policy), str(a.dest))
    if a.cmd == "parse-issue":
        repo, tag = parse_issue(os.environ.get("ISSUE_BODY", ""))
        a.out.write_text(json.dumps({"repository": repo, "tag": tag}) + "\n", "utf-8")
        print(f"{repo} {tag}")
        return 0
    if a.cmd == "fetch":
        if a.request:
            req = json.loads(a.request.read_text("utf-8"))
            repo, tag = req["repository"], req["tag"]
        else:
            repo, tag = a.repo, a.tag
        if not repo or not tag:
            raise ValueError("fetch needs --request or --repo and --tag")
        src = fetch_release(repo, tag, a.out_dir, policy.limits["max_archive_bytes"], _token())
        (a.out_dir / "source.json").write_text(json.dumps(src, indent=2) + "\n", "utf-8")
        print(src["archive"])
        return 0
    if a.cmd == "entry":
        src = json.loads(a.source.read_text("utf-8"))
        info = inspect_archive(a.archive, policy, a.luac)
        if info.problems.errors:
            info.problems.report()
            return 1
        m = info.manifest
        expected_name = f"{m['id']}-{m['version']}.zip"
        if not src["asset_url"].endswith("/" + expected_name):
            raise ValueError(f"release asset must be named {expected_name}")
        ns = load_namespaces(a.root).get(m["id"].split(".")[0])
        if ns and "github_ids" in ns and src.get("owner_id") not in ns["github_ids"]:
            raise ValueError("repository owner account id does not match the namespace "
                             "(renamed or re-registered account?)")
        entry = make_entry(info, src["repository"], src["tag"], src["commit"], src["asset_url"],
                           a.added or _utc_now())
        p = check_entry(entry, policy, "generated entry")
        p.extend(info.problems)
        if p.errors:
            p.report()
            return 1
        dest = a.out or entry_path(a.root, m["id"], m["version"])
        if entry_path(a.root, m["id"], m["version"]).exists():
            raise ValueError(f"{m['id']} {m['version']} is already listed; published versions are immutable")
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text(json.dumps(entry, indent=2, ensure_ascii=False) + "\n", "utf-8")
        p.report()
        print(dest)
        return 0
    if a.cmd == "place-entry":
        dest, new_ns = place_entry(a.entry, a.source, a.root, policy)
        print(json.dumps({"path": dest.relative_to(a.root).as_posix(), "new_namespace": new_ns}))
        return 0
    if a.cmd == "verify-entry":
        p = verify_entry(a.entry, a.root, policy, a.archive, a.download, a.luac, _token())
        return _finish(p, f"{a.entry}: matches the release")
    if a.cmd == "verify-changed":
        p = check_entries(a.root, policy, a.base)
        if not p.errors:
            for i, f in enumerate(changed_entries(a.root, a.base)):
                sub = verify_entry(f, a.root, policy, None, a.download / str(i), a.luac, _token())
                p.extend(sub)
                if not sub.errors:
                    print(f"{f.relative_to(a.root)}: matches the release")
                    archive = next((a.download / str(i)).glob("*.zip"))
                    if a.unpack:
                        p.extend(unpack(archive, a.unpack / str(i), policy))
                    if a.summary:
                        entry = json.loads(f.read_text("utf-8"))
                        with open(a.summary, "a", encoding="utf-8") as out:
                            out.write(review_summary(entry, archive, policy) + "\n")
        return _finish(p, "all entries ok")
    if a.cmd == "check-entries":
        return _finish(check_entries(a.root, policy, a.base), "entries ok")
    if a.cmd == "build-index":
        p = check_entries(a.root, policy)
        if p.errors:
            p.report()
            return 1
        now = _dt.datetime.now(_dt.timezone.utc).replace(microsecond=0)
        skip = frozenset()
        if a.skip_digests and a.skip_digests.exists():
            skip = frozenset(a.skip_digests.read_text("utf-8").split())
        # release = generation time in Unix seconds: monotonic without any stored counter.
        idx = build_index(a.root, policy, int(now.timestamp()), now.strftime("%Y-%m-%dT%H:%M:%SZ"),
                          skip)
        a.out.write_bytes(canonical_json(idx))
        print(a.out)
        return 0
    if a.cmd == "mirror":
        have = frozenset()
        if a.have and a.have.exists():
            have = frozenset(x.removesuffix(".zip") for x in a.have.read_text("utf-8").split())
        failed = mirror(a.root, policy, a.out_dir, have)
        for _digest, problem in failed:
            print(f"warning: {problem} (left out of the index)", file=sys.stderr)
        if a.failed:
            a.failed.write_text("".join(f"{d}\n" for d, _ in failed), "utf-8")
        return 0
    if a.cmd == "list-withdrawn":
        for e in load_entries(a.root).values():
            if "withdrawn" in e:
                print(e["archive"]["sha256"])
        return 0
    if a.cmd == "check-requester":
        req = json.loads(a.request.read_text("utf-8"))
        if not requester_allowed(req["repository"], a.user, _token()):
            raise ValueError(f"{a.user} is neither the owner nor a public member of the owning "
                             f"organisation of {req['repository']}; ask an index maintainer to "
                             f"start the helper instead")
        return 0
    if a.cmd == "poll":
        skip = set()
        if a.skip_branches and a.skip_branches.exists():
            skip = set(a.skip_branches.read_text("utf-8").split())
        failed = set()
        if a.skip_failed and a.skip_failed.exists():
            failed = {line.strip() for line in a.skip_failed.read_text("utf-8").splitlines() if line.strip()}
        print(json.dumps(poll(a.root, _token(), skip, a.limit, skip_failed=failed)))
        return 0
    if a.cmd == "branch-name":
        src = json.loads(a.source.read_text("utf-8"))
        src = src.get("source", src)  # an entry file or a source.json
        print(branch_name(src["repository"], src["tag"]))
        return 0
    return 2


if __name__ == "__main__":
    sys.exit(main())
