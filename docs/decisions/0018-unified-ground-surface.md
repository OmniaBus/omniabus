# ADR 0018: One ground surface — a constrained ground mesh, built on smooth road profiles

- **Status:** Accepted (decided by the maintainer on 2026-12-04: option b directly, staged;
  see "Decisions" at the end)
- **Date:** 2026-12-04
- **Builds on:** ADR 0006 as amended by ADR 0012 (the importer decides, the game meshes),
  ADR 0007 (ENU frames, SI), ADR 0012 (z14 tiles, 1025² heightfield, migration steps),
  ADR 0014 (placed objects), and the running tile-part work (water, structures, rail,
  objects, ground surface; project memory `contract/tile-parts`).
- **Amends:** ADR 0012's migration step "roads" (0.8 in its list; 0.8 is now WATER): roads,
  sidewalks and junction surfaces move into the constrained ground part (an optional part with
  its own `part_version`, `contract/tile-parts`) instead of a road mesher on top of the terrain.

## Context

Today the ground is two separate things:

- the **terrain**: the 1025² heightfield of a tile (1.6 m at Linz), carved by the importer
  under roads, meshed by the game (render LOD 0/1/2 every 4.8 / 16 / 64 m), Jolt heightfield
  collision;
- the **surfaces**: road ribbons, junction polygons, junction caps, sidewalks and paths as
  triangles in `meshes.glb`, placed *on top of* the terrain, with their own trimesh collision.

The importer decides the road heights like this (`road_network.py`, `tile_build.py`):
support points every 10 m, height = DEM under the centre line + 0.10 m, then 12 rounds of
Laplacian smoothing over the road graph (every way at a node pulls equally), linear between
support points. The terrain is set 0.25 m below the road across the half width + 2 m and
blended back to the DEM over a 4 m shoulder. Paths are draped on the terrain, not carved.
Tunnels, `building_passage` ways and `area=yes` highways are skipped.

The maintainer's idea (2026-12-04): merge terrain and surfaces into **one surface** — x/z from
OSM, y from the elevation model (with exceptions) — so no terrain pokes through, and smooth
it, because edges stick out and the ground sometimes jumps so the bus feels a ramp.

### Measurements (linz38 region, 0.7, 24 tiles; line 38 both directions)

Scripts: `tools/prototypes/unified_ground/` (offline, on the decompressed region). The
"felt" profile is the topmost road surface under the bus lane (lane offset applied) every
1 m, as the wheel rays would see it, max'd with the collision heightfield.

**Longitudinal profile** (outbound 4 369 m / inbound 4 469 m):

| | outbound | inbound |
|---|---:|---:|
| route metres with a grade change > 2 % per 5 m | 123 (2.8 %) | 122 (2.7 %) |
| … > 4 % per 5 m (events) | 26 m (8) | 49 m (9) |
| … > 6 % per 5 m (events) | 6 m (5) | 23 m (8) |
| largest grade change per 5 m | 12.6 % | 11.7 % |
| largest 1 m second difference (a step) | 24 cm | 29 cm (the passage hole) |
| 1 m steps > 3 cm | 40 | 39 |

The three worst "ramps" (profile plots and screenshots in the PR / report):

1. Outbound s = 3 356 m, a junction: a **35 cm deep V-dip** over ~10 m (−1.6 % → +11 %).
2. Inbound s = 918 m, a junction: a **40 cm crest** over ~15 m (+3.7 % → −8 %).
3. Outbound s = 1 517 m, a junction + way join: a **23 cm vertical step** within 1 m
   (junction polygon/cap and ribbon at different heights).

**Where they come from** (events > 4 % per 5 m, both directions; each event counts under the first
matching cause in the order tile seam, bridge/tunnel end, junction, way join, else profile only):

| Cause | Events | Note |
|---|---:|---|
| Junctions (within 15 m of a drivable junction node) | **15 of 17** | Only 37 % of the route is that close to a junction. Side streets pull the node height (equal-weight smoothing); junction polygons/caps don't share the ribbon heights exactly. |
| `building_passage` driveway mouth | 1 | Inbound s ≈ 3 651 m: the passage way is skipped; 6 m of route without road mesh, a ~30 cm pit onto the terrain (+11.4 % grade change per 5 m). |
| Profile only (DTM + 10 m linear supports) | 1 | Small: the 10 m kinks show up as 3–7 cm 1 m steps. |
| Tile seams | 0 | Only three 3 cm steps (neighbours agree to ~1 cm). |
| Bridges / tunnels | 0 | One bridge end with a 4 cm step; line 38 has no tunnels. |

