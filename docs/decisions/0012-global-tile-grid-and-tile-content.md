# ADR 0012: Global tile grid and tile content

- **Status:** Accepted (2026-12-03, all recommendations; see "Decisions" at the end),
  **amended by [ADR 0017](0017-on-demand-tiles-and-line-catalogue.md)** (recipes, on-demand
  tiles; see "Amendment by ADR 0017" at the end) and **by
  [ADR 0018](0018-unified-ground-surface.md)** (the "roads" migration step becomes a constrained
  ground part); region manifests and offline region packs as the delivery unit are
  **superseded by [ADR 0019](0019-dumb-client-all-world-data-from-the-cdn.md)** (accepted 2026-12-07:
  one global tile index with per-tile versions, offline pins per line)
- **Date:** 2026-12-03 (extended the same day after maintainer feedback)
- **Answers the open points of:** ADR 0006 (tile format details), ADR 0007 (global tile grid
  and tile size). Builds on ADR 0004 (overlay linked by OSM ids). Related: ADR 0014
  (placed objects), ADR 0016 (CDN layout on Cloudflare R2).
- **Amends:** ADR 0006 — its decision "the game only loads tiles, it never generates them"
  (also a [DECIDED] line in the workspace `CLAUDE.md`) is narrowed, see "Relation to
  ADR 0006" below.

## Context

Tile format v0 (`docs/formats/tile-v0.md`, `format_version` 0.3) is one ad-hoc tile around
line 38. Before we build several Linz tiles and streaming (roadmap W1), two things must be
fixed, because every later tile, the CDN layout, the overlay and the editor depend on them:

1. **The global grid** — how the world is cut into tiles, how tiles are named, and how a
   tile's local frame relates to its neighbours.
2. **What a tile contains** — finished triangles (today) or compact descriptions that the
   client turns into meshes.

### Measurements on the line-38 tile

Real tile `linz38-dev` (1.6 × 4.5 km = 7.26 km², 5 430 buildings, 30 631 highway nodes in
OSM, 13 653 trees). Scripts in `tools/prototypes/` (see the README there); zstd level 19.

| Component | Raw MB | zstd MB | Vertices | Triangles |
|-----------|-------:|--------:|---------:|----------:|
| glb: terrain LOD 0 (4 m) | 8.22 | 2.03 | 499 212 | 967 890 |
| glb: terrain LOD 1 + 2 | 0.74 | 0.21 | 44 799 | 79 596 |
| glb: buildings | 10.78 | 0.92 | 385 404 | 128 468 |
| glb: roads + sidewalks + kerbs + markings | 11.88 | 4.34 | 434 263 | 410 824 |
| glb: JSON chunk | 0.72 | — | | |
| `terrain.bin` (2 m float32, collision) | 7.27 | 6.08 | | |
| `trees.bin` + `lamps.bin` + `tile.json` | 0.75 | 0.28 | | |
| **Total** | **40.34** | **13.9** (glb as a whole: 7.51) | | |

- **Terrain is ~28 % of the glb** (9.0 of 32.3 MB; trimesh already shares one index buffer
  between equally sized chunks), and the same heights are shipped a second time as
  `terrain.bin` (7.3 MB float32) for collision — together 16.2 MB, 40 % of the tile.
  Compressed, terrain is the largest part: 2.2 MB (glb) + 6.1 MB (`terrain.bin`) of 13.9 MB.
- **Heightfield as int16 centimetres:** 3.64 MB raw, max error 5 mm (RMS 2.9 mm); with a
  2-D predictor (west + north − northwest) and zstd: **1.29 MB** (float32 + zstd: 6.08 MB).
  The same at 4 m (render LOD 0 spacing): 0.43 MB (coarser grids compress less per
  sample: 0.95 vs 0.71 B). The tile spans −25…+268 m around its base
  height; int16 cm covers ±327 m, so mountain tiles need a per-tile offset and step
  (e.g. 2 cm → 1 310 m range).
- **Ground cover** (baked into terrain vertex colours today) as a 4 m `uint8` class raster:
  455 KB raw, **23 KB** zstd, 18 classes.
