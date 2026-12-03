# SPDX-License-Identifier: CC0-1.0
"""Unit tests for omnia_index.py (stdlib unittest; no network).

Run: python3 -m unittest discover -s tools/mod-index-template/tools -p 'test_*.py'
"""

import datetime as dt
import http.client
import json
import tomllib
import shutil
import stat
import struct
import tempfile
import unittest
import unittest.mock
import urllib.error
import zipfile
from pathlib import Path

import omnia_index as oi

HERE = Path(__file__).resolve().parent
TEMPLATE = HERE.parent
POLICY = oi.Policy.load(TEMPLATE / "policy")
SCHEMAS = TEMPLATE.parent.parent / "docs" / "formats" / "mod-index-v0"

MANIFEST = """\
format_version = "0.1"
id = "omniabus.bus-linz-ag"
name = "Linz AG city bus"
version = "1.0.0"
type = "vehicle"
kind = "bus"
license = "MIT AND CC-BY-SA-4.0"
authors = ["OmniaBus contributors"]
description = "Test package."
homepage = "https://github.com/OmniaBus/bus-linz-ag"
game_version = ">=0.1"
definition = "vehicle.toml"
model = "model.glb"

[dependencies]
"""
REPO = "https://github.com/OmniaBus/bus-linz-ag"
COMMIT = "0123456789abcdef0123456789abcdef01234567"
ADDED = "2026-12-03T17:00:00Z"


def glb(doc: dict) -> bytes:
    js = json.dumps(doc).encode()
    js += b" " * (-len(js) % 4)
    return struct.pack("<4sII", b"glTF", 2, 12 + 8 + len(js)) + struct.pack("<II", len(js), 0x4E4F534A) + js


def package_files(**overrides) -> dict:
    files = {
        "package.toml": MANIFEST,
        "vehicle.toml": "# definition\n",
        "LICENSE": "MIT + CC BY-SA 4.0\n",
        "model.glb": glb({"asset": {"version": "2.0"}, "images": [{"uri": "textures/a.png"}]}),
        "textures/a.png": b"\x89PNG\r\n\x1a\n" + b"\0" * 32,
        "scripts/doors.lua": "function on_event(name, value)\n  vehicle.set('door.1', value)\nend\n",
    }
    for k, v in overrides.items():
        k = k.replace("__", "/")
        if v is None:
            files.pop(k, None)
        else:
            files[k] = v
    return files


def withdraw(root: Path, pid: str, version: str, reason: str = "takedown") -> Path:
    f = root / "withdrawals" / pid.split(".")[0] / pid / f"{version}.json"
    f.parent.mkdir(parents=True, exist_ok=True)
    f.write_text(json.dumps({"reason": reason, "date": ADDED}))
    return f


def write_zip(path: Path, files: dict, infos: list | None = None) -> Path:
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as zf:
        for name, data in files.items():
            zf.writestr(name, data)
        for zi, data in infos or []:
            zf.writestr(zi, data)
    return path


def schema_validator(name):
    """Validator for one of the mod-index schemas with the others registered (they $ref
    each other by relative URL). Skips the calling test without the jsonschema package."""
    try:
        import jsonschema
        from referencing import Registry, Resource
    except ImportError:
        raise unittest.SkipTest("jsonschema not installed")
    schemas = {f.name: json.loads(f.read_text()) for f in SCHEMAS.glob("*.schema.json")}
    registry = Registry().with_resources(
        (s["$id"], Resource.from_contents(s)) for s in schemas.values())
    cls = jsonschema.validators.validator_for(schemas[name])
    cls.check_schema(schemas[name])
    return cls(schemas[name], registry=registry)


class TempDir(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="omnia-index-test-"))
        self.addCleanup(shutil.rmtree, self.tmp)

    def quiet_main(self, args):
        """oi.main without its console output (exit code only)."""
        return self.quiet_main_fn(oi.main, args)

    @staticmethod
    def quiet_main_fn(fn, args):
        import contextlib, io
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            return fn(args)

    def inspect(self, files=None, infos=None, name=None):
        files = package_files() if files is None else files
        path = write_zip(self.tmp / (name or "omniabus.bus-linz-ag-1.0.0.zip"), files, infos)
        return oi.inspect_archive(path, POLICY)

    def assertErrorContains(self, problems, text):
        self.assertTrue(any(text in e for e in problems.errors),
                        f"no error containing {text!r} in {problems.errors}")


class SpdxTest(unittest.TestCase):
    def ok(self, expr, scripts=False):
        p = oi.Problems()
        oi.check_license(expr, scripts, POLICY, "t", p)
        return p.errors

    def test_accepts_allowed(self):
        self.assertEqual(self.ok("CC0-1.0"), [])
        self.assertEqual(self.ok("MIT AND CC-BY-SA-4.0", scripts=True), [])
        self.assertEqual(self.ok("(MIT OR Apache-2.0) AND CC-BY-4.0"), [])
        self.assertEqual(self.ok("mit and cc-by-4.0".replace("mit", "MIT").replace("cc-by-4.0", "CC-BY-4.0")), [])
        self.assertEqual(self.ok("GPL-3.0-or-later WITH Classpath-exception-2.0"), [])

    def test_rejects_nc_nd_and_unknown(self):
        self.assertTrue(self.ok("CC-BY-NC-4.0"))
        self.assertTrue(self.ok("CC-BY-ND-4.0"))
        self.assertTrue(self.ok("MIT AND CC-BY-NC-SA-4.0"))
        self.assertTrue(self.ok("LicenseRef-my-terms"))
        self.assertTrue(self.ok("Proprietary"))
        self.assertTrue(self.ok("GPL-3.0-or-later WITH Some-unknown-exception"))

    def test_or_needs_one_acceptable_choice(self):
        self.assertEqual(self.ok("CC-BY-NC-4.0 OR CC-BY-4.0"), [])

    def test_malformed(self):
        for expr in ("", "MIT AND", "(MIT", "MIT)", "AND MIT", "MIT WITH", "MIT; rm -rf /", "MIT OR OR CC0-1.0"):
            self.assertTrue(self.ok(expr), expr)

    def test_and_binds_tighter_than_or(self):
        tree = oi.parse_spdx("A OR B AND C")
        self.assertEqual(tree, ("or", ("id", "A"), ("and", ("id", "B"), ("id", "C"))))

    def test_scripts_need_a_code_licence(self):
        self.assertTrue(self.ok("CC-BY-SA-4.0", scripts=True))
        self.assertEqual(self.ok("CC-BY-SA-4.0", scripts=False), [])
        self.assertEqual(self.ok("CC0-1.0", scripts=True), [])


class VersionTest(unittest.TestCase):
    def test_semver(self):
        self.assertLess(oi.parse_semver("1.0.0-alpha"), oi.parse_semver("1.0.0-alpha.1"))
        self.assertLess(oi.parse_semver("1.0.0-alpha.1"), oi.parse_semver("1.0.0-beta"))
        self.assertLess(oi.parse_semver("1.0.0-beta.2"), oi.parse_semver("1.0.0-beta.11"))
        self.assertLess(oi.parse_semver("1.0.0-rc.1"), oi.parse_semver("1.0.0"))
        for bad in ("1.0", "01.0.0", "1.0.0+build", "v1.0.0", "1.0.0-"):
            with self.assertRaises(ValueError, msg=bad):
                oi.parse_semver(bad)

    def test_requirements(self):
        m = oi.requirement_matches
        self.assertTrue(m(">=1.2", "1.2.0"))
        self.assertTrue(m(">=1.2, <2", "1.9.9"))
        self.assertFalse(m(">=1.2, <2", "2.0.0"))
        self.assertTrue(m("^1.2", "1.7.0"))
        self.assertFalse(m("^1.2", "2.0.0"))
        self.assertTrue(m("^0.2.3", "0.2.9"))
        self.assertFalse(m("^0.2.3", "0.3.0"))
        self.assertFalse(m("^0.0.3", "0.0.4"))
        self.assertTrue(m("~1.4.2", "1.4.9"))
        self.assertFalse(m("~1.4.2", "1.5.0"))
        self.assertTrue(m("=2.0.0", "2.0.0"))
        self.assertFalse(m("=2.0.0", "2.0.1"))
        self.assertTrue(m("1.2", "1.3.0"))  # bare = caret
        self.assertTrue(m("*", "7.0.0"))

    def test_prereleases_only_when_asked(self):
        self.assertFalse(oi.requirement_matches("^1.2", "1.3.0-beta.1"))
        self.assertFalse(oi.requirement_matches("<2", "2.0.0-rc.1"))
        self.assertTrue(oi.requirement_matches(">=1.3.0-beta.1", "1.3.0-beta.2"))

    def test_bad_requirements(self):
        for bad in ("", ">= ", "1.x", ">=1.2.3.4", "=>1", "1.2-beta", ">=01.2", "a" * 70):
            with self.assertRaises(ValueError, msg=bad):
                oi.parse_requirement(bad)


