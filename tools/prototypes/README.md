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
