# omniabus — repo notes

The game itself. Project-wide vision, decisions, open questions and **working rules**
(commit/push window, GitHub remotes) live in the workspace file `../CLAUDE.md` — read it first.

## This repo

- Godot 4 project (Jolt physics), GDScript + C++ GDExtension, sandboxed Lua for vehicle mods.
  No C#.
- Status: box bus drivable on a procedural test track and on the first Linz tile (line 38).

## Layout & commands

- `game/` — Godot project (`project.godot`, scenes, GDScript); `game/bin/omniabus.gdextension`.
- `src/` — C++ GDExtension sources; library builds into `game/bin/<platform>/` (ignored).
  - `src/sim/` — pure C++ driving simulation (engine, converter, gearbox, Pacejka tyres),
    **no Godot includes** so it stays unit-testable. Parameters: `src/sim/bus_params.h`.
  - `src/bus_vehicle.*` — `BusVehicle` (RigidBody3D): ray suspension, feeds `BusSim`, applies forces.
- `game/bus/` (bus scene, visuals, keyboard input), `game/world/test_track.gd`, `game/ui/hud.gd`.
- `game/world/sky_clock.gd` + `sun_position.gd`: game clock (starts at real time; `OMNIABUS_TIME=
  2026-06-21T05:30:00` sets local Austrian time), real sun position (NOAA) at the tile origin,
  sky/light/fog for day, twilight and night. Sky colours update only on noticeable sun movement
  (changing them rebuilds sky radiance). Test: `godot --headless --path game --script res://tests/sun_test.gd`.
- Sky: `shaders/sky.gdshader` (material `world/sky_material.tres`) = ProceduralSkyMaterial-style
  gradient + sun glow + a flat cloud layer at 1500 m from a seamless NoiseTexture2D, self-shadowed
  toward the sun, orange cloud bases at sunset (`cloud_glow`), city glow at night. Clouds drift via
  the global `sky_cloud_offset` (set every frame): globals don't mark the sky dirty, so radiance is
  not rebuilt (measured cost ≈ 0 ms). Cover follows the weather (only re-set on a change > 0.03:
  radiance rebuild), clouds drift with the wind; `OMNIABUS_CLOUDS=0..1` fixes the cover.
- Weather: `world/weather.gd` (pure logic, test `tests/unit/test_weather.gd`) = types clear …
  thunderstorm with a look each (`LOOK`: cover, gloom, fog, rain, snow, wind, gusts, lightning),
  decided per 3 h slot by a `Weather.Source` (seasonal `RandomSource` — deterministic, slow
  "humidity" noise, snow only below 1 °C, fog on cold-season mornings, thunderstorms on summer
  afternoons; `FixedSource` from the setting; an online source would implement the same API),
  blended over 30 min, plus wind with gusts, lightning (soft single pulses ≥ 6 s apart, signal
  `thunder` as sound hook, setting `lightning`) and ground state (wetness, snow cover; re-settled
  over 72 h after a jump). The sky clock owns it (`clock.weather`, group `game_clock`) and drives
  light/gloom (shadows off under a closed deck), fog on top of the view-distance base
  (`base_fog_density` meta from `Game.apply_world`), `world/precipitation.gd` (GPU rain/snow
  around the camera) and globals `weather_wetness`, `weather_snow`, `wind` (dir.xy world x/z,
  mean speed, gust speed m/s) read by `lit_surface` (wet/puddles/snow per material:
  `wet_response`, `puddle_amount`, `snow_from`) and `building` (wet walls, roof snow).
  Env: `OMNIABUS_WEATHER=<name>` (overrides the setting), `OMNIABUS_SNOW_COVER=0..1`,
  `OMNIABUS_FLASH=0..1` (hold a lightning flash); `VIEW_HIDE_BUS=1` for `tree_views.sh`.
- Night: global shader uniform `night_level` (project `shader_globals`, set by the sky clock).
  `shaders/lit_surface.gdshader` (terrain/roads: baked lamp light from vertex alpha),
  `shaders/building.gdshader` (procedural windows: one row per OSM storey from the ground floor,
  per-building data in UV — glTF V arrives in Godot as `1 - v`; wall direction from derivatives
  of the chunk-local position, snapped to 0.25°; no `return` allowed in `fragment()`),
  `world/street_lights.gd` (masts, cables, pooled spot lights), `bus/bus_lights.gd` (L key).
  `OMNIABUS_CAMERA=driver` starts in the driver's view (for screenshots).
