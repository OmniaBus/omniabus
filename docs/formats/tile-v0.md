# Tile format v0 (`format_version` "0.3")

> **Status: experimental.** v0 exists to get the first Linz tile into the game. Breaking
> changes are allowed until the MVP; every change bumps `format_version`.

A tile is a directory:

| File | Content |
|------|---------|
| `tile.json` | Metadata (below). UTF-8 JSON. |
| `terrain.bin` | Height grid, little-endian float32, `depth` rows × `width` columns, row-major. Row 0 is the northern edge (smallest z). Heights in metres relative to the tile base height. Used for collision. |
| `lamps.bin` | Street lamps, little-endian float32 records of 13: head `x, y, z`, `heading` (rad about +y; the arm/cable direction), `kind` (0 mast, 1 cable-suspended over the road), anchor A `x, y, z, is_pole`, anchor B `x, y, z, is_pole`. Masts: anchor A is the foot of the pole. Suspended lamps: anchors are where the cable is fixed (house wall, or a pole if `is_pole`). |
| `trees.bin` | Trees, little-endian float32 records `x, y, z, height, kind` (kind 0 broadleaf, 1 conifer), tile frame. From OSM single trees, tree rows and woods (deterministic fill seeded by OSM id). |
| `meshes.glb` | glTF 2.0 binary with render meshes, each a node translated to its chunk centre (256 m chunks): `terrain_<row>_<col>_lod<0-2>` (4 / 16 / 64 m vertex spacing, with skirts against cracks; vertex colours = ground cover from land use), and per chunk `roads_<i>_<j>` (carriageways), `sidewalks_…` (attached sidewalks, footways, paths), `kerbs_…` (kerb faces), `markings_…` (lane lines), `buildings_…` (walls and roofs with per-face vertex colours, unshared vertices = flat normals; **TEXCOORD_0 carries facade data**: `u = storeys * 1000 + (ground height + 500)`, `v = eave height`, used to lay out one window row per OSM storey from the ground floor up; **vertex colour alpha 0** marks road-facing walls of buildings with a shop/restaurant — shop fronts on the ground floor). Road and terrain meshes carry **baked street-light illumination in the vertex colour alpha** (0..1; terrain LOD 2 has none). Coordinates are tile-frame Godot coordinates. The game assigns materials and visibility ranges by name prefix and builds collision for `roads*`, `sidewalks*`, `kerbs*` and `buildings*`. |

## Coordinate frame (`frame: "flat-enu-v0"`)

- Origin: `origin.lon/lat` (WGS84) at the tile base height `origin.orthometric_height`.
- Axes follow ADR 0007's Godot mapping: `x = east`, `y = up`, `z = -north`, metres (SI).
- Horizontal positions are exact local East-North-Up metres. Vertical: orthometric height
  minus the base height. Earth curvature is ignored inside a tile (< 0.5 m within 2.5 km).
  A later version moves to ellipsoidal heights (geoid applied) as ADR 0007 requires.

## `tile.json`

```jsonc
{
  "format": "omniabus-tile", "format_version": "0.3",
  "id": "linz38-dev", "name": "Linz",                    // name: region shown in the place search
  "origin": { "lon": 14.2872, "lat": 48.3292, "orthometric_height": 267.0 },
  "frame": "flat-enu-v0",
  "bounds": { "min_x": -798, "max_x": 798, "min_z": -2274, "max_z": 2274 },
  "terrain": { "file": "terrain.bin", "encoding": "float32-le", "width": 799, "depth": 2275,
               "spacing": 2.0, "min_x": -798, "min_z": -2274, "sha256": "…" },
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

- 0.3: street lamps (`lamps.bin`, masts and cable-suspended lamps from a regional style rule),
  baked street light in vertex alpha, flat building normals, per-building facade data in UV
  (storeys, ground and eave height); shop-front walls (alpha 0) for buildings with OSM shops.
- 0.2: trees (`trees.bin`) and land-use ground colours; buildings (extruded footprints, gabled/flat roofs, deterministic colours); terrain LODs with skirts, chunked road meshes; road cross-sections, sidewalks/paths, kerbs, markings; route `lane_offsets`; spawn in
  the driving lane; road heights smoothed over the network and terrain shaped to fit roads.
- 0.1: terrain, draped road ribbons, bridges spanning straight, stops, routes, spawn.

## v0 limitations

No global tile grid (one ad-hoc tile), no intersection polygons, bridges or tunnels
(tunnels are skipped), no building multipolygons/parts, no streaming.