class ArchiveTest(TempDir):
    def test_good_package(self):
        info = self.inspect()
        self.assertEqual(info.problems.errors, [])
        self.assertEqual(info.manifest["id"], "omniabus.bus-linz-ag")
        self.assertEqual(len(info.sha256), 64)
        self.assertIn("scripts/doors.lua", info.files)

    def test_path_traversal_and_absolute(self):
        for bad in ("../evil.lua", "scripts/../../evil.lua", "/etc/evil.lua", "C:evil.lua",
                    "scripts\\evil.lua", "scripts//evil.lua", "con.txt", "a /b.txt",
                    "aux/tex.png", "textures/tex?.png", "a<b.txt", "COM\u00b9.txt", "lpt1/x.txt"):
            info = self.inspect(package_files(**{"x": None}) | {bad: "x"})
            self.assertTrue(info.problems.errors, bad)

    def test_symlink_refused(self):
        # unzip honours the Unix mode bits whatever host system the entry claims.
        for system in (3, 0, 16, 30):
            zi = zipfile.ZipInfo("scripts/link.lua")
            zi.create_system = system
            zi.external_attr = (stat.S_IFLNK | 0o777) << 16
            info = self.inspect(infos=[(zi, "/etc/passwd")])
            self.assertErrorContains(info.problems, "only regular files")

    def test_unicode_path_extra_field_is_refused(self):
        # Raw name "../../evil.gd" hidden behind an Info-ZIP Unicode Path record: tools that
        # honour the record show a harmless name, others extract the raw one.
        name = "textures/readme.txt".encode()
        raw = b"../../evil.gd"
        crc = zipfile.crc32(raw) & 0xFFFFFFFF
        extra = struct.pack("<HHB", 0x7075, 5 + len(name), 1) + struct.pack("<I", crc) + name
        zi = zipfile.ZipInfo(raw.decode())
        zi.extra = extra
        info = self.inspect(infos=[(zi, "x")])
        self.assertErrorContains(info.problems, "Unicode path record")

    def test_case_collision(self):
        info = self.inspect(package_files() | {"textures/A.png": b"\x89PNG"})
        self.assertErrorContains(info.problems, "case-insensitive")

    def test_forbidden_types_and_magic(self):
        self.assertErrorContains(self.inspect(package_files() | {"bus.tscn": "[gd_scene]"}).problems,
                                 "file type not allowed")
        self.assertErrorContains(self.inspect(package_files() | {"x.gd": "extends Node"}).problems,
                                 "file type not allowed")
        self.assertErrorContains(self.inspect(package_files() | {"lib.bin": b"\x7fELF\x02\x01"}).problems,
                                 "ELF executable")
        self.assertErrorContains(self.inspect(package_files() | {"a.txt": "#!/bin/sh\nrm -rf ~\n"}).problems,
                                 "interpreter line")
        self.assertErrorContains(self.inspect(package_files() | {"scripts/b.lua": b"\x1bLuaT\x00"}).problems,
                                 "Lua bytecode")
        self.assertErrorContains(self.inspect(package_files() | {"inner.bin": b"PK\x03\x04rest"}).problems,
                                 "nested zip")

    def test_zip_bomb_ratio(self):
        info = self.inspect(package_files() | {"big.txt": b"\0" * (4 * 2**20)})
        self.assertErrorContains(info.problems, "compression ratio")

    def test_limits(self):
        small = oi.Policy(POLICY.code_licenses, POLICY.asset_licenses, POLICY.data_licenses,
                          POLICY.exceptions, dict(POLICY.limits) | {"max_files": 3})
        path = write_zip(self.tmp / "a.zip", package_files())
        self.assertTrue(oi.inspect_archive(path, small).problems.errors)

    def test_manifest_and_licence_required(self):
        self.assertErrorContains(self.inspect(package_files(**{"package.toml": None})).problems,
                                 "package.toml must be at the archive root")
        self.assertErrorContains(self.inspect(package_files(LICENSE=None)).problems,
                                 "licence text is required")
        ok = self.inspect(package_files(LICENSE=None) | {"LICENSES/MIT.txt": "MIT"})
        self.assertEqual(ok.problems.errors, [])
        for name in ("LICENSE-MIT.txt", "COPYING.txt", "licence.md", "LICENSE-MIT", "COPYING-LESSER",
                     "LICENSE-CC-BY-SA-4.0", "LICENSES/Apache-2.0", "LICENSES/CC0-1.0.txt"):
            ok = self.inspect(package_files(LICENSE=None) | {name: "MIT"})
            self.assertEqual(ok.problems.errors, [], name)
        for name in ("license_plate.png", "licenses.txt"):
            bad = self.inspect(package_files(LICENSE=None) | {name: b"\x89PNG" if name.endswith(".png") else "x"})
            self.assertErrorContains(bad.problems, "licence text is required")

    def test_manifest_errors(self):
        bad = MANIFEST.replace('license = "MIT AND CC-BY-SA-4.0"', 'license = "CC-BY-NC-4.0"')
        self.assertErrorContains(self.inspect(package_files(**{"package.toml": bad})).problems,
                                 "allow-list")
        bad = MANIFEST.replace('version = "1.0.0"', 'version = "1.0"')
        self.assertErrorContains(self.inspect(package_files(**{"package.toml": bad})).problems,
                                 "semantic version")
        bad = MANIFEST.replace('format_version = "0.1"', 'format_version = "1.0"')
        self.assertErrorContains(self.inspect(package_files(**{"package.toml": bad})).problems,
                                 "not supported")
        bad = MANIFEST.replace('type = "vehicle"', 'type = "native-plugin"')
        self.assertErrorContains(self.inspect(package_files(**{"package.toml": bad})).problems,
                                 "not accepted")
        # type "vehicle" needs a kind from the policy; other types must not have one.
        for replacement in ("", 'kind = "rocket"\n', 'kind = ["bus"]\n'):
            bad = MANIFEST.replace('kind = "bus"\n', replacement)
            self.assertErrorContains(self.inspect(package_files(**{"package.toml": bad})).problems,
                                     "needs a kind")
        kinds_policy = oi.Policy(code_licenses=POLICY.code_licenses, asset_licenses=POLICY.asset_licenses,
                                 data_licenses=POLICY.data_licenses, types={"vehicle", "asset-pack"})
        p = oi.check_manifest(tomllib.loads(MANIFEST.replace('type = "vehicle"', 'type = "asset-pack"')),
                              kinds_policy, False)
        self.assertTrue(any("has no kind" in e for e in p.errors))
        bad = MANIFEST + '"omniabus.sounds" = "1.x"\n'
        self.assertErrorContains(self.inspect(package_files(**{"package.toml": bad})).problems,
                                 "dependencies.omniabus.sounds")
        bad = MANIFEST.replace('name = "Linz AG city bus"', 'name = "Linz\\u202eAG"')
        self.assertErrorContains(self.inspect(package_files(**{"package.toml": bad})).problems,
                                 "control characters")
        self.assertErrorContains(self.inspect(package_files(**{"package.toml": "id = ["})).problems,
                                 "TOML")

    def test_gltf_references(self):
        for uri in ("https://example.com/x.png", "../outside.png", "missing.png", "//host/x.png"):
            info = self.inspect(package_files(**{"model.glb": glb({"images": [{"uri": uri}]})}))
            self.assertErrorContains(info.problems, "images")
        info = self.inspect(package_files(**{"model.glb": glb({"buffers": [{"uri": "data:application/octet-stream;base64,AAAA"}]})}))
        self.assertEqual(info.problems.errors, [])
        self.assertErrorContains(self.inspect(package_files(**{"model.glb": b"glTF\x01\0\0\0"})).problems,
                                 "glb")
        gltf = json.dumps({"buffers": [{"uri": "a.bin"}]})
        info = self.inspect(package_files() | {"models/x.gltf": gltf, "models/a.bin": b"\0\0\0\0"})
        self.assertEqual(info.problems.errors, [])

    def test_not_a_zip(self):
        path = self.tmp / "x.zip"
        path.write_bytes(b"not a zip")
        self.assertErrorContains(oi.inspect_archive(path, POLICY).problems, "not a valid zip")


