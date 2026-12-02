# ADR 0007: Units, coordinate systems and large-world precision

- **Status:** Accepted
- **Date:** 2026-12-02

## Context

OmniaBus has one world map covering, eventually, the whole planet. The importer, the tile
format, the game, the driving physics and mods all need to agree on units and coordinates.
Changing this later would touch everything.

Constraints:

- The Earth is curved; no single flat projection covers the world without distortion.
  Web Mercator, for example, stretches distances by ~1.5× at the latitude of Linz —
  unusable for vehicle physics.
- Zone-based projections (e.g. UTM) give true metres but switch systems at zone borders,
  which contradicts a seamless world map.
- 32-bit floats (Godot's default) lose precision far from the origin.
- Source data (OSM, GTFS, GPS) is in WGS84 longitude/latitude.

## Decision

### Units

- Internally everything uses **SI units**: metre, kilogram, second, newton, watt, pascal,
  **radian** for angles.
- Conversions to display units (km/h, bar, °, …) happen only in the UI.
- Exception: geographic coordinates in data files are WGS84 longitude/latitude in
  **degrees**, matching OSM and GTFS.
- File formats state units explicitly in their specification; no implicit non-SI values.

### Coordinate systems (worldwide, no zones)

1. **Global reference: WGS84.**
   - Geodetic: longitude, latitude (degrees), ellipsoidal height (metres) — EPSG:4979.
   - Cartesian: Earth-centred, Earth-fixed (ECEF, metres) — EPSG:4978 — for exact
     transformations.
   - Every point and every tile in the world is addressed in this one system.
2. **Local frame per tile: East-North-Up (ENU) tangent plane, in metres.**
   - Origin: tile centre on the WGS84 ellipsoid.
   - Geometry inside a tile is stored and simulated in this frame.
   - Transformations between neighbouring tile frames are exact rigid transforms derived
     via ECEF. Earth curvature is therefore represented correctly without extra effort.
3. **Mapping ENU → Godot** (Y up, right-handed, −Z forward):
   `x = East`, `y = Up`, `z = −North`.

### Precision: floating origin

- The game uses a **floating origin**: the scene origin is periodically rebased to the
  current local frame near the player. Coordinates in the scene therefore stay small.
- A Godot double-precision build is **not** required.
- Driving physics (C++) may use `double` internally; this is independent of the engine build.

## Consequences

- One worldwide system: no zone borders, true metres locally.
- Importer converts all inputs to WGS84 (incl. heights: DEMs typically use orthometric /
  geoid heights; the geoid offset around Linz is roughly 48 m and must be applied
  consistently).
- Rebasing must update everything with a world position (vehicles, AI, audio, particles,
  physics bodies) in one step; this needs a central service from the start.
- Gravity direction is the local "Up" of the current frame.
- **Still open:** the global tile grid (own lon/lat quadtree vs. an existing scheme such as
  S2) and tile size — to be decided together with the tile format.
