# ADR 0006: Pre-built tiles delivered via CDN, not git

- **Status:** Accepted, **amended by [ADR 0012](0012-global-tile-grid-and-tile-content.md)**
  (the game never *decides*: it loads tiles and meshes their compact geometry; it still
  never reads raw sources)
- **Date:** 2026-12-02

## Context

A world map built from open data is large. Generating it at runtime would be slow and
non-reproducible across machines; storing generated output in git does not scale.

## Decision

- The importer produces **finished tiles** in an OmniaBus-specific, fast-loading format.
  At runtime the game only loads tiles, it never generates them.
- Tiles are **versioned with checksums** and delivered via a **CDN**.
- The game downloads only the regions it needs and updates individual tiles.
- Tiles are streamed asynchronously.

## Consequences

- The tile format is a core, versioned interface (format details still **open**).
- We need hosting for the CDN and a manifest format (tile ID, version, checksum).