- **Compact descriptions** (OSM-id + attribute bytes + centimetre int32 delta coordinates,
  roads with an int16 height per vertex, column-wise, zstd): buildings **0.17 MB**
  (32 B per building) vs. 10.78 MB baked (0.92 MB zstd); roads and paths **0.20 MB**
  (6.5 B per highway node) vs. 11.88 MB baked (4.34 MB zstd). Junction polygons and
  cross-section details would add to this; the order of magnitude will not change.
- **Mesh compression for glTF does not help in the client today:** Godot 4.7.2's runtime
  `GLTFDocument` refuses files that require `KHR_mesh_quantization`, `EXT_meshopt_compression`
  or `KHR_draco_mesh_compression` (tested). Offline they would give 7.0 MB (meshopt, 14-bit
  positions), 7.3 MB (meshopt, 16-bit), 3.6 MB (Draco, default quantisation) for the 32.3 MB glb — but only zstd on
  the whole file (7.5 MB) is usable without our own decoder.
- **Meshing the terrain in the client** (same 378 chunk-LODs, 544 011 vertices, 1 047 486
  triangles as the baked glb, plus normals), UHD 630, like for like:

  | Terrain of the line-38 tile | Time |
  |---|---:|
  | Load baked terrain (terrain-only glb via `GLTFDocument`, parse + `generate_scene`) | ~255 ms |
  | Mesh in GDScript (arrays ~380 ms + `ArrayMesh` creation ~82 ms) | ~465 ms |
  | Mesh in C++ (arrays ~12 ms, measured without Godot) + the same `ArrayMesh` creation | ~95 ms (est.) |

  GDScript meshing is slower than loading the baked terrain; C++ is ~2.5× faster than loading
  and can run on worker threads per chunk. (The whole `meshes.glb` loads in ~555 ms; without
  terrain ~310 ms.)

### Extrapolation (zstd, same density per km² / per building / per highway node)

Counts from the OSM extracts: Linz extract (bbox 14.20–14.40 E, 48.24–48.37 N, ~214 km²):
64 701 buildings, 382 873 highway nodes. Austria (83 879 km²): 4 262 907 buildings,
27 269 961 highway nodes. "Linz city" = the extract scaled to 96 km² (lower bound: the city
centre is denser than the suburbs).

| Region | Baked v0, raw | Baked v0, zstd | Step 1 (terrain from heightfield), zstd | Compact, zstd |
|--------|-------------:|---------------:|----------------------------------------:|--------------:|
| Line-38 tile (7.3 km²) | 40 MB | 14 MB | 7 MB | 2 MB |
| Linz city (~96 km²) | 0.34 GB | 0.14 GB | 0.05 GB | 0.02 GB |
| Linz extract (214 km²) | 0.76 GB | 0.31 GB | 0.10 GB | 0.04 GB |
| Austria | ~210 GB | ~100 GB | ~20 GB | ~15 GB (2 m grid) |

With compact content, the 2 m heightfield is ~90 % of the bytes (Austria: ~15 GB, of which
buildings 0.14 GB and roads 0.18 GB). Alpine terrain compresses worse than Linz, so the
Austria figures may be 1.5–2× higher for terrain. Trees are not extrapolated: forests are
48 % of Austria; explicit tree records do not scale there (see migration step 8, "Later").

## Options

### 1. Global grid

| | **A. Own lon/lat quadtree** | **B. S2 cells** | **C. Web-Mercator XYZ** | **D. Metre grid (UTM-like / LAEA)** |
|---|---|---|---|---|
| Tile shape on the ground | Lon/lat rectangle; width shrinks with cos(lat) (Linz: 0.66 × as wide as tall) unless longitude steps vary per latitude band (e.g. FlightGear buckets) | Near-equal area (max/min ≈ 2 per level), but quadrilaterals with geodesic edges, skewed and rotated against north depending on position on the cube face | Lon/lat rectangle that is **square on the ground** (conformal); edge length scales with cos(lat): z14 = 2.45 km at the equator, **1.63 km at Linz**, 1.22 km at 60° | Exact metre squares |
| Seams / neighbours | Simple (4 / 8 neighbours, edges are meridians and parallels) | Neighbours across cube faces; ENU-aligned height grids do not fit skewed cells — clipping everywhere | Simple, like A | Broken at zone borders: UTM 32/33 border (12° E) runs through Tyrol/Salzburg; LAEA (EPSG:3035) is Europe-only |
| IDs | z/x/y, own definition | 64-bit cell id, Hilbert order | z/x/y, de-facto standard | Zone + easting/northing |
| Ecosystem | none | s2geometry (C++), Python bindings — a new dependency in game and importer | Everything: osmium/tilemaker, vector tiles, **WMTS orthophotos (basemap.at is served in exactly these tiles)**, DEM tile services | GIS tools; BEV DTM is EPSG:3035 |
| Polar coverage | Degenerates at the poles | Full | Up to ±85.05° (all bus networks are inside) | Per zone |
| Fits ADR 0007 (one worldwide system, no zones) | yes | yes | yes (grid is only the address; geometry stays in local ENU) | **no** |

