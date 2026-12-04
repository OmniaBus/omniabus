# Tile part `rail.bin` (`part_version` 1)

Railway and tram tracks, switches, level crossings and overhead contact lines of one tile.
An **optional part** of a region tile (format 0.7 and later, `docs/formats/tile-v0.md`): it does
not change the tile's `format_version`; the manifest lists it with its own `part_version`:

```jsonc
"parts": { …, "rail.bin": { "file": "rail.bin.zst", "sha256": "…", "size": 2184, "raw_size": 2172,
                            "part_version": 1 } }
```

A tile without tracks has no `rail.bin`. One zstd frame like every part; the game refuses a
`raw_size` above 32 MiB. A `part_version` above the one the game reads (1) makes it skip the part
with a warning (the tile still loads); a `part_version` that is not a whole number >= 1 is a
broken manifest (so is a `part_version` above 1 on a core part, which cannot be skipped). A part that fails to parse is reported and skipped; the tile loads without it.
`tile.json` is unchanged (the counts live in the part's header).

Contract owner: game side (`contract/rail` in the project memory); the importer writes it,
the game decides the looks.

## Layout

Little-endian, packed, no padding. All coordinates are `f32` in the tile frame (`enu-v1`,
Godot `x` = east, `y` = up (ellipsoidal), `z` = −north). Headings are radians about +y in the
tile frame, 0 = −z (north), direction `(−sin h, 0, −cos h)`.

| Block | Size | Content |
|-------|------|---------|
| header | 28 B | `char[4] "OBRL"`, `u32 version` = 1, `u32` track, switch, crossing, support and wire counts |
| tracks | 32 B + 12 B per point | `u8 kind`, `u8 bed`, `u8 flags`, `u8 0`, `u16 gauge_mm`, `u16 0`, `u32 point_count` (≥ 2), `u64 osm_id` (way), `u64 road_osm_id` (bed 1: the carrying road, else 0), `f32 start_m`, then `point_count × (x, y, z)` |
| switches | 32 B | `u8 kind`, `u8 flags`, `u16 gauge_mm`, `u32 0`, `u64 osm_id` (node), `x, y, z` (top of rail), `f32 heading` (from the points towards the diverging tracks) |
| crossings | 44 B | `u8 kind`, `u8 flags`, `u16 gauge_mm`, `u32 0`, `u64 osm_id` (node), `x, y, z` (road surface on the track centreline), `f32 track_heading`, `f32 road_heading`, `f32 road_width` (m, 0 = unknown), `f32 0` |
| supports | 40 B | `u8 kind`, `u8 flags`, `u16 0`, `u64 osm_id` (0 = generated), foot `x, y, z`, `f32 height` (above the foot), attach `x, y, z` (contact wire support point) |
| wires | 24 B + 12 B per point | `u8 kind`, `u8 flags`, `u16 0`, `u32 point_count` (≥ 2), `u64 track_osm_id`, `f32 system_height`, `f32 0`, then `point_count × (x, y, z)` |

Nothing may follow the last record.

### Tracks

- Points: the track **centreline at the top of the rail**, in OSM way direction, ≤ 5 m apart
  (≤ 2 m on bed 1 so the rails follow the road surface). One way can give several records (the
  bed changes, e.g. at a level crossing; `tracks=N` → N parallel records).
- `kind`: 0 rail, 1 light_rail, 2 tram, 3 narrow_gauge, 4 subway, 5 funicular.
- `bed`: 0 ballast (the importer shapes the terrain to the formation, 0.65 m below the rail top),
  1 embedded in a carriageway (rail top = road surface at that point), 2 grass track, 3 paved own
  right of way, 4 deck (bridge or tunnel: the structure carries it, `y` interpolated between the
  ends; no ballast skirt).
- `flags`: bit 0 electrified, bit 1 tunnel, bit 2 bridge, bit 3 service (siding, yard, spur,
  crossover), bit 4 wooden sleepers (else concrete).
- `gauge_mm`: 300…2000, distance between the inner faces of the rail heads (Linz tram 900).
- `start_m`: distance along the whole OSM way from its first node to point 0, measured in 3D along
  the way's points (the same metric the game uses between the points of a piece). The game puts
  sleepers at multiples of 0.6 m of this chainage, so they continue across tile edges.
- Seams: tracks are cut at the tile's ownership boundary; the cut point lies on the original
  segment and appears in both tiles. Each piece ends square to its last segment, so the pieces
  meet exactly.

### Switches, crossings, supports, wires

- Switch `kind`: 0 simple turnout, 1 double slip, 2 single slip, 3 three-way, 4 diamond crossing.
  `flags`: bit 0 embedded (tram style, no point machine drawn), bit 1 motorised.
- Crossing `kind`: 0 road (`railway=level_crossing`, `tram_level_crossing`), 1 path
  (`railway=crossing`, `tram_crossing`). `flags`: bit 0 full barriers, bit 1 half barriers, bit 2
  lights, bit 3 cross-buck sign, bit 4 bells. One record per track crossing the road.
- Support `kind`: 0 mast with cantilever, 1 span pole (span wire to the contact wire), 2 wall
  anchor (no pole; foot = ground at the wall, `height` = anchor height), 3 centre pole.
  `flags`: bit 0 shared with a street lamp (no pole drawn), bit 1 also carries trolleybus wires.
- Wire `kind`: 0 contact (trolley) wire only (tram), 1 catenary with messenger and droppers
  (`system_height` = messenger above the contact wire at the supports), 2 trolleybus pair (two
  wires 0.6 m apart; reserved for the O-Bus). Points: the contact wire at consecutive supports
  (stagger applied by the importer); the first and last point may be free ends. Wires are
  **never cut mid-span**: the span from support i to i + 1 belongs to the tile that owns support
  i, so a tile's wire can end at a point just outside the tile.
- Switches, crossings and supports belong to the tile containing their position (supports: foot).
  Known limitation (game): a crossing cuts the tracks of its own tile only, so a level crossing
  within its panel half-length (≤ 20 m) of a tile edge keeps the neighbour tile's rails and
  sleepers in the road up to the seam.

### Limits (the game skips the part above them)

Tracks ≤ 65535; switches, crossings, supports, wires ≤ 65535 each; track points and wire points
≤ 1 M each per tile; consecutive points ≤ 1 km apart and ≤ 500 km of track (and of wire) per tile; coordinates finite, |x|, |z| ≤ 50 km, |y| ≤ 10 km; support height 0…20 m;
system height 0…5 m; road width 0…100 m; known kinds and beds only.

## In the game (not part of the format)

`src/rail/` (pure C++, tests in `tests/sim/test_rail.cpp`) parses and meshes the part behind
the GDExtension class `RailBuilder`; `game/world/rail_layer.gd` adds it below each tile node as
`Rail` with materials and visibility ranges. Visual only: nothing gets collision, the bus drives
on the road and terrain.

- Ballast (shoulder 0.20 m, toe 0.65 m below the rail top; bed 0 with a 1.5 m skirt below the toe
  that hides terrain mismatch, bed 4 without),
  rail profiles, instanced sleepers (concrete or wood).
- Beds 1–3 and level crossings: grooved rails as a flush strip 3 mm above the surface with a
  view-ray depth bias in the shader (`shaders/rail_inset.gdshader`) — no z-fighting with the
  road; grass/paved beds as strips. Crossings: panels between and beside the rails, placeholder
  cross-buck signs, lights and raised barriers.
- Overhead wires as camera-facing ribbons at least ~1.4 px wide whose alpha follows the covered
  width (`shaders/rail_wire.gdshader`): thin wires do not alias; messenger sag from the span
  length, droppers every ~6 m. Poles and cantilever arms instanced.
- Fixture: `tests/fixtures/tiles/rail-region` (`tests/fixtures/make_rail_region.py`).
