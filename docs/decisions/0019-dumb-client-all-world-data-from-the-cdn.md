# ADR 0019: Dumb client — all world data from the CDN

- **Status:** Accepted (2026-12-07, by the maintainer, with the additions of 2026-12-07:
  overview render, developer source, start places, download size, diagnostics page,
  rollout order, the catalogue/route split)
- **Date:** 2026-12-05 (accepted 2026-12-07)
- **Maintainer decisions:** 2026-12-05 and 2026-12-07 (project memory
  `feature/cdn-client-adr/decisions`); this ADR writes them out.
- **Builds on:** ADR 0006/0012 (z14 tiles, content-addressed parts, the importer decides and
  the game meshes), ADR 0013/0015 (packages, mod index), ADR 0016 (R2, `cdn.omniabus.org`,
  phase-1 trust model, immutable objects, GC), ADR 0017 §1 (line catalogue), §3 (rings),
  §6 (determinism), ADR 0018 (ground part).
- **Supersedes:**
  - ADR 0017 §2 (recipes, tile entries, overlay digests, folds, warming), §4 (Worker,
    Durable Object, `tile-builder`, client-triggered builds) and §5 (lazy z8 shards) — for
    now. On-demand building may return in a later ADR on top of this index (§10).
  - ADR 0016 §2's world chain `latest/world-1.json` → release index → region manifests, and
    ADR 0012's region manifests and offline region packs as the *delivery* unit (§1, §8).
  - The maintainer decision of 2026-12-03 "official packages bundled with the game"
    (`game/vehicles/official.toml`): only the default bus is bundled (§7).
- **Keeps:** ADR 0016 phase 1 (HTTPS + sha256, no signing), its immutable-object headers,
  `cdn-mods.omniabus.org`, GC with 90-day retention; ADR 0017 §1 catalogue format, §3 ring
  rule, §6 per-tile purity.

## Context

Today a player gets world data in three ways: tiles bundled in a developer's
`~/OmniaBus/data/tiles`, the curated region `linz38` downloaded once from the CDN (release 2,
`RegionDownload`), and a Linz catalogue subset bundled in the game. The Linz AG bus is
fetched into the build by `official.toml`. ADR 0017 planned a build service that players
trigger. The maintainer decided on 2026-12-05 to start simpler: the game is a **dumb
client**. It knows nothing about the world except what the CDN publishes: one tile index,
the line catalogue, the tiles and the mods. What gets built is decided in the importer
repository (named rectangles plus manual dispatch). The client never triggers a build.

Measured inputs (release 2, 2026-12-05): the Linz region has 24 z14 tiles, 51.1 MB of parts
(about 2.1 MB per urban tile; `meshes.glb` 30.5 MB, `terrain.bin` 15.4 MB, `trees.bin`
3.1 MB). Its region manifest is 48.7 KB, about 2 KB per tile. The Linz build area
14.20,48.24 – 14.40,48.37 covers z14 x 8838–8847 × y 5670–5678, which is **90 tiles**.

## Decision

### 1. CDN layout

Everything lives in bucket `omniabus-cdn` on `https://cdn.omniabus.org/`. Format major
**`1`** is the same major as tile format 0.x and today's `tiles/1/` keys.

```
latest/index-1.json                          head: the ONE mutable pointer           [mutable, max-age=60]
heads/1/<sha256>.json                        every published head (GC roots, history) [immutable]
index/1/<sha256>.tiles.json.zst              the global tile index                    [immutable]
index/1/shards/8/<x>/<y>/<sha256>.json.zst   later: index shards (§1.4)               [immutable]
tiles/1/<z>/<x>/<y>/<sha256>.<part>.zst      tile parts (unchanged from ADR 0016)     [immutable]
catalogue/0/<sha256>.index.json              catalogue country list (contract/line-catalogue) [immutable]
catalogue/0/<sha256>.<CC>.json.zst           one catalogue file per country           [immutable]
overview/1/<sha256>.index.json               overview index, named by the head (§5.5) [immutable]
overview/1/<z>/<x>/<y>/<sha256>.webp         coarse overview raster (§5.5)            [immutable]
sources/world/1/b/<build id>/                ODbL inputs + release note of one build  [immutable]
attribution/<sha256>.json                    attribution texts (attribution-v0)       [immutable]
```

The headers follow ADR 0016 §2: immutable objects get `max-age=31536000, immutable,
no-transform`; the head gets `max-age=60, no-transform` and an ETag. The client verifies the
size and sha256 of every immutable object before it opens it. The head needs no hash
(HTTPS, phase 1). Release 2 (`latest/world-1.json` and its chain) stays untouched during the
migration (§8).

#### 1.1 Head `latest/index-1.json`

```json
{
  "format": "omniabus-world-head", "format_version": 1, "major": 1,
  "generation": 7,
  "generated": "2026-12-12T03:10:00Z",
  "min_game": "0.2.0",
  "tiles": {"sha256": "…", "size": 41233, "raw_size": 126512},
  "catalogue": {"sha256": "…", "size": 1104},
  "overview": {"sha256": "…", "size": 812},
  "attribution": {"sha256": "…", "size": 345}
}
```

- **`generation`** is a monotonic integer. It rises by one with every publish of the index
  or the catalogue. It is the cheap sync key: the client keeps the highest generation it
  has seen and its ETag. A conditional GET answers `304` when nothing changed, so a sync is
  one tiny request. The client never adopts a head whose generation is lower than the highest
  it has seen (no rollback). Such a head is treated as "no change", not as an error: an edge
  cache may serve the previous head for up to 60 s after a publish. It applies no upper bound
  in phase 1; phase 2 adds one together with signing (ADR 0016).
- **`min_game`**: the oldest game (SemVer, ADR 0015) that can parse this head, the tile index
  and the catalogue. An older game does not adopt the head, keeps its local data and shows
  "Update the game to get new map data". It is raised only when one of these formats changes
  incompatibly. Which *tiles* a game can load is decided per tile by the tile's own
  `min_game` (§1.2): a game that adopted the head skips (and the map hatches) the tiles it
  cannot load.
