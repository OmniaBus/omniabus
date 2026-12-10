# Graphics settings

All options live in `Game.settings` (`game/core/game.gd`), are saved in `user://settings.cfg` and
apply live (menu and pause menu share `menu/settings_screen.gd`), except the renderer.

| Setting | Values | Applied by |
|---------|--------|------------|
| `msaa` | 0 / 2 / 4 | viewport `msaa_3d` |
| `aa_post` | `off` / `fxaa` / `taa` (TAA: Forward+ only) | viewport `screen_space_aa` / `use_taa` |
| `upscaler`, `render_scale` | `bilinear` / `fsr1` / `fsr2` (FSR 2: Forward+ only), 50–100 % | viewport `scaling_3d_mode` / `scaling_3d_scale` |
| `shadows`, `shadow_distance` | 0 off / 1 low (2048 atlas) / 2 high (4096 atlas), 30–300 m | `RenderingServer` atlas + filter, sun `directional_shadow_max_distance` |
| `ssao` | on / off (Forward+ only) | environment |
| `view_distance` | 800–5000 m | camera `far`, fog density |
| `tree_quality` | 0–3 → `TREE_QUALITY` (LOD 1/2 start, fade-out range) | `visibility_range_*` of the tree MultiMeshInstance3Ds (meta `tree_lod`) |
| `terrain_quality` | 0–3 → `TERRAIN_QUALITY` (end of LOD 0 / LOD 1 chunks) | `visibility_range_*` of the terrain meshes (meta `terrain_lod`) |
| `water_quality` | 0 opaque, sky reflection only / 1 screen-space reflections (16 steps) / 2 (28 steps) → `world/water.gd` `QUALITY` | material of the water meshes (group `water_mesh`; shader variant `water_opaque` / `water`) |
| `auto_quality` | on / off | `QualityGovernor` (`core/quality_governor.gd`) via `Game._process`, see below |
| `vsync`, `fps_limit` | on/off, 0 (unlimited) … 240 | `DisplayServer`, `Engine.max_fps` |
| `renderer` | `forward_plus` / `mobile` | **needs a restart**, see below |

The presets `low`, `medium`, `high`, `ultra` (`Game.PRESETS`) set the first eight rows;
`Game.current_preset()` says `custom` as soon as one value differs. Vsync, fps limit, renderer,
window mode, time, audio and `auto_quality` are not part of a preset. A first start on an
integrated GPU selects `medium`; the default on any other GPU is `high`.

**Automatic quality** (`auto_quality`, on by default, "Automatisch anpassen" under Grafik). While a
world is driven (not loading, not paused) `Game` feeds the GPU time of every frame to the
`QualityGovernor`: after a 5 s warm-up it takes the median over 8 s; above 20 ms (a little over
the 60 fps budget) it steps the preset down one level (a `custom` mix to the highest preset that is
nowhere above it, `Game.preset_below_custom()`, or not at all), never below `low`, and
the HUD says so ("Grafik automatisch auf „Mittel“ gesenkt …"). It only lowers. Choosing any
graphics value or preset by hand switches it off — the player's choice wins; a settings file from
before the option keeps it off. It stays off in tool
runs (a SceneTree `--script`), headless, and while `OMNIABUS_PRESET` / `OMNIABUS_SETTINGS` set
graphics values.

**Renderer.** Godot reads the renderer at startup only. The choice is written to
`user://override.cfg` (`application/config/project_settings_override` in `project.godot`); the
settings screen shows "Neustart erforderlich" with a restart button (`Game.restart()`, which drops
an explicit `--rendering-method` from the command line). The Mobile renderer has no SSAO, and
TAA / FSR 2 fall back to FXAA / FSR 1 there (`Game.effective_graphics()`; the stored choice is kept).

**Tools.** `OMNIABUS_PRESET=low|medium|high|ultra` and `OMNIABUS_SETTINGS="key=value,…"` override
the settings in memory only (never saved) — for `perf_probe.sh`, `perf_breakdown.sh`,
`tree_views.sh`, screenshots. `RENDERER=mobile tools/perf_breakdown.sh` / `--rendering-method mobile`
select the renderer for a run.

## Measured cost (Intel UHD 630, 1600×900, Forward+, 12:00 in June, GPU ms)

`tools/perf_probe.sh` at five route positions (5 / 35 / 55 / 65 / 95 %; 55 % is the tree avenue):

| Preset | 5 % | 35 % | 55 % | 65 % | 95 % |
|--------|----:|-----:|-----:|-----:|-----:|
| Low (mean of 2 runs) | 13.0 | 13.3 | 11.6 | 12.5 | 11.5 |
| Medium | 22.4 | 23.5 | 22.0 | 22.5 | 22.6 |
| High | 41.5 | 44.1 | 36.2 | 38.6 | 48.2 |
| Ultra | 43.7 | 54.2 | 39.0 | 41.8 | 47.1 |
| Low, Mobile renderer | 13.0 | 10.2 | 9.4 | 10.2 | 11.7 |
| Medium, Mobile renderer | 23.3 | 21.3 | 17.4 | 18.4 | 20.8 |
| High, Mobile renderer | 28.7 | 27.4 | 21.6 | 23.5 | 33.5 |

Single measurements vary by about ±2 ms between runs. Optional extras on top of Low: **FSR 1 +3 ms** (up to +6 ms in other
spots), **TAA +4…6 ms**, **FSR 2 +17 ms** — none is in a preset; bilinear upscaling at 75 % is cheap.
The Mobile renderer saves up to 15 ms at High, and terrain + buildings + roads dominate what is left on Low (`perf_breakdown.sh`).

