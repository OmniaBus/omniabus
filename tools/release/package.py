#!/usr/bin/env python3
"""Builds the package of this platform (ADR 0021 §2): exports the game with the pinned engine and
adds launcher, licences, README.txt, state.json and install.json.

  package.py --channel test --version 0.4.0 --build 112 --godot EDITOR --template FILE --out DIR

Before: scons target=template_release (macOS: arch=universal) and, except on macOS, scons launcher.
Prints the path of the zip. Python standard library only.
"""

from __future__ import annotations

import argparse
import contextlib
import json
import os
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
GAME = ROOT / "game"
PINS = json.loads(Path(__file__).with_name("godot.json").read_text())
PLATFORMS = {"linux": "linux-x86_64", "win32": "windows-x86_64", "darwin": "macos-universal"}
CHANNELS = ("test", "stable")
REPO_URL = "https://github.com/OmniaBus/omniabus"

# Name in the folder licenses/ -> file in the repository. godot-engine.txt is generated.
LICENSES = {
    "GPL-3.0.txt": "LICENSE",
    "mod-exception.md": "LICENSE-MOD-EXCEPTION.md",
    "credits.md": "CREDITS.md",
    "credits-textures.md": "game/assets/textures/CREDITS.md",
    "credits-passengers.md": "game/assets/passengers/CREDITS.md",
    "CC-BY-SA-4.0.txt": "game/assets/vehicles/bus-linz-ag/LICENSE",
    "CC0-1.0.txt": "game/vehicles/default/LICENSE",
    "godot-cpp.txt": "extern/godot-cpp/LICENSE.md",
    "lua.txt": "extern/lua/LICENSE",
    "tomlplusplus.txt": "extern/tomlplusplus/LICENSE",
    "earcut.txt": "extern/earcut/LICENSE",
    "CDT.txt": "extern/CDT/LICENSE",
    "CDT-LLVM.txt": "extern/CDT/LICENSE-LLVM.txt",
    "CDT-predicates.txt": "extern/CDT/LICENSE-predicates.txt",
}
START = {
    "windows-x86_64": (
        "Das ganze Archiv entpacken, dann OmniaBus.exe starten. Windows warnt beim ersten Start vor\n"
        "einem unbekannten Herausgeber, weil das Spiel nicht kostenpflichtig signiert ist.\n"
        "Anleitung mit Bildern: https://omniabus.org/download",
        "Unpack the whole archive, then start OmniaBus.exe. Windows warns about an unknown publisher\n"
        "at the first start, because the game carries no paid signature.\n"
        "Steps with pictures: https://omniabus.org/en/download"),
    "linux-x86_64": (
        "Das ganze Archiv entpacken, dann die Datei OmniaBus starten.",
        "Unpack the whole archive, then start the file OmniaBus."),
    "macos-universal": (
        "OmniaBus.app in den Ordner Programme ziehen und starten. macOS verweigert den ersten Start,\n"
        "weil das Spiel nicht kostenpflichtig beglaubigt ist.\n"
        "Anleitung mit Bildern: https://omniabus.org/download",
        "Move OmniaBus.app to the Applications folder and start it. macOS refuses the first start,\n"
        "because the game is not notarised.\n"
        "Steps with pictures: https://omniabus.org/en/download"),
}


def full_version(version: str, channel: str, build: int) -> str:
    """The version of ADR 0021 §1: 0.4.0 for Stabil, 0.4.0-test.112 for Test."""
    return f"{version}-test.{build}" if channel == "test" else version


def tag_of(version: str, channel: str, build: int) -> str:
    return f"test-{build}" if channel == "test" else f"v{version}"


def zip_name(version: str, channel: str, build: int, platform: str) -> str:
    return f"OmniaBus-{full_version(version, channel, build)}-{platform}.zip"


def source_name(version: str, channel: str, build: int) -> str:
    return f"OmniaBus-{full_version(version, channel, build)}-source"


def write_json(path: Path, data: dict) -> None:
    path.write_text(json.dumps(data) + "\n", encoding="utf-8", newline="\n")


def write_licenses(target: Path, engine: Path) -> None:
    target.mkdir(parents=True)
    for name, source in LICENSES.items():
        shutil.copyfile(ROOT / source, target / name)
    shutil.copyfile(engine, target / "godot-engine.txt")