Web Mercator's distortion (ADR 0007) does not matter here: the grid only decides *where a
tile is cut and how it is named*. All geometry inside a tile stays in true local ENU metres.

### 2. Tile content

| | **Baked triangles (today)** | **Compact descriptions, meshed in the client** | **Hybrid** |
|---|---|---|---|
| What the tile holds | glTF meshes per chunk/LOD + collision heightfield | Heightfield, ground-cover raster, road centrelines + cross-section profile + node heights, junction polygons, building footprint + height + levels + roof + style seed, vegetation/lamp placements — all **decisions** taken by the importer | Compact for procedural bulk (terrain, roads, buildings); glTF only for hand-made or irregular things (POIs from `world-assets`, special structures) |
| Download (Austria, zstd) | ~100 GB | ~25 GB (1025² heights; 513²: ~9 GB) | as compact + POIs |
| Load time (terrain of the line-38 tile) | ~255 ms glb load on the main thread (whole tile ~555 ms) | C++ mesher on worker threads: ~95 ms est. incl. `ArrayMesh` creation; GDScript ~465 ms | as compact |
| Visual improvement (better kerbs, LODs, facade detail) | Re-import **and re-download** every tile | Game update; tiles unchanged | as compact for procedural content |
| Overlay / editor / mods | Overlay works on importer input; editing needs an importer run | Edit a description, re-mesh locally in milliseconds | as compact |
| Determinism (multiplayer, overlay) | Triangles identical for everyone | Mesher must be deterministic and versioned; physics-relevant geometry (collision) must be bit-identical between clients of one game version | as compact |
| Debugging | Open the glb in Blender | Needs a "dump tile as glb" tool from the client mesher | as compact |
| Code | Mesh code only in the importer (Python) | Mesh code moves to C++ in the game; importer keeps the decisions | as compact |

Godot-native resources (`.res`/`.scn`) were rejected as a tile format: they are tied to the
engine version and not a documented, stable interface for other tools and mods.

## Decision

### Grid

- **Web-Mercator XYZ tiles as the global address grid.** Base tiles are **zoom 14**
  (~1.6 km square around Linz, ~2.6 km², ~32 000 tiles for Austria, ~36 for Linz city).
  Coarser levels of the same quadtree carry far content: **z12** (~6.5 km, ~6.4 m heights at Linz,
  merged building silhouettes), **z10** (~26 km, ~25 m heights), **z8** (~104 km, ~100 m heights for
  mountain horizons such as the Alps seen from Linz). Finer levels (z15) stay possible for
  very dense content without changing the scheme.
- **Tile ID:** `z/x/y` (string in files and URLs; packed into 64 bits in code:
  5 bits z, 29 bits x, 29 bits y).
- **Local frame:** each tile keeps its own ENU frame (ADR 0007) with the origin at the tile's
  centre (lon/lat of the centre, ellipsoidal height 0) — a true ENU frame (`frame: "enu-v1"`),
  not v0's flat approximation, so neighbour transforms are the exact rigid transforms via ECEF.
  Between neighbouring z14 tiles at Linz this is a rotation of ~0.015° (north/south
  neighbour) to ~0.022° about the Earth's axis (east/west neighbour: tilt plus a heading
  change from meridian convergence); ignoring it would show as 5 cm of curvature drop at a
  tile edge, which is why it is not ignored.
- **Floating origin:** the scene origin is the frame of the tile the player is in; crossing
  into a neighbour rebases with that tile's ECEF-derived transform (ADR 0007 rebasing
  service). Gravity follows the current tile's up.
