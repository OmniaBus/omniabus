# OmniaBus

A modern, open-source, cross-platform bus simulator — a successor in spirit to
*Virtual Bus* / vBus2.

> **Status: early development.** A placeholder box bus can be driven on a test track and on
> line 38 in Linz, generated from OpenStreetMap and a 1 m terrain model — with roads, lane
> markings, buildings, trees, street lights and the real position of the sun.

## Vision

- **One world map** instead of many separate maps: generated automatically from open data
  (OpenStreetMap, open elevation models, orthophotos) and refined by the community.
- **For players:** a convincing driving feel, good sound and performance, an easy start and
  switchable realism levels.
- **For modders:** open, documented formats (glTF models, definition files, sandboxed Lua
  scripts), good tooling and simple distribution.
- **For timetable enthusiasts:** real timetables via GTFS, vehicle blocks, punctuality,
  dispatch and statistics.
- Runs on **Windows, Linux and macOS**.

The first milestone is deliberately small: **one bus, one line, in Linz (Austria)**.

## Tech stack

| Area                 | Choice                                           |
|----------------------|--------------------------------------------------|
| Engine               | Godot 4 (Jolt physics)                           |
| Game logic / UI      | GDScript                                         |
| Performance-critical | C++ via GDExtension (driving physics, drivetrain, passenger simulation) |
| Vehicle scripts      | Lua (strictly sandboxed)                         |
| World data           | OpenStreetMap, Copernicus DEM / national DEMs, GTFS |

## Building

Requirements: Godot 4.7.x, Python 3 with SCons, a C++17 compiler, git and **git-lfs**
(textures are stored via Git LFS, ADR 0011).

```sh
git submodule update --init --recursive
scons                        # builds the C++ core into game/bin/<platform>/
godot --path game            # run the game (or open game/ in the editor)
scons tests                  # C++ driving-simulation tests (no Godot needed)
GODOT=/path/to/godot tools/run_tests.sh    # all automated tests (as in CI), see docs/testing.md
GODOT=/path/to/godot tools/drive_test.sh   # scripted test drive
```

Controls: `W`/`S` throttle/brake, `A`/`D` steer, `1` D, `2` N, `3` R, `Space` parking brake,
`C` camera (chase / driver), right mouse button look around (hold, or click to keep it on), middle mouse button centre the view, mouse wheel chase distance, `F1` help with all keys, `F2` performance overlay (off at first, remembered), `F3` engine and wheel data, `F4` cycle anti-aliasing (saved in the settings), `F6`/`F7` time −/+ 1 h, `F8` time speed, `L` bus lights (auto / on / off), `Esc` pause menu.
The game starts in the main menu: search a start place (e.g. a stop in Linz) or the test track.

The first `scons` run compiles godot-cpp and takes a few minutes.

Architecture decisions are recorded in [`docs/decisions/`](docs/decisions/).

## Links

- Organization: https://github.com/OmniaBus
- Website: *(TBD)*

## License

OmniaBus is free software under the **GNU GPL v3.0 or later** (`GPL-3.0-or-later`, see
[LICENSE](LICENSE)). Mods (vehicle packages, Lua scripts, map overlays) may use any license —
see the [mod exception](LICENSE-MOD-EXCEPTION.md) and [ADR 0010](docs/decisions/0010-licensing.md).
Map data derived from OpenStreetMap is subject to the ODbL.
