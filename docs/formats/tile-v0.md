# Tile format v0 (`format_version` "0.9")

> **Status: experimental.** v0 exists to get the first Linz map into the game. Breaking
> changes are allowed until the MVP; every change bumps `format_version`.

Since 0.7 the map comes in **regions**: a set of tiles of the global Web-Mercator grid (ADR 0012,
base zoom 14 ≈ 1.6 km), each tile in its own East-North-Up frame, listed in one `manifest.json`.
The per-tile parts (`terrain.bin`, `groundcover.bin`, `lamps.bin`, `trees.bin`, `meshes.glb`) keep
their 0.4 encodings (described further down); what changed is how they are packaged, the frame and
which keys `tile.json` has. A 0.4 tile directory still loads for one release (as a one-tile region).

Since 0.8 a tile may have **water** (optional part `water.bin`, [below](#water-since-08)); a 0.7
region (no water) still loads.

Since 0.9 every tile carries the route pieces and stops of **every** bus, trolleybus and tram
relation with a way in it (ADR 0019 §4.8, [below](#per-tile-routes-since-09)), so tiles can be built
and delivered one by one through the tile index (ADR 0019 §1.2); games before 0.2.0 refuse 0.9
(`min_game` "0.2.0" in the index).

## Regions (since 0.7)

A region is a directory (e.g. `~/OmniaBus/data/tiles/linz38/`):

```
linz38/manifest.json
linz38/<z>/<x>/<y>/<part>.zst      <part> in tile.json, terrain.bin, groundcover.bin, meshes.glb,
                                    lamps.bin, trees.bin, water.bin (0.8)
```

The game finds regions as subdirectories with a `manifest.json` of `~/OmniaBus/data/tiles`,
`user://tiles` or `OMNIABUS_TILE` (format 0.4 directories with a `tile.json` are found the same way).
It derives each part's path from the tile id and the part name; the CDN/download cache of ADR
0016 stores the same files content-addressed and is not described here.

Every part is **one zstd frame** (RFC 8878, the importer writes level 19 with the content size in the
header). `sha256` lives **only in the manifest** and covers the `.zst` file as stored; the game checks
it before decompressing, then checks that the frame yields exactly `raw_size` bytes.
`terrain.bin.zst` decompresses to the raw int16 residuals of the 0.4 encoding (encoding name
`int16-le-pred2d`: the zstd frame is the part file itself now, not inside it).

### `manifest.json`

```jsonc
{
  "format": "omniabus-tile-manifest", "format_version": "0.7",
  "id": "linz38", "name": "Linz",                      // name: region shown in the place search
  "importer": { "name": "omniabus-importer", "version": "…" },
  "grid": { "scheme": "web-mercator-xyz", "z": 14 },
  "frame": "enu-v1",
  "sources": [ … ], "attribution": [ "…" ],             // attribution must be shown (ODbL, CC BY)
  "spawn": { "tile": "14/8841/5671", "position": [x, y, z], "heading_deg": 102.7 },  // in that tile's frame
  "lines": [ { "osm_relation": 32260, "ref": "38", "name": "Bus 38: Rudolfstraße => Jäger im Tal",
               "stops": [ 123, 456, … ],                // stop OSM ids in travel order
               "tiles": [ "14/8841/5671", "14/8841/5672", … ] } ],  // tile of route piece 0, 1, …
  "tiles": {
    "14/8841/5671": {
      "format_version": "0.7", "min_mesher": 1,
      "origin": { "lon": 14.2932, "lat": 48.3214 }, "bounds_lonlat": [ w, s, e, n ],
      "dem_covered_fraction": 1.0,
      "parts": {
        "tile.json":   { "file": "tile.json.zst", "sha256": "…", "size": 3196, "raw_size": 3184 },
        "terrain.bin": { … }, "groundcover.bin": { … }, "meshes.glb": { … },
        "lamps.bin": { … }, "trees.bin": { … } } } }
}
```

- Tile ids are `"z/x/y"`. `tile.json`, `terrain.bin`, `groundcover.bin` and `meshes.glb` are required,
  `lamps.bin`, `trees.bin` and `water.bin` (0.8) optional. The manifest's `format_version` and every
  tile's (and its `tile.json`'s) are the same. Each part needs `sha256` (lowercase hex) and `raw_size`;
  `file` is optional and, if present, must be `"<part>.zst"`. The game refuses parts whose
  `raw_size` exceeds its limit: tile.json, groundcover.bin, lamps.bin 16 MiB; terrain.bin, water.bin,
  rail.bin 32 MiB; trees.bin 64 MiB; meshes.glb 256 MiB.
- Feature parts added after 0.7 (`water.bin`, `rail.bin` — tracks, crossings, overhead wires, `docs/formats/rail-v1.md` —, …) carry a `part_version` (integer ≥ 1, missing = 1) in
  their parts entry. A game that reads an older version of that part skips it with a warning (the
  tile still loads); parts it does not know at all are ignored.
- At most 1024 tiles per region (the game loads a region as a whole until tiles stream, ADR 0017).
- `min_mesher`: version of the game's terrain mesher the tile needs; the game (mesher 1) refuses
  tiles that need a newer one.
- The game refuses the whole region on any broken entry, a missing or damaged part, a route piece
  in a tile the region lacks, or a stop id no tile lists.

### `tile.json` (0.7)

As in 0.4 (below) with these differences:

- `"format_version": "0.7"`, `"id"` = the manifest key (`"14/8841/5671"`), `"frame": "enu-v1"`.
- `origin`: `{ "lon", "lat", "h": 0, "ecef": [X, Y, Z] }` — no `orthometric_height`.
- `corners`: `[[x, z] NW, NE, SE, SW]`, the four geodetic tile corners in the tile frame. The game
  refuses `bounds` and `corners` farther than 50 km from the origin, inverted `bounds` and corner
  quads narrower than 1 m.
- `terrain`: `encoding: "int16-le-pred2d"`, `width` = `depth` = 1025, `spacing` per tile so the grid
  covers the tile's bounding box plus at least one sample of overlap, `min_x` = `min_z` =
  `-512 * spacing` (grid centred on the origin); no `file`/`sha256` (those are in the manifest).
  The overlap holds the real heights there, so neighbours agree on their shared edge (~1 cm).
- `groundcover`, `lamps`, `trees`: as 0.4 without `file`/`sha256`.
- `stops`: only the stops the tile owns; an `osm_id` is unique within the region.
- `routes`: route **pieces** `{ osm_relation, ref, name, piece, points, lane_offsets }` in the tile
  frame. Line `k`'s piece `i` is the entry with its `osm_relation` and `piece == i` in tile
  `lines[k].tiles[i]`; the last point of piece `i` is the first point of piece `i + 1` (the same WGS84
  vertex). No `stops` indices (the line lists them) and no `spawn` (the manifest has it).

### Optional part `structures.bin`: bridges and tunnels (part_version 1)

Added after 0.7 as an optional part (no `format_version` change of its own; the manifest entry
carries `"part_version": 1`; a newer version is skipped with a warning (the tile still loads); `raw_size` is limited to
32 MiB). A tile with the part has a header in `tile.json`:
`"structures": { "encoding": "omniabus-structures-v1", "decks": D, "tunnels": T, "holes": H }`
(counts must match the part; a part without header, or a header without part, is an error).

The road or rail **surface** on a bridge or in a tunnel stays where it is (roads in `meshes.glb`
at their real level, tracks from the rail part); `structures.bin` carries the structure around
it. Little-endian, packed, tile frame:

| Record | Layout |
|--------|--------|
| header (20 B) | `char[4] "OBST"`, `u32` version = 1, `u32` deck count, `u32` tunnel count, `u32` hole count |
| deck (32 B) | `u8` structure (0 beam, 1 arch, 2 truss, 3 suspension, 4 cable-stayed, 5 tied arch), `u8` material (0 concrete, 1 steel, 2 stone, 3 brick, 4 wood), `u8` carries (0 road, 1 rail, 2 path, 3 mixed), `u8` flags (1 START_OPEN, 2 END_OPEN, 4 NO_DECK_TOP), `u8` parapet left, `u8` parapet right (0 none, 1 steel railing, 2 concrete, 3 stone, 4 noise wall, 5 wooden railing; left/right of the point order), `u8` osm_type (1 way, 2 relation), `u8` 0, `u32` point count (≥ 2), `u64` osm_id, `f32` parapet height left, `f32` right (0 = default per type), `f32` super height (truss height) |
| deck point (24 B) | `f32` x, y, z (centreline; y = road surface, or rail formation level = track − 0.65 m), `f32` width left, `f32` width right (centreline to the outer deck edge, 0 < w ≤ 100), `f32` depth (top to soffit, 0.2–30; arches: the arch profile) — points ≤ 2 m apart (5 m on arches) |
| supports | `u32` count, then per support (32 B): `u8` kind (0 round column, 1 wall pier, 2 abutment, 3 pylon), `u8` material, `u16` 0, `f32` x, y_top (deck underside), z, y_bottom (foot, below ground), heading (rad about +y, long axis), length, width |
| tunnel (28 B) | `u8` shape (0 box, 1 arched, 2 pipe), `u8` carries (as decks, plus 4 water = culvert), `u8` flags (1 START_OPEN, 2 END_OPEN, 4 UNLIT, 8 GALLERY), `u8` osm_type, `u32` point count (≥ 2), `u64` osm_id, `f32` clear width (3–60; culverts 0.3–60), `f32` clear height (2.5–15; culverts ≥ 0.3), `u32` 0 |
| tunnel point (12 B) | `f32` x, y, z: road surface / rail formation / culvert bed on the centreline, ≤ 10 m apart |
| hole | `u32` vertex count (≥ 3), then x, z (`f32`) per vertex |

- **Seams:** decks and tunnels are cut at the tile edge; the cut point lies on the original
  centreline and appears in both tiles, whose pieces get START_OPEN/END_OPEN there (no end face,
  abutment or portal). Supports belong to the tile that owns their position.
- **Portals** are drawn at every tunnel end that is not open; the importer carves the approach
  cutting down to the road. **Holes** cut the terrain open where it would close the portal:
  every tile lists the holes that overlap its own heightfield (duplicates across neighbours
  are intended). The game drops terrain triangles whose centroid lies in a hole (LOD 0 and 1)
  and every collision triangle touching a sample in or within one sample of a hole.
- Limits (the game refuses the tile above them): ≤ 65535 decks and tunnels each, ≤ 1024 holes;
  ≤ 16384 points per deck or tunnel and ≤ 1 M deck points, tunnel points and supports in total;
  ≤ 1024 supports per deck; ≤ 4096 vertices per hole and ≤ 65536 hole vertices in total;
  enum values and flags as listed (pipes only for culverts; culverts may also be box or arched); coordinates within 50 km of the
  origin and ±10 km in height; no trailing bytes. Meshing stops at 4 M triangles per tile.

### Frame `enu-v1` and ownership

- Each tile has a true East-North-Up frame (via ECEF) at the geodetic point of its Mercator tile
  centre, ellipsoidal height 0; Godot axes `x = east`, `y = up`, `z = -north`, metres. All heights
  are ellipsoidal (geoid applied, ADR 0007), so `y` includes the curvature drop away from the origin.
- Ownership is decided once per region on half-open geodetic tile bounds: terrain triangles by
  centroid, buildings by footprint centroid, trees, lamps and stops by position. Nothing appears twice.

### Regions in the game (not part of the format)

- The scene frame is the frame of one **anchor** tile: the tile of the chosen start place, else of
  the region's spawn. Every other tile is a child node `Tile_<z>_<x>_<y>` placed by the exact rigid
  transform between the two ECEF frames (computed in doubles, `world/geo.gd`).
- Terrain is meshed per tile and clipped to the `corners` quad (the edges lean a few mm with the
  ellipsoid normal, so the clip follows the tile's own frame); skirts hide the remaining cracks.
  Collision is one square 1025² heightfield per tile (~80 ms to build; the non-square 0.4 grid took
  ~3.8 s in Jolt). Road and building collision is built at load only for tiles within
  `collision_reach` (600 m) of the bus, for the others when the bus comes that close (≤ 3 ms per
  physics frame). Ground masks render one tile at a time, nearest to the bus first
  (`ground_masks_done` when all are there). Street-light glow on a tile's terrain also uses the
  lamps of its neighbours.
- Routes are stitched from their pieces in the scene frame (the duplicate joint point is dropped).
- Start places are `{tile_dir, tile, position, heading}` in the frame of the stop's tile. A route in
  both a 0.4 tile and a 0.7 region (same relation and stop) is listed once, from the newer format.

## Water (since 0.8)

Optional part `water.bin` (`part_version` 1) with water areas (lakes, rivers, ponds, …) and
waterways as lines. `tile.json` then has `"water": { "encoding": "omniabus-water-v1", "areas": N,
"lines": M }` with the counts of the part; tiles without water have neither.

Binary, little-endian, packed (no padding), all coordinates in the tile frame, `y` = the **water
surface** (ellipsoidal height) at that vertex — rivers fall downstream vertex by vertex, lakes are
level:

```
header   16 B   char[4] "OBWT", u32 version = 1, u32 area_count, u32 line_count
area     16 B   u8 kind, u8 flags, u8 osm_type, u8 0, u32 ring_count (>= 1), u64 osm_id
                then ring_count rings: u32 n (>= 3), n x f32 (x, y, z)
line     20 B   u8 kind, u8 flags, u8 osm_type, u8 0, u32 point_count (>= 2), u64 osm_id, f32 width
                then point_count x f32 (x, y, z)
```

- Areas: ring 0 is the outline, further rings are islands; any orientation, no repeated closing
  vertex. `kind` 0 lake (also reservoirs, harbours, oxbows), 1 pond (may freeze in winter; also any
  standing water < 0.5 ha), 2 river, 3 canal, 4 sea (from coastline water polygons, `osm_type` 0).
  Areas never overlap (the importer de-overlaps them); one OSM area may yield several areas.
- Lines: in **flow direction**; `kind` 0 river, 1 stream, 2 canal, 3 ditch/drain; `width` in metres
  (0 < width ≤ 500, from OSM `width` or a default per kind). Points at most 10 m apart. Culverts and
  underground waterways are left out.
- `flags`: bit 0 intermittent; bit 1 (lines) **in area**: the line runs inside a water area — it is
  not drawn, it only gives the area its flow direction. Lines are split where they enter an area.
- `osm_type` 1 way, 2 relation, 0 none.
- Seams: areas are clipped to the tile's ownership area along its geodetic boundary (densified with
  32 points per edge), with the same vertices on both sides; lines are cut at the tile edge on one
  of their segments, the cut point is in both tiles.
- The importer carves the terrain below areas and along lines, so the surface is above the ground
  (no terrain pokes through; the carved ground is what wheels touch — water has no collision).
- Limits (the game refuses the tile above them): 8192 vertices per area (all its rings; split
  bigger areas — triangulation cost grows about quadratically), 65 536 area vertices and 262 144
  line points per tile, line points at most 50 m apart, 1024 rings per area and 4096 per tile, coordinates finite
  and within 50 km of the origin, heights within ±10 km.

### Water in the game (not part of the format)

The C++ `WaterBuilder` (`src/water/`) triangulates the areas (earcut), refines flowing ones to
32 m edges (flow resolution; never on the tile edge, so neighbours keep the same vertices; at most
65 536 extra vertices per area), puts the triangles into 256 m chunks `water_<row>_<col>` and gives
every vertex the flow velocity of the nearest in-area line (river 1.2 m/s, canal 0.3 m/s; standing
water 0). Waterways outside areas become strips `stream_<row>_<col>` (densified to 2 m, square
ends, lifted onto the finest terrain mesh, visible as far as that mesh). Shaders:
`shaders/water*.gdshader`.

## Optional parts with their own version (on top of 0.7)

Extensions arrive as **new optional parts** without a `format_version` bump: the manifest's part
entry carries a `"part_version"` (integer), a tile without the part is valid, and the game ignores
parts it does not know (it logs each unknown part name once). A part with a `part_version` above
the one the game reads is skipped the same way (one warning); the region still loads.

### `objects.bin` (encoding `omniabus-objects-v1`, `part_version` 1)

Generic placed objects of ADR 0014 §2: traffic lights, signs, stop poles, shelters, street
furniture — one record type for every kind, the look decided by the game (class registry +
regional style), not by the tile. Limit `raw_size` ≤ 64 MiB. `tile.json` then has
`"objects": { "encoding": "omniabus-objects-v1", "count": N, "controllers": M }` (must match the
part) and, in every tile, `"region_keys": ["at", "at.ooe", "at.ooe.linz"]` (country, state, city;
most general first) for the style lookup.

Layout (little-endian, packed, column-wise):

| Section | Content |
|---------|---------|
| header, 32 B | `char[4] "OBOB"`, `u32 version = 1`, `u32 count N`, `u32 string_count S`, `u32 strings_bytes`, `u32 params_bytes`, `u32 controllers_bytes`, `u32 reserved = 0` |
| strings | S × {`u16 len` (≤ 1024), UTF-8 bytes}: class names, param keys, string values |
| `class` | N × `u16` string index (dotted class name) |
| `x`, `y`, `z` | N × `i32` each, centimetres in the tile frame; `y` = height of the object's **foot** (the surface it stands on) |
| `heading` | N × `i16`, 1/10 000 rad about +y, counter-clockwise seen from above, 0 = the object's **front** faces −z (north), in (−π, π]. Signs and signal heads face the traffic they apply to; stop poles, shelters and benches face the road |
| `scale` | N × `u16`, 1/1000 (0 is read as 1.0) |
| `params` | N × `u32` byte offset into the params blob, `0xFFFFFFFF` = none |
| params blob | at an offset: `u8 n`, then n × {`u16` key (string index), `u8` type, value}: type 1 `f32`, 2 `i32`, 3 string (`u16` string index), 4 instance link (`u32` record index in this tile), 5 `i64`. Records may share an entry. Links are params. |
| controllers | UTF-8 JSON array of signal controllers (interim home until ADR 0014's `network` part) |

A controller: `{"id": "c12", "kind": "junction" | "crossing", "position": [x, y, z],
"groups": {"g1": {"kind": "vehicle" | "pedestrian", "heading": rad}, …}, "offset_s"?,
"programs"?, "schedule"?}`. A group's `heading` is the travel direction of the traffic approaching
on that arm (pedestrian groups: of the arm whose carriageway they cross). `programs` and
`schedule` have the shape of ADR 0014 §3 (`phases` of `{green: [groups], duration_s}`, a program
with `flashing_amber`, schedule entries `{from: "HH:MM", program}`); without a `day` program the
game derives one. Traffic lights link to their group with the string param
`signal_group = "<controller id>.<group id>"`.

The game refuses the whole part (the tile still loads, without objects) on a wrong magic, version
or size, N > 200 000, S > 65 535, `params_bytes` > 32 MiB, `controllers_bytes` > 4 MiB,
> 10 000 controllers, > 32 groups each or > 4 000 in total, controller/group ids containing `.` or
`:`, > 8 programs, > 64 phases, phase durations outside 0–3600 s, > 48 schedule entries, positions
beyond 50 km / ±10 km, an index out of range, overlapping params entries, an unknown param type
or a malformed controller. `scale` sizes free-standing furniture only; signs, poles, lights and
shelters keep their standard sizes (from their params). Unknown classes, params and links are ignored.

Classes (registry v1, built into the game until the `world` repo exists; an unknown class
resolves by dropping its last name segment):

| Class | Params (type, default) |
|-------|-------------------------|
| `traffic_light.vehicle.3aspect` | `height` f32 3.0 (bottom of the head), `mounting` str `pole` / `mast_arm`, `arm_length` f32 4.0, `signal_group` str. With `mast_arm` the pole stands at `pos` and the head hangs at `pos + arm_length · (cos h, 0, −sin h)` (over the carriageway) |
| `traffic_light.pedestrian` | `height` f32 2.2, `signal_group` str |
| `sign.<category>.<name>` | `value` i32 (number on the sign), `stack` i32 0 (0 = topmost of the signs at one position, which share a pole), `height` f32 2.2 (bottom of the lowest plate), `panel` str (additional panel below), `code` str (e.g. `AT:52a.10a`), `name` str (`city_limit`, `city_limit_end`, `street_name`). Categories `priority`, `prohibition`, `mandatory`, `info`, `warning`; names as in the game's `world/objects/object_styles.gd` |
| `bus_stop.pole`, `bus_stop.pole.linz_ag` | `name` str, `lines` str (`"12;33;38"`), `mode` str, `stop` i64 (OSM id of a stop in this tile's `stops`), `stops` str (`"id;id"`: every stop of `stops` the pole serves when several lines share it; the game draws no fallback pole for any of them), `timetable`, `bay`, `tactile_paving` i32, `departures_board`, `kerb` str |
| `bus_stop.shelter` | `length` f32 3.0, `depth` f32 1.4 |
| `bench` (`length` f32 1.8), `waste_basket`, `bollard`, `post_box`, `bicycle_parking` (`capacity` i32) | |

`tests/fixtures/make_objects.py` is the reference writer.

## Parts (encodings since 0.4)

In a 0.4 tile directory the parts are plain files listed in `tile.json`:

A tile is a directory:

| File | Content |
|------|---------|
| `tile.json` | Metadata (below). UTF-8 JSON. |
| `terrain.bin` | Height grid (below), int16, 2-D predicted, zstd. Feeds collision and the game's terrain mesher. |
| `groundcover.bin` | Ground-cover class per 4 m point sample, `uint8`, raw (below). |
| `lamps.bin` | Street lamps, little-endian float32 records of 13: head `x, y, z`, `heading` (rad about +y; the arm/cable direction), `kind` (0 mast, 1 cable-suspended over the road), anchor A `x, y, z, is_pole`, anchor B `x, y, z, is_pole`. Masts: anchor A is the foot of the pole. Suspended lamps: anchors are where the cable is fixed (house wall, or a pole if `is_pole`). |
| `trees.bin` | Trees, little-endian float32 records `x, y, z, height, kind` (kind 0 broadleaf, 1 conifer), tile frame. From OSM single trees, tree rows and woods (deterministic fill seeded by OSM id). |
| `meshes.glb` | glTF 2.0 binary with render meshes, each a node translated to its chunk centre (256 m chunks): per chunk `roads_<i>_<j>` (carriageways), `sidewalks_…` (attached sidewalks, footways, paths), `kerbs_…` (kerb faces), `markings_…` (lane lines), `buildings_…` (walls and roofs with per-face vertex colours, unshared vertices = flat normals; **TEXCOORD_0 carries facade data**: `u = storeys * 1000 + (ground height + 500)`, `v = eave height`, used to lay out one window row per OSM storey from the ground floor up; a face whose eave lies below its ground height (`v` < ground) is a plain wall without windows or cornice, e.g. the side walls of a building passage; **vertex colour alpha 0** marks road-facing walls of buildings with a shop/restaurant — shop fronts on the ground floor). Road meshes carry **baked street-light illumination in the vertex colour alpha** (0..1). **No terrain meshes** (since 0.4). Coordinates are tile-frame Godot coordinates. The game assigns materials and visibility ranges by name prefix and builds collision for `roads*`, `sidewalks*`, `kerbs*` and `buildings*`. |

Every part is listed in `tile.json` with its `file` (a plain file name in the tile directory) and
`sha256` (lowercase hex of the file as stored). The game verifies every part before using it
and refuses the tile on a missing part, a missing or wrong `sha256`, or a file name with a path.
`terrain`, `groundcover` and `meshes` are required; `lamps` and `trees` are optional. The meshes part
(GLB, or a text glTF as in the test fixture) must not refer to external files: every buffer and
image `uri` is a `data:` URI (a GLB's own BIN chunk has none), so the part's `sha256` covers
everything it loads.

### `terrain.bin` (encoding `int16-le-pred2d-zstd`)

- Grid: `depth` rows × `width` columns, `spacing` metres apart, sample `(r, c)` at
  `x = min_x + c * spacing`, `z = min_z + r * spacing`. Row 0 is the northern edge (smallest z).
- Heights: `h = offset + q * step` metres relative to the tile base height, `q` an int16.
  The importer picks `step` 0.01 m if the tile's height range fits int16, else 0.02 m (larger
  ranges are an import error), and `offset` = mid-height snapped to a multiple of `step`. It
  quantises its own heights the same way before placing roads, buildings, lamps, trees and stops,
  so they sit exactly on the decoded raster. No nodata: the importer fills gaps.
- 2-D predictor: stored residual `res[r][c] = q[r][c] - (W + N - NW)` with `W = q[r][c-1]`,
  `N = q[r-1][c]`, `NW = q[r-1][c-1]` and missing neighbours = 0 (row 0: `W`; column 0: `N`;
  `[0][0]`: 0). All arithmetic is modulo 2^16 (16-bit wrap-around), so any int16 grid round-trips.
- The `width * depth` residuals (int16 little-endian, row-major) form **one standard zstd frame**
  (RFC 8878) — the whole file. Decoders must check that it yields exactly `width * depth * 2` bytes.

### `groundcover.bin` (encoding `uint8`)

- Point samples, row-major, row 0 north: `value[r][c]` = class at
  `x = min(min_x + c * spacing, bounds.max_x)`, `z = min(min_z + r * spacing, bounds.max_z)`,
  `spacing` 4 m; `width = ceil((max_x - min_x) / spacing) + 1`, `depth` likewise, so the last
  row/column lies exactly on the tile edge. `min_x/min_z` equal the terrain's (the game refuses a
raster that does not cover the terrain exactly this way).
- `palette`: class name per value; index 0 is `"default"` (no land-use area). Names are land-use
  classes (`forest`, `wood`, `scrub`, `meadow`, `grass`, `village_green`, `park`, `garden`,
  `orchard`, `farmland`, `farmyard`, `residential`, `commercial`, `retail`, `industrial`, `railway`,
  `cemetery`, `allotments`, `construction`, `parking`, `water`, `wetland`). The tile states the
  semantics, the game decides the look (`game/world/ground_cover.gd`); unknown names get the
  default look.

### `surface.bin` (optional, `part_version` 1, contract/ground)

Hard ground surfaces. Without it the free ground is grass (the look the ground-cover colours
give); a game that does not know the part ignores it. Declared in the manifest tile entry's `parts`
with `"part_version": 1` (a newer version than the game reads: the part is ignored, with a
warning). `tile.json` carries `"surface": { "encoding": "uint8", "spacing": 2.0, "min_x", "min_z",
"width", "depth", "palette": [...] }`.

- **Cells**, not point samples, row-major, row 0 north (= `min_z`): cell `(r, c)` covers
  `x ∈ [min_x + c·spacing, +spacing)`, `z ∈ [min_z + r·spacing, +spacing)` in the tile frame;
  `min_x/min_z` equal the terrain's, `width = ceil((bounds.max_x − min_x) / spacing)`, `depth`
  likewise (cells outside the corner quad are never drawn). `spacing` 1–8 m (2 m expected),
  at most 8192 cells per axis, `raw_size` ≤ 16 MiB; the file holds `width · depth` bytes.
- Value = index into `palette` (≤ 32 names; an index beyond the list = grass). Names: `grass`
  (index 0 by convention), `paved` (asphalt: car parks, yards, courts), `paving` (setts and
  paving stones: squares, pedestrian areas), `gravel`, `sand` (sand, bare soil, scree).
  Accepted aliases: `asphalt`, `concrete` → paved; `paving_stones`, `sett`, `cobblestone` →
  paving; `compacted`, `fine_gravel` → gravel; `dirt`, `soil`, `ground`, `earth` → sand.
  **Unknown names are grass.**
- The raster classifies only the free ground; roads, sidewalks and buildings are meshes on top.
  The game reads the cells as a filtered coverage texture (no blending between types near by;
  diagonal edges are smoothed by the coverage of the four nearest cells; far away the looks are
  averaged by coverage) and decides the look (`game/world/surface_map.gd`).

### `ground.bin` (optional, `part_version` 1, ADR 0018 stage 2: the constrained ground)

One ground surface per tile instead of terrain + road meshes on top (pilot: only the tiles the
importer's `--ground-tile` names carry it; design note and reference mesher in the importer's
`docs/ground.md`). A game that does not know the part, or a newer `part_version`, skips it and
draws the heightfield terrain and the `meshes.glb` roads as before. `raw_size` ≤ 64 MiB.
`tile.json` carries `"ground": {"encoding": "ground-v1", "classes": [...], "chunk": 256.0,
"faces": F, "vertices": V}` (the counts must match the part).

The importer decides a planar **arrangement** of faces covering the tile quad exactly once; every
face has a class: `road`, `sidewalk`, `path` (**decided**: every ring vertex carries its height),
`paved`, `paving`, `gravel`, `sand`, `rail`, `water`, `ground` (**terrain**: ring vertices shared
with a decided face are pinned to its height, the highest if several meet, the others follow the
heightfield) and `hole` (tunnel portals, not meshed). Faces never cross the lines x, z = k · chunk
of the tile frame; shared edges have identical vertices; coordinates and heights are millimetres.
Little-endian:

```
char[4]  "OBGD"
u32      version (1), V vertex count, F face count
i32[V][2]  x, z (tile frame, mm; sorted by (x, z))
F times: u8 class (index into tile.json ground.classes), u8 reserved, u16 R rings,
         u32[R] ring sizes, then per ring: u32[n] vertex indices (outer ring positive shoelace
         area in x/z, holes negative, each starting at its smallest index),
         i32[n] heights (mm, or -2^31 = follow the heightfield)
```

A reader refuses (skips) the part on a bad magic or version, a class ≥ the class count, a face
without rings, a ring with fewer than 3 vertices, an index ≥ V, a heightfield height on a decided
face, an outer ring without positive or a hole without negative x/z area, trailing bytes, a vertex
more than 16 m off the terrain grid or more than 8 M points to mesh (counted per face).

### The constrained ground in the game (not part of the format)

The C++ `GroundBuilder` (`src/ground/`) triangulates every face with a constrained Delaunay
triangulation (vendored `extern/CDT`, artem-ogre/CDT 2.1.0, MPL-2.0; built with exceptions caught
inside and without FMA contraction): decided faces from their ring vertices only (heights linear
inside); terrain faces plus the heightfield samples of the LOD step strictly inside (farther than
a tenth of the step from the rings), their ring edges split where they cross a grid line of the
step (bilinear heights there) unless the edge is shared with a decided face. LODs: every 3rd /
10th / 40th sample (4.8 / 16 / 64 m at 1.6 m). LOD 0 on flat ground: a sample off the 6th-sample
grid farther than 10 m from the face's rings is left out where it lies within 5 cm of that coarse
grid's bilinear height. LOD 1 meshes every face with **simplified outlines**: runs of ring edges
between the same two faces (chains between junction vertices) are simplified by Douglas-Peucker
(0.25 m across, 5 cm in decided height), the same way for both faces; tile edges, junctions and
changes between decided and heightfield heights keep their vertices, and a simplified chain that
would cross or touch another outline (exact test in millimetres) keeps all of its vertices. LOD 2
is a chunk's outline (tile edges, holes, chunk lines; simplified like LOD 1) filled with the
samples and heightfield heights only (roads are narrower than 64 m; beyond 1200 m they show only
in the ground-cover colours). Where two faces meet with different heights a vertical wall faces
the lower side (kerbs, `kerbs_ground_*`; LOD 0 only).

**Tile edges (stage 3).** An edge used by one face only lies on the tile quad. If both its ends
carry decided heights (the importer writes the same vertices and heights on both sides of a shared
edge), it is never split and keeps its vertices and heights at every LOD (LOD 2 included), so
neighbouring tiles meet exactly whatever LOD each shows; at LOD 0 on a quad side whose neighbour
tile has its own `ground.bin` (and `tile.json` `ground.shared_edges` marks that side as decided
with the tile beyond) it gets no skirt (coarser LODs drop the walls, so they keep one). A ring
edge counts as lying on a quad side within 0.5 m plus its lean at height (y · d / R: the corners are
at ellipsoidal height 0). Other tile-edge rings (heightfield ends, e.g. a pilot
region) are split like any terrain edge and get skirts (2 / 6 / 15 m). Chunk lines inside a tile
keep their skirts (neighbouring chunks may show different LODs).

Meshes per 256 m chunk: `terrain_<row>_<col>_lod<k>` (ground-cover colours, street-light glow at
LOD 0–1), `roads_ground_…` (road, paved), `sidewalks_ground_…` (sidewalk, path, paving),
`kerbs_ground_…`; row/col = floor(z or x / 256) of the tile frame. All kinds of a chunk switch LOD
at the same distance as the terrain. The tile's heightfield collision is not built, nor the
layer-0 `roads_*`, `sidewalks_*`, `kerbs_*` meshes of `meshes.glb` (drawn or collided) — the
`*_elevated_*` ones (bridges, tunnels) stay.

**Streaming (stage 3).** At load every chunk gets LOD 1 and 2; LOD 0 and the collision (the LOD 0
triangles of the chunk, walls included, skirts not, a `ConcavePolygonShape3D` per chunk in
`TerrainCollision`) are built on a worker thread only for chunks within reach of the camera (LOD 0
view distance + 150 m), the bus and the fly-mode ghost (250 m), and freed 200 m beyond that. Until
a chunk has its LOD 0, its LOD 1 is drawn from 0 m. A chunk is meshed the same whether alone or
with its whole tile. A tile's prepared part (decoded, outlines simplified) is kept only while it
has chunks near, else prepared again on demand. Water strips on a ground tile stay above both
diagonals of the LOD 0 sample grid plus 5 cm.

Crossing ring edges are not resolved: if a face or chunk outline fails to triangulate at load
(LOD 1/2, or LOD 0 near the start), the part is malformed or meshing aborts (out of memory), the
whole tile ignores `ground.bin` and keeps its heightfield terrain, collision and `meshes.glb`
roads; a chunk whose streamed LOD 0 fails keeps its LOD 1 from 0 m and collides with it.
`OMNIABUS_DEBUG_NO_GROUND=1` ignores the part (before/after comparisons).

### Bridges and tunnels in the game (not part of the format)

The C++ `StructureBuilder` (`src/structures/`) meshes every deck (slab on a narrower girder, or a
solid spandrel section for arches, stone, brick and timber), parapets, truss members, cable fans
from pylons (cable-stayed), arch ribs with hangers over each span (tied arch; suspension bridges
are drawn as beams for now), supports,
tunnel tubes (lining inside, shell outside; the shell is left out where the full `terrain.bin`
heights bury it, as the coarser ground LODs cut below its edges), portal facades (up to the terrain above them),
culvert headwalls and tunnel lamps, per 256 m chunk and material (`structures_<material>_…`,
small parts `structdetail_…` with a shorter view distance), plus collision (deck tops, parapets,
supports, tunnel walls, ceilings and portals). Covered areas (below decks, inside tunnels) go
into a cover map around the camera (`shaders/cover.gdshaderinc`): no wetness or snow there,
tunnels lose sky light and sun and are lit by their lamps; rain and snow particles stop at any
geometry above them (a collision heightfield follows the camera).

### Terrain in the game (not part of the format)

The C++ mesher (`src/terrain/`) builds the terrain from `terrain.bin` as the 0.3 importer did:
256 m chunks `terrain_<row>_<col>_lod<0-2>` at 4 / 16 / 64 m vertex spacing, each with a skirt
(2 / 6 / 15 m) against cracks between LODs, normals from the heightfield, the ground-cover colour
of the nearest sample in the vertex RGB and the street-light glow computed from the `lamps.bin`
heads (point lights with the cosine law, 30 m reach; LOD 0 and 1 only) in the vertex alpha.

## Coordinate frame of 0.4 (`frame: "flat-enu-v0"`)

- Origin: `origin.lon/lat` (WGS84) at the tile base height `origin.orthometric_height`.
- Axes follow ADR 0007's Godot mapping: `x = east`, `y = up`, `z = -north`, metres (SI).
- Horizontal positions are exact local East-North-Up metres. Vertical: orthometric height
  minus the base height. Earth curvature is ignored inside a tile (< 0.5 m within 2.5 km).
  A later version moves to ellipsoidal heights (geoid applied) as ADR 0007 requires.

## `tile.json` (0.4)

```jsonc
{
  "format": "omniabus-tile", "format_version": "0.4",
  "id": "linz38-dev", "name": "Linz",                    // name: region shown in the place search
  "origin": { "lon": 14.2872, "lat": 48.3292, "orthometric_height": 267.0 },
  "frame": "flat-enu-v0",
  "bounds": { "min_x": -798, "max_x": 798, "min_z": -2274, "max_z": 2274 },
  "terrain": { "file": "terrain.bin", "encoding": "int16-le-pred2d-zstd", "width": 799, "depth": 2275,
               "spacing": 2.0, "min_x": -798, "min_z": -2274, "offset": 121.7, "step": 0.01, "sha256": "…" },
  "groundcover": { "file": "groundcover.bin", "encoding": "uint8", "width": 400, "depth": 1138,
               "spacing": 4.0, "min_x": -798, "min_z": -2274,
               "palette": ["default", "residential", …, "water"], "sha256": "…" },
  "meshes": { "file": "meshes.glb", "sha256": "…" },
  "lamps":  { "file": "lamps.bin", "count": 2165, "record_floats": 13,
               "encoding": "float32-le head x,y,z, heading, kind (0 mast, 1 suspended), anchor A x,y,z, is_pole, anchor B x,y,z, is_pole",
               "sha256": "…" },
  "trees":  { "file": "trees.bin", "count": 13653,
               "encoding": "float32-le x,y,z,height,kind (0 broadleaf, 1 conifer)", "sha256": "…" },
  "roads":  [ { "osm_id": 123, "highway": "secondary", "name": "…", "width": 6.5,
                "lanes": 2, "oneway": false, "bridge": false } ],
  "stops":  [ { "osm_id": 456, "name": "Rudolfstraße", "position": [x, y, z] } ],
  "routes": [ { "osm_relation": 32260, "ref": "38", "name": "…",
                "points": [[x, y, z], …], "stops": [0, 1, …],          // indices into stops
                "lane_offsets": [1.45, …] } ],  // driving lane centre, metres right of each point
  "spawn":  { "position": [x, y, z], "heading_deg": 102.7 },              // rotation about +y from -z
  "attribution": [ "…" ]
}
```

OSM ids are kept so overlay data (ADR 0004) can refer to base-layer objects.
`attribution` must be shown in the game (ODbL, CC BY).

## Road cross-sections (since 0.2)

Lanes come from `lanes` (default: 2 on two-way roads, 1 on one-way and service roads), lane
width by class (2.9–3.5 m), carriageway width from `width` if tagged. Markings: centre line on
two-way roads of class tertiary and above (or when `lanes` is tagged), lane dividers, edge
lines on primary/secondary; no paint within 10 m of a way's ends (junctions). Sidewalks
attached via `sidewalk*=yes/both/left/right` are 2 m wide on a 12 cm kerb; separately mapped
sidewalks (`footway=sidewalk`) are raised by the same kerb height.

### Per-tile routes (since 0.9)

As 0.7 with these differences in `tile.json` (the importer's `route_pieces.py` is the reference):

- `routes`: `{ osm_relation, ref, name, seq, points, lane_offsets }` for every route relation with a
  way in the tile. `seq` numbers the relation's separate passes through this tile in the relation's
  way order (local to the tile; replaces `piece`). A piece that leaves the tile ends exactly on the
  tile edge, and the piece in the neighbouring tile starts at the same WGS84 point.
  Optional `stops: [[stop key, platform, side], …]` (ADR 0020 §1, additive in 0.9): the stops the
  relation serves on this piece, in the order of the line catalogue's variant. `stop key` = the
  catalogue's stop id (the stop position, else the platform; negative for ways); `platform` = the
  platform's id by the same convention, `0` if none is known (a stop that only has a platform
  repeats its key); `side` = `"right"` or `"left"` of the travel direction, always given (`"right"`
  when no platform is known). The piece is the one the bus passes the stop on, so the stop's own
  entry (`stops` of a `tile.json`) can lie in the neighbouring tile. A stop more than 150 m from the
  relation's ways is on no piece, although the variant lists it: match by stop key, not by position
  in the variant. A key can occur more than once (a loop that ends at its first stop): take the
  entries in order. Left out when the piece has no stop; older tiles never have it.
- `stops`: every stop and platform of those relations inside the tile, `{ osm_id, name, position,
  role }` with `role` `"stop"` or `"platform"`; platform ways have a negative `osm_id` (as in the
  line catalogue).
- The game stitches one catalogue variant (`WorldRegion.from_store` / `stitch_variant`): from the
  piece of the variant's relation nearest its first stop, each piece's end point continues with the
  unused piece of the same relation whose start lies within 0.05 m in plan (0.25 m in height: ground
  edges on z11 cell borders are not shared) in the same or a neighbouring
  tile. The route ends "open" at a tile edge whose neighbour is not loaded yet (extended when it
  is), "inconsistent" when the loaded neighbour has no matching piece, or at the relation's end.
  Stops follow the variant's order, matched by `osm_id` (sign ignored as a fallback), else by name
  within 50 m of the catalogue position. 0.7/0.8 pieces stitch the same way (their `piece` numbers
  are not needed).

## Changelog

- 0.9 (ADR 0019 §4.8): per-tile route pieces (`seq`) and stops (`role`) of every transit relation;
  game 0.2.0. Tiles of different formats (0.7–0.9) mix in one store region.

- Optional part `ground.bin` (part_version 1, ADR 0018 stage 2 pilot): the constrained ground —
  one arrangement of road, sidewalk, path, hard-surface, rail, water, ground and hole faces per
  tile; the game meshes it (CDT) and uses it for drawing and collision instead of the heightfield
  terrain and the ground-level road meshes.
- Optional part `structures.bin` (part_version 1, contract/structures): bridge decks, parapets,
  supports, tunnel tubes, portals, culverts and terrain holes; the game meshes them.
- 0.8 + `objects.bin` part 1 (ADR 0014 §2–4): generic placed objects (traffic lights with
  fixed-time controllers, signs, stop poles, shelters, street furniture) as an optional part;
  `region_keys` in `tile.json`. Accepted in 0.7 and 0.8 regions (no format bump).

- 0.8: optional part `water.bin` (water areas, waterways, flow direction, surface heights; per-part
  `part_version`); unknown parts are ignored.

- 0.7 (ADR 0012, migration steps 0.5 + 0.7; placed objects arrived as the optional part `objects.bin`): regions of Web-Mercator
  z14 tiles with a `manifest.json` (sha256, sizes, lines, spawn) and every part zstd-compressed in
  `<z>/<x>/<y>/<part>.zst`; frame `enu-v1` (true ENU via ECEF, ellipsoidal heights, tile `corners`);
  square 1025² terrain grid with overlap; route pieces per tile stitched by the game; stops owned by
  one tile. 0.4 tiles still load for one release.

- 0.4 (ADR 0012, migration step 1): terrain meshed by the game from the heightfield — no
  `terrain_*` meshes in the glb; `terrain.bin` int16 with `offset`/`step`, 2-D predictor, zstd;
  ground cover as its own 4 m `uint8` raster with a palette of class names (was: terrain vertex
  colours); street-light glow on the terrain computed by the game from `lamps.bin`; `sha256` of
  every part required and verified on load. Linz line-38 tile: 40.3 → 25.2 MB.
- 0.3: street lamps (`lamps.bin`, masts and cable-suspended lamps from a regional style rule),
  baked street light in vertex alpha, flat building normals, per-building facade data in UV
  (storeys, ground and eave height); shop-front walls (alpha 0) for buildings with OSM shops.
- 0.2: trees (`trees.bin`) and land-use ground colours; buildings (extruded footprints, gabled/flat roofs, deterministic colours); terrain LODs with skirts, chunked road meshes; road cross-sections, sidewalks/paths, kerbs, markings; route `lane_offsets`; spawn in
  the driving lane; road heights smoothed over the network and terrain shaped to fit roads.
- 0.1: terrain, draped road ribbons, bridges spanning straight, stops, routes, spawn.

## v0 limitations

No intersection polygons, no bridges or tunnels without the optional `structures.bin`
part, no building multipolygons/parts, no streaming
(a region loads as a whole).