**Offline check of the quick win:** low-passing the felt profile with a 10 m Gaussian removes
**every** event > 2 % per 5 m in both directions (max grade change 1.0 % per 5 m) and moves
the road by at most 32 cm (p99 11–12 cm) — well within what the terrain carve can absorb.
(5 m: max 2.0–2.5 %, ≤ 25 cm; `lowpass.py`, which also gives the 37 % junction share.)
The real fix must be done on the network, not per route
(below), but this shows the size of the change.

**Terrain vs. surfaces** (all 24 tiles; 1.82 M heightfield samples lie under a road or
sidewalk):

| | samples | share |
|---|---:|---:|
| Collision heightfield above the surface under the line-38 bus lane by > 2 cm | 0 (outbound), 6 (inbound s ≈ 1 428–1 433 m, a junction, up to 12 cm) | — |
| Render LOD 0 (4.8 m) above the topmost surface by > 5 cm | 43 741 | 2.4 % |
| … by > 30 cm | 7 347 | 0.4 % |
| Render LOD 1 (16 m, 220–1 200 m away) above the surface by > 5 cm | 257 438 | 14 % |
| … by > 30 cm | 126 470 | 7.0 % |

LOD 0 poke-through depends on the slope of the ground: 0.3 % of samples on flat ground
(< 5 %), 5.7 % at 5–15 %, 13.8 % above 15 %. 73 % are on carriageways (overlapping roads,
junctions, uphill road edges), 27 % on sidewalks and paths (paths are draped, not carved).
LOD 1 cannot represent a 2 m carved band at all: at 16 m spacing the far terrain swallows the
roads wherever the ground is not flat (also seen by the terrain-holes child, TH).

**Floating edges:** the carve puts the ground 25 cm below the road surface by design, and road
ribbons have no side face, so **85 % of carriageway edge vertices hang > 20 cm above the
terrain** (median 25 cm, 4 % > 50 cm): a slab look at every road edge without a kerb. Sidewalk
outer edges: median 9–25 cm per tile, 4 % > 50 cm. 21 846 samples have a sidewalk surface > 5 cm
*under* a carriageway (separately mapped sidewalks crossing junction mouths). The 4 m shoulder
makes steep walls where the road is cut into or built up over a slope; the top-down ground
textures stretch on them (green vertical streaks in the screenshots).

Not covered at all today: pedestrian areas and squares (`area=yes`), `building_passage`,
tunnels (being added by STRUCTURES), and the paved/unpaved ground classes (GS is adding a 2 m
surface-class raster).

### What the numbers say

- The "ramps" the bus feels are **junction height conflicts**, not DTM noise and not tile
  seams. They are an importer decision problem and need no format change.
- "Terrain pokes through" is mostly a **render LOD** problem (collision is clean under the bus
  lane) plus overlapping/uncarved surfaces on slopes.
- "Edges sticking out" is the **25 cm gap** at every road edge and the steep 4 m shoulders.

## Options

### a) Keep the separate meshes; smooth the profiles and conform the terrain tighter (incremental)

(Items 1, 2 and 5 became stage 1 of the decision; items 3, 4 and 6 were not chosen.)

Importer only, same tile format:

1. **Network profile solve with a road hierarchy.** Replace equal-weight Laplacian smoothing
   with a least-squares fit per connected network: data term = robust DEM height across the
   road width (median of centre and edges); smoothness term = squared second differences
   along each way (support points every 2–5 m, C1 interpolation instead of linear); a
   **priority order** at junctions (bus route / higher `highway` rank / more lanes first): the
   major road keeps its own smooth profile through the junction, minor arms meet it with a
   bounded grade change. Grade-change limits per road class (e.g. ≤ 2 % per 5 m on primary …
   residential, looser on service/track), soft where the DEM demands more.
2. **Junction plane fit.** Each junction polygon gets one plane (or a twisted bilinear patch)
   fitted to the major road through it; arms, caps, kerbs, sidewalks and paint use exactly those
   heights at their cut lines — no separate cap heights.
3. **Crossfall** (later in this option): 2.5 % camber, one-sided in curves.
4. **Terrain conform by distance to the surface outline** instead of per centre-line point:
   ground just under every surface = surface − ~3 cm (not − 25 cm); side faces (a 30 cm skirt)
   on ribbon edges without a kerb; outside the outline an embankment/cutting with a slope limit
   (e.g. 1:1.5) back to the DEM instead of a fixed 4 m blend; overlapping roads take the
   *higher* priority road's surface, not the first one written. Paths are carved like roads.
5. **`building_passage` ways meshed** at ground level (the building keeps its walls; an
   opening comes with the building mesher).