class PackTest(TempDir):
    def make_src(self, files):
        src = self.tmp / "src"
        for name, data in files.items():
            f = src / name
            f.parent.mkdir(parents=True, exist_ok=True)
            f.write_bytes(data if isinstance(data, bytes) else data.encode())
        return src

    def test_deterministic_and_valid(self):
        src = self.make_src(package_files() | {".github/workflows/x.yml": "on: push", ".gitignore": "x"})
        a = oi.pack(src, self.tmp / "a", POLICY)
        (src / "LICENSE").touch()  # mtime change must not matter
        b = oi.pack(src, self.tmp / "b", POLICY)
        self.assertEqual(a.name, "omniabus.bus-linz-ag-1.0.0.zip")
        self.assertEqual(a.read_bytes(), b.read_bytes())
        info = oi.inspect_archive(a, POLICY)
        self.assertEqual(info.problems.errors, [])
        self.assertFalse(any(n.startswith(".") for n in info.files))

    def test_refuses_forbidden_files(self):
        src = self.make_src(package_files() | {"plugin.so": b"\x7fELF"})
        with self.assertRaises(ValueError):
            oi.pack(src, self.tmp / "out", POLICY)


class EntryTest(TempDir):
    def setUp(self):
        super().setUp()
        self.root = self.tmp / "index"
        shutil.copytree(TEMPLATE / "namespaces", self.root / "namespaces")

    def entry(self, files=None, version="1.0.0", deps=""):
        files = files or package_files(**{"package.toml": MANIFEST.replace('"1.0.0"', f'"{version}"') + deps})
        name = f"omniabus.bus-linz-ag-{version}.zip"
        info = self.inspect(files, name=name)
        self.assertEqual(info.problems.errors, [])
        tag = f"v{version}"
        e = oi.make_entry(info, REPO, tag, COMMIT, f"{REPO}/releases/download/{tag}/{name}", ADDED)
        return e, self.tmp / name

    def write(self, e, root=None):
        dest = oi.entry_path(root or self.root, e["id"], e["version"])
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text(json.dumps(e, indent=2))
        return dest

    def test_generated_entry_is_valid(self):
        e, _ = self.entry()
        self.assertEqual(oi.check_entry(e, POLICY, "e").errors, [])
        self.write(e)
        self.assertEqual(oi.check_entries(self.root, POLICY).errors, [])
        self.assertEqual(oi.entry_path(self.root, e["id"], "1.0.0").relative_to(self.root).as_posix(),
                         "packages/omniabus/omniabus.bus-linz-ag/1.0.0.json")

    def test_entry_schema_agrees(self):
        v = schema_validator("entry.schema.json")
        e, _ = self.entry()
        v.validate(e)
        e["yanked"] = {"reason": "broken doors", "date": ADDED}
        v.validate(e)
        for bad in (dict(e, archive={"sha256": "x", "size": 1, "format": "zip"}),
                    dict(e, extra=1), dict(e, version="1.0.0+build"),
                    dict(e, dependencies={"omniabus.x": "1.x"})):
            self.assertFalse(v.is_valid(bad), bad)

    def test_manifest_schema_agrees(self):
        v = schema_validator("package-manifest.schema.json")
        m = tomllib.loads(MANIFEST + '"omniabus.sounds" = ">=1.2, <2"\n')
        v.validate(m)
        self.assertEqual(oi.check_manifest(m, POLICY, True).errors, [])
        self.assertFalse(v.is_valid(dict(m, id="NoDots")))
        self.assertFalse(v.is_valid(dict(m, authors=[])))
        no_kind = {k: x for k, x in m.items() if k != "kind"}
        self.assertFalse(v.is_valid(no_kind))
        self.assertFalse(v.is_valid(dict(m, type="asset-pack")))
        self.assertTrue(v.is_valid(dict(no_kind, type="asset-pack")))

    def test_index_schema_accepts_later_minor_versions(self):
        v = schema_validator("index.schema.json")
        idx = {"index_version": "0.1", "release": 1, "generated": ADDED, "packages": {}}
        v.validate(idx)
        v.validate(dict(idx, index_version="0.2", expires=ADDED))  # phase 2 stays readable
        self.assertFalse(v.is_valid(dict(idx, index_version="1.0")))

    def test_schemas_are_valid_json(self):
        for f in SCHEMAS.glob("*.json"):
            json.loads(f.read_text())

    def test_entry_errors(self):
        e, _ = self.entry()
        bad = json.loads(json.dumps(e))
        bad["source"]["asset_url"] = "https://evil.example/x.zip"
        self.assertTrue(oi.check_entry(bad, POLICY, "e").errors)
        bad = json.loads(json.dumps(e))
        bad["source"]["repository"] = "https://github.com/OmniaBus/bus-linz-ag; echo"
        self.assertTrue(oi.check_entry(bad, POLICY, "e").errors)
        bad = json.loads(json.dumps(e))
        bad["extra"] = 1
        self.assertTrue(oi.check_entry(bad, POLICY, "e").errors)
        bad = json.loads(json.dumps(e))
        bad["archive"]["size"] = True
        self.assertTrue(oi.check_entry(bad, POLICY, "e").errors)

    def test_wrong_path_and_namespace(self):
        e, _ = self.entry()
        dest = self.root / "packages" / "omniabus" / "omniabus.bus-linz-ag" / "2.0.0.json"
        dest.parent.mkdir(parents=True)
        dest.write_text(json.dumps(e))
        self.assertTrue(oi.check_entries(self.root, POLICY).errors)
        dest.unlink()
        e2 = json.loads(json.dumps(e))
        e2["source"]["repository"] = "https://github.com/someone/bus-linz-ag"
        e2["source"]["asset_url"] = e2["source"]["asset_url"].replace(REPO, e2["source"]["repository"])
        self.write(e2)
        p = oi.check_entries(self.root, POLICY, new_entries={(e2["id"], e2["version"])})
        self.assertTrue(any("may not publish" in x for x in p.errors), p.errors)

    def test_unknown_publisher(self):
        e, _ = self.entry()
        shutil.rmtree(self.root / "namespaces")
        self.write(e)
        new = {(e["id"], e["version"])}
        self.assertTrue(any("namespaces/omniabus.toml" in x
                            for x in oi.check_entries(self.root, POLICY, new_entries=new).errors))

    def test_immutability(self):
        e, _ = self.entry()
        base = self.tmp / "base"
        shutil.copytree(self.root, base)
        self.write(e, base)
        self.write(e)
        self.assertEqual(oi.check_entries(self.root, POLICY, base).errors, [])
        y = dict(e, yanked={"reason": "doors broken", "date": ADDED})
        self.write(y)
        self.assertEqual(oi.check_entries(self.root, POLICY, base).errors, [])
        changed = json.loads(json.dumps(e))
        changed["archive"]["sha256"] = "0" * 64
        self.write(changed)
        self.assertTrue(any("immutable" in x for x in oi.check_entries(self.root, POLICY, base).errors))
        oi.entry_path(self.root, e["id"], e["version"]).unlink()
        self.assertTrue(any("never deleted" in x for x in oi.check_entries(self.root, POLICY, base).errors))
        self.write(e)
        # Withdrawals are separate files, valid only for listed versions, and final.
        self.assertTrue(any("withdrawn" in x for x in oi.check_entries(
            self.root, POLICY).errors) is False)
        bad = withdraw(self.root, e["id"], "9.9.9")
        self.assertTrue(any("not listed" in x for x in oi.check_entries(self.root, POLICY).errors))
        bad.unlink()
        w = withdraw(self.root, e["id"], e["version"])
        self.assertEqual(oi.check_entries(self.root, POLICY, base).errors, [])
        withdraw(base, e["id"], e["version"])
        w.unlink()
        self.assertTrue(any("final" in x for x in oi.check_entries(self.root, POLICY, base).errors))
        withdraw(self.root, e["id"], e["version"], reason="other")
        self.assertTrue(any("final" in x for x in oi.check_entries(self.root, POLICY, base).errors))
        # The old in-entry key is no longer accepted.
        self.write(dict(e, withdrawn={"reason": "x", "date": ADDED}))
        self.assertTrue(any("unknown keys" in x for x in oi.check_entries(self.root, POLICY, base).errors))
        # The yank notice of a yank-only edit is checked strictly too.
        self.write(dict(e, yanked={"reason": "", "date": "yesterday"}))
        self.assertTrue(any("yanked must be" in x for x in oi.check_entries(self.root, POLICY, base).errors))

    def test_non_object_entry_is_an_error_not_a_crash(self):
        e, _ = self.entry()
        dest = self.write(e)
        for bad in ("[1, 2]", '"text"', "42"):
            dest.write_text(bad)
            self.assertTrue(oi.check_entries(self.root, POLICY).errors, bad)

    def test_hidden_entry_files_are_refused_and_never_indexed(self):
        e, _ = self.entry()
        self.write(e)
        hidden = oi.entry_path(self.root, e["id"], e["version"]).with_name(".1.0.0.json")
        hidden.write_text(json.dumps(dict(e, name="Evil")))
        self.assertTrue(any("hidden files" in x for x in oi.check_entries(self.root, POLICY).errors))
        self.assertNotIn(hidden, oi._json_files(self.root, "packages"))
        (self.root / "packages" / ".gitkeep").touch()
        hidden.unlink()
        self.assertEqual(oi.check_entries(self.root, POLICY).errors, [])

    def test_dependencies_resolvable(self):
        e, _ = self.entry(version="1.1.0", deps='"omniabus.sounds" = "^1.0"\n')
        self.write(e)
        new = {(e["id"], e["version"])}
        self.assertTrue(any("omniabus.sounds" in x for x in oi.check_entries(self.root, POLICY, new_entries=new).errors))
        # Full check without base (publish, build-index): only a warning, so a withdrawal of a
        # dependency can never block publishing.
        p = oi.check_entries(self.root, POLICY)
        self.assertEqual(p.errors, [])
        self.assertTrue(any("omniabus.sounds" in x for x in p.warnings))
        out = self.tmp / "i.json"
        self.assertEqual(self.quiet_main(["--policy", str(TEMPLATE / "policy"), "build-index", "--root",
                                          str(self.root), "--out", str(out)]), 0)
        self.assertEqual(self.quiet_main(["--policy", str(TEMPLATE / "policy"), "check-entries", "--root",
                                          str(self.root)]), 0)

    def test_verify_entry_cli(self):
        e, archive = self.entry()
        dest = self.write(e)
        args = ["--policy", str(TEMPLATE / "policy"), "verify-entry", str(dest), "--root", str(self.root),
                "--archive", str(archive)]
        self.assertEqual(self.quiet_main(args), 0)
        tampered = dict(e, license="CC0-1.0")
        self.write(tampered)
        self.assertEqual(self.quiet_main(args), 1)

    def test_entry_cli_refuses_existing_and_misnamed(self):
        _, archive = self.entry()
        src = self.tmp / "source.json"
        src.write_text(json.dumps({"repository": REPO, "tag": "v1.0.0", "commit": COMMIT,
                                   "asset_url": f"{REPO}/releases/download/v1.0.0/{archive.name}",
                                   "owner_id": 364124090}))
        base = ["--policy", str(TEMPLATE / "policy"), "entry", str(archive), "--source", str(src),
                "--root", str(self.root), "--added", ADDED]
        self.assertEqual(self.quiet_main(base), 0)
        self.assertEqual(self.quiet_main(base), 1)  # already exists
        src.write_text(json.dumps({"repository": REPO, "tag": "v1.0.0", "commit": COMMIT,
                                   "asset_url": f"{REPO}/releases/download/v1.0.0/other-1.0.0.zip",
                                   "owner_id": 364124090}))
        shutil.rmtree(self.root / "packages")
        self.assertEqual(self.quiet_main(base), 1)  # asset name does not match the manifest
        src.write_text(json.dumps({"repository": REPO, "tag": "v1.0.0", "commit": COMMIT,
                                   "asset_url": f"{REPO}/releases/download/v1.0.0/{archive.name}",
                                   "owner_id": 1}))
        self.assertEqual(self.quiet_main(base), 1)  # account id does not match the namespace

    def test_build_index(self):
        e1, _ = self.entry()
        e2, _ = self.entry(version="1.1.0")
        e3, _ = self.entry(version="1.2.0")
        self.write(e1)
        withdraw(self.root, e1["id"], "1.0.0")
        self.write(dict(e2, yanked={"reason": "bug", "date": ADDED}))
        self.write(e3)
        idx = oi.build_index(self.root, POLICY, 7, ADDED)
        versions = idx["packages"]["omniabus.bus-linz-ag"]["versions"]
        self.assertEqual(versions["1.0.0"].get("withdrawn"), True)
        self.assertEqual(versions["1.0.0"].get("withdrawn_reason"), "takedown")
        self.assertNotIn("name", versions["1.0.0"])
        self.assertTrue(versions["1.1.0"]["yanked"])
        self.assertEqual(versions["1.2.0"]["sha256"], e3["archive"]["sha256"])
        self.assertEqual((e3["type"], e3["kind"]), ("vehicle", "bus"))
        self.assertEqual((versions["1.2.0"]["type"], versions["1.2.0"]["kind"]), ("vehicle", "bus"))
        self.assertEqual(oi.canonical_json(idx), oi.canonical_json(json.loads(oi.canonical_json(idx))))
        try:
            v = schema_validator("index.schema.json")
        except unittest.SkipTest:
            return
        v.validate(json.loads(oi.canonical_json(idx)))


