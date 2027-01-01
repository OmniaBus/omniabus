# Testing

One entry point runs everything that needs neither a GPU nor local map data — the same set
GitHub Actions runs on every push and pull request (`.github/workflows/tests.yml`):

```sh
tools/run_tests.sh               # C++ sim tests + headless Godot tests
tools/run_tests.sh --local-gpu   # + tests that need a real GPU (display :0) or the Linz tile
tools/run_tests.sh --skip-cpp    # Godot tests only
```

`GODOT` overrides the Godot binary (default: the workspace-local 4.7.2 editor). Godot's user
data (`settings.cfg`, …) always goes to a fresh scratch `XDG_DATA_HOME`, so real settings stay untouched.
The GDExtension must be built first (`scons`).

`native.yml` builds the extension on Windows (MSVC) and macOS (universal) and runs the C++ tests and a part of the
headless Godot tests there (`tools/native_tests.py`: smoke, unit, drive, default bus). It runs on pushes to `main` and on
pull requests that touch native code or the build; a platform problem from GDScript alone first shows on `main`.

`package.yml` builds the packages for all three platforms and starts each with `--smoke` (`tools/release/smoke.py`);
`release.yml` calls it too. Trying a package here: `docs/releases/README.md`.

## What runs where

| Suite | What | CI | Needs |
|-------|------|----|-------|
| `cpp-sim` | `tests/sim/*.cpp` via `scons tests`: tyre, powertrain, bus sim units + straight-line integration, terrain decoder/mesher, Lua sandbox (limits, escapes), bus package loader (default package = built-in parameters) | yes | C++17 compiler |
| `bus-package-schema` | bus package JSON Schemas (`docs/formats/schemas/`) + `tools/validate_bus_package.py --self-test`: negative cases mirroring `tests/sim/test_bus_package.cpp`, then validates `game/vehicles/default` | yes | Python 3.11+ with `jsonschema` (`PYTHON` overrides; default the workspace venv, else `python3`; skipped locally without `jsonschema`) |
| `unit` | GDScript unit tests `game/tests/unit/test_*.gd` | yes | headless Godot |
| `smoke`, `sun`, `season`, `datetime-live` | older single-script tests in `game/tests/` | yes | headless Godot |
| `drive` | scripted drive with the full Jolt vehicle on the test track | yes | headless Godot |
| `tree-multimesh` | tree MultiMesh buffer layout + per-LOD counts, no engine errors (`tools/tree_multimesh_test.sh` on the fixture tile) | yes | headless Godot |
| `tree-multimesh-linz` | the same on the Linz tile | `--local-gpu` | Linz tile |
| `unit-gpu` | the unit tests again on the real renderer | `--local-gpu` | GPU, display `:0` |
| `ground-mask` | road mask on the real renderer: orientation, strips, asynchronous = synchronous read-back, wiring in `tile_world.gd`; run it after changes to `ground_mask.gd` | `--local-gpu` | GPU, display `:0` |
| `line-starts` | every line whose first stop is in a built tile: the bus stands in the zone of its start stop (pose + zone, no physics) | `--local-gpu` | `OMNIABUS_WORLD_SOURCE` |
| `menu-flow` | Fahren → line → bus page → Losfahren (store start) → pause menu (Esc pauses, Esc resumes) | `--local-gpu` | GPU, `OMNIABUS_WORLD_SOURCE` (line 38) or the mini-CDN fixture (line 99) |
| `route-drive-service` | autopilot drives the fixture line 99 with passenger service: every wanted stop served, doors, nobody left on board | no (needs the importer) | the mini-CDN fixture (skipped without it) |
| `route-drive` | autopilot drives line 38 end to end | `--local-gpu` | Linz tile |

Manual tools, never automated: `tools/screenshot.sh`, `tools/fly_views.sh` (fly-over in fly mode), `tools/perf_probe.sh`,
`tools/perf_breakdown.sh` (both follow `OMNIABUS_PRESET` / `OMNIABUS_SETTINGS`, see
`docs/graphics-settings.md`), view rendering of `drive_test.sh` / `route_drive_test.sh`.

**Headless = dummy renderer.** It keeps no MultiMesh instance data or texture data: reading
`MultiMesh.buffer` or instance transforms back returns nothing, so tests check those only on the
real renderer (`headless()` in `test_case.gd`).