- `tiles` names the tile index. Later it may be replaced by `shards` (§1.4). `catalogue`
  names the catalogue country list and `overview` the overview index (§5.5). Unknown fields
  are ignored.
- **Required:** `format`, `format_version`, `major`, `generation`, `generated`, `min_game`,
  `tiles` (or `shards`) and `attribution`. **Optional:** `catalogue` (absent: the line picker
  says "Linien noch nicht verfügbar", and the map and fly mode work) and `overview` (absent:
  the §5.5 fallback background). The first `index-1` head comes from a build run and has no
  `catalogue`. The maintainer then dispatches `publish-catalogue.yml` once, which adds it
  (§2). A catalogue run that finds no live head uploads nothing and fails with "no head yet".

#### 1.2 Tile index `index/1/<sha256>.tiles.json.zst`

The index is canonical JSON (sorted keys, `(",",":")` separators, UTF-8) in one zstd frame
with the content size. It lists **only built tiles**.

```json
{
  "format": "omniabus-tile-index", "format_version": 1, "major": 1,
  "generation": 7,
  "builds": {
    "b20261212-0042": {
      "importer": "0.3.0+2cd2112",
      "sources": "sources/world/1/b/b20261212-0042/",
      "inputs": {
        "linz": {"osm": [{"url": "https://download.openstreetmap.fr/…/oberosterreich.osm.pbf", "md5": "…",
                          "sha256": "…", "snapshot": "20261211T205813Z"}],
                 "dem": [{"url": "…", "sha256": "…"}], "geoid": {"name": "…", "sha256": "…"}}
      }
    }
  },
  "retired": {"14/8850/5680": 4},
  "tiles": {
    "14/8842/5674": {
      "v": 3,
      "fmt": "0.8",
      "min_game": "0.2.0",
      "cc": ["AT"],
      "b": "b20261212-0042",
      "parts": {
        "terrain.bin": {"sha256": "…", "size": 595637, "raw_size": 2101250},
        "surface.bin": {"sha256": "…", "size": 1373, "raw_size": 664224, "part_version": 1}
      }
    }
  }
}
```

| Field | Meaning |
|---|---|
| key `z/x/y` | Web-Mercator XYZ tile id (ADR 0012), z = 14 today. |
| `v` | **Per-tile version**, an integer starting at 1. The publish job raises it only when at least one part's sha256 differs from the live entry, or a part was added or removed. A byte-identical rebuild keeps `v`, so clients download nothing. "Outdated locally" means local `v` < index `v` **and** the index entry's `min_game` ≤ the game version. An installed tile whose newer version needs a newer game stays CURRENT for this game: it is never updated, replaced or promoted, and plays as installed. |
| `fmt` | Tile `format_version` (ADR 0012, `docs/formats/tile-v0.md`). |
| `min_game` | Lowest game version that can load this tile. The importer derives it from `fmt` and the `part_version`s through `ci/compat.toml` (one table, reviewed in pull requests). |
| `cc` | ISO 3166-1 alpha-2 country codes the tile overlaps (uppercase, sorted). A tile on a border is built whole and carries both codes. The UI filters by them. `ZZ` = no country (sea). |
| `b` | Build id. `builds[b].sources` holds the ODbL inputs and release note of that build (ADR 0016 §7). `builds[b].inputs` maps each area the build used to its input hashes (OSM extracts with snapshot, DEM windows, geoid); the weekly plan compares them (§3.2). Builds no tile references any more are dropped from `builds` at the next publish. |
| `parts` | Part name → `{sha256, size, raw_size, part_version?}` exactly as in today's manifest tile entry, without `file`: the object is always `tiles/1/<z>/<x>/<y>/<sha256>.<part>.zst`. Optional parts and unknown `part_version`s follow `contract/tile-parts` (skip). |

Region-level manifest fields are no longer needed. `grid` and `frame` are fixed for major 1.
`spawn` is replaced by the chosen start stop. `lines` (relation, stops, tiles) comes from the
catalogue variant. `attribution` comes from the head. Per-tile `origin` and `bounds_lonlat`
follow from the tile id and stay in `tile.json`.

**Size.** One entry with ~11 parts is ~1.4 KB raw. The sha256 hex strings dominate and
compress only to ~half, so an entry is ~0.45–0.5 KB zstd.

| Coverage | Tiles | Raw | zstd |
|---|---:|---:|---:|
| Linz area | 90 | ~130 KB | ~45 KB |
| Upper Austria | ~4 400 | ~6 MB | ~2.2 MB |
| **All of Austria** (83 900 km², ~2.7 km² per z14 tile) | **~32 000** | **~45 MB** | **~15 MB** |

#### 1.3 Publishing the head

Only one writer at a time touches `latest/index-1.json`: the publish job of a build,
catalogue or `retire-tiles` run in the importer repository (retire runs steps 1 and 3–6), in concurrency group `cdn-publish-omniabus-cdn` (shared with today's
`publish-world.yml`). It works in this order:

1. Read the live head and index.
2. Upload the new parts (`rclone copy --immutable`).
3. Merge the built tiles into a copy of the index: apply the `v` rule, continue a tile listed
   in `retired` at `retired v + 1` and remove it from `retired`, and keep all other entries.
4. Upload the index.
5. Check that every object the new head names transitively exists.
6. Upload `heads/1/<sha>.json`, then switch `latest/index-1.json` **last**.

A run never removes tiles from the index. Removal is a manual `retire-tiles` dispatch with a
tile range. It moves the entries into `retired` (tile id → last `v`), and these stay there
forever (a few bytes each). A tile built again continues at `retired v + 1` and leaves
`retired`, so `v` never repeats for a tile id. A client treats an installed tile as **RETIRED** only when its id is in the `retired` map of
the index, or of the fetched shard that covers it. An installed tile in a shard the client
did not fetch keeps its last known status. A RETIRED tile is playable as installed and counts as local for a line (old
tiles are OK). It is never updated, is evicted first, and the map draws it green with a
dashed outline. GC (ADR 0016 §3) treats every head in `heads/1/` that was live within the last
90 days, plus the live one, as a root, and keeps everything such a head names transitively:
the index (or shards) and every part it lists, the `sources` prefix of every build in
`builds`, the catalogue country list and its country files, the overview index and its
rasters, and the attribution. The head is its own objects list, so no `.objects` file is
needed; the GC planner walks it like `ci/verify_world.py`.