- **Seams:** a tile owns everything whose reference point lies inside its geodetic bounds
  (meridians/parallels). In ENU a z14 tile is a slight trapezoid (~0.5 m difference between
  north and south edge width at Linz), so the heightfield covers the bounding box plus one
  sample of overlap on every side; render seams are hidden by skirts as today. Roads and
  other lines are split at the tile edge at a point computed once in WGS84, so both tiles
  hold the identical vertex (each in its own frame).
- **Heightfield grid:** a fixed number of samples per tile edge (**1025 × 1025 at z14**:
  1.6 m at Linz, 2.4 m at the equator; parents use the same count, so each level halves the
  resolution). int16 with a per-tile offset and step (≤ 2 cm), predictor + zstd. That is
  ~1.6× the samples of the 2 m grid measured above: ~0.75 MB per z14 tile at Linz, Austria
  ~24 GB of terrain (513² would be ~8 GB: coarser grids compress less per sample).
- **Versioning and CDN (ADR 0006, ADR 0016):** every tile part is addressed by its content
  hash, so CDN objects are immutable and cache forever. **Region manifests** (one per z8
  region, ~100 km) list, per tile, format version, data version, size and `sha256` of each
  part; they are content-addressed too. Each data release has **one head** that names the
  release's **release index** by `sha256`; the release index lists the region manifests and
  the official asset packs (ADR 0014; id, version) by `sha256`. The documents, bucket layout
  and URLs (Cloudflare R2 under `cdn.omniabus.org`) are defined in ADR 0016, not here. The client verifies every `sha256`
  before use (v0 writes the hashes but never checks them).
- **Integrity, phase 1 (maintainer decision 2026-12-03, with ADR 0016): no signing.** The
  game fetches the release head over **HTTPS from an omniabus.org domain** and verifies
  every region manifest and every part by `sha256` against it. Parts may therefore come from
  any mirror or cache — a changed byte fails its hash — as long as the head itself comes from
  our domain. Heads, manifests and the mod index are unsigned; no keys or secrets are needed.
- **Signing, later phase (ADR 0016 phase 2):** the signature is a **detached envelope** over
  the unchanged head (`latest/world-<major>.sig`, ADR 0016 §2/§4); a phase-1 client never
  reads it, so adding signatures needs no format break. Signing becomes necessary when heads themselves are mirrored or distributed
  offline. Planned scheme: Ed25519; an offline **root key** (public half compiled into the
  game) only certifies short-lived **signing keys**; rotation = the root certifies a new
  signing key; a compromised signing key is revoked by a root-signed revocation list or a
  game release, never by the compromised key itself.
- **Freshness:** release heads carry a release number (and, once signed, an expiry date).
  For the *latest* pointer the client never goes back to an older release than it has seen
  (no rollback); an explicitly named older release (e.g. pinned by a multiplayer session) is
  still accepted while it is inside the retention period.
- **Retention:** every data release stays on the CDN for a fixed period after it was
  superseded (**90 days**), independent of the format-major window below.
- **Compatibility policy (from the MVP on):** the format major is part of the CDN path
  (ADR 0016). Minor versions only add (readers ignore unknown fields and parts).
  Each part (terrain, network, …) also has its own schema version; the format version is the
  combination the importer writes, and a part schema change that old clients cannot ignore
  bumps the major. A new major is built and published **next to** the old one; the CDN keeps
  at least the current and the previous major (deprecation window **12 months or two game
  releases**, announced in the index). The client loads the newest major it understands. Until the MVP,
  breaking changes stay allowed as today.
- **Overlay (ADR 0004):** overlay entries key on the **OSM element type and id**
  (`n123`, `w456`, `r789` — OSM ids are only unique per type; v0 stores bare ids) plus, for
  POIs, a WGS84 anchor. Overlay data is tile-independent; the importer decides which tiles an
  entry affects, so changing the grid or the tile size later does not break the overlay.

### Content

- **"Decide in the importer, mesh in the client"** — the **hybrid**: the importer resolves
  every decision (network topology, smoothed road heights, cross-sections, junction outlines,
  terrain shaped to the roads, roof types, heights, style seeds, lamp/tree positions) and
  writes compact, versioned data. A **C++ mesher in the GDExtension** turns it into meshes
  and collision on worker threads. glTF remains only for hand-made models (POIs, landmark
  buildings, special structures), referenced from the tile, not baked into it.