def readme(platform: str, version: str, channel: str, build: int) -> str:
    de, en = START[platform]
    return Path(__file__).with_name("README.package.txt").read_text(encoding="utf-8").format(
        version=full_version(version, channel, build), start_de=de, start_en=en,
        source_url=f"{REPO_URL}/releases/tag/{tag_of(version, channel, build)}")


def make_zip(folder: Path, target: Path) -> None:
    """Zips the content of `folder` with its executable bits. Links are refused: none belong here."""
    with zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        # install.json last: without it an archive that was unpacked only in part counts as incomplete.
        for path in sorted(folder.rglob("*"), key=lambda p: (p.name == "install.json", p)):
            if path.is_symlink():
                raise SystemExit(f"{path}: a link in the package")
            if path.is_dir():
                continue
            info = zipfile.ZipInfo.from_file(path, path.relative_to(folder).as_posix())
            info.compress_type = zipfile.ZIP_DEFLATED
            mode = 0o755 if is_program(path) else 0o644
            info.create_system = 3  # Unix: the mode below counts
            info.external_attr = (stat.S_IFREG | mode) << 16
            with path.open("rb") as r, z.open(info, "w") as w:
                shutil.copyfileobj(r, w, 1 << 20)


def check_macos_target(shown: str, highest: str) -> None:
    """`shown`: output of vtool -show-build. Refuses a library that needs a newer macOS than the app promises."""
    found = re.findall(r"^\s*minos (\d+)\.(\d+)", shown, re.M)
    limit = tuple(map(int, highest.split(".")))
    if not found or any(tuple(map(int, f)) > limit for f in found):
        raise SystemExit(f"the library is built for macOS {['.'.join(f) for f in found]}, the app promises {highest}")


def is_program(path: Path) -> bool:
    """By content, so that a package zipped on Windows is right too."""
    with path.open("rb") as f:
        magic = f.read(4)
    return magic in (b"\x7fELF", b"\xca\xfe\xba\xbe", b"\xcf\xfa\xed\xfe") or magic[:2] == b"MZ"


@contextlib.contextmanager
def library_for_editor(platform: str):
    """The editor that exports loads the debug library: without one, scripts that use its classes do
    not compile and the export fails. Only the release library is built for a package, so it stands
    in under the other name for as long as the editor needs it. The export itself takes the release one."""
    key = {"linux-x86_64": ("linux", ".x86_64"), "windows-x86_64": ("windows", ".x86_64"), "macos-universal": ("macos", "")}[platform]
    text = (GAME / "bin/omniabus.gdextension").read_text(encoding="utf-8")
    debug, release = (GAME / re.search(rf'^{key[0]}\.{kind}{re.escape(key[1])} = "res://(.*)"$', text, re.M)[1]
                      for kind in ("debug", "release"))
    if not release.exists():
        raise SystemExit(f"{release} is missing: build it first (scons target=template_release)")
    if debug.exists():
        yield
        return
    shutil.copy2(release, debug)
    try:
        yield
    finally:
        debug.unlink()


