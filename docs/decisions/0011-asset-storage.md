# ADR 0011: Where textures, models and imagery are stored

- **Status:** Accepted
- **Date:** 2026-12-02

## Context

The game needs generic materials, the world needs region-specific models, and the importer
consumes large imagery (orthophotos). Binary files bloat git history permanently, and each
kind of asset has a different owner and update cycle.

## Decision

1. **Generic ground and surface textures** (asphalt, pavement, paving, grass, gravel,
   markings, plaster, …) live in the game repo **`omniabus`** under `game/assets/textures/`,
   with a `CREDITS.md`. Sources: ambientCG, Poly Haven (CC0 PBR textures).
   Binary assets are **always stored via Git LFS** (`.gitattributes`: `*.png *.jpg *.jpeg
   *.exr *.ktx2 *.webp *.tga *.hdr *.glb`). Once artists contribute independently of the
   code, they may move into a separate repo `base-assets`.
2. **Orthophotos / aerial imagery** (e.g. basemap.at) are stored in **no repo**. The importer
   downloads them and bakes them into the tiles; they are delivered with the tiles via the
   CDN (versioned, with checksums, ADR 0006). The source attribution is shipped with the
   tiles and shown in the game (basemap.at: "Datenquelle: basemap.at", CC BY 4.0).
3. **World overlay** lives in the repo **`world`** (ADR 0004): text data only — OSM
   corrections, POI placements, regional style rules, line/stop corrections, build
   configuration. No binaries, no raw OSM data, no DEMs, no tiles.
4. **Models and textures for POIs and regions** (landmark buildings, regional facades,
   Austrian road signs) live in the repo **`world-assets`**, stored via Git LFS.

| Location       | Content                                         |
|----------------|-------------------------------------------------|
| `omniabus`     | Code + generic base textures (LFS)              |
| `world`        | Overlay as text                                 |
| `world-assets` | Models + textures for POIs and regions (LFS)    |
| CDN            | Generated tiles incl. baked orthophotos         |

## Consequences

- Cloning `omniabus` requires `git-lfs`; without it, textures are checked out as pointer
  files.
- The `omniabus` history was rewritten once (2026-12-02) to move already committed
  textures into LFS, while the repo was brand new.
- GitHub's LFS quota (storage and download bandwidth, counted per clone) is limited on the
  free plan; large asset growth is a reason to move assets to `base-assets` / `world-assets`
  or to another host early.
- The tile format must gain an imagery layer and an attribution field (tile format v0 has
  neither yet).