- The mesher has a **version**; tiles state the minimum mesher version they need. Collision
  geometry must be bit-identical between clients of one game version (no fast-math, no FMA
  contraction in the collision path); multiplayer requires the same game version anyway.
- Compression: one zstd stream per tile part; quantised integers (cm) instead of float32.

### What is not in a tile

- **Timetables (GTFS) are a separate layer**, versioned per feed and released on their own
  cycle (operators change timetables several times a year; historical timetables may be
  wanted). They reference stops through stable stop ids; the importer derives the mapping GTFS
  `stop_id` → stop in a tile (OSM `ref`/`gtfs:stop_id` tags, name and distance matching) and
  the overlay (ADR 0004) only corrects it.
- **Raw OSM tags** (and the v0 `roads` list in `tile.json`) stay on the importer side; the
  client only gets decided data it renders or simulates — including display names of stops,
  routes and places (ADR 0014).

### Delivery, cache and sessions

- **Client cache:** a content-addressed store (by sha256) with a user-set size budget
  (default e.g. 5 GB). Eviction is least-recently-used, weighted by distance from the player;
  tiles of the running session and pinned offline packs are never evicted.
- **Offline region packs:** a named subset of the manifests (e.g. "Upper Austria complete",
  ~3.6 GB with 1025² heights) that the player downloads in one go and pins. Packs are just
  lists of content hashes, so they share cached files with normal streaming.
- **Multiplayer:** the session handshake carries the game/mesher version and the data
  release (release number + `sha256` of the release head, which pins — through the release
  index — region manifests and official asset packs). All players must
  use the same data; a client with another release downloads the session's release by its
  name (allowed while it is in the retention period, see freshness) or cannot join.

### Open data obligations (ODbL)

Tiles contain data derived from OSM, so they are a derivative database (ODbL) and are
themselves released under the **ODbL** (share-alike, §4.4) with the notice §4.2 requires.
For every data release we **offer** (linked from the game and the download page) a
machine-readable release note: importer version (git tag/commit), the exact OSM input (planet
replication sequence number / timestamp, or the extract itself kept with the release —
Geofabrik does not archive old extracts for long), the `world` overlay commit (the
"additional contents") and the DEM and imagery sources with their versions. Together with the
GPL importer this is the "method of making the alterations to the Database (such as an
algorithm), including any additional Contents …" that ODbL §4.6(b) accepts instead of the whole derived database. The
notes stay available as long as the release is distributed. Attribution for all sources ships
with each release and is shown in the game.

### Relation to ADR 0006

ADR 0006 decided that the importer produces finished tiles and the game never generates. Its
reasons were speed and reproducibility: runtime generation from raw sources would be slow and
give different results on different machines. This ADR keeps both goals but changes the
boundary: the game still **never reads raw sources and never makes a decision** (no OSM
parsing, no network solving, no style rules, no randomness without a seed from the tile);
it only turns already decided, compact geometry into triangles with a deterministic,
versioned mesher. ADR 0006 is therefore marked *amended by 0012*, and the workspace
`CLAUDE.md` says "the game never decides: it loads tiles and meshes their compact geometry"
instead of "the game only *loads* at runtime, it never generates".

### Migration from tile v0 (0.3), small steps

Each step bumps `format_version`; the game loads only the current version (v0 allows
breaking changes until the MVP).

1. **0.4 — terrain from the heightfield** (first step): drop `terrain_*` meshes from the glb;
   `terrain.bin` becomes int16 cm (offset + step in `tile.json`) and feeds both collision and a
   C++ terrain mesher (LODs and skirts as today); add a ground-cover raster (`uint8`, 4 m) with
   a palette in `tile.json`; the baked street-light glow on terrain is computed in the client
   from `lamps.bin` (roads keep their baked alpha until step 5). Verify sha256 on load.
   Line-38 tile: 40.3 → ~25 MB (−37 %; heightfield zstd-packed, the rest raw), 13.9 → ~7 MB
   (−50 %) with every part zstd-compressed.
2. **0.5 — zstd + manifest:** every part zstd-compressed, a manifest per tile set; record DEM
   fill info (v0 roadmap item).
3. **0.6 — placed objects** (ADR 0014): lamps and trees become generic instances; the OSM
   `roads` list leaves `tile.json`.