#### 1.4 Sharding later (transparent to the client)

When the single index passes **4 MB zstd** (~8 500 tiles, i.e. beyond Upper Austria), the
publish job switches to shards **per z8 cell**:

```json
"shards": {"8/138/88": {"sha256": "…", "size": 1830211, "raw_size": 5402233, "generation": 7}}
```

Each shard has the same `omniabus-tile-index` format and holds only that cell's tiles. Its
`generation` is the head generation at which the shard last changed. The client implements
both forms **from the first version**. It fetches only shards whose sha256 changed, and
optionally only shards of the countries the player chose (the shard map gets a `cc` list per
shard). Switching therefore needs no game update. Austria then spans ~15 z8 cells, and a
weekly rebuild of Linz re-downloads one ~2 MB shard instead of 15 MB.

### 2. Line catalogue on the CDN

**Catalogue vs per-tile routes.** There are two different things, built for different jobs.
The **catalogue** is a separate file per country, extracted weekly from OSM route relations.
It feeds the menus, the map and the availability check: which lines exist, their stops with
names and positions, their variants, length, and which tiles they cross. It holds no road
geometry. The **route pieces** that the bus actually drives (the lane-accurate polyline with
lane offsets, and the stop positions on the kerb) live **in the tiles** (§4.8). They must
match the built road geometry exactly (carriageway, junctions, bridges, the ground mesh), so
they are produced by the same `build-tile` run and are rebuilt whenever the tile is. The
game links the two by OSM relation and stop ids.

- **Format:** `contract/line-catalogue` v0.1 unchanged (`omniabus-line-catalogue-index` +
  per-country `omniabus-line-catalogue`, `catalogue/0/…` keys, deterministic bytes). One
  **additive** field joins it while `format_version` stays `"0.1"`: an optional `climb_m`
  per variant, the sum of positive height differences along the route, sampled every 100 m
  from the DEM the build uses (Copernicus GLO-30 is enough). Today's parser
  (`line_catalogue.gd`) checks `format_version` exactly but reads only the fields it knows,
  so it keeps working; the game shows "—" without the field. A real version bump would need
  head `min_game` raised to the first game that accepts it (§1.1). The per-line objects
  (`<snapshot>/lines/`) are **not** uploaded: their only consumer was ADR 0017's Worker.
- **Cadence:** weekly. `publish-catalogue.yml` in the importer runs on `schedule` (Mondays
  03:00 UTC) and on dispatch. It reads the extracts listed in `ci/catalogue.toml` (first:
  Austria, from openstreetmap.fr like `curated.toml` today; cross-border union as in the
  contract). The same run renders the overview rasters from the same extracts (§5.5). It
  uploads the files and publishes a new head (§1.3) with the new `catalogue` and `overview`
  and the unchanged `tiles`. If the snapshot equals the one in the live head's catalogue, it
  publishes nothing. Without a live head it stops before uploading (§1.1).
- The catalogue and the tiles may come from **different OSM snapshots**. That is accepted:
  the catalogue says which lines exist, the tiles say what the world looks like.
- **Drivable** (computed by the client, `LineAvailability`). A variant is
  - **local**: every tile in its `tiles` list (route + 1 ring) is installed in a version
    this game can load;
  - **downloadable**: every tile is local *or* in the index with `min_game` ≤ the game
    version;
  - **unavailable**: anything else (the UI says "not built yet").

  **Download size** (shown as "34 MB, davon 12 MB lokal"): `bytes_total` = the sum of the
  index part sizes of the current versions of all variant tiles; `bytes_local` = the part of
  it already installed in that version (CURRENT or PENDING tiles). A download fetches
  `bytes_total − bytes_local` at most (unchanged parts are copied locally, §4.1).
  Outdated local tiles count as available ("old tiles are OK"). Offline, "downloadable"
  turns into "needs download — offline". A line is as good as its best variant. Variants
  with the `gap` issue keep the "route incomplete in OSM" warning (ADR 0017 §1).

### 3. Build areas and the build workflow (importer)

#### 3.1 `ci/build-areas.toml` (replaces `ci/curated.toml`)

```toml
format = 1

# bbox = [west, south, east, north], WGS84 degrees. Builds every z14 tile that intersects it.
[[area]]
id = "linz"                       # [a-z0-9-]{1,32}, unique
name = "Linz"
bbox = [14.20, 48.24, 14.40, 48.37]
osm = ["https://download.openstreetmap.fr/extracts/europe/austria/oberosterreich.osm.pbf"]
dem = ["/vsicurl/https://data.bev.gv.at/download/ALS/DTM/20250915/ALS_DTM_CRS3035RES50000mN2800000E4600000.tif"]
geoid = "at_bev_GEOID_GRS80_Oesterreich"
weekly = true                     # include in the weekly rebuild
```

The `[osm]` and `[geoid.*]` tables move over from `curated.toml`, with the same pinning
rules. `osm` is a list: a later Vienna area names `niederosterreich` and `wien`, and a chunk
whose areas use several extracts is cut from each and merged (`osmium merge`, same day, as in
ADR 0017 §5). A tile in two areas is built once, with the sources of the first area in file
order. A pull request that adds an area runs the plan job (§3.2) and prints the tile count.
It also lists the catalogue lines that touch the area but are not fully covered, so an area
can be drawn with enough margin.

#### 3.2 `build-tiles.yml` (replaces `publish-world.yml`)

