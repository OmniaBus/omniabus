# Tile format v0 (`format_version` "0.4")

> **Status: experimental.** v0 exists to get the first Linz tile into the game. Breaking
> changes are allowed until the MVP; every change bumps `format_version`.

A tile is a directory:

| File | Content |
|------|---------|
| `tile.json` | Metadata (below). UTF-8 JSON. |
| `terrain.bin` | Height grid (below), int16, 2-D predicted, zstd. Feeds collision and the game's terrain mesher. |
| `groundcover.bin` | Ground-cover class per 4 m point sample, `uint8`, raw (below). |
| `lamps.bin` | Street lamps, little-endian float32 records of 13: head `x, y, z`, `heading` (rad about +y; the arm/cable direction), `kind` (0 mast, 1 cable-suspended over the road), anchor A `x, y, z, is_pole`, anchor B `x, y, z, is_pole`. Masts: anchor A is the foot of the pole. Suspended lamps: anchors are where the cable is fixed (house wall, or a pole if `is_pole`). |
| `trees.bin` | Trees, little-endian float32 records `x, y, z, height, kind` (kind 0 broadleaf, 1 conifer), tile frame. From OSM single trees, tree rows and woods (deterministic fill seeded by OSM id). |
| `meshes.glb` | glTF 2.0 binary with render meshes, each a node translated to its chunk centre (256 m chunks): per chunk `roads_<i>_<j>` (carriageways), `sidewalks_…` (attached sidewalks, footways, paths), `kerbs_…` (kerb faces), `markings_…` (lane lines), `buildings_…` (walls and roofs with per-face vertex colours, unshared vertices = flat normals; **TEXCOORD_0 carries facade data**: `u = storeys * 1000 + (ground height + 500)`, `v = eave height`, used to lay out one window row per OSM storey from the ground floor up; **vertex colour alpha 0** marks road-facing walls of buildings with a shop/restaurant — shop fronts on the ground floor). Road meshes carry **baked street-light illumination in the vertex colour alpha** (0..1). **No terrain meshes** (since 0.4). Coordinates are tile-frame Godot coordinates. The game assigns materials and visibility ranges by name prefix and builds collision for `roads*`, `sidewalks*`, `kerbs*` and `buildings*`. |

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

### Terrain in the game (not part of the format)

The C++ mesher (`src/terrain/`) builds the terrain from `terrain.bin` as the 0.3 importer did:
256 m chunks `terrain_<row>_<col>_lod<0-2>` at 4 / 16 / 64 m vertex spacing, each with a skirt
(2 / 6 / 15 m) against cracks between LODs, normals from the heightfield, the ground-cover colour
of the nearest sample in the vertex RGB and the street-light glow computed from the `lamps.bin`
heads (point lights with the cosine law, 30 m reach; LOD 0 and 1 only) in the vertex alpha.

## Coordinate frame (`frame: "flat-enu-v0"`)

- Origin: `origin.lon/lat` (WGS84) at the tile base height `origin.orthometric_height`.
- Axes follow ADR 0007's Godot mapping: `x = east`, `y = up`, `z = -north`, metres (SI).
- Horizontal positions are exact local East-North-Up metres. Vertical: orthometric height
  minus the base height. Earth curvature is ignored inside a tile (< 0.5 m within 2.5 km).
  A later version moves to ellipsoidal heights (geoid applied) as ADR 0007 requires.

## `tile.json`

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

## Changelog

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

No global tile grid (one ad-hoc tile), no intersection polygons, bridges or tunnels
(tunnels are skipped), no building multipolygons/parts, no streaming.
