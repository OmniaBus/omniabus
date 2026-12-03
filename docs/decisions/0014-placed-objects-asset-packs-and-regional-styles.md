# ADR 0014: Placed objects, asset packs and regional styles

- **Status:** Accepted (2026-12-03, all recommendations; see "Decisions" at the end)
- **Date:** 2026-12-03
- **Builds on:** ADR 0004 (base layer + overlay), ADR 0005 (mod index), ADR 0010 (licences),
  ADR 0011 (asset storage), ADR 0012 (tile grid and content). Related: ADR 0013
  (vehicle packages), ADR 0015 (mod index and the common package manifest), ADR 0016 (CDN).

## Context

Tile v0 has one hard-wired file per object kind: `lamps.bin` (13 floats per lamp, with a
`kind` for mast vs. cable-suspended) and `trees.bin` (5 floats per tree). Every new kind —
traffic lights, signs, bus-stop poles, benches, bollards, hand-made landmarks — would need a
new file, a new loader and a format bump. Meanwhile `tile.json` ships OSM metadata the game
does not need: the `roads` list is 237 KB of the 255 KB JSON (compact; 93 %) of the line-38
tile, and the game only reads its length for a log line (`tile_world.gd`).

The look of an object also depends on the region (Austrian vs. German traffic lights, Linz
lamp types, cable-suspended lamps over narrow streets — a Linz style rule today, baked into
the tile as `kind`). Improving a lamp model should not require re-downloading tiles.

And some objects are hand-made: a landmark such as Cologne Cathedral should replace the
generated building for its OSM element, survive every re-import (ADR 0004) and reach players
without rebuilding the world.

The goal: **a generic tile format that does not change when new object types appear, and a
client that never needs OSM metadata.**

## Options

| | **A. One file/record type per object kind (v0)** | **B. Generic typed placements + asset packs** | **C. A glTF per placed object in the tile** |
|---|---|---|---|
| New object kind | New file, loader, format bump | New class name in the registry; no format change | New model, no format change |
| Regional look | Baked into the tile (`kind`) | Resolved in the client by a regional style | Baked into the tile |
| Better model | Re-import + re-download tiles | New asset-pack version only | Re-import + re-download |
| Size | 15.9 B/object (zstd, measured) | 9.7 B/object (zstd, measured) | Model bytes per object (or references only = B) |

## Decision

### 1. Tile layers carry semantics, not looks

A tile (ADR 0012) has these parts, each with its own schema version:

| Part | Content |
|------|---------|
| `meta` | Tile id, frame, region keys (`at`, `at.ooe`, `at.ooe.linz`), display names (tile/region for the place search), attribution, part list, per-part schema versions, spawn/start places |
| `terrain` | Heightfield + ground-cover raster (ADR 0012) |
| `network` | Roads, lane graph, junctions (ADR 0012 step 0.8), stops (position, lane, display name, stable stop id), routes (line, display name, path, stop sequence) **and behaviour**: signal controllers, lighting schedules |
| `buildings` | Footprints, heights, roofs, style seeds (ADR 0012 step 0.9) |
| `instances` | **Generic placed objects** (below) |
| `source` *(optional, not downloaded by default)* | Back-references to OSM elements (`w123`) for editor, overlay authoring and debugging |
| `imagery` *(later, ADR 0011)* | Baked orthophoto layer with its attribution |

The list may grow; unknown parts are ignored by older clients. **Raw OSM tags never reach
the client.** Everything the game needs was decided by the importer and is expressed as
classes, parameters, geometry and display strings (names of stops, routes and places).

### 2. Generic placed objects

Every placed object is one record:

```jsonc
{ "class": "traffic_light.vehicle.3aspect",
  "transform": { "pos": [12.34, 0.0, -56.78], "heading": 1.5708, "scale": 1.0 },  // tile frame, SI
  "params": { "mounting": "pole", "height": 3.2 },
  "links": { "signal_group": "j17.g2" } }
```

