# Prototypes (not part of the game)

Throw-away measurement scripts behind design decisions. They are not run by CI and nothing
in the game or importer depends on them.

ADR 0012 (global tile grid and tile content) — run against a tile-v0 directory:

| Script | Measures |
|--------|----------|
| `tile_size_breakdown.py <tile_dir> [--json out]` | Bytes / vertices / triangles per glb mesh prefix and side file, raw and zstd; int16 heightfield size and error; ground-cover raster size. Needs numpy + `zstd`. |
| `compact_estimate.py tile <tile_dir> <pbf>` | Size of compact building / road records for the tile's area. `count <pbf>` counts buildings and highway nodes of a whole extract (for extrapolation). Needs numpy, pyosmium, `zstd`. |
| `glb_subset.py <in.glb> <out.glb> <prefix>[,…] [--exclude]` | Writes a glb with only (or without) the mesh nodes of the given name prefixes, e.g. terrain only, for like-for-like load timing. |
| `terrain_mesh_bench.gd` | Time to mesh the terrain from `terrain.bin` in GDScript (same chunks/LODs as the importer) (split into array building and `ArrayMesh` creation) and to load glb files through `GLTFDocument`: `DISPLAY=:0 flock /tmp/omniabus-gpu.lock godot --path <project> --script terrain_mesh_bench.gd -- <tile_dir> [x.glb …]` (the ADR's UHD 630 numbers; `--headless` works too but skips the GPU upload, so `ArrayMesh` creation and glb loading come out faster) |
| `terrain_mesh_bench.cpp` | Same terrain meshing in plain C++ (no GPU upload): `g++ -O2 -std=c++17 terrain_mesh_bench.cpp -o tmb && ./tmb terrain.bin <width> <depth> <spacing>` |

The importer venv (`~/OmniaBus/.tools/venv-importer`) has numpy and pyosmium.

ADR 0014 (placed objects):

| Script | Measures |
|--------|----------|
| `instances_estimate.py <tile_dir>` | Re-encodes `trees.bin` + `lamps.bin` as generic instance records (class string table, cm positions, params blob) and compares raw/zstd sizes with v0. Needs numpy + `zstd`. |

ADR 0018 (unified ground surface) — in `unified_ground/`, run against a 0.7 region. First
decompress every part into a parallel tree:
`cd <region> && for f in $(find . -name '*.zst'); do mkdir -p "$RAW/$(dirname "$f")"; zstd -dqf "$f" -o "$RAW/${f%.zst}"; done`,
then set `UG_REGION=<region>`, `UG_RAW=$RAW`, `UG_IMPORTER_SRC=<importer>/src` (its pure-Python
`geo`/`grid` helpers; `zstandard` is not needed) and `UG_OUT=<dir>`. Needs the importer venv
(numpy, scipy, trimesh, pyosmium).

| Script | Measures |
|--------|----------|
| `route_probe.py` | The "felt" profile of every manifest line: topmost road/sidewalk surface under the bus lane (lane offset applied) every 1 m, and the collision heightfield there → `route_profile.json`. |
| `grade.py` | Grade change per 5 m and 1 m steps along that profile; the largest events. |
| `osmctx.py <extract.osm.pbf>` | Drivable junction nodes, way joins, bridges, tunnels, `building_passage` near the lines → `osmctx.json`. |
| `lowpass.py` | The quick-win check: the felt profile low-passed with a Gaussian (σ 0/5/10/20 m) — remaining grade changes and how far the road moves; share of each line within 15 m of a junction node (needs scipy). |
| `classify.py` | Assigns each grade-change event and 1 m step a likely cause (junction, way join, tile seam, bridge/tunnel end, profile only). |
| `surface_probe.py` | Per tile: terrain above the topmost road/sidewalk (collision grid and the game's render LOD 0/1 triangulation), by slope and surface kind; gap between surface edges and terrain (floating edges); sidewalks under carriageways → `surface_probe.json`. |