4. **0.7 — global grid:** importer cuts z14 tiles with `z/x/y` ids and `enu-v1` frames
   (ellipsoidal heights, geoid applied — ADR 0007); several Linz tiles; streaming and a loading
   screen in the game.
5. **0.8 — roads and lane graph:** centrelines + cross-section profiles + node heights +
   junction polygons; C++ road mesher (carriageway, sidewalks, kerbs, markings, collision);
   drop them from the glb. The same step writes the **lane graph**, so AI traffic (phase 3)
   needs no format change: lanes per segment (id, direction, width, allowed vehicles such as
   bus lanes, speed limit), lane connections through junctions (turn relations incl. OSM
   `turn:lanes` and restriction relations), stop lines per approach, priority/give-way, and
   signal groups that link to signal controllers (ADR 0014).
6. **0.9 — buildings:** footprint + heights + levels + roof + style seed + shop flags; C++
   building mesher; the glb is then empty except for referenced POI models.
7. **0.10 — structures:** explicit descriptions for **bridges** (deck profile, piers,
   abutments, railings), **tunnels** (portals, tube profile, a cut-out in the terrain mesh and
   collision) and **multi-level junctions** (ramps with their own height profile, layer
   order). Today they are projected onto the ground mask (a v0 limitation); until this step
   bridges stay straight spans as in v0.
8. **Later:** far-LOD pyramid (z12/z10/z8 heightfields and silhouettes); vegetation from
   wood polygons + seed rules in the client instead of per-tree records (needed before
   forested regions); imagery layer and attribution per tile (ADR 0011).

## Consequences

- The importer stops producing triangles step by step; its mesh code moves to C++ in the
  game. The Python mesh code may stay as a reference for tests until each step lands.
- Download shrinks ~4× against today's zstd'd tiles with the chosen 1025² heightfield
  (Austria ~25 GB instead of ~100 GB; ~9 GB and ~11× with 513²); the heightfield
  dominates, so its resolution away from roads is the next lever.
- Rendering improvements no longer need a re-import or re-download.
- A debugging tool that dumps a client-meshed tile as glb is needed.
- The z14 tile size varies with latitude (2.45 km at the equator, 1.22 km at 60°); acceptable
  for streaming, and dense areas can split to z15.
- Bridges, tunnels and multi-level junctions get explicit descriptions in step 0.10; until
  then the v0 limitation (projected onto the ground mask) remains.
- Phase 1 needs no keys; mirrors are safe for parts and manifests but not for the head. Once
  signing is introduced, it needs an offline key-handling process.
- Two format majors on the CDN at times doubles storage for the deprecation window.

## Decisions (maintainer, 2026-12-03)

All recommendations accepted:

1. Grid: **Web-Mercator XYZ** (not an own lon/lat quadtree or S2).
2. Base tile size: **z14** (~1.6 km at Linz).
3. Content: **hybrid "the importer decides, the game meshes"**; ADR 0006 is amended
   accordingly ("the game never decides").
4. Heightfield: **1025² samples per z14 tile** (~1.6 m at Linz).
5. First step (0.4): the terrain is meshed in the client by **C++** (~95 ms est. per tile,
   threadable), not GDScript.
6. Superseded data releases stay on the CDN for **90 days**; signing follows the phases of
   ADR 0016 (phase 1 unsigned, phase 2 signed heads once mirrors or offline heads need it).
7. Old format majors are kept for **12 months or two game releases** after the MVP.

## Amendment by ADR 0017 (2026-12-04)

- A **data release** is split into a **recipe** (the world-wide inputs: format, importer
  version, OSM snapshot, DEM set, style rules) and the **releases** that list the tiles built
  from it so far. Tiles are built on demand; a release may list only part of a region, and
  region manifests grow with each daily **fold** (same `release` number, higher `fold`).
- Overlay entries reach tiles through a per-tile **overlay digest**, pinned by a
  content-addressed overlay index named in the release index (ADR 0017 §2).
- Region manifests are no longer complete by construction; a missing tile is looked up at its
  write-once entry path and otherwise built on request (ADR 0017 §2–§4).
- The ODbL release note names the recipe; OSM inputs are kept once per snapshot (ADR 0017
  §5, §7).