### Water (`tools/water_perf.sh`, Danube next to line 38, region with water parts)

Extra GPU ms against the same view without water, two views (bank level 6 m / 60 m up):

| Preset (rest of the settings) | water off | `water_quality` 0 | 1 | 2 |
|-------------------------------|----------:|------:|------:|------:|
| Low | 11.2 / 12.4 | −0.5 / −0.8 | +4.9 / +7.2 | +5.9 / +8.1 |
| Medium | 21.4 / 26.4 | −0.9 / −2.2 | +13.7 / +17.0 | +15.0 / +17.8 |
| High | 40.0 / 52.0 | +0.6 / −3.9 | +16.8 / +20.6 | +19.5 / +19.5 |

The opaque variant costs nothing (it hides the riverbed). The reflecting variant is transparent and
reads the depth and screen textures — with MSAA the depth resolve alone cost 2–4 ms, receiving sun
shadows ~3 ms (water receives none) — so the presets use it only from High up.


### Ground-heavy views (rail yard south of the Hbf, `tools/spot_probe.sh` with `SPOT_AT`)

UHD 630, 1920×1080, High (= the maintainer's settings), two runs each, GPU ms:

| | High | High, SSAO off | High, MSAA off | Medium |
|-|-----:|------:|------:|------:|
| gravel/soil textures without mipmaps (before) | 75.8 / 80.2 | 49.4 / 50.7 | 55.7 / 60.3 | 39.8 / 42.7 |
| with mipmaps | 68.8 / 70.6 | 46.9 / 48.4 | 49.8 / 50.1 | 37.4 / 42.6 |

Where the ground fills the lower half of the screen, the ground shader (`lit_surface`) is the
largest cost: hiding the terrain saved ~23 ms, a trivial shader as much (geometry costs nothing).
**SSAO doubles it**: with SSAO Forward+ renders a normal/roughness prepass that runs the material's
fragment code a second time, so SSAO cost 20–33 ms here instead of the ~10 ms elsewhere. All rail
geometry together (ballast, rails, sleepers, wires, masts) cost ~5 ms; shorter rail and sleeper
ranges saved ~1.5 ms but lost the track lines of the distant yard.

### Cheaper ground shader (GROUND-PERF)

What the ground shader costs and why (UHD 630, Mesa): with SSAO the normal/roughness prepass
compiles the ground's fragment code without the colour-only parts, but everything that feeds
`ROUGHNESS` and `NORMAL` (noise, surface type, both colour fetches through the roughness, normal
map, road mask, cover map) runs again — ~1040 instructions and 57 memory sends against 88 and 4 of
a trivial shader. It runs once per pixel (not per MSAA sample), but it *builds* the depth: every
ground fragment behind something drawn later was shaded as well.

Changes: the hard surfaces are one filtered fetch of a mipmapped per-tile coverage texture
(`SurfaceMap.cover_image`, channel per type; before: 4 `texelFetch` + a palette lookup near by and
16 more far away for the averaged colour), the looks are picked by constant indices (no per-pixel
uniform-array indexing), the second texture scale is fetched only where the noise blends it in,
the road-mask edge code is skipped once its bands have faded, and the ground materials are drawn
after everything standing on them (`TileWorld.GROUND_PRIORITY`, ~3 ms here with SSAO).
Tried without measurable gain (reverted): fading out the normal map beyond 40–120 m, roughness
without the colour texture, implicit instead of explicit texture gradients. Anisotropic filtering
on all ground textures costs ~4.7 ms, but without it the ground blurs at grazing angles (kept).

Before / after, UHD 630, 1920×1080, GPU ms (`tools/spot_probe.sh`; spots: rail yard =
`SPOT_AT=-436,352,200`, city = Hbf line 77 start, countryside = Jäger im Tal, line 38
`OMNIABUS_START=line:r1148642/1148636`; another session loaded the CPU, so ±2–3 ms):

| spot | preset | SSAO on (preset) | SSAO off |
|------|--------|-----------------:|---------:|
| rail yard | High | 68.0 / 69.5 → 60.9 / 60.0 | 46.3 / 50.4 → 44.3 / 43.4 |
| rail yard | Ultra | 80.1 / 78.2 → 72.2 | 58.2 / 57.4 → 55.5 |
| city (Hbf) | High | 65.8 → 59.3 | 46.2 → 43.2 |
| city (Hbf) | Ultra | 72.8 → 63.6 | 50.3 → 47.0 |
| countryside | High | 81.3 → 70.9 | 56.6 → 58.4 |
| countryside | Ultra | 99.5 → 78.1 | 64.1 → 60.9 |

A trivial ground shader would reach ~56 ms (SSAO on) / ~40 ms (off) at the yard, High: of the
ground's ~16 ms (with SSAO) ~5 remain. Screenshots before/after differ in < 0.6 % of the pixels
(> 8/255), none on the ground near the bus.

Memory: the coverage texture is RGBA8 with mip levels, ~5.3 bytes per 2 m cell against 1 byte of
the R8 raster before: ~3.4 MB instead of ~0.64 MB per z14 tile, ~+70 MB of (shared) video memory
for the 5×5 ring of a tile with hard surfaces everywhere. If that ever matters: a compressed format
or fewer cells for the far mip levels.
