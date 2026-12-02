# ADR 0009: Importer in Python — library with thin front ends

- **Status:** Accepted
- **Date:** 2026-12-02

## Context

The importer turns OpenStreetMap data, elevation models, orthophotos and GTFS into
OmniaBus tiles (ADR 0004, 0006). It runs ahead of time, not inside the game, so raw speed
matters less than a mature geodata ecosystem and fast iteration. The maintainer wants to
put a graphical user interface on top of it later.

## Decision

- The importer lives in its own repo **`importer`** and is written in **Python 3.11+**.
- Core libraries: `osmium` (OSM .pbf), `pyproj` (coordinates, ADR 0007), `shapely`
  (geometry), `numpy`, `rasterio` (elevation rasters).
- Architecture: **all functionality in the library** (`omniabus_importer`). Library code
  never prints, prompts or exits; it returns data, reports progress via callbacks and
  raises exceptions. The **CLI is a thin front end**; a future **GUI** calls the same
  library functions.
- Input data comes from **local extracts** (e.g. Geofabrik `.osm.pbf`), not from live
  Overpass queries — reproducible builds and no load on public servers.
- Performance-critical steps may move to C++ later if profiling demands it.

## Consequences

- A GUI can be added without touching the import logic (toolkit still open).
- Importer and game share formats only through versioned file specifications
  (tile format, ADR to follow), not through code.
- Source data (`.osm.pbf`, DEMs) lives outside all repos, in `~/OmniaBus/data/`.