6. **Game side, small:** far terrain LODs (1, 2) must not rise above roads. The game already
   renders a top-down road mask per tile (`world/ground_mask.gd`); the mesher can take the
   minimum of the heightfield samples of a far-LOD cell where the mask says "road" (or the
   importer writes a per-sample "surfaced" bit). Coordinate with TH.

- **Pros:** no format change, no new game code except item 6; removes the measured ramps and
  most poke-through; each item is testable with the probes; fits the carve-pass order of
  `contract/tile-parts` (roads → water → rail → structures).
- **Cons:** still two surfaces with a seam between them; LOD 1/2 stay approximations; kerbs,
  pedestrian areas and paved squares remain separate meshes; exact contact between ribbon
  edge and terrain is still by carving, not by construction.
- **Effort:** importer medium (items 1, 2, 4, 5: the profile solver is the bulk), game small
  (item 6). **Format impact:** none (heights change; same parts).

### b) One constrained ground surface per tile (the maintainer's idea)

The tile carries the **decided outlines** — road and junction polygons, sidewalks, kerb lines,
pedestrian areas, parking, paved squares (GS classes), rail beds, water shores, tunnel-portal
holes — as **breaklines with decided heights**, plus the heightfield for the free ground. The
game's C++ mesher builds per 256 m chunk a **constrained Delaunay triangulation** (CDT) of
the breakline vertices and the heightfield samples outside the outlines; vertices inside
surfaced polygons get their height from the decided profiles, outside from the heightfield,
with transition zones (embankments) that the importer also decides as breaklines. Material
per triangle from the polygon class (asphalt, paving, gravel, grass…) and, for unsurfaced
ground, from GS's 2 m surface-class raster.

- **Collision:** the same triangles. Practical form: Jolt heightfield **with holes** under
  surfaced polygons + a trimesh of the surfaced part sharing the exact boundary vertices — or
  one MeshShape per chunk if that measures fast enough.