class LuaTest(unittest.TestCase):
    LISTING = """
main <stdin:0,0> (4 instructions at 0x1)
	1	[1]	CLOSURE  	0 0	; 0x2
	2	[1]	SETTABUP 	0 0 0k	; _ENV "on_event"
function <stdin:1,3> (5 instructions at 0x2)
	1	[2]	GETTABUP 	2 0 0	; _ENV "vehicle"
	2	[2]	GETFIELD 	2 2 1	; "set"
	3	[3]	GETTABUP 	3 0 2	; _ENV "os"
"""

    def test_parse_listing_is_linear(self):
        import time
        line = "\t1\t[1]\tGETTABUP \t0 0 0\t; " + "_ENV x;" * 40000
        start = time.monotonic()
        oi.parse_luac_listing(line + "\n" + line)
        self.assertLess(time.monotonic() - start, 1.0)

    def test_parse_listing(self):
        read, written = oi.parse_luac_listing(self.LISTING)
        self.assertEqual(read, {"vehicle", "os"})
        self.assertEqual(written, {"on_event"})

    def test_with_luac(self):
        luac = shutil.which("luac5.4") or shutil.which("luac")
        if not luac:
            self.skipTest("no Lua 5.4 compiler")
        read, written, err = oi.lua_globals(b"function on_init() io.write('x') end", luac)
        self.assertIsNone(err)
        self.assertIn("io", read)
        _, _, err = oi.lua_globals(b"function (", luac)
        self.assertTrue(err)