- Seasons: `world/season.gd` (day of year → leaves/spring/autumn/dormant, test
  `tests/season_test.gd`), set as global shader uniforms `season_*` by the sky clock once per day.
  Trees (`tile_world._tree_model`): bark trunk + crown of alpha-tested foliage cards around a dark
  inner volume, three LODs per chunk (`TREE_LODS`; LOD 2 = volume only). Atlases in
  `assets/textures/foliage/` come from `tools/textures/make_foliage.py` (right half of the
  broadleaf atlas = bare twigs; cards drop leaves one by one in autumn; both halves keep an 8 px
  transparent gutter so near mip levels 0–3 don't blend them). `shaders/tree_crown.gdshaderinc` (cards:
  `tree_crown.gdshader`, inner volumes: `tree_crown_core.gdshader` with `#define CORE` — separate
  variants measured ~2 ms cheaper than uniform `if`s at spot 95 % on the UHD 630) bends card normals to the
  crown, fades edge-on cards, keeps alpha through mip levels (boost from the sharpest axis, else
  slanted cards smear into streaks) and tints by season (per-tree variation from the MultiMesh
  instance colour). Cores sample a blurred atlas level, alpha-tested and solid only where they
  face the camera (clumps of foliage, no faceted block); they drop their leaves in noise blotches
  (noise only while leaves fall — in autumn it cost ~1.5 ms); the LOD 2 core shows bare twigs in
  winter. Near conifers: bent two-segment sprays, no core (it read as a dark cone; an
  upright card per spray cost up to 3 ms in the spruce group, `OMNIABUS_PERF_SPOTS=0.735`); cone cores need surface normals (normals from the centre made them black below).
  Cost is card overdraw (~4–6 ms in tree-heavy views on the UHD 630); LOD distances barely
  matter. `textureLod` on the cards cost ~2 ms more than `texture` — measure shader changes with
  `perf_probe.sh`. Ground cover dulls in winter in `lit_surface.gdshader`.
  `tools/tree_views.sh <dir> ["name:route_m:height:side:yaw:pitch[:fov];…"]` renders free camera
  views without HUD (defaults: two far views + the tree alley); combine with `OMNIABUS_TIME`.
  `VIEW_STOPS=8` picks the stops rendered by `route_drive_test.sh <dir>`.
- Menu: main scene `menu/main_menu.tscn` — the player picks a **start place**, not a map
  (`world/place_catalog.gd` collects places from all local tiles: `~/OmniaBus/data/tiles/*`,
  `user://tiles/*`, `OMNIABUS_TILE`; later from the online tile index). Autoload `Game`
  (`core/game.gd`): settings in `user://settings.cfg` (display mode incl. fullscreen, VSync,
  render scale, quality presets, MSAA, shadows, view distance, start time), `start_place`,
  scene switching, Esc pause menu (`menu/pause_menu.gd`) added to world scenes automatically.
  Autoload names are not known when SceneTree test scripts compile: use `root.get_node("Game")`.
  Test: `godot --path game --script res://tests/menu_flow_test.gd` (headless or on `:0`).
- Textures: `game/assets/textures/<material>/{color,normal,roughness}.jpg` (CC0, see CREDITS.md).
  Import as VRAM-compressed **with mipmaps** (`compress/mode=2`, `mipmaps/generate=true`, normal
  maps `compress/normal_map=1`) — headless import defaults to uncompressed without mipmaps.
  Ground surfaces (`shaders/lit_surface.gdshader`) sample in world space at two rotated scales
  (anti-tiling), vary at large scale with `world/ground_noise.tres` (meadow patches; texture
  contrast fades beyond ~40–260 m) and use a top-down road mask (`world/ground_mask.gd`, rendered
  once at load, 1 m/px, mipmapped; none on the headless server) for gravel verges, worn path edges,
  dusty road edges and kerb gutters. Ground roughness = mean of the map varied by colour (no
  roughness fetch). Cost measured +0.1–0.5 ms on the UHD 630. Buildings get plaster on
  walls, roof tiles on pitched roofs, procedural window frames/sills/mullions, plinth, cornice.
- Post-processing: AgX tonemapping + contrast/saturation adjustment; SSAO is its own setting
  (~10 ms on the UHD 630). Glow was dropped (~7 ms, little gain).