- **Transform:** `pos` in the tile frame in Godot axis order (ADR 0007: `x` = east, `y` = up,
  `z` = −north), metres; `heading` in radians about +y, counter-clockwise seen from above,
  0 = facing −z (north), normalised to (−π, π] (the convention of v0's `spawn.heading_deg`); `scale` uniform.
- **Classes** are dotted names from a **class registry** (text, versioned, in the `world`
  repo): `street_light.mast`, `street_light.suspended`, `traffic_light.vehicle.3aspect`,
  `traffic_light.pedestrian`, `bus_stop.pole`, `tree.broadleaf`, `tree.conifer`, `sign.*`,
  `bench`, `poi.model`, … The registry defines each class's parameters (type, unit, default)
  and link types. Today's lamps and trees become instances of this mechanism.
- **Forward compatible:** a client resolves an unknown class by dropping the last name
  segment (`traffic_light.vehicle.3aspect` → `traffic_light.vehicle` → `traffic_light`); if
  nothing matches, it shows the class's generic fallback (if the registry gives one) or
  ignores the object. Unknown parameters and links are ignored. **New classes therefore need
  no format bump**; only a new record layout bumps the `instances` schema version.
- **Links** point into the `network` part (signal groups, lighting schedules, lanes, stop
  ids) or to other instances (a cable lamp's anchor poles), by tile-local ids. An
  instance's id is its **record index** in the `instances` part; links never cross tiles,
  and all parts of a tile are rebuilt together, so indices stay consistent within one tile
  build (they are not stable across builds — the overlay keys on OSM ids and anchors, never
  on instance indices).
- **Binary layout** (column-wise, zstd): class index `u16` into a per-tile string table,
  position `int32` cm × 3, heading `int16` (1/10 000 rad), scale `u16` (1/1000), params
  offset `u32` into a per-tile params blob (typed key/value; `0xFFFFFFFF` = none), links in
  the params blob. Measured on the line-38 tile (13 653 trees + 2 165 lamps):
  **154 KB zstd (9.7 B per object)** vs. 252 KB for today's `trees.bin` + `lamps.bin`
  (`tools/prototypes/instances_estimate.py`). The prototype stores the lamp anchors as untyped
  fixed records, so with key/type tags and links the real figure is somewhat higher — a lower
  bound, still well below v0.

### 3. Behaviour lives in the network layer

Placed objects only show state; the logic is data in `network`:

```jsonc
"signal_controllers": [ {
  "id": "j17", "junction": 17,
  "groups": { "g1": { "lanes": ["l301", "l302"] }, "g2": { "lanes": ["l310"] },
              "p1": { "crossing": "c4" } },
  "programs": [ { "id": "day", "cycle_s": 90, "offset_s": 12,
                  "phases": [ { "green": ["g1", "p1"], "duration_s": 40 },
                              { "green": [], "duration_s": 4 },          // intergreen
                              { "green": ["g2"], "duration_s": 42 },
                              { "green": [], "duration_s": 4 } ] },
                { "id": "night", "flashing_amber": ["g1", "g2"] } ],
  "schedule": [ { "from": "05:00", "program": "day" }, { "from": "23:00", "program": "night" } ]
} ],
"lighting_schedules": [ { "id": "dusk_dawn", "on": "sun_below_deg:-2", "off": "sun_above_deg:-2" } ]
```

Traffic-light instances link to a signal group; AI traffic reads the same groups through the
lane graph (ADR 0012 step 0.8); lamps link to a lighting schedule (today: all lamps follow
`night_level`).

### 4. Asset packs and regional styles

- The tile stores **what** (class + params); the client resolves **how it looks** through a
  **style**: a mapping class → asset (model, materials, LOD chain, impostor) + defaults.
- **Styles are chosen by region** using the tile's region keys, most specific first:
  `at.ooe.linz` → `at.ooe` → `at` → `builtin` (a supra-national key such as `eu` can be
  added to the region keys later). A Linz style can map `street_light.suspended` to the
  Linz cable lamp; a German style maps `traffic_light.vehicle.3aspect` to a German head.
  Regional style rules that the importer needs (where cable lamps go) stay importer-side;
  only the visual mapping is in the style.
- **Asset packs** are versioned packages of `type = "asset-pack"` in the common package
  manifest (section 6), listing per asset the files by `sha256` (glTF, KTX2/textures) and
  the attribution. **On the CDN** a pack is its pack manifest (derived from `package.toml`,
  stored content-addressed) plus each file stored under its own `sha256` (layout: ADR 0016),
  so unchanged files are shared between pack versions; the `<id>-<version>.zip` of ADR 0015
  is only the authoring / mod-index form. **Official** packs are pinned by the `sha256` of
  their pack manifest in the release index that the release head names (ADR 0012, 0016); community packs come through the mod index (ADR 0015). Sources of official
  packs live in `world-assets` (Git LFS, ADR 0011). The client loads packs on demand for the regions it
  enters. A **minimal built-in fallback pack** ships with the game (in `omniabus`), so a
  tile always renders.
- **Improving a lamp model = a new pack version**; tiles stay unchanged and are not
  re-downloaded.
- Attribution of every loaded asset is shown in the game alongside tile attribution.
- **Budgets:** a class→model mapping multiplies over every instance (13 653 trees on the
  line-38 tile), so the class registry gives each class a budget (triangles per LOD,
  texture size, draw calls, file size). Pack CI rejects assets over budget, and the client
  checks the same limits when it loads a pack and falls back to the built-in asset for that
  class if one is exceeded. These budgets protect frame time and VRAM; they do not protect
  the parsers. Against broken or hostile files (packs are unsigned in phase 1, ADR 0012) the
  client also checks the declared file sizes before download and decode, verifies every
  `sha256`, and decodes glTF/KTX2 with hard limits (buffer, image and accessor sizes) before
  any budget check runs.

### 5. Hand-made landmarks (example: Cologne Cathedral)

Hand-made work lives in the **overlay** (`world` repo, ADR 0004), never in a tile — tiles are
regenerable output. "Edit one tile and publish" becomes:

1. **Author** the model and textures in `world-assets` (Git LFS): glTF with a LOD chain and a
   far impostor/silhouette, licence (CC0 / CC BY / CC BY-SA, ADR 0010), attribution.
2. **Overlay entry** in `world` (text):
   ```jsonc
   { "target": "w123456789",                // OSM way of the generated building (illustrative id)
     "action": "replace",
     "model": "omniabus.koeln-landmarks/dom",   // package id / asset id
     "anchor": { "lon": 6.95812, "lat": 50.94129, "height_m": 0.0, "heading_deg": 0.0 },
     "suppress": ["building", "trees_within_footprint"] }
   ```
   The importer suppresses the generated building (and conflicting trees/lamps) and emits a
   `poi.model` instance whose params name the asset by **pack id + asset id**
   (`omniabus.koeln-landmarks/dom`), not by content hash — the pack manifest resolves the
   files, so a better cathedral model is a new pack version and the tile stays unchanged; the far LOD also goes into
   the coarse silhouette layer (ADR 0012, z12).
3. **Review and CI** (like the mod index, ADR 0005): a pull request against `world` and
   `world-assets`; CI checks the licence, the glTF (validator), triangle and texture budgets,
   that the target OSM element exists, and renders a preview; maintainers review.
4. **Rebuild and publish:** the pipeline rebuilds only the tiles the footprint touches (first
   placement, moved anchor or changed suppression; a model update alone needs no rebuild). With
   content-addressed files only those tile parts get new hashes; the affected region manifest
   changes in a few lines and a new release head is published; clients fetch just those parts
   (plus the asset pack).
5. **Orphans:** if the OSM element disappears, the overlay entry is reported as an orphan
   (ADR 0004 consequence) and the landmark stays placed by its anchor until someone fixes it.

### 6. World asset packs and vehicle packages share one packaging

Vehicle packages (ADR 0013: glTF + definition + Lua) and world asset packs are both
**content packages** with **one common manifest envelope**, owned by ADR 0015: a
`package.toml` at the root of `<id>-<version>.zip` with `format_version`, `id`
(`<publisher>.<name>`), `name`, `version` (SemVer), `type`, `license` (SPDX), `authors`, and
optionally `description`, `homepage`, `repository`, `game_version` (requirement) and
`dependencies` (Cargo-style requirements) — key names identical in ADR 0013, 0014 and 0015.
ADR 0013 adds the fields for `type = "vehicle"` (with the required `kind`, e.g. `"bus"`);
this ADR adds those for `type = "asset-pack"`, which has no `kind` (a style-only pack type
may follow later):

```toml
format_version = "0.1"
id = "omniabus.linz-street-furniture"
name = "Linz street furniture"
version = "3.1.0"
type = "asset-pack"
license = "CC-BY-SA-4.0"
authors = ["…"]
repository = "https://github.com/OmniaBus/world-assets"
game_version = ">=0.6"

# asset-pack fields (this ADR); plain keys must come before the first [table]
region = "at.ooe.linz"

[dependencies]
"omniabus.at-street-furniture" = "^7.0"

[style]                                   # class -> asset
"street_light.suspended" = "linz_cable_lamp"
"street_light.mast" = "linz_mast_2010"

[assets.linz_cable_lamp]
files = { "model.glb" = "sha256:…", "albedo.ktx2" = "sha256:…" }
lods = [0, 40, 120]                       # switch distances, m
attribution = "…"
```

Both use the same CDN storage and the same integrity rules (ADR 0012: `sha256` per file over
HTTPS; signing in a later phase). They differ
in kind and review path: vehicle packages come from authors' own repos through the mod index
(ADR 0005); official world asset packs come from `world-assets`, community world packs may
use the mod index as well. The client verifies index → package manifest → files by `sha256`
(details in ADR 0015); signatures can be added later without a format change.
**Precedence:** for a region, the official style wins; a community pack that maps the same
classes applies only if the player enables it, and then overrides the official one.
World asset packs carry **no scripts** in this version — behaviour stays data (section 3).

### 7. Example tile under this model

Logical content of z14 tile `14/8842/5672` (the tile containing the v0 tile origin in Linz);
object paths and URLs on the CDN are defined by ADR 0016:

```
meta        ~1 KB      tile id, frame, region keys, names, part list, schema versions
terrain     ~0.75 MB   heightfield + ground cover
network                roads, lane graph, junctions, stops, routes, controllers, schedules
buildings              footprints, heights, roofs, seeds
instances              placed objects (string table + columns + params blob)
source      optional   OSM back-references
```

Each part is one zstd-compressed, content-addressed object. The tile is listed in the
content-addressed region manifest of z8 region `8/138/88`, which the release index (named
by the release head) lists by `sha256`; official asset packs are listed there the same way.
Object paths, URLs and the head / release-index documents are defined by ADR 0016.

Manifest entry for one tile:

```jsonc
"14/8842/5672": {
  "format": "1.0", "release": 42, "data": "2026-12-01",
  "parts": {
    "meta":      { "sha256": "…", "size": 812,    "schema": 1 },
    "terrain":   { "sha256": "…", "size": 750000, "schema": 1 },
    "network":   { "sha256": "…", "size": 90000,  "schema": 1 },
    "buildings": { "sha256": "…", "size": 62000,  "schema": 1 },
    "instances": { "sha256": "…", "size": 55000,  "schema": 1 },
    "source":    { "sha256": "…", "size": 85000,  "schema": 1, "optional": true } } }
```

The tile entry names no asset packs: the client picks styles from the tile's region keys
(section 4), and the release index lists the official packs (id, version, `sha256`) for the
whole release, so a pack update needs a new release index and head but no new tile part.

(`8842/5672` is the z14 tile at 14.2872° E, 48.3292° N, the v0 tile origin; the z8 parent is
`138/88`. Sizes are scaled by area (2.6 of 7.26 km²) from the line-38 measurements in ADR 0012
and above; the network part adds an assumed ~25 % for the lane graph. A z14 tile at Linz is
thus ~1 MB.)

### Migration

This is ADR 0012 step 0.6 (after zstd + manifest, before the global grid):

1. `trees.bin` and `lamps.bin` become one `instances` part with a string table; the
   suspended-lamp `kind` becomes the class `street_light.suspended`; anchors become params.
2. The OSM `roads` list leaves `tile.json` (it moves to the optional `source` part); the
   game's load log line (`tile_world.gd`, `tile.roads.size()`) is dropped in the same step.
3. A built-in fallback pack holds today's procedural tree/lamp models; styles start with
   `builtin` and `at.ooe.linz`.
4. New classes (traffic lights, signs, bus-stop poles) arrive together with the lane graph
   and signal controllers (ADR 0012 step 0.8).

## Consequences

- New object kinds need a registry entry and (optionally) an asset — no format change, no
  re-download of tiles for a better model.
- The client contains no OSM knowledge; the class registry becomes the shared vocabulary of
  importer, game, styles and editor, and needs the same care as a format.
- Regional looks come from style packs, so one tile looks right in Linz and in Cologne without
  the importer baking looks into geometry.
- Landmarks go through review, CI and the overlay; they survive every re-import, and
  publishing touches only the affected tiles.
- A class without an asset in any reachable style shows the fallback or nothing — the
  built-in pack must cover every class the importer emits.
- Packaging is shared with vehicle packages and the mod index; ADR 0013, 0014 and 0015 must
  keep the common envelope identical (ADR 0015 owns it).

## Decisions (maintainer, 2026-12-03)

All recommendations accepted:

1. **Generic placed objects + regional styles + asset packs** (not one file type per object
   kind).
2. The **class registry lives in the `world` repo**.
3. **Region keys** for style selection: **country / state / city**.
4. **Community landmarks** via pull request with **CI + maintainer review**.
5. **One common package manifest** for vehicle packages and world asset packs (envelope owned
   by ADR 0015, vehicle fields by ADR 0013).