- **Determinism:** CDT is deterministic for a fixed input order with exact orientation
  predicates (Shewchuk's predicates, public domain). The importer emits breaklines in a
  canonical order; the mesher gets a version bump (`min_mesher`), no FMA in that path
  (ADR 0012). Candidate library: `artem-ogre/CDT` (header-only C++, MPL-2.0, compatible with
  GPL-3.0) — licence and robustness to be checked in the pilot.
- **Cost (estimate, to be measured in a pilot):** LOD 0 per tile ≈ 117 k grid points (4.8 m)
  + an estimated 30–60 k breakline vertices in dense tiles → ~150–170 k points; CDT libraries do roughly
  0.5–1 M points/s per thread, so ~0.2–0.3 s per tile spread over ~49 chunk jobs (7 × 7 chunks) on worker
  threads (today: 15–30 ms meshing + 60 ms `ArrayMesh` per tile). Acceptable for streaming,
  must be measured on the UHD 630 before committing.
- **LOD and seams:** far LODs simplify the CDT with breaklines kept as long as they are larger
  than the LOD step (road outlines survive at LOD 1, kerbs do not), so roads stay visible at
  distance. Chunk and tile edges are breaklines too, with split points computed once in WGS84
  (as routes are today), so neighbours meet exactly; skirts stay as a fallback.
- **Bridges / tunnels / rail:** decks and tubes are **not** part of the ground (STRUCTURES owns
  them, the ground under a deck stays natural, `contract/structures`); tunnel-portal holes
  become hole polygons of the CDT; rail beds become surfaced corridors with the rail profile
  (RAIL); tram tracks stay inlays in the road. Only layer-0, non-bridge, non-tunnel surfaces
  enter the ground surface, so the arrangement stays planar.
- **Exceptions:** embankments and cuttings = transition breaklines (decided by the importer
  with slope limits); **retaining walls** (OSM `barrier=retaining_wall`, or where the slope
  limit cannot be met) = a breakline with two heights (a vertical face); **underpasses** = the
  lower road is ground, the upper one a structure; **`building_passage`** = ground surface
  through the footprint, the building gets an opening.
- **Importer decides / game meshes:** kept. The importer decides every outline, every height on
  it, every class and every exception; the game only triangulates and textures. The tile
  shrinks further: road/sidewalk triangles leave `meshes.glb` (this *is* ADR 0012 migration
  step "roads": centrelines, cross-sections and junction polygons — option b extends it to all
  surfaced ground).
- **Pros:** terrain cannot poke through by construction; exact edges; one material system for
  roads, squares, verges; collision equals what is drawn; far LODs can keep roads.
- **Cons:** a new part and a new mesher (CDT + LOD simplification + holes in collision);
  mesher cost higher than today; topology bugs (self-intersecting OSM outlines, overlapping
  areas) must be cleaned in the importer; every running tile-part pair is touched once.
- **Effort:** large (format + C++ mesher + collision + tests + importer arrangement cleanup).
  **Format impact:** a new optional part (e.g. `ground.bin`, part_version 1) per
  `contract/tile-parts`; road/sidewalk meshes leave `meshes.glb` when it lands.

### c) Locally refined heightfield (e.g. 0.5 m under roads) with surfaces as decals / texture layers

- **Pros:** one surface type; heightfield collision and LOD as today; simple seams.
- **Cons:** a heightfield cannot make vertical steps: kerbs (12 cm), retaining walls and sharp
  road edges need extra meshes anyway; diagonal road edges become a 0.5 m staircase unless the
  edge is a decal; markings need ~5 cm texel decals; ~10× the samples under roads (linz38:
  ~1.8 M → ~18 M samples, ~36 MB raw); nested-grid LOD and seams are their own project.
- **Effort:** large, with a worse result at road edges than (b). **Format impact:** a new
  refined-height part.

## Decision

**Option (b): one constrained ground surface. The road profile solve from (a) items 1, 2 and 5
is its first stage, because the breaklines need decided, smooth heights. Options (a) items
3, 4 and 6 (crossfall as a heightfield tweak, ground at −3 cm, skirts, embankments in the heightfield, far-LOD clamping) are
not built: the constrained surface replaces them. (c) is rejected.**
(Maintainer, 2026-12-04: "go for the unified surface directly, no throwaway work".)

The game's rule stays as ADR 0012 amended ADR 0006: the importer decides every outline,
every height on it, every surface class and every exception; the game only triangulates,
textures and builds collision, deterministically and versioned.

### Stage 1 — road profiles (importer, now, no format change)

Ships on its own and is the height source of every later breakline:

- **Hierarchical profile solve** per connected road network: least squares with a data term
  (robust DEM height across the road width) and a smoothness term (second differences along
  each way), support points every 2–5 m with C1 interpolation instead of 10 m linear.
- **Priority at junctions:** the major road (bus route, then `highway` rank, then lanes) keeps
  its own smooth profile through the junction; minor arms meet it within their grade-change
  limit. No more equal-weight averaging at a node.
- **One junction plane** (or bilinear patch) per junction polygon, fitted to the major road;
  ribbons, caps, kerbs, sidewalks and paint take exactly these heights at their cut lines.
- **Grade-change limits** per road class (e.g. ≤ 2 % per 5 m from primary down to residential,
  looser on service/track), soft against the DEM where the terrain really demands more.
- **`building_passage` ways meshed** at ground level (no hole in the road; the building keeps
  its walls until the building mesher adds an opening).

**Acceptance (probes in `tools/prototypes/unified_ground/`, line 38, both directions):** no
grade change > 4 % per 5 m and ≤ 5 events > 2 % per 5 m; no 1 m step > 3 cm on the bus lane;
no route metre without a road surface. Expected height change near junctions up to ~0.3 m
(p99 ~0.1 m, from the offline low-pass check).

### Stage 2 — constrained ground pilot on ONE tile (after the running tile-part work merges)

Starts once water, rail, structures, objects, winter ground and ground surface are merged
(planned from 2026-12-05). Pilot tile: the **Rudolfstraße tile** (line 38 start: junctions,
sidewalks and slope).

- **Breaklines** (importer): outlines of carriageways, junction polygons, sidewalks, kerb lines,
  pedestrian areas, parking and paved areas (the GS classes) with stage-1 heights; **water
  shores** (water surface + bed from `water.bin`'s rules); **rail beds** (formation corridor
  from RAIL's track profile); **tunnel portals** (as holes, from STRUCTURES); **bridge
  abutments** (ground meets the abutment, from STRUCTURES); embankment/cutting transition lines
  with slope limits; retaining walls (OSM `barrier=retaining_wall`, or where the slope limit
  cannot be met) as two-height breaklines (a vertical face). Only layer-0, non-bridge,
  non-tunnel surfaces enter the ground, so the arrangement stays planar; decks and tubes stay
  with STRUCTURES.
- **New optional part** (working name `ground.bin`, `part_version` 1), **owned by the game
  side** like the other parts, following `contract/tile-parts`: declared in the manifest
  `parts`, no `format_version` bump by the pair; the contract is written in project memory
  (`contract/ground-mesh`) before code. It carries breakline vertices (cm-quantised, canonical
  order), segments, polygon classes, holes and two-height edges; the heightfield stays the
  source for the free ground.
- **C++ mesher in the game** (`src/terrain/`, pure C++, unit-tested like `terrain_mesher`): a
  constrained Delaunay triangulation per 256 m chunk of the breakline vertices plus the
  heightfield samples outside the surfaced polygons; chunk and tile edges are breaklines with
  split points computed once in WGS84. Deterministic: fixed input order, exact orientation
  predicates (Shewchuk, public domain), no FMA in the path, `min_mesher` bump. Candidate
  library `artem-ogre/CDT` (header-only, MPL-2.0, GPL-3.0-compatible) — licence and robustness
  checked in the pilot. Material per triangle from its polygon class; unsurfaced ground from
  GS's 2 m surface raster and the ground-cover raster as today.
- **Collision = the same triangles** (Jolt mesh per chunk near the bus, like road collision
  today; the pilot measures whether heightfield-with-holes + mesh is needed for speed).
- **Fallback:** a tile without the part (or a game that does not know its `part_version`) uses
  today's heightfield terrain + `meshes.glb` roads unchanged.
- **Pilot measurements:** mesh + collision build time per tile and per chunk on the UHD 630
  (estimate: ~117 k LOD-0 grid points + an estimated 30–60 k breakline vertices per dense tile,
  ~0.2–0.3 s per tile on worker threads vs. ~90 ms today), GPU frame time, tile size, and the
  probes. **Acceptance:** terrain above a surfaced polygon at LOD 0 and LOD 1: 0 samples by
  construction (the probes must show it); surface edges meet the ground (edge gap 0 except at
  kerbs and retaining walls, which have faces); the stage-1 route criteria still hold; load-time
  and frame-time budgets agreed with the coordinator after the measurement.

### Stage 3 — roll out (if the pilot convinces)

All tiles get the part; road/sidewalk/junction triangles leave `meshes.glb` (this merges with
ADR 0012's "roads" migration step: centrelines, cross-sections, junction polygons, lane graph).
Far LODs simplify the constrained mesh with breaklines kept down to the LOD step, so roads stay
visible at distance. Then **retire**: the carve-below-road (terrain set 0.25 m under roads), the
floating ribbon edges, and the skirts along chunk and tile edges that are shared breaklines
(neighbours meet exactly there). Skirts between chunks of *different* LODs stay until the LOD
transitions are crack-free (e.g. by stitching the coarser border to the finer one).
`ROAD_LIFT` is dropped when roads are part of the ground.

### Impact on running work

- **WATER (0.8), RAIL, STRUCTURES, OBJECTS, WINTER GROUND:** unaffected by stage 1 except that
  road heights near junctions change (≤ ~0.3 m) — objects and lamps are placed after the carve,
  so they follow; their carve order (roads → water → rail → structures) stays. In stage 2 their
  geometry becomes breaklines of the ground part; their own parts keep their data.
- **GROUND SURFACE (GS / GS-game, `contract/ground`, `surface.bin`):** stays the class source
  for unsurfaced ground. For stage 2, GS should keep the OSM polygons (ids, classes) its raster
  comes from, so paved areas can become crisp breaklines instead of 2 m cells.
- **Terrain holes (TH):** its LOD-gap fix ships now; the constrained surface makes it
  unnecessary for surfaced areas after stage 3.

## Consequences

- Stage 1 changes road heights near junctions: the linz38 region is rebuilt; screenshots and
  `route_drive_test.sh` are rechecked.
- The probes are the yardstick for ground quality; a later CI check can run them on the
  fixture region.
- Stage 2/3 add a tile part, a mesher version and mesh collision for the ground; collision must
  get its own determinism test (bit-identical between clients of one game version).
- Pedestrian areas, squares and building passages finally get a surface.
- Until stage 3, the known artefacts (25 cm floating edges, far-LOD terrain over roads outside
  TH's fix) remain on purpose — no interim heightfield work.

## Decisions (maintainer, 2026-12-04)

1. Target: the unified constrained ground surface (option b), no interim heightfield fixes.
2. Stage 1 now: hierarchical road profile solve, junction plane, grade-change limits,
   `building_passage` meshed — importer only, no format change.
3. Stage 2 from 2026-12-05 (after the running tile-part work merges): pilot on the Rudolfstraße
   tile; new optional game-owned part; C++ mesher; same mesh for collision; heightfield fallback.
4. Stage 3: roll out if the pilot convinces; retire carve-below-road, floating edges and the
   skirts that shared breaklines make unnecessary.

## Open questions

1. Exact grade-change limits per road class and how soft they are against the DEM (stage 1).
2. Collision form for the pilot: mesh per chunk vs. heightfield with holes + mesh (measured).
3. Load-time and frame-time budget for the constrained mesher (set after the pilot).