- Graphics presets Low/Medium/High/Ultra + Custom, all options live except the renderer (Forward+ /
  Mobile, via `user://override.cfg`): `docs/graphics-settings.md` (settings table, measured ms per
  preset on the UHD 630). First start on an integrated GPU selects Low (~12 ms). FSR 1 costs 3–6 ms,
  TAA 4–6 ms, FSR 2 ~17 ms there. Tools: `OMNIABUS_PRESET=…` / `OMNIABUS_SETTINGS="k=v,…"` in memory.
- **Stop the watch/game service before measuring performance** — a second Godot instance on
  `:0` skewed every measurement by 5–8 ms once.
- The perf overlay no longer shows "physics" time: Godot's monitor includes waiting for the
  GPU (it scaled with resolution); the real physics step is ~0.5 ms.
- Scenes: `main.tscn` = test track, `linz.tscn` = Linz tile via `world/tile_world.gd`
  (tile dir from `OMNIABUS_TILE`, default `~/OmniaBus/data/tiles/linz38-dev`; build it with the
  importer's `build-tile`). Tile format spec: `docs/formats/tile-v0.md` (bump the version on change).
- `extern/godot-cpp/` — submodule, pinned to `10.0.0-stable`.
- Build: `~/OmniaBus/.tools/venv/bin/scons` (workspace-local SCons).
- Tests: `tools/run_tests.sh` runs everything CI runs (C++ sim tests, GDScript unit tests in
  `game/tests/unit/`, headless scene tests); `--local-gpu` adds GPU/Linz-data tests. Details,
  runner features (`expect_error`, `known_bug`) and the synthetic fixture tile: `docs/testing.md`.
  New logic gets a unit test in `game/tests/unit/test_*.gd` or `tests/sim/`.
  Individual tests (run after every physics change):
  - `scons tests` — pure C++ sim tests (tyre, powertrain, bus sim units + point-mass drives).
  - `tools/smoke_test.sh` — extension loads, Jolt active.
  - `tools/drive_test.sh [shot_dir]` — scripted drive with the full Jolt vehicle (headless,
    fixed 120 Hz); with a directory it renders on display `:0` and saves screenshots.
  - `tools/screenshot.sh [scene] [out.png]` — render any scene on `:0`.
  - `tools/route_drive_test.sh [view_dir [m,m,…]]` — autopilot drives line 38 on the Linz tile
    end to end (headless); with a directory it renders views at stops or at route distances;
    `--watch` drives in real time on `:0`. `ROUTE_TRACE=<from_m>,<to_m>` prints pitch/roll and
    per-wheel load/contact for a stretch — use it to find geometry problems instead of guessing.
- Display `:0` (HDMI dummy, Intel UHD 630) is available for rendering; the user may watch via VNC.
  Long runs the user should watch: start them with `systemd-run --user --unit=<name> …` —
  processes started from the session (even with setsid/nohup) get cleaned up when a turn ends.
  Never `pkill -f <pattern>` from the shell: the pattern matches the shell's own command line.
- `tools/perf_probe.sh [tile_dir]` — triangles, draw calls, GPU time at 5 route positions (no VSync;
  `OMNIABUS_PERF_SPOTS=0.72,0.735` = other route fractions, 0.735 = spruce group).
- `tools/perf_breakdown.sh` (`RENDERER=mobile` optional) — GPU cost per feature (shadows, MSAA,
  fog, trees, buildings, near terrain, …) at two spots. Stop the watch service first.
  Lessons (UHD 630, 1600×900): moving the sun every frame re-rendered the sky (~6 ms) — the
  sky clock now only moves it after 0.1°; sun shadows ~8 ms (2 splits, 120 m); MSAA 4× ~5 ms;
  near terrain LOD ~5 ms (range 220 m). Mobile renderer ~4 ms cheaper — candidate low preset.
  Look at screenshots after visual changes — numbers alone missed real bugs.
- Godot rigid bodies default to linear/angular damping 0.1; vehicles must use damp mode
  REPLACE with 0 (we model drag ourselves).
- Headless `--fixed-fps` may warn "Jolt job system exceeded…" (upstream #110724) — harmless.
- Cold headless import crashes at exit (upstream #111645); the script retries — not our bug.
- Architecture Decision Records: `docs/decisions/NNNN-title.md`.
  A decided question changes only via a new ADR that supersedes the old one.
- No `LICENSE` file until the license question (MIT vs. GPL) is decided.
- Never commit raw OSM data, DEMs, generated tiles or build artifacts.