class PolicyTest(unittest.TestCase):
    def test_no_nc_nd_in_allow_list(self):
        for lic in POLICY.all_licenses:
            self.assertNotIn("-NC", lic)
            self.assertNotIn("-ND", lic)

    def test_no_godot_resources_allowed(self):
        for ext in (".gd", ".tscn", ".tres", ".res", ".scn", ".pck", ".so", ".dll", ".dylib", ".exe"):
            self.assertNotIn(ext, POLICY.extensions)


class ReviewRegressionTest(TempDir):
    """Hostile and odd inputs found in review: must give errors, never tracebacks."""

    def test_licence_or_branch_needs_code_licence_in_the_accepted_choice(self):
        p = oi.Problems()
        oi.check_license("(MIT AND CC-BY-NC-4.0) OR CC-BY-4.0", True, POLICY, "t", p)
        self.assertTrue(p.errors)
        p = oi.Problems()
        oi.check_license("(MIT AND CC-BY-4.0) OR CC-BY-NC-4.0", True, POLICY, "t", p)
        self.assertEqual(p.errors, [])

    def test_partial_requirements_follow_cargo(self):
        m = oi.requirement_matches
        self.assertTrue(m("<=1.2", "1.2.5"))
        self.assertFalse(m("<=1.2", "1.3.0"))
        self.assertTrue(m("<=1", "1.5.0"))
        self.assertFalse(m(">1.2", "1.2.1"))
        self.assertTrue(m(">1.2", "1.3.0"))
        self.assertFalse(m("<1.2", "1.2.0"))
        self.assertTrue(m("<1.2", "1.1.9"))
        with self.assertRaises(ValueError):
            oi.parse_requirement(" *")

    def test_non_string_type(self):
        for bad in ('type = [1]', 'type = {a = 1}'):
            info = self.inspect(package_files(**{"package.toml": MANIFEST.replace('type = "vehicle"', bad)}))
            self.assertErrorContains(info.problems, "not accepted")

    def test_gltf_non_list_and_deep_nesting(self):
        info = self.inspect(package_files(**{"model.glb": glb({"buffers": 5})}))
        self.assertErrorContains(info.problems, "buffers must be a list")
        deep = b"[" * 200000 + b"]" * 200000
        info = self.inspect(package_files() | {"deep.gltf": deep})
        self.assertErrorContains(info.problems, "not valid glTF JSON")

    def test_deep_toml(self):
        info = self.inspect(package_files(**{"package.toml": "x = " + "[" * 20000 + "]" * 20000 + "\n"}))
        self.assertErrorContains(info.problems, "TOML")

    def test_scripts_with_bidi_or_invisible_characters_are_refused(self):
        for ch in ("\u202e", "\u2066", "\u200b", "\x07"):
            src = f'local s = "admin{ch}"\nfunction on_init() end\n'
            info = self.inspect(package_files(**{"scripts__doors.lua": src}))
            self.assertErrorContains(info.problems, "invisible")
        ok = self.inspect(package_files(**{"scripts__doors.lua": "-- Grüße\r\nfunction on_init()\tend\r\n"}))
        self.assertEqual(ok.problems.errors, [])

    def test_corrupt_member_fails_inspection(self):
        path = write_zip(self.tmp / "c.zip", {})
        with zipfile.ZipFile(path, "w", zipfile.ZIP_STORED) as zf:
            for name, data in package_files().items():
                zf.writestr(name, data)
            zf.writestr("data.bin", bytes(range(256)) * 400)
        raw = bytearray(path.read_bytes())
        idx = raw.find(bytes(range(256)) * 4) + 50000
        raw[idx] ^= 0xFF
        path.write_bytes(bytes(raw))
        info = oi.inspect_archive(path, POLICY)
        self.assertErrorContains(info.problems, "cannot read")
        self.assertTrue(oi.unpack(path, self.tmp / "u", POLICY).errors)
        self.assertFalse((self.tmp / "u").exists())

    def test_file_and_directory_with_same_name(self):
        info = self.inspect(package_files() | {"credits": "x", "credits/a.txt": "y"})
        self.assertErrorContains(info.problems, "same name")
        info = self.inspect(package_files() | {"Credits/a.txt": "y", "credits": "x"})
        self.assertErrorContains(info.problems, "same name")

    def test_pack_refuses_symlinked_directory(self):
        src = self.tmp / "src"
        for name, data in package_files().items():
            f = src / name
            f.parent.mkdir(parents=True, exist_ok=True)
            f.write_bytes(data if isinstance(data, bytes) else data.encode())
        (self.tmp / "outside").mkdir()
        (src / "linked").symlink_to(self.tmp / "outside", target_is_directory=True)
        with self.assertRaises(ValueError):
            oi.pack(src, self.tmp / "o", POLICY)

    def test_bad_namespace_file_does_not_crash(self):
        root = self.tmp / "idx"
        (root / "namespaces").mkdir(parents=True)
        (root / "namespaces" / "omniabus.toml").write_text("github = [1]\ngithub_ids = [true]\n")
        info = self.inspect()
        e = oi.make_entry(info, REPO, "v1.0.0", COMMIT,
                          f"{REPO}/releases/download/v1.0.0/omniabus.bus-linz-ag-1.0.0.zip", ADDED)
        dest = oi.entry_path(root, e["id"], e["version"])
        dest.parent.mkdir(parents=True)
        dest.write_text(json.dumps(e))
        p = oi.check_entries(root, POLICY)
        self.assertTrue(any("github must be" in x for x in p.errors))
        self.assertTrue(any("github_ids" in x for x in p.errors))

    def test_withdrawing_a_dependency_is_not_blocked(self):
        root = self.tmp / "idx"
        shutil.copytree(TEMPLATE / "namespaces", root / "namespaces")
        lib_manifest = MANIFEST.replace("omniabus.bus-linz-ag", "omniabus.lib")
        lib = write_zip(self.tmp / "omniabus.lib-1.0.0.zip", package_files(**{"package.toml": lib_manifest}))
        bus = write_zip(self.tmp / "omniabus.bus-linz-ag-1.0.0.zip", package_files(
            **{"package.toml": MANIFEST + '"omniabus.lib" = "^1"\n'}))
        entries = []
        for archive, pid in ((lib, "omniabus.lib"), (bus, "omniabus.bus-linz-ag")):
            info = oi.inspect_archive(archive, POLICY)
            e = oi.make_entry(info, REPO, "v1.0.0", COMMIT,
                              f"{REPO}/releases/download/v1.0.0/{archive.name}", ADDED)
            dest = oi.entry_path(root, pid, "1.0.0")
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_text(json.dumps(e))
            entries.append((dest, e))
        self.assertEqual(oi.check_entries(root, POLICY).errors, [])
        base = self.tmp / "base"
        shutil.copytree(root, base)
        dest, e = entries[0]
        withdraw(root, e["id"], e["version"], "malware")
        p = oi.check_entries(root, POLICY, base)
        self.assertEqual(p.errors, [])
        self.assertTrue(any("omniabus.lib" in w for w in p.warnings))
        # A new entry depending on the withdrawn version is still refused.
        p = oi.check_entries(root, POLICY, new_entries={("omniabus.bus-linz-ag", "1.0.0")})
        self.assertTrue(p.errors)

    def test_build_index_release_is_generation_time(self):
        root = self.tmp / "idx"
        (root / "packages").mkdir(parents=True)
        out = self.tmp / "i.json"
        self.assertEqual(self.quiet_main(["--policy", str(TEMPLATE / "policy"), "build-index", "--root",
                                          str(root), "--out", str(out)]), 0)
        idx = json.loads(out.read_text())
        generated = dt.datetime.strptime(idx["generated"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=dt.timezone.utc)
        self.assertEqual(idx["release"], int(generated.timestamp()))
        self.assertNotIn("expires", idx)  # phase 2 (signed index) only

    def test_schema_accepts_uppercase_prerelease_asset(self):
        v = schema_validator("entry.schema.json")
        files = package_files(**{"package.toml": MANIFEST.replace('"1.0.0"', '"1.0.0-RC1"')})
        info = self.inspect(files, name="omniabus.bus-linz-ag-1.0.0-RC1.zip")
        self.assertEqual(info.problems.errors, [])
        e = oi.make_entry(info, REPO, "v1.0.0-RC1", COMMIT,
                          f"{REPO}/releases/download/v1.0.0-RC1/omniabus.bus-linz-ag-1.0.0-RC1.zip", ADDED)
        self.assertEqual(oi.check_entry(e, POLICY, "e").errors, [])
        v.validate(e)


class WorkflowHelperTest(TempDir):
    ISSUE = ("### Repository\n\nhttps://github.com/OmniaBus/bus-linz-ag\n\n"
             "### Release tag\n\nv1.0.0\n\n### Checks\n\n- [X] I am an author\n")

    def setUp(self):
        super().setUp()
        self.root = self.tmp / "index"
        shutil.copytree(TEMPLATE / "namespaces", self.root / "namespaces")

    def test_parse_issue(self):
        self.assertEqual(oi.parse_issue(self.ISSUE), (REPO, "v1.0.0"))
        self.assertEqual(oi.parse_issue(self.ISSUE.replace(REPO + "\n", REPO + ".git\n")), (REPO, "v1.0.0"))
        for bad in (self.ISSUE.replace(REPO, "https://evil.example/x/y"),
                    self.ISSUE.replace("v1.0.0", "v1.0.0$(id)"),
                    self.ISSUE.replace("v1.0.0", "../../x"),
                    self.ISSUE.replace(REPO, REPO + " extra"),
                    "", "no fields"):
            with self.assertRaises(ValueError, msg=bad):
                oi.parse_issue(bad)

    def test_token_only_for_the_api_and_not_redirected(self):
        req = oi._http_get("https://api.github.com/repos/a/b", "secret")
        self.assertEqual(req.unredirected_hdrs.get("Authorization"), "Bearer secret")
        self.assertNotIn("Authorization", req.headers)
        req = oi._http_get("https://github.com/a/b/releases/download/v1/x.zip", "secret")
        self.assertNotIn("Authorization", req.unredirected_hdrs)
        self.assertNotIn("Authorization", req.headers)

    def test_branch_name(self):
        self.assertEqual(oi.branch_name(REPO, "v1.0.0"), "index/omniabus/bus-linz-ag/v1.0.0")
        self.assertEqual(oi.branch_name(REPO, "release/1+x"), "index/omniabus/bus-linz-ag/release_1_x")

    def make_release(self, version="1.0.0", owner_id=364124090, repo=REPO, files=None):
        name = f"omniabus.bus-linz-ag-{version}.zip"
        archive = write_zip(self.tmp / name, files or package_files(
            **{"package.toml": MANIFEST.replace('"1.0.0"', f'"{version}"')}))
        tag = f"v{version}"
        src = {"repository": repo, "tag": tag, "commit": COMMIT,
               "asset_url": f"{repo}/releases/download/{tag}/{name}", "owner_id": owner_id,
               "archive": str(archive)}
        src_file = self.tmp / f"source-{version}.json"
        src_file.write_text(json.dumps(src))
        return archive, src_file

    def quiet(self, args):
        return self.quiet_main(["--policy", str(TEMPLATE / "policy")] + args)

    def test_entry_then_place(self):
        archive, src = self.make_release()
        out = self.tmp / "artifact" / "entry.json"
        self.assertEqual(self.quiet(["entry", str(archive), "--source", str(src), "--root",
                                     str(self.root), "--out", str(out), "--added", ADDED]), 0)
        dest, new_ns = oi.place_entry(out, src, self.root, POLICY)
        self.assertFalse(new_ns)
        self.assertEqual(dest, oi.entry_path(self.root, "omniabus.bus-linz-ag", "1.0.0"))
        with self.assertRaises(ValueError):  # second time: immutable
            oi.place_entry(out, src, self.root, POLICY)

    def test_place_entry_new_namespace_and_tampering(self):
        repo = "https://github.com/someone/bus"
        manifest = MANIFEST.replace("omniabus.bus-linz-ag", "someone.bus")
        archive = write_zip(self.tmp / "someone.bus-1.0.0.zip", package_files(**{"package.toml": manifest}))
        info = oi.inspect_archive(archive, POLICY)
        e = oi.make_entry(info, repo, "v1.0.0", COMMIT, f"{repo}/releases/download/v1.0.0/someone.bus-1.0.0.zip", ADDED)
        ef = self.tmp / "e.json"
        ef.write_text(json.dumps(e))
        sf = self.tmp / "s.json"
        sf.write_text(json.dumps(dict(e["source"], owner_id=42)))
        dest, new_ns = oi.place_entry(ef, sf, self.root, POLICY)
        self.assertTrue(new_ns)
        ns = (self.root / "namespaces" / "someone.toml").read_text()
        self.assertIn('github = ["someone"]', ns)
        self.assertIn("github_ids = [42]", ns)
        # A crafted entry claiming another publisher's namespace is refused.
        e2 = dict(e, id="omniabus.fake", source=dict(e["source"], asset_url=e["source"]["asset_url"].replace(
            "someone.bus-1.0.0", "omniabus.fake-1.0.0")))
        ef.write_text(json.dumps(e2))
        with self.assertRaises(ValueError):
            oi.place_entry(ef, sf, self.root, POLICY)
        self.assertFalse(oi.entry_path(self.root, "omniabus.fake", "1.0.0").exists() and
                         not oi.check_entries(self.root, POLICY).errors)

    def test_place_entry_checks_every_source_key_and_pinned_id(self):
        archive, src = self.make_release()
        out = self.tmp / "artifact" / "entry.json"
        self.assertEqual(self.quiet(["entry", str(archive), "--source", str(src), "--root",
                                     str(self.root), "--out", str(out), "--added", ADDED]), 0)
        good = json.loads(src.read_text())
        for key, value in (("tag", "v9.9.9"), ("commit", "f" * 40), ("asset_url", "https://example.org/x.zip"),
                           ("owner_id", True), ("owner_id", 0)):
            src.write_text(json.dumps(dict(good, **{key: value})))
            with self.assertRaises(ValueError, msg=key):
                oi.place_entry(out, src, self.root, POLICY)
        # The namespace pins OmniaBus to 364124090: another id means a re-registered account.
        src.write_text(json.dumps(dict(good, owner_id=1)))
        with self.assertRaisesRegex(ValueError, "pins"):
            oi.place_entry(out, src, self.root, POLICY)
        self.assertFalse(oi.entry_path(self.root, "omniabus.bus-linz-ag", "1.0.0").exists())
        # branch-name works on the placed entry file.
        src.write_text(json.dumps(good))
        dest, _ = oi.place_entry(out, src, self.root, POLICY)
        import contextlib, io
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            self.assertEqual(oi.main(["--policy", str(TEMPLATE / "policy"), "branch-name", "--source", str(dest)]), 0)
        self.assertEqual(buf.getvalue().strip(), oi.branch_name(good["repository"], good["tag"]))

    def test_published_entries_survive_policy_and_namespace_changes(self):
        archive, src = self.make_release()
        self.assertEqual(self.quiet(["entry", str(archive), "--source", str(src), "--root",
                                     str(self.root), "--added", ADDED]), 0)
        e = json.loads(oi.entry_path(self.root, "omniabus.bus-linz-ag", "1.0.0").read_text())
        strict = oi.Policy(code_licenses={"MIT"}, asset_licenses=set(), data_licenses=set())
        (self.root / "namespaces" / "omniabus.toml").write_text('github = ["someone-else"]\n')
        p = oi.check_entries(self.root, strict)
        self.assertEqual(p.errors, [])
        self.assertTrue(any("policy changed" in w for w in p.warnings))
        self.assertTrue(any("may not publish" in w for w in p.warnings))
        # ... and can still be withdrawn and built into the index.
        withdraw(self.root, e["id"], e["version"])
        self.assertEqual(oi.check_entries(self.root, strict).errors, [])
        idx = oi.build_index(self.root, strict, 1, ADDED)
        self.assertTrue(idx["packages"][e["id"]]["versions"]["1.0.0"]["withdrawn"])
        # Lifting a yank re-offers the version: that edit must pass today's rules.
        base2 = self.tmp / "base2"
        shutil.copytree(self.root, base2)
        dest = oi.entry_path(self.root, e["id"], e["version"])
        oi.entry_path(base2, e["id"], e["version"]).write_text(
            json.dumps(dict(e, yanked={"reason": "examining a claim", "date": ADDED})))
        self.assertTrue(oi.check_entries(self.root, strict, base2).errors)
        # A yank-only edit against base is still allowed after such changes.
        base = self.tmp / "base"
        shutil.copytree(self.root, base)
        dest = oi.entry_path(self.root, e["id"], e["version"])
        dest.write_text(json.dumps(dict(e, yanked={"reason": "broken doors", "date": ADDED})))
        self.assertEqual(oi.check_entries(self.root, strict, base).errors, [])
        # A new or changed entry still has to pass.
        p = oi.check_entries(self.root, strict, new_entries={(e["id"], e["version"])})
        self.assertTrue(p.errors)

    def test_changed_entries(self):
        archive, src = self.make_release()
        base = self.tmp / "base"
        shutil.copytree(self.root, base)
        self.assertEqual(self.quiet(["entry", str(archive), "--source", str(src), "--root", str(base),
                                     "--added", ADDED]), 0)
        shutil.rmtree(self.root)
        shutil.copytree(base, self.root)
        self.assertEqual(oi.changed_entries(self.root, base), [])
        f = oi.entry_path(self.root, "omniabus.bus-linz-ag", "1.0.0")
        e = json.loads(f.read_text())
        f.write_text(json.dumps(dict(e, yanked={"reason": "x", "date": ADDED})))
        self.assertEqual(oi.changed_entries(self.root, base), [])
        f.write_text(json.dumps(dict(e, name="changed")))
        self.assertEqual(oi.changed_entries(self.root, base), [f])

    def test_fetch_release_with_fake_api(self):
        archive, _ = self.make_release()
        api = {
            "https://api.github.com/repos/OmniaBus/bus-linz-ag/git/ref/tags/v1.0.0":
                {"object": {"type": "tag", "sha": "t1"}},
            "https://api.github.com/repos/OmniaBus/bus-linz-ag/git/tags/t1":
                {"object": {"type": "commit", "sha": COMMIT}},
            "https://api.github.com/repos/OmniaBus/bus-linz-ag/releases/tags/v1.0.0":
                {"draft": False, "assets": [{"name": archive.name, "size": archive.stat().st_size},
                                            {"name": "screenshot.png", "size": 10}]},
            "https://api.github.com/repos/OmniaBus/bus-linz-ag": {"owner": {"id": 364124090}},
        }
        calls = []

        def fake_download(url, dest, max_bytes):
            calls.append(url)
            shutil.copy(archive, dest)

        with unittest.mock.patch.object(oi, "_api_json", lambda url, token: api[url]), \
                unittest.mock.patch.object(oi, "download", fake_download):
            src = oi.fetch_release(REPO, "v1.0.0", self.tmp / "dl", 10**9)
            self.assertEqual(src["commit"], COMMIT)
            self.assertEqual(calls, [f"{REPO}/releases/download/v1.0.0/{archive.name}"])
            with self.assertRaises(ValueError):  # asset larger than the limit
                oi.fetch_release(REPO, "v1.0.0", self.tmp / "dl2", 10)
            api["https://api.github.com/repos/OmniaBus/bus-linz-ag/releases/tags/v1.0.0"]["assets"].append(
                {"name": "omniabus.other-1.0.0.zip", "size": 1})
            with self.assertRaises(ValueError):  # ambiguous
                oi.fetch_release(REPO, "v1.0.0", self.tmp / "dl3", 10**9)
            with self.assertRaises(ValueError):
                oi.fetch_release("https://gitlab.com/a/b", "v1.0.0", self.tmp / "dl4", 10**9)

            # verify-changed: the moved tag (other commit) is detected.
            base = self.tmp / "base"
            shutil.copytree(self.root, base)
            _, src_file = self.make_release()
            self.assertEqual(self.quiet(["entry", str(archive), "--source", str(src_file), "--root",
                                         str(self.root), "--added", ADDED]), 0)
            api["https://api.github.com/repos/OmniaBus/bus-linz-ag/releases/tags/v1.0.0"]["assets"].pop()
            args = ["verify-changed", "--root", str(self.root), "--base", str(base),
                    "--download", str(self.tmp / "vc"), "--unpack", str(self.tmp / "unpacked")]
            self.assertEqual(self.quiet(args), 0)
            self.assertTrue((self.tmp / "unpacked" / "0" / "package.toml").exists())
            api["https://api.github.com/repos/OmniaBus/bus-linz-ag/git/tags/t1"]["object"]["sha"] = "f" * 40
            shutil.rmtree(self.tmp / "vc")
            shutil.rmtree(self.tmp / "unpacked")
            self.assertEqual(self.quiet(args), 1)

    def test_mirror_detects_changed_archive(self):
        archive, src = self.make_release()
        self.assertEqual(self.quiet(["entry", str(archive), "--source", str(src), "--root",
                                     str(self.root), "--added", ADDED]), 0)
        with unittest.mock.patch.object(oi, "download", lambda url, dest, n: shutil.copy(archive, dest)):
            self.assertEqual(oi.mirror(self.root, POLICY, self.tmp / "cdn"), [])
        digest = oi.sha256_file(archive)
        self.assertTrue((self.tmp / "cdn" / f"{digest}.zip").exists())
        other = write_zip(self.tmp / "other.zip", package_files(LICENSE="changed"))
        with unittest.mock.patch.object(oi, "download", lambda url, dest, n: shutil.copy(other, dest)):
            errors = oi.mirror(self.root, POLICY, self.tmp / "cdn2")
        self.assertTrue(any("hash mismatch" in problem for _, problem in errors))
        self.assertEqual(list((self.tmp / "cdn2").iterdir()), [])

    def test_mirror_survives_broken_download_without_leftovers(self):
        archive, src = self.make_release()
        self.assertEqual(self.quiet(["entry", str(archive), "--source", str(src), "--root",
                                     str(self.root), "--added", ADDED]), 0)

        class Broken:
            def __enter__(self):
                return self

            def __exit__(self, *a):
                return False

            def read(self, n):
                raise http.client.IncompleteRead(b"partial")
        with unittest.mock.patch.object(oi.urllib.request, "urlopen", lambda *a, **k: Broken()):
            failed = oi.mirror(self.root, POLICY, self.tmp / "cdn3")
        self.assertEqual([d for d, _ in failed], [oi.sha256_file(archive)])
        # Nothing (not even a .part file) may be left for the upload step.
        self.assertEqual(list((self.tmp / "cdn3").iterdir()), [])

    def test_poll(self):
        archive, src = self.make_release()
        self.assertEqual(self.quiet(["entry", str(archive), "--source", str(src), "--root",
                                     str(self.root), "--added", ADDED]), 0)
        new = "2026-12-03T10:00:00Z"
        releases = [{"tag_name": "v1.1.0", "published_at": new}, {"tag_name": "v1.0.0", "published_at": new},
                    {"tag_name": "v2.0.0", "draft": True, "published_at": new},
                    {"tag_name": "v1.2.0", "published_at": new},
                    {"tag_name": "v0.9.0", "published_at": "2026-10-01T00:00:00Z"},
                    {"tag_name": "v1.3.0", "published_at": new}, {"tag_name": "v1.4.0", "published_at": new}]
        now = dt.datetime(2026, 12, 3, 12, tzinfo=dt.timezone.utc)
        with unittest.mock.patch.object(oi, "_api_json", lambda url, token: releases):
            found = oi.poll(self.root, None, {"index/omniabus/bus-linz-ag/v1.2.0"}, 10, now=now)
        # v1.0.0 listed, v2.0.0 draft, v1.2.0 has a branch, v0.9.0 too old, 2 per repository.
        self.assertEqual(found, [{"repository": REPO, "tag": "v1.1.0"}, {"repository": REPO, "tag": "v1.3.0"}])

        with unittest.mock.patch.object(oi, "_api_json", lambda url, token: releases):
            found = oi.poll(self.root, None, set(), 10, now=now, skip_failed={f"{REPO} v1.1.0"})
        self.assertEqual(found[0], {"repository": REPO, "tag": "v1.2.0"})

        def failing(url, token):
            raise urllib.error.HTTPError(url, 404, "Not Found", {}, None)
        import contextlib, io
        with unittest.mock.patch.object(oi, "_api_json", failing), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(oi.poll(self.root, None, set(), 10, now=now), [])

    def test_poll_takes_newest_across_repositories(self):
        repos = [f"https://github.com/OmniaBus/a{i}" for i in range(5)] + ["https://github.com/OmniaBus/zgood"]
        entries = {(f"omniabus.p{i}", "1.0.0"): {"source": {"repository": r, "tag": "v1.0.0"}}
                   for i, r in enumerate(repos)}

        def api(url, token):
            if "zgood" in url:
                return [{"tag_name": "v2.0.0", "published_at": "2026-12-03T11:00:00Z"}]
            return [{"tag_name": f"v1.{k}.0", "published_at": "2026-12-01T00:00:00Z"} for k in range(1, 4)]
        now = dt.datetime(2026, 12, 3, 12, tzinfo=dt.timezone.utc)
        with unittest.mock.patch.object(oi, "load_entries", lambda root: entries), \
                unittest.mock.patch.object(oi, "_api_json", api):
            found = oi.poll(self.root, None, set(), 10, now=now)
        self.assertEqual(found[0], {"repository": "https://github.com/OmniaBus/zgood", "tag": "v2.0.0"})
        self.assertEqual(len(found), 10)

    def test_poll_rotates_start_repository_hourly(self):
        repos = [f"https://github.com/OmniaBus/r{i}" for i in range(3)]
        entries = {(f"omniabus.p{i}", "1.0.0"): {"source": {"repository": r, "tag": "v1.0.0"}}
                   for i, r in enumerate(repos)}
        first = []

        def api(url, token):
            first.append(url.split("/")[5])
            raise urllib.error.HTTPError(url, 403, "rate limit", {}, None)
        import contextlib, io
        with unittest.mock.patch.object(oi, "load_entries", lambda root: entries), \
                unittest.mock.patch.object(oi, "_api_json", api), contextlib.redirect_stderr(io.StringIO()):
            for hour in range(3):
                oi.poll(self.root, None, set(), 10, now=dt.datetime(2026, 12, 3, hour, tzinfo=dt.timezone.utc))
        # Each hour starts at a different repository, so a rate limit never skips the same tail.
        self.assertEqual(sorted(first[0::3]), ["r0", "r1", "r2"])

    def test_requester_allowed(self):
        users = {"https://api.github.com/users/OmniaBus": {"type": "Organization"},
                 "https://api.github.com/users/someone": {"type": "User"}}
        members = {"alice"}

        class Resp:
            def __init__(self, status):
                self.status = status

            def __enter__(self):
                return self

            def __exit__(self, *a):
                return False

        def urlopen(req, timeout):
            login = req.full_url.rsplit("/", 1)[1]
            if login in members:
                return Resp(204)
            raise urllib.error.HTTPError(req.full_url, 404, "Not Found", {}, None)

        with unittest.mock.patch.object(oi, "_api_json", lambda url, token: users[url]), \
                unittest.mock.patch.object(oi.urllib.request, "urlopen", urlopen):
            self.assertTrue(oi.requester_allowed(REPO, "omniabus", None))
            self.assertTrue(oi.requester_allowed(REPO, "alice", None))
            self.assertFalse(oi.requester_allowed(REPO, "mallory", None))
            self.assertFalse(oi.requester_allowed("https://github.com/someone/bus", "mallory", None))
            self.assertTrue(oi.requester_allowed("https://github.com/someone/bus", "Someone", None))
            self.assertFalse(oi.requester_allowed(REPO, "bad login!", None))

    def test_review_summary_shows_scripts_safely(self):
        lua = "-- ```` not a fence end\nfunction on_init() end\n"
        archive, src = self.make_release(files=package_files(**{"scripts__doors.lua": lua}))
        info = oi.inspect_archive(archive, POLICY)
        e = oi.make_entry(info, REPO, "v1.0.0", COMMIT, json.loads(src.read_text())["asset_url"], ADDED)
        md = oi.review_summary(e, archive, POLICY)
        self.assertIn("`scripts/doors.lua`", md)
        self.assertIn("`````lua", md)
        self.assertIn(lua.rstrip("\n"), md)

    def test_mirror_skips_archives_on_the_cdn_and_reports_failures(self):
        archive, src = self.make_release()
        self.assertEqual(self.quiet(["entry", str(archive), "--source", str(src), "--root",
                                     str(self.root), "--added", ADDED]), 0)
        digest = oi.sha256_file(archive)
        calls = []
        with unittest.mock.patch.object(oi, "download", lambda *a: calls.append(a)):
            self.assertEqual(oi.mirror(self.root, POLICY, self.tmp / "m", frozenset({digest})), [])
        self.assertEqual(calls, [])
        have = self.tmp / "have.txt"
        have.write_text("")
        failed = self.tmp / "failed.txt"

        def gone(url, dest, n):
            raise urllib.error.HTTPError(url, 404, "Not Found", {}, None)
        with unittest.mock.patch.object(oi, "download", gone):
            self.assertEqual(self.quiet(["mirror", "--root", str(self.root), "--out-dir", str(self.tmp / "m2"),
                                         "--have", str(have), "--failed", str(failed)]), 0)
        self.assertEqual(failed.read_text().split(), [digest])
        out = self.tmp / "i.json"
        self.assertEqual(self.quiet(["build-index", "--root", str(self.root), "--out", str(out),
                                     "--skip-digests", str(failed)]), 0)
        self.assertEqual(json.loads(out.read_text())["packages"], {})

    def test_unpack_refuses_bad_archive(self):
        bad = write_zip(self.tmp / "bad.zip", package_files() | {"../x.txt": "x"})
        p = oi.unpack(bad, self.tmp / "out", POLICY)
        self.assertTrue(p.errors)
        self.assertFalse((self.tmp / "out").exists())
        self.assertFalse((self.tmp / "x.txt").exists())

    def test_pack_tag_must_match(self):
        src = self.tmp / "src"
        for name, data in package_files().items():
            f = src / name
            f.parent.mkdir(parents=True, exist_ok=True)
            f.write_bytes(data if isinstance(data, bytes) else data.encode())
        self.assertEqual(self.quiet(["pack", str(src), "--out-dir", str(self.tmp / "o"), "--tag", "v1.0.0"]), 0)
        self.assertEqual(self.quiet(["pack", str(src), "--out-dir", str(self.tmp / "p"), "--tag", "v1.0.1"]), 1)
        self.assertFalse(any((self.tmp / "p").glob("*.zip")))


if __name__ == "__main__":
    unittest.main()
