# ADR 0004: Single world map with base layer + overlay

- **Status:** Accepted
- **Date:** 2026-12-02

## Context

Classic bus simulators ship many separate hand-made maps. OmniaBus aims for one world map
generated from open data (OSM, DEMs, orthophotos, GTFS). Open data changes constantly, but
hand-made improvements must survive regeneration.

## Decision

- An **importer** generates the world procedurally (road splines + cross-sections,
  intersection polygons, buildings from footprints with OSM ID as random seed, MultiMesh
  vegetation, lane graph).
- The world has **two layers**:
  - **Base layer** — fully regenerable at any time from source data.
  - **Overlay** — hand-made corrections and POIs, linked to the base via OSM IDs.
    It must never be lost on re-import.
- The `world` repo contains only overlay data, POI placements, regional style rules,
  route/stop corrections and build configuration — no raw OSM data, DEMs or tiles.
  POI/facade 3D models live in separate asset repos (possibly Git LFS).

## Consequences

- Generation must be deterministic.
- We need a strategy for overlay entries whose OSM IDs disappear or change (orphan detection).
- Derived map data falls under the ODbL and stays open.