class Exporter:
    """Runs the editor with an empty user directory that holds nothing but the template."""

    def __init__(self, godot: Path, template: Path, scratch: Path):
        self.godot = godot
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("OMNIABUS_")}
        if sys.platform == "win32":
            self.env["APPDATA"] = str(scratch)
            data = scratch / "Godot"
        elif sys.platform == "darwin":
            self.env["HOME"] = str(scratch)
            data = scratch / "Library/Application Support/Godot"
        else:
            self.env["XDG_DATA_HOME"] = str(scratch)
            data = scratch / "godot"
        templates = data / "export_templates" / PINS["templates"]["folder"]
        templates.mkdir(parents=True)
        shutil.copyfile(template, templates / template.name)
        (templates / "version.txt").write_text(PINS["templates"]["folder"] + "\n")

    def run(self, *args: str, check: bool = True) -> str:
        r = subprocess.run([self.godot, "--headless", "--path", str(GAME), *args], env=self.env, timeout=1200,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace")
        if check and r.returncode:
            raise SystemExit(f"godot {' '.join(args)} ended with {r.returncode}:\n{r.stdout[-6000:]}")
        return r.stdout

    def export(self, platform: str, target: Path) -> None:
        # A cold import may crash at exit after its work is done (upstream #111645).
        self.run("--import", check=False)
        self.run("--import")
        log = self.run("--export-release", platform, str(target))
        # Godot reports some export problems with exit code 0.
        if not target.exists() or re.search(r"^(SCRIPT )?ERROR", log, re.M):
            raise SystemExit(f"the export failed:\n{log[-6000:]}")


def build(args: argparse.Namespace) -> Path:
    platform = PLATFORMS[sys.platform]
    configured = re.search(r'^config/version="(.*)"$', (GAME / "project.godot").read_text(encoding="utf-8"), re.M)
    if not configured or configured[1] != args.version:
        raise SystemExit(f"project.godot has version {configured and configured[1]}, not {args.version}")
    install = {"build": args.build, "channel": args.channel, "platform": platform}
    with library_for_editor(platform), tempfile.TemporaryDirectory(prefix="omniabus-package.") as tmp:
        scratch = Path(tmp)
        exporter = Exporter(args.godot.resolve(), args.template.resolve(), scratch / "user")
        stage = scratch / "stage"
        macos = platform == "macos-universal"
        top = stage if macos else stage / "OmniaBus"
        if macos:
            top.mkdir(parents=True)
            exporter.export(platform, top / "OmniaBus.app")
            write_json(top / "OmniaBus.app/Contents/Resources/install.json", install)
            promised = plistlib.loads((top / "OmniaBus.app/Contents/Info.plist").read_bytes())["LSMinimumSystemVersionByArchitecture"]
            libraries = list((top / "OmniaBus.app/Contents/Frameworks").rglob("*.dylib"))
            if not libraries:
                raise SystemExit("the app has no extension library")
            for lib in libraries:
                shown = subprocess.run(["vtool", "-show-build", str(lib)], check=True, capture_output=True, text=True).stdout
                for highest in promised.values():
                    check_macos_target(shown, highest)
            # install.json changed the sealed resources: sign again, ad hoc (no account), inside out.
            for part in [*libraries, top / "OmniaBus.app"]:
                subprocess.run(["codesign", "--force", "--sign", "-", str(part)], check=True)
            subprocess.run(["codesign", "--verify", "--deep", "--strict", str(top / "OmniaBus.app")], check=True)
        else:
            exe = ".exe" if platform.startswith("windows") else ""
            version = top / "versions" / str(args.build)
            version.mkdir(parents=True)
            exporter.export(platform, version / f"omniabus-game{exe}")
            write_json(version / "install.json", install)
            write_json(top / "state.json", {"schema": 1, "current": args.build, "previous": None, "trying": None, "bad": []})
            shutil.copyfile(ROOT / f"build/launcher/OmniaBus{exe}", top / f"OmniaBus{exe}")
        engine = scratch / "godot-engine.txt"
        exporter.run("--script", str(Path(__file__).with_name("engine_licenses.gd")), "--", str(engine))
        write_licenses(top / "licenses", engine)
        (top / "README.txt").write_text(readme(platform, args.version, args.channel, args.build),
                                        encoding="utf-8", newline="\r\n" if platform.startswith("windows") else "\n")
        args.out.mkdir(parents=True, exist_ok=True)
        target = args.out / zip_name(args.version, args.channel, args.build, platform)
        make_zip(stage, target)
    return target


def main(argv: list[str]) -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--channel", choices=CHANNELS, required=True)
    p.add_argument("--version", required=True)
    p.add_argument("--build", type=int, required=True)
    p.add_argument("--godot", type=Path)
    p.add_argument("--template", type=Path)
    p.add_argument("--out", type=Path)
    p.add_argument("--print-source-name", action="store_true", help="only print the name of the source archive")
    args = p.parse_args(argv)
    if args.build < 1 or not re.fullmatch(r"\d+\.\d+\.\d+", args.version):
        p.error("--version must be X.Y.Z and --build a positive number")
    if args.print_source_name:
        print(source_name(args.version, args.channel, args.build))
        return 0
    if not (args.godot and args.template and args.out):
        p.error("--godot, --template and --out are required")
    start = time.monotonic()
    print(build(args))
    print(f"packaged in {time.monotonic() - start:.0f} s", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
