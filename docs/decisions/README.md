# Architecture Decision Records

Short records of fundamental decisions. Format: Context → Decision → Consequences.
A decision is changed only by a new ADR that marks the old one as *Superseded*.

| ADR | Title | Status |
|-----|-------|--------|
| [0001](0001-engine-godot-4-with-jolt.md) | Engine: Godot 4 with Jolt | Accepted |
| [0002](0002-languages-gdscript-cpp-no-csharp.md) | Languages: GDScript + C++ (GDExtension), no C# | Accepted, amended by 0020 |
| [0003](0003-sandboxed-lua-for-vehicle-scripts.md) | Sandboxed Lua for vehicle scripts | Accepted |
| [0004](0004-single-world-map-with-overlay.md) | Single world map with base layer + overlay | Accepted |
| [0005](0005-decentralised-mod-index.md) | Decentralised mods with a central mod index | Accepted |
| [0006](0006-tile-delivery-via-cdn.md) | Pre-built tiles delivered via CDN, not git | Accepted, amended by 0012 |
| [0007](0007-units-coordinates-and-precision.md) | Units (SI), coordinate systems (WGS84 + local ENU), floating origin | Accepted |
| [0008](0008-toolchain-godot-4-7-godot-cpp-10-scons.md) | Toolchain: Godot 4.7, godot-cpp 10, SCons | Accepted |
| [0009](0009-importer-python-library-with-thin-front-ends.md) | Importer in Python: library with thin front ends (CLI now, GUI later) | Accepted |
| [0010](0010-licensing.md) | Licensing: GPL-3.0-or-later with a mod exception | Accepted |
| [0011](0011-asset-storage.md) | Asset storage: textures in the game repo via LFS, imagery via CDN, world-assets repo | Accepted |
| [0012](0012-global-tile-grid-and-tile-content.md) | Global tile grid (Web-Mercator z14, local ENU) and tile content (decide in the importer, mesh in the client) | Accepted, amended by 0017, 0018; delivery unit superseded by 0019 |
| [0013](0013-bus-package-format.md) | Bus package format (TOML) and vehicle script sandbox | Accepted |
| [0014](0014-placed-objects-asset-packs-and-regional-styles.md) | Placed objects (generic typed instances), asset packs and regional styles | Accepted |
| [0015](0015-package-format-and-mod-index.md) | One package concept and the mod index (index helper, validation, CDN index) | Accepted |
| [0016](0016-content-delivery.md) | Content delivery: Cloudflare R2, URL layout, publishing, mirrors | Accepted, amended by 0017, world chain superseded by 0019 |
| [0017](0017-on-demand-tiles-and-line-catalogue.md) | On-demand tiles (Worker + build jobs) and a worldwide line catalogue | Accepted, §2/§4/§5 superseded by 0019 |
| [0018](0018-unified-ground-surface.md) | One ground surface: a constrained ground mesh, built on smooth road profiles | Accepted |
| [0019](0019-dumb-client-all-world-data-from-the-cdn.md) | Dumb client: all world data from the CDN (one global tile index, build areas) | Accepted |
| [0020](0020-stops-and-passenger-service.md) | Stops and passenger service (phase 1: serve one line) | Accepted |
| [0021](0021-releases-and-self-update.md) | Releases (channels Test and Stabil) and self-update of the game | Accepted |