```
on: workflow_dispatch  { areas: "linz" | "all" | "",  range: "14/8838-8847/5670-5678" | "",
                         line: "linz:r1148642" | "" (area id : route_master or route relation),
                         publish: bool (default true), force: bool (rebuild unchanged sources) }
    schedule (weekly, Sunday 01:00 UTC) → areas with weekly = true, low priority

plan      (no secrets)  tiles = ∪ areas ∪ range ∪ line (range ≤ 5 000 tiles; line = the
                        route + 1 ring tiles of all its variants, computed with the catalogue
                        code from that area's extract); drop tiles whose
                        sources are unchanged unless force; chunk; output the matrix
sources   (no secrets)  download every distinct extract once, verify .md5, cut per chunk
                        (chunk bbox + 2 km buffer) from each extract the chunk needs, merge, upload as artifacts
build     (no secrets)  matrix over chunks, fail-fast: false, max-parallel 14 (dispatch) / 5 (weekly);
                        `omniabus-import build-tile` per tile → artifact per chunk
publish   (env publish) if: always(); uploads the parts of every successful tile, merges into
                        the index (§1.3), switches the head; job summary lists failed tiles
```

- **Chunking against the 6 h job limit.** The plan budgets **60 s per tile** on a 4-vCPU
  runner (15 s measured locally for the 0.7 region, ground CDT and structures since then;
  `timeout-minutes: 300`). A chunk is ≤ **120 tiles** (~2 h, a factor of 3 below the limit).
  Chunks are compact rectangles inside one z8 cell, so their cut extracts stay small. A run has at most
  **256 chunks** (GitHub's matrix limit, ~30 000 tiles). A larger request is refused by
  the plan with a hint to split it.
- **Throughput:** 14 parallel jobs × 120 tiles / 2 h ≈ **800 tiles/h**. Linz (90 tiles) takes
  ~1 chunk, ~1.5 h with setup. Austria (~32 000) takes 2 runs and ~40 h.
- **Weekly rebuild = low priority:** `max-parallel: 5` leaves ≥ 15 of the organisation's 20
  job slots to CI and dispatches. Its plan fetches only the published `.md5` of each extract
  (openstreetmap.fr publishes no sha256) and skips a tile when the importer version, the
  extract md5s, the DEM URLs (BEV paths carry their date) and the pinned geoid sha256 of its
  area equal `builds[b].inputs[area]` of the tile's live entry. The sha256 and snapshot in
  `inputs` are recorded by the sources job for the ODbL release note. A weekly run that is cancelled
  as pending (concurrency rule) simply waits for the next week. A dropped manual publish is
  re-run with "Re-run failed jobs": the artifacts live 7 days and publishing is idempotent.
- The `simulate` job of today's workflow stays. It publishes into a local rclone remote and
  walks it with `ci/verify_world.py`, now via head → index → parts. Pull requests run it on
  one tile.
- **Determinism and seams:** chunks are built at different times on different runners, so
  ADR 0017 §6 (per-tile purity, influence radius < buffer) stays binding. CI builds two
  neighbouring tiles alone and together and compares hashes.
- **GitHub terms:** building and publishing the project's own map data from a curated list
  and maintainer dispatches is "producing and publishing the project". That is a milder use
  than ADR 0017's player-triggered service. **Maintainer action:** read GitHub's current
  Actions terms once more before Austria-scale runs (open since ADR 0017).

### 4. Client data layer

#### 4.1 Local cache layout

```
user://world/1/
  state.cfg                 highest generation, head ETag, last successful sync (UTC), settings mirror
  head.json                 last verified head (verbatim)
  index/<sha256>.tiles.json.zst  current index (or index/shards/8/x/y/<sha>.json.zst); previous kept until swap
  catalogue/<sha256>.index.json, <sha256>.<CC>.json.zst
  overview/…                overview rasters, same keys as the CDN
  tiles/<z>/<x>/<y>/        installed version of a tile:
      entry.json            the index entry it was installed from (v, fmt, parts, …)
      <part>.zst            parts verbatim as downloaded (verified at load, as WorldRegion does today)
  pending/<z>/<x>/<y>/      a verified newer version waiting for the swap rule (§4.6)
  tmp/                      partial downloads (by expected sha256, Range resume)
  pins.json                 offline pins {line id: {cc, tiles: [...], pinned}}
  lru.cfg                   last use per tile (unix seconds)
user://profile/driven.cfg   line id → {count, last}  ("driven before"), last-seen drivable set ("new")
```

- A download writes to `tmp/`, is streamed into sha256, and is moved to `pending/` or
  `tiles/` only on a match. Unchanged parts of a new version are copied from the installed
  version (same sha256), so only changed parts are downloaded.
- `WorldRegion` gets a second source: `WorldRegion.from_store(store, tile_ids, variant)`
  builds the same `view(anchor)` from installed tiles plus the catalogue variant, using the
  per-tile route contract of §4.8 instead of manifest `lines`.
- **Developer source.** `OMNIABUS_WORLD_SOURCE=file:///abs/dir` (or the command-line flag
  `--world-source=<url>`) replaces `https://cdn.omniabus.org/` as the base of every world
  request. The directory is laid out exactly like the CDN (`latest/index-1.json`, `index/1/…`,
  `tiles/1/…`, `catalogue/0/…`, `overview/1/…`), with the same hashing and verification. It
  is honoured only in debug builds, or in release builds together with the explicit flag
  `--dev-world-source`; otherwise it is ignored with a log line. `http://localhost` URLs
  follow the same rule (they replace today's `OMNIABUS_CDN_URL`). A developer source uses its
  own cache root `user://world-dev/<first 12 hex of sha256(source URL)>/1/`, so its data and
  its generation mark never mix with the CDN cache. The importer writes such a directory
  with the same publish code (`omniabus-import publish-local <dir>`; the `simulate` job's
  local remote, §3.2), and work package 1's mini-CDN fixture is one. It **replaces** the
  start-place scan of `~/OmniaBus/data/tiles/*` and `user://tiles/*` region dirs
  (`PlaceCatalog`, removed in work package 2; `adopt_regions` still reads `user://tiles/*`
  once to migrate it, §8) and `OMNIABUS_TILE` for real data. Tools that drive real data
  (route drive, perf probes, views) pass `OMNIABUS_WORLD_SOURCE` plus
  `OMNIABUS_START=line:<line id>/<variant relation>` or `OMNIABUS_START=tile:14/<x>/<y>`
  (fly mode) instead of a region dir.
- **Synthetic test fixtures stay region dirs.** The existing generators
  (`tests/fixtures/make_*_region.py`: mini, mini-region, mini-water, structures-region,
  rail-region, ground-region; mostly z18 tiles with manifest `lines`) and the unit tests and
  CI jobs that load them keep working through `WorldRegion.open(dir)`. `OMNIABUS_TILE=<dir>`
  stays for exactly this, as a **test/debug-only** loader: honoured in debug builds only,
  never listed in a menu, no data layer behind it. New tests of the data layer (sync, store,
  needed set, stitching) use the mini-CDN fixture through the developer source. Moving the
  synthetic fixtures to CDN-shaped trees is not part of this ADR.

#### 4.2 Start sync and offline rules

At start, the main menu appears at once and `WorldSync.sync()` runs in the background:

1. Send a conditional GET for the head (timeout 10 s, `If-None-Match`). On `304`, stop
   here.
2. On `200`: parse it, check `format`/`major` and no-rollback, then fetch the index (or the
   changed shards), the catalogue country list and the country files for the chosen
   countries. Each object is verified, then swapped in atomically (write new, rename, then
   delete old).
3. Write `state.cfg` with the generation, ETag and time.

| Situation | Result |
|---|---|
| Sync OK | Silent. |
| Network error / timeout / 5xx / 429 after retries, **local head + data present** | **Warning** banner on the home screen: "Offline — map data may be outdated (last update <date>)". Everything installed can be played. |
| Same, **no local head or no installed tile** | **Error** screen: "Map data could not be downloaded. An internet connection is needed once." with Retry. Fahren / Karte are disabled. |
| Head with a lower generation than seen | "No change" (stale edge cache, §1.1); silent. |
| Hash mismatch, malformed object | Treated like offline (warning or error as above), and the old data stays. Logged with the URL. |
| Head `min_game` > game version | Notice "Update the game for new map data". Installed data plays. |

The catalogue countries default to every `cc` that occurs in the index. The settings
category "Karte" lets the player narrow them.

#### 4.3 Background sync in the main menu

- The sync never blocks the menu. Screens that need data (Fahren, Karte) show a small
  spinner in the footer until `WorldSync.synced` or `failed` fires. They work with the last
  local data meanwhile.
- When the player returns to the main menu and the last check is older than 15 min, the
  head is checked again (one conditional GET).
- While in the menu, the downloader updates **outdated pinned tiles** and outdated tiles of
  the last driven line, at low priority, at most 2 parallel requests.

#### 4.4 Needed set

```gdscript
class_name NeededSet   # pure logic, unit-tested
# corridor: the variant's tile list in route order (catalogue), may be empty (free driving / fly)
static func compute(bus_tile: Vector2i, focus_tile: Vector2i, heading_rad: float, speed_mps: float,
        corridor: Array[Vector2i], route_index: int) -> Dictionary
# → {load: Array[Vector2i], prefetch: Array[Vector2i], corridor_rest: Array[Vector2i]}
#    each sorted by priority; disjoint; z = 14
```

- **load** = 3×3 around the bus tile ∪ 3×3 around `focus_tile` (ADR 0017 §3; the focus is
  the fly-mode ghost, otherwise the bus tile, §4.6). Prefetch, the cone and `heading_rad` /
  `speed_mps` refer to the focus. The start waits for it behind the
  loading screen.
- **prefetch** = 5×5 + a 3-tile-wide heading cone reaching `max(2, ceil(speed × 300 s / tile
  size))` tiles + the next corridor tiles within 5 km ahead of `route_index`, sorted by
  distance.
- **`route_index`** is an index into `corridor`. At the start it is the first corridor entry
  equal to the start stop's tile. On every tile change it advances to the first entry at or
  after the previous `route_index` that equals the bus tile, and stays put if there is none
  (the bus left the route). If the route revisits a tile (loops; the catalogue lists a tile
  once), the fallback is the nearest entry equal to the bus tile anywhere in the corridor.
  The corridor interleaves route tiles and their ring (~3 entries per route step), so "5 km
  ahead" means the next `3 × ceil(5000 m / tile size)` entries after `route_index` (12 at
  Linz, 1.63 km tiles); the catalogue holds no distances.
- **corridor_rest** = the rest of the selected variant, downloaded in the background after
  the prefetch set, so an early warning (§4.5) is possible for the whole line.
- Missing tiles are fetched in the order load → prefetch → corridor_rest. Outdated tiles come
  after the missing ones of the same class. 4 parallel requests in a session (ADR 0016 §6
  backoff, `ModHttp` rules), 2 in the menu.

#### 4.5 Streaming on a tile change

- When the bus (or the fly-mode ghost, `TileWorld.focus`) enters another tile,
  `NeededSet.compute` runs again and the download queue is re-prioritised. Nothing pauses and
  no loading screen appears. Tiles join the scene as today (`tile_world.gd`, asynchronous
  build).
- A **corner indicator** (bottom right, HUD) shows "Karte ↓ 3 tiles · 12 MB" while it
  downloads and hides when idle.
- **Early warning:** the HUD warns at once ("Map data ahead missing (~2 km)") if a tile of the
  **corridor** (the selected variant's route + 1 ring) or of the current **load set** is
  unavailable (offline, or not in the index). Unbuilt tiles of the 5×5 ring or the heading
  cone outside the corridor are skipped silently: lines near an area edge or the coast are
  fully drivable with only their corridor built. In free driving and fly mode only the load
  set warns. The edge of missing land is a soft barrier (ADR 0017 §8), and there are no flat
  placeholders.

#### 4.6 Scene set and swap rule

- The **loaded scene set** is owned by `TileWorld`: a tile enters it when its asynchronous
  build starts (it must be in the load set, §4.4) and leaves it only when its nodes are freed.
  The load set is the union of the 3×3 around the bus tile and the 3×3 around the focus tile
  (they are the same except in fly mode, where the held bus keeps its collision).
  `TileWorld` frees a tile once it is outside both 5×5 rings (hysteresis: a tile leaving the
  3×3 stays loaded until it leaves the 5×5). `TileWorld.scene_set()` returns
  it; it is passed to `TileStore.promote_pending(loaded)` and `TileStore.evict(protect)`.
- A tile in the **loaded scene set** is never replaced or deleted. A newer version is
  downloaded into `pending/<z>/<x>/<y>/` and stays there.
- A pending version is promoted (rename `tiles/…` → `.old`, `pending/…` → `tiles/…`, delete
  `.old`) when the tile is not loaded: at the next session start, after unloading, or in the
  menu. `recover()` at start finishes or undoes a half swap, as `RegionDownload` does today.
- Neighbours may therefore have different versions for a while. A seam step between two
  versions is accepted (rare: both edges come from the same inputs within the influence
  radius; ADR 0018 skirts hide cracks). On a session start the downloader promotes the whole
  load set before it loads.

#### 4.7 Disk cap, LRU and offline pins

- Setting `world_cache_gb` defaults to **5 GB** (ADR 0012/0016), with a minimum of 0.5 GB and
  "unlimited" allowed. The heads, indexes, catalogue and overview do not count against it.
- Eviction removes RETIRED tiles first, then the least recently used by `lru.cfg` (a tile
  is "used" when it is loaded or downloaded). It runs after a session ends, after a sync, and before a download that would
  exceed the cap. It **never** evicts the loaded scene set (§4.6), the current load or
  prefetch set and the corridor of a running session, pending versions, or pinned tiles.
- **"Make line available offline"** (line page): pins the union of the line's variant tiles
  in `pins.json` and downloads them. Pinned tiles are kept up to date in the background (§4.3).
  Unpinning lets them age normally. If the pins exceed the cap, the settings show
  "Offline lines use X GB, more than the limit" and nothing pinned is evicted.

#### 4.8 Per-tile routes and stops (tile format contract)

Region builds today emit route pieces only for the lines named in `curated.toml` and number
them per region (manifest `lines[].tiles`). Area builds have no line list and are built in
chunks, so the contract changes with the next tile format minor (`docs/formats/tile-v0.md`):

- `build-tile` writes into `tile.json` a piece for **every** `route=bus|trolleybus|tram`
  relation with a way in the tile: `{osm_relation, ref, name, seq, points, lane_offsets}`.
  `seq` numbers the relation's separate passes through this tile in the relation's way order,
  so it is local to the tile. Points that leave the tile end exactly on the tile edge,
  quantised as in ADR 0012, so the two pieces of a crossing share their end point.
- The tile owns every stop and platform of those relations that lies inside it (by position,
  as today), keyed by OSM id.
- `from_store` stitches one variant without a global index. It starts at the piece of
  `variant.relation` in the start stop's tile that is nearest the stop. From each piece's end
  point it continues with the piece of the same relation whose start point is within 0.05 m
  in a neighbouring tile, transformed into the anchor frame. Stops follow the variant's
  `stops` order, matched by OSM id. If the catalogue `osm_id` is 0 (unknown) or no tile stop
  has it, the stop matches by name within 50 m of its catalogue position (as `line_start.gd`
  does today). An unmatched stop is skipped with a log warning.
- The route is built **incrementally**. If the next tile is not installed or not loaded yet
  (MISSING, PENDING, or still downloading), the route stays **open** at that end. There is no
  message, and guidance continues up to the open end. When `TileDownloader.tile_ready` or the
  tile's load completes, `TileWorld` extends the route from the open end and keeps the route
  distance already driven.
- Only when the next tile **is installed and loaded** and has no matching piece does the
  route end there (neighbours from different snapshots, or a relation edited between builds).
  Route guidance and the autopilot stop at that point. The HUD says "Route data inconsistent
  ahead", and the downloader moves both tiles' updates to the front of the queue.

#### 4.9 Contracts between the game modules

| Module | API (signals in *italics*) |
|---|---|
| `world/cdn/world_sync.gd` (`WorldSync`, autoload) | `sync()`, `state() -> {source, generation, generated, last_sync, online: bool, error}`, `check_reachable() -> {ok, ms, error}` (one head request), `disk_usage() -> {tiles, pending, index, catalogue, overview}` bytes, `clear_cache(keep_pins: bool)` (false also empties `pins.json`, §5.6), `index() -> TileIndex`, `catalogue() -> CatalogueSource`; *`synced`, `failed(reason)`, `offline_warning(last_sync)`* |
| `world/cdn/tile_index.gd` (`TileIndex`) | `has(id)`, `entry(id) -> Dictionary`, `ids_in(rect, cc := [])`, `generation`; parses single-file and shard forms |
| `world/cdn/tile_store.gd` (`TileStore`) | `status(id) -> CURRENT/OUTDATED/PENDING/MISSING/TOO_NEW/RETIRED/UNAVAILABLE` (RETIRED = installed and listed in `retired` (§1.3); MISSING = in the index, not installed; TOO_NEW = in the index but its `min_game` is above the game version, not installed; UNAVAILABLE = not in the index, not installed; PENDING = installed and a newer verified version waits in `pending/`), `installed_version(id)`, `paths(id)`, `promote_pending(loaded: Array)`, `evict(protect: Array)`, `pin(line_id, tiles)`, `unpin(line_id)`, `used(id)` |
| `world/cdn/tile_downloader.gd` (`TileDownloader`) | `want(ids: Array, priority: int)`, `cancel_all()`, `progress() -> {tiles, bytes, total_bytes}`; *`tile_ready(id)`, `tile_failed(id, reason)`, `idle`* |
| `world/cdn/needed_set.gd` (`NeededSet`) | §4.4 |
| `catalogue/line_availability.gd` (`LineAvailability`) | `variant_status(variant) -> {state: LOCAL/DOWNLOADABLE/UNAVAILABLE, missing: Array, bytes_total: int, bytes_local: int}` (§2) |

`TileWorld` takes its tiles from `TileStore`, asks `TileDownloader` through `NeededSet` and exposes `scene_set()` (§4.6).
The menus use only `WorldSync`, `TileStore`, `LineAvailability` and the existing `VehicleCatalog`
and mod modules.

### 5. UI flows

The menus follow `docs/ui/menu-guidelines.md` (MenuStack, MenuScreen, amber primary action).
The home screen entries become **Fahren · Karte · Mods · Einstellungen · Beenden**. "Linien"
merges into Fahren, and "Welt ansehen" becomes Karte → tap → fly.

#### 5.1 Karte (map menu)

- A 2D top-down Web-Mercator map with pan (drag, stick), zoom (wheel, triggers) and a search
  field for places and lines.
- The background is the coarse overview layer (§5.5). z14 tiles from the index and the store
  are drawn over it with status colours:
  - **green** = installed and current (also while a newer version waits in `pending/`);
  - **amber/orange** = installed, newer version in the index;
  - **grey** = in the index, not downloaded;
  - green with a dashed outline = installed but retired from the index (RETIRED, §1.3);
  - no overlay = not built.

  Pinned tiles get a pin mark. Tiles excluded by `min_game` (`TOO_NEW`) are hatched.
- A tap or click on a tile opens a panel: tile status, size, countries, lines through it.
  Actions: **"Hier umsehen"** (download the 3×3 if needed, then start fly mode at the tile
  centre; the default bus waits at the nearest stop of the tile, as today's "Welt ansehen")
  and "Herunterladen"/"Entfernen" for that tile's 3×3.
- The legend and the cache usage ("2.1 of 5 GB") sit in the footer.

#### 5.2 Fahren → line picker

- Filters: country → region (state → municipality, catalogue `regions`), mode, free-text
  search (ADR 0017 fields), toggles "nur fahrbare" (default on), "offline verfügbar", "neu".
  Sort by ref (natural), name, length.
- A row shows the ref badge in the line colour, the name, from – to, and a status chip:
  "offline ✓" / "↓ 34 MB, davon 12 MB lokal" (§2) / "nicht verfügbar" / "OSM-Route
  unvollständig ⚠".
- The **line page** shows:
  - a line map: the overview background, the variant's tiles in status colours, stops as
    dots in route order;
  - a direction selector (one entry per variant: "→ Jäger im Tal"); the drive starts at the
    **first stop of the chosen direction**;
  - **line info**: length (`length_m`), stops (`stop_count`), est. time (`length_m / 5.5
    m/s` ≈ 20 km/h scheduled speed, rounded to 5 min), climb (`climb_m` or "—"), "schon
    gefahren (3×, zuletzt 2026-12-04)" or "**neu**". "New" means the line became drivable
    since the player last opened the picker.

  Actions: "Offline verfügbar machen" / "Offline entfernen", and primary **"Weiter"** → bus
  page. There is no stop picker and no list of all stops any more; a free start anywhere is
  Karte → tile → "Hier umsehen" (fly mode, §5.1). Depots are not start places for now.

#### 5.3 Bus page

- A list of installed buses (`VehicleCatalog`: the bundled default + `user://vehicles/*`).
- A detail pane shows `package.toml` `name`, `description`, `authors`, `license`, `version`.
- A **turntable**: a SubViewport with the package model rotating slowly (drag to turn,
  stick on gamepad). Neutral studio light with no world.
- "Mehr Busse…" → Mods. The primary action is **"Losfahren"**. It computes the needed set for
  the start stop, shows the loading screen until the load set is installed, and then starts.

#### 5.4 Mods

- The existing mod browser (ADR 0015 §8, `menu/mod_browser.gd`) with three actions per
  package: **Herunterladen** / **Aktualisieren** (when a newer non-withdrawn release exists) /
  **Löschen** (confirmation; deleting the selected bus selects the default bus).
- An "Updates (n)" filter is added.

#### 5.5 Overview layer

- Rasters `overview/1/<z>/<x>/<y>/<sha256>.webp` at z6 and z10, 256 px, named by an overview
  index `{format: "omniabus-overview-index", levels: {"6": {"6/x/y": {sha256, size}}, …}}`
  that the head names. **Decided style:** an own simple OSM render with four layers only —
  water, forest, settlement (residential/commercial/industrial land use and building
  density) and main roads (motorway to secondary) — on a neutral land colour. No hillshade,
  no orthophotos (decided). A later far-horizon LOD in the game may reuse the z10 level.
- **Extent and cadence:** z6 and z10 for the countries in `ci/catalogue.toml` (first:
  Austria), rendered weekly by `publish-catalogue.yml` from the same extracts as the
  catalogue (§2). It is the lowest priority of work package 1. Until the overview index exists, the client
  draws a plain background with one rectangle per country: the extent of the index tiles
  with that `cc`, merged with the `bbox` of that country's catalogue lines. The catalogue
  `regions` have no geometry.

#### 5.6 Diagnose (settings)

A page under Einstellungen → "Diagnose" (`WorldSync` APIs, §4.9):

- data source (CDN or developer source, §4.1) and **CDN reachable** (result and latency of
  one head request, "Jetzt prüfen");
- head **generation** and its `generated` time, **last successful sync**, last error;
- **disk use** split into tiles, pending, index, catalogue, overview, against the cap;
- **"Cache leeren"**: deletes all tiles, pending versions and partial downloads except those
  of offline lines; pins and their tiles stay. A second confirmation offers "inklusive
  Offline-Linien", which also empties `pins.json` (every line is unpinned), so the background
  update (§4.3) does not fetch them again. The head, index and catalogue stay in both cases. Only available in the menu, never while a world scene runs.

### 6. Line, bus → session

1. The player picks a line variant (direction) and a bus; the start stop is the variant's
   first stop.
2. `NeededSet.compute(start tile, start tile, heading of the first route segment, 0, corridor, route_index
   of the start stop's tile (§4.4))` runs.
3. The loading screen waits until **load** is installed: promote pending, download missing.
   Outdated tiles in load are updated first only if online and they are under 50 MB;
   otherwise the old version plays.
4. The scene starts. `prefetch` and `corridor_rest` continue in the background (§4.5).
   `driven.cfg` is updated when the player reaches the last stop or drives ≥ 50 % of the
   route.

### 7. Bundling

- The game bundles exactly one vehicle, `res://vehicles/default/`.
- `game/vehicles/official.toml` and `tools/fetch_official_packages.py` are removed in work
  package 3. The Linz AG bus (`OmniaBus/bus-linz-ag`) is listed in the mod index like any mod
  (mod-index pull request, `v0/index.json`).
- A saved setting `vehicle` that names a package that is not installed falls back to the
  default bus with the notice "Bus nicht installiert — unter Mods herunterladen".
- No tiles and no catalogue are bundled. `game/catalogue/bundled/` and
  `tools/catalogue/make_bundled_catalogue.py` are removed, and tests use fixtures under
  `tests/fixtures/` only (e.g. a new `tests/fixtures/catalogue/`).

### 8. Migration

| Today | After |
|---|---|
| CDN release 2: `latest/world-1.json` → release index → manifest `8/138/88` → 24 tiles | Left in place, unchanged, until the new client is merged; then frozen (no new releases). It is **frozen** when work package 2 is merged. No game build that reads it has been released (0.1.x exists only as developer builds from `main`), so nothing outside development depends on it after the freeze; until then GC keeps the newest `world-1` release regardless of age. The 90-day retention clock starts at the freeze, not at the first `index-1` head. |
| `publish-world.yml` + `ci/curated.toml` | `build-tiles.yml` + `ci/build-areas.toml` (area `linz`). **Rollout order:** the first dispatch builds only line 38 (`line: "linz:r1148642"`, the route + 1 ring tiles of both variants) and publishes `latest/index-1.json` generation 1; then `publish-catalogue.yml` once (§1.1); then the rest of the area (`areas: "linz"`, 90 tiles; line 38's tiles are skipped as unchanged). Parts that are byte-identical with release 2 are not uploaded again (same keys). |
| `RegionDownload`, `user://tiles/<id>/` | Removed from the start flow. After the first **successful** sync, `TileStore.adopt_regions()` moves every tile of `user://tiles/*/manifest.json` that is in the index into `user://world/1/tiles/…`: with `v` of the index entry if all part hashes match (current), else with `v: 0` (outdated but playable, updated by the normal rules). Only tiles the index does not list are deleted, and the region dir after it is emptied. Offline (no index yet) nothing is adopted or deleted: the old region dirs stay untouched until a sync succeeds, and since no index exists the start falls under the "no local head" error of §4.2. |
| `PlaceCatalog` (start places from local tiles, every stop per direction) | Removed. Start = first stop of the chosen line direction (§5.2); free start via Karte + fly mode. The `~/OmniaBus/data/tiles` scan is replaced by the developer source (§4.1); `OMNIABUS_TILE` remains only as the debug-only loader of the synthetic region-dir fixtures (§4.1). |
| Bundled Linz catalogue | Catalogue from the CDN (weekly), or from the developer source (§4.1), which replaces `OMNIABUS_CATALOGUE`. |
| `official.toml` (Linz AG bus bundled) | Default bus only, Linz AG bus in the mod index (§7). |
| Line browser "start only on a local place" (`line_start.gd`) | `LineAvailability` (§2) plus the needed set. |

### 9. Work packages

The three packages can be built in parallel against the contracts above. Fixtures make
packages 2 and 3 independent of a live CDN.

1. **CDN + jobs [importer]**
   - `ci/build-areas.toml`, `build-tiles.yml` (plan / sources / build / publish /
     simulate), the index merge and `v` rule, `ci/compat.toml`.
   - `publish-catalogue.yml` (weekly), the additive catalogue field `climb_m`.
   - `retire-tiles`, GC update (heads as roots), overview rasters in `publish-catalogue.yml`
     (last), `omniabus-import publish-local <dir>` (developer source, §4.1).
   - Deliverables: the live `latest/index-1.json` (line 38 first, then Linz, §8), and a
     fixture generator that writes a mini CDN tree (head + index + parts + catalogue) for
     the game tests.
   - Contract: §1, §2, §3, and the per-tile route pieces of §4.8 (next tile format minor).
2. **Game data layer**
   - `WorldSync`, `TileIndex` (single + shard form), `TileStore` (layout §4.1, swap rule,
     LRU, pins, `adopt_regions`), `TileDownloader`, `NeededSet`, `LineAvailability`.
   - `WorldRegion.from_store`, and `TileWorld` streaming via the needed set, the corner
     indicator and early warning.
   - Developer source (§4.1) replacing `OMNIABUS_CDN_URL`, `OMNIABUS_CATALOGUE`,
     `PlaceCatalog` and `OMNIABUS_TILE` for real data; real-data tools switch to
     `OMNIABUS_START`; `OMNIABUS_TILE` stays debug-only for the synthetic fixtures (§4.1).
   - Tests against the fixture CDN through the developer source.
   - Contract: §4.9 APIs, the §1 formats, §4.8 stitching.
3. **Game menus**
   - Home entries, Karte (§5.1, with the overview fallback), the line picker and line page
     (§5.2), the bus page with turntable (§5.3), and mod actions plus updates (§5.4).
   - Settings for cache size and countries, the diagnostics page (§5.6), the offline
     warning/error screens (§4.2), and bundling cleanup (§7).
   - Builds against stubs of the §4.9 APIs, then the real ones.

Order of merging: (1) can go live first. Release 2 stays until (2) is merged, and (3) merges
after or together with (2).

### 10. Out of scope

- **Signing** (ADR 0016 phase 2). The head's `generation` gets its upper bound and
  signature then.
- **Game self-update.** `min_game` only tells the player to update.
- **Client-triggered builds** (ADR 0017 §4). If they return, a build service adds tiles to the
  same index through the same publish step. The client contract (§1, §4) does not change.
- Timetables (GTFS), multiplayer pinning of an index generation, and community mirrors.

## Consequences

- The game holds no world knowledge of its own. Coverage grows by editing one TOML file in the
  importer and dispatching a run. The CDN shows exactly what exists.
- Tiles are built only where the maintainer draws rectangles. Lines outside them show as "not
  built yet" until an area is added.
- One small mutable object (`latest/index-1.json`) and a generation number make the start sync
  one conditional request. Austria-scale index sizes are handled by sharding without a client
  change.
- The swap rule and the per-tile versions allow mixed tile versions in a session. Seam steps
  between versions are a known, accepted artefact.
- ADR 0017's Worker, Durable Object, `tile-builder` repository, recipes and folds are not
  built now. That removes the largest infrastructure risk and the sharpest GitHub-terms
  question.
- The first start needs a network connection. Without one, nothing can be driven (by
  decision).