Git LFS bandwidth on the free plan is ~1 GB/month: CI checks out without LFS and restores the
LFS objects (~24 MB of textures) from the Actions cache, keyed by their object ids; `git lfs
pull` downloads only on a cache miss (an asset changed or the cache was unused for 7 days).
The textures are needed: `tile_world.gd` builds tree models from the foliage atlases.

## GDScript unit tests

A tiny self-written runner (`game/tests/run_unit_tests.gd`, base class
`game/tests/framework/test_case.gd`) instead of GUT or gdUnit4: no addon in the project, no
dependency to keep in step with Godot 4.7, ~200 lines that do what we need.

```sh
XDG_DATA_HOME=/tmp/omniabus-xdg OMNIABUS_TEST_SCRATCH=1 \
	godot --headless --path game --script res://tests/run_unit_tests.gd [-- <filter>]
```

Tests write and delete files in `user://`, so the runner refuses to start unless
`XDG_DATA_HOME` is a scratch directory confirmed by `OMNIABUS_TEST_SCRATCH=1` (and never the
default `~/.local/share`). `run_tests.sh` always creates a fresh scratch dir.

- Every `test_*` method of `game/tests/unit/test_*.gd` runs on a fresh instance; tests may
  `await` (e.g. `await tree.physics_frame` before ray casts). Hooks: `before_each`, `after_each`.
- Asserts: `assert_true/false`, `assert_eq` (type-strict), `assert_near`, `assert_vec_near`,
  `assert_between`, `fail`.
- **Engine/script errors fail a test** unless declared with `expect_error("fragment")` — a
  runtime error in production code aborts only that function, so it would otherwise pass silently.
- `known_bug("description", "symptom")` documents a bug that is not fixed yet: if every problem
  of the test contains `symptom`, it is reported as `BUG` and does not fail the run; any other
  problem still fails, and so does the test once it passes (then remove the mark).
- `add_to_tree(node)` (freed after the test), `set_env(name, value)` (restored after the test),
  `game()` (the `Game` autoload), `fixture_tile_dir()`.
- Exit code 1 on any failure.

## World CDN fixtures (ADR 0019)

`game/tests/framework/cdn_fixture.gd` writes a mini world CDN (head, tile index or shards, parts,
catalogue from `tests/fixtures/catalogue/linz/`) from a fixture region; tests read it as a developer
source (`file://`) or through `http_fixture.gd` (ETag/304, request counting). The importer's
`omniabus-import cdn-fixture <dir>` writes three published generations (g1–g3, `fixture.json`);
`tools/run_tests.sh` generates it when `OMNIABUS_IMPORT` (default: the workspace importer venv) knows
the command and exports `OMNIABUS_CDN_FIXTURE`, else `test_cdn_fixture_sync.gd` skips.

## Mod browser fixtures

`game/tests/framework/http_fixture.gd` is a tiny HTTP server on 127.0.0.1 (main loop, non-blocking,
ETag/304) for the mod index and archive downloads; `zip_fixture.gd` writes zips by hand (path
traversal, symlinks, encryption flags, wrong sizes — what normal tools refuse to produce) and builds
real packages from `game/vehicles/default`. Tests: `test_package_archive.gd`, `test_mod_index.gd`,
`test_mod_resolver.gd`, `test_mod_installer.gd`, `test_mod_browser.gd` (UI, also on the GPU in
`unit-gpu`). `tests/fixtures/archives/vectors.json` holds the archive safety cases both
the game installer and `tools/package_archive.py` must agree on (written by the same
minimal zip writer on both sides). No network access: everything runs against the fixture server or `file://`.

## Fixture tile

`tests/fixtures/tiles/mini/` is a tiny synthetic tile (format 0.4, made-up place
"Testhausen", no real map data): planar sloped terrain (int16 heightfield in a zstd frame of
raw blocks — the standard library has no zstd compressor), ground cover with three classes, one
road, one building, two stops, two routes, three trees, two lamps, sha256 for every part. Meshes are a text glTF so no LFS is needed. Regenerate it
with `python3 tests/fixtures/make_mini_tile.py` after a tile format change.

## C++ tests

`tests/sim/` — plain C++17 without Godot, built and run by `scons tests` (driving simulation
and the terrain decoder/mesher in `src/terrain/`). Shared helpers in
`check.h` (`check`, `check_near`), suites declared in `suites.h`.
