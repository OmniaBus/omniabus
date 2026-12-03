# ADR 0017: On-demand tiles and a worldwide line catalogue

- **Status:** Proposed
- **Date:** 2026-12-03
- **Builds on:** ADR 0006 (tiles via CDN), ADR 0011 (imagery via CDN), ADR 0012 (z14 grid,
  content-addressed parts, region manifests, releases, ODbL), ADR 0014 (regional styles,
  asset packs), ADR 0016 (Cloudflare R2, URL layout, publishing, GC, phases) — all accepted.
- **Would amend (on acceptance):** ADR 0012 (a data release is split into a *recipe* and the
  *releases* that list tiles built from it) and ADR 0016 (new key types, a build host, sources
  stored per recipe). Details in "Relation to other ADRs".

## Context

ADR 0012 and 0016 assume that a data release is **built in full before it is published**: the
release job builds every tile, writes the region manifests, the release index and the head.
That works for Linz and still for Austria (~32 000 z14 tiles), but not for the world:

- **Build time.** One z14 tile takes ~2 min on a CI runner (line-38 tile today, before the
  compact formats). Austria alone is ~32 000 × 2 min ≈ **1 070 runner-hours** per data
  release; the populated land of the world is a few million z14 tiles. Rebuilding that every
  month (fresh OSM data) is out of reach for a volunteer project.
- **Waste.** Players drive a tiny fraction of the world. Almost every pre-built tile would
  never be downloaded.
- **Discovery.** The menu lists start places of *local* tiles only (`place_catalog.gd`).
  A player in Lyon or Osaka has nothing to choose from.

The maintainer proposed (2026-12-03) to turn this around:

1. **Line catalogue:** rarely (monthly) extract all bus lines worldwide from OSM and publish a
   compact catalogue per country on the CDN. The game shows the lines sorted and searchable
   (country → city → line).
2. **On-demand tiles:** the client asks for the tiles it needs. If the CDN has them, it
   downloads them; if not, the request triggers a build, and the result is cached on the CDN
   for everyone.
3. **Policy** (agreed with the coordinator): load the own tile + one ring (3×3); request one
   ring further (5×5) as the trigger; when a line is selected, pre-build its route in the
   background; start once the 3×3 around the start point is ready.
4. **No own server**, if possible: a small Cloudflare Worker takes requests and starts a
   GitHub Actions job in the importer repository, which builds and uploads.

This ADR works that idea out, checks the timing, names the risks and lists the decisions the
maintainer has to take. It decides nothing about the tile format itself (ADR 0012) and keeps
ADR 0016's URL layout, trust model and phases.

## Terms

| Term | Meaning |
|---|---|
| **Recipe** | Everything a tile is built from: format version, importer version (tag + commit), OSM snapshot (timestamp / replication sequence), DEM source set and its version, the style rules, and — per z8 region — a digest of the overlay entries that affect it. Identified by a sha256 (`recipe id`). Same recipe + same tile id ⇒ the same bytes (see §6). |
| **Tile entry** | A small JSON document for one tile under one recipe: tile id, recipe id, and size + sha256 of every part (the same data a region manifest holds per tile, ADR 0012). Written **once**, after its parts. |
| **Release** (ADR 0016) | A head → release index → region manifests chain. In this ADR a release names one recipe and lists the tiles built from it *so far*; new releases of the same recipe only add tiles ("fold", §2). |
| **Warm set** | Tiles that were requested recently (last 90 days) or lie on lines players selected; rebuilt eagerly when the recipe changes (§2). |
| **Load set / request set** | The 3×3 tiles the client keeps loaded / the 5×5 (plus look-ahead) it asks the build service for (§3). |

## Options

| | **A. Pre-generate per country** (ADR 0012/0016 as they are) | **B. On-demand: Worker + GitHub Actions** (maintainer's idea) | **C. On-demand: own build server (VPS)** | **D. Hybrid of A and B** |
|---|---|---|---|---|
| What is built | Every tile of the chosen countries, every release | Only requested tiles (+ warm set on recipe change) | Only requested tiles | Curated countries in full (Austria first), everything else on demand |
| Coverage | Only the chosen countries | Whole world (where OSM has data) | Whole world | Whole world |
| Wait for the player | None inside the countries; outside: nothing to drive | First visit of an area: ~3–4 min; then none | First visit: ~2–3 min (no CI start, sources on local disk) | None in curated countries; elsewhere as B |
| Build cost | Austria ~1 070 runner-hours per release (free on public repos, but ~2 days on 20 runners); world impossible | ~2 runner-minutes per requested tile; free on public repos | VPS ~5–15 EUR/month (4–8 vCPU, 160–240 GB disk) | as A for curated + as B |
| Storage (R2) | Austria ~25–40 GB per release (ADR 0016) | Grows with what players visit (~1 MB per urban z14 tile) | as B | as A + B |
| Infrastructure | Release job only (exists as template) | + Worker, Durable Object, GitHub App, build workflow | + server to secure, patch, monitor; R2 credentials on a server; single point of failure | as B |
| Trust model of ADR 0016 | Unchanged | Unchanged in phase 1; unfolded tiles only from `cdn.omniabus.org` in phase 2 (§4) | as B | as B |
| Main risk | Doesn't scale; stale data (monthly rebuilds too expensive) | GitHub's Actions terms (§4, "GitHub terms"); CI queue at peaks | Maintainer pays and operates a server | Two paths to maintain (but they share everything except the trigger) |

A worker on **Cloudflare Containers** (the importer as a container started by the Worker)
would remove the GitHub dependency without an own server; it is a paid, young product with
small disks — worth re-checking if B runs into the limits of §4. **Community build workers**
(volunteers run the importer) need a way to trust results that someone else built; that is
possible later by comparing two independent builds (determinism, §6), not now.

## Decision (proposed)

**Option D:** on-demand building (B) as the general mechanism, with curated regions that are
built in full by the normal release job (Linz now, Austria once the formats are stable).
Both write the same tile entries, so the client does not care how a tile was made.

### 1. Line catalogue

- **Source:** OSM `type=route` + `route=bus` relations (also `trolleybus`, later `tram` etc.
  under the same scheme), grouped into lines by their `route_master` (a line with its
  variants/directions). Fields: `ref`, `name`, `network`, `operator`, `from`, `to`,
  `colour`, length, number of stops, bbox, and the **stops** (name + position as integer
  micro-degrees) so the player can pick a start stop without any tile.
- **Region path:** country (admin level 2) → state (the level each country uses) →
  municipality, taken from the boundaries that contain the majority of the line's stops;
  lines crossing municipalities also list the others (`also_in`), so "Linz → 38" and
  "Leonding → …" both find their lines.
- **Tile list:** every z14 tile the route touches **plus one ring** — what the client asks to
  pre-build (§3). Delta-coded, typically a few dozen ids per line.
- **Quality flags:** the job checks the relation (PTv2 order, gaps, stops without a platform,
  unnamed stops). Lines with a gap (like relation 32271 of line 33 today) are listed but
  marked "route incomplete in OpenStreetMap", with a link to the relation, so players can
  fix the data upstream.
- **Size:** a few hundred thousand route relations worldwide (to be measured by the
  prototype); ~200–400 bytes per line variant with its stops before compression. Austria is a
  few thousand variants, i.e. a few hundred KB zstd-compressed per country; a game that only
  wants Austria downloads only Austria.
- **Delivery:** one content-addressed file per country
  (`catalogue/<major>/<sha256>.<cc>.json.zst`) and a small country list
  (`catalogue/<major>/<sha256>.index.json`: country code, names, line count, sha256). The
  **release index names the country list** (new field `catalogue`), so catalogue and tiles
  come from the **same OSM snapshot** and the tile lists in the catalogue match the tiles.
- **Cadence:** monthly, with the recipe change (§2). Timetables stay a separate layer
  (ADR 0012); the catalogue only says which lines exist.
- **In the game:** a line browser next to today's start-place list: country → city → line,
  free-text search over ref/name/from/to/operator, then a stop. Today's local start places
  stay (curated tiles, test track).

### 2. Recipes, releases, versioning and invalidation

- **Every tile is addressed by recipe + tile id.** The tile entry lives at a deterministic,
  listable path:
  `tiles/<major>/r/<recipe id>/<z>/<x>/<y>.json` (parts stay where ADR 0016 puts them:
  `tiles/<major>/<z>/<x>/<y>/<sha256>.<part>.zst`). A client that knows the recipe can look a
  tile up without any manifest.
- **The release index names the recipe** (new field `recipe`, with its inputs in clear text
  for the ODbL note) and, for z8 regions whose overlay or style rules differ, a per-region
  digest. The effective recipe of a tile is `sha256(recipe, region digest)` — so an overlay
  change in Linz re-builds Linz, not the world.
- **Lookup order in the client:** the region manifest of the current release (one download
  per ~100 km region — fast for curated and already folded areas) → the tile entry path of
  the current recipe → ask the build service (§4).
- **Fold:** a scheduled job (daily) lists the new tile entries of the current recipe, writes
  new region manifests that include them, and publishes a **new release with the same
  recipe** through ADR 0016's normal pipeline (release number +1). This keeps ADR 0016
  intact: everything a release references — the parts *and* the tile entries — is in its
  `.objects` list, GC works as before (a tile entry older than the 7-day grace period has
  long been folded), and phase-2 signatures cover folded tiles. The fold job fails visibly
  if it has not run for 3 days, well inside the grace period.
- **Write-once:** tile entries and parts are uploaded with `rclone copy --immutable`. A second
  build of the same tile must produce identical bytes (§6); if it does not, the upload fails,
  the first version stays, and the mismatch is reported as a determinism bug. A wrong tile is
  never overwritten — it is fixed by a new recipe (importer patch release).
- **Recipe change** (monthly OSM refresh, importer release, DEM set change, style change):
  1. The source job (§5) prepares the new snapshot and the catalogue.
  2. The release job builds the **warm set** under the new recipe (requested in the last
     90 days, or on a line selected in that time; the Worker keeps these counters, §4) and
     the curated regions.
  3. Only then the new release (new recipe) goes live. Unchanged tiles cost upload nothing:
     identical bytes have identical hashes, so `rclone --immutable` skips them.
- **Stale while rebuilding:** a client never mixes recipes inside its load set (seams would
  not match). If a tile of the new recipe is missing but the **whole** request set exists
  under the previous recipe (still on the CDN for 90 days, ADR 0012), the client drives that
  session on the previous recipe and requests the new tiles in the background. A cold area
  therefore waits only when it was never built at all.
- **Format majors** behave as in ADR 0012: a new major is a new recipe space
  (`tiles/<major+1>/…`); the old one is kept for the deprecation window; nothing is
  auto-converted.

### 3. Request policy (client)

Base tile at Linz: z14 ≈ **1.63 km**. Time to cross one tile: **50 km/h ≈ 117 s**,
**80 km/h ≈ 73 s**.

- **Load set:** own tile + 1 ring (**3×3**). Crossing an edge adds 3 tiles, a corner 5.
- **Request set:** own tile + 2 rings (**5×5**). Crossing an edge adds 5 requested tiles, a
  corner 9. A tile already built is just downloaded.
- **Timing.** A tile requested when it enters the 5×5 joins the load set after the player
  crossed **one** more tile (soft deadline: 117 s at 50 km/h, 73 s at 80 km/h) and is
  physically reached after **two** (hard deadline: ~3.3 km — 235 s at 50 km/h, 147 s at
  80 km/h). The build pipeline needs CI start (30–60 s) + build (~120 s) + upload and download
  (~15–30 s) ≈ **165–210 s**, with the 5–9 new tiles built in parallel. So the 5×5 is enough
  in town; **at 80 km/h on a cold road the player would reach unbuilt land**. Therefore:
- **Look-ahead (proposed addition):** above ~40 km/h the client also requests the third ring
  in a 3-tile-wide cone along its heading (hard deadline ~4.9 km: 220 s at 80 km/h). Cost: up to
  3 more tiles per crossing; only cold tiles cost a build.
- **Selected line:** the client sends the **line id** (not a tile list); the service takes the
  route's tile list from the catalogue (§1) and builds it in route order, starting at the
  chosen stop. Driving the line then never waits once the start is ready, because every route
  tile already has its ring.
- **Start:** allowed once the 3×3 around the start stop is ready. A progress screen shows
  tiles ready / building / queued with an estimate; the rest of the line builds in the
  background.
- **Free driving** (no line): ring rule + look-ahead only.
- **First start in a brand-new region:** a one-time wait of a few minutes (9 tiles in
  parallel ≈ one build ≈ 3–4 min), with the same progress screen.
- **Far view (future, not decided here):** a coarse terrain LOD (ADR 0012 z12/z10/z8
  pyramid) can be built and requested the same way, so the horizon is not empty while near
  tiles build.

### 4. Build service

```
game ──POST /v0/request──▶ Worker (build.omniabus.org) ──▶ Durable Object per z8 region
                              │  R2 binding: entry exists?        │ dedupe, queue, budgets
                              │                                  ▼  every ~15 s, one batch
                              │                     GitHub API: workflow_dispatch (ref main)
                              ▼                                  ▼
game ◀── GET /v0/status ── Worker ◀── callback (done/failed) ── importer: build-tiles.yml
game ──GET tiles──▶ cdn.omniabus.org ◀── rclone --immutable ── publish job (env "publish")
```

- **Worker on `build.omniabus.org`** (one-level subdomain, ADR 0016's certificate note).
  `POST /v0/request` with `{major, recipe, kind: "start"|"ring"|"line", centre tile | line id,
  heading}` — the client sends a **centre and a kind**, the Worker computes the tile set
  itself, so a client cannot ask for arbitrary areas. Answer per tile: `ready`, `queued`
  (position, estimate), `building`, `failed` (reason) or `refused` (reason).
  `GET /v0/status` returns the same for a set of tiles; the client polls every ~10 s while it
  waits. The Worker never serves tile bytes — the CDN does, so the trust model of ADR 0016 is
  unchanged.
- **Existence check:** the Worker reads the tile entry key through an R2 binding (a Class B
  read; no build if it exists).
- **Durable Object per z8 region:** holds in-flight tiles (dedupe: a tile requested by 50
  players is built once), the queue with priorities **start > ring > line > warm set**, failure
  counts and the warm-set counters. Every ~15 s it dispatches one batch.
- **Dispatch:** `workflow_dispatch` of `build-tiles.yml` in the importer repository (later
  `world`), `ref: main`, inputs = recipe id and a compact tile list. The Worker authenticates
  as a **GitHub App** installed only on that repository with only **Actions: write** —
  `repository_dispatch` would need *Contents: write*, i.e. push access. A leaked Worker
  credential can therefore start builds, nothing else.
- **Workflow:** follows ADR 0016 §4 — build jobs without secrets (a matrix: one job per z8
  shard, up to 20 in parallel, each building several tiles on its 4 vCPUs), then one publish
  job in environment `publish` that uploads parts, then entries (entry last, so an entry never
  points to missing parts). Inputs are untrusted: validated (regex, count, recipe = the live
  one or the one being warmed) before use and passed to scripts through `env:`, never
  interpolated into `run:`. The publish job reports `done`/`failed` per tile to the Worker
  (a shared secret in the environment); the Worker double-checks the entry in R2.
- **GitHub limits:** standard runners for public repositories are free (4 vCPU, 16 GB RAM,
  14 GB SSD), up to **20 concurrent jobs** per free organisation, 6 h per job; more jobs wait
  in the queue. At ~2 min per tile that is roughly **500–600 tiles per hour** at full use.
- **GitHub terms (risk):** GitHub's terms for Actions restrict it to producing, testing,
  deploying and publishing the repository's project and name "serverless computing" as not
  allowed. Building and publishing the project's own map data in batches is the former;
  but a build service triggered by players could be read as the latter. **The maintainer
  should read the current wording before accepting.** The design keeps an exit: the build
  workflow is a plain script, so the same jobs can run on a self-hosted runner, a VPS
  (option C) or Cloudflare Containers without changing the client or the Worker API.
- **Abuse and cost limits** (no accounts):
  - Requests are bounded by construction: a centre + kind (≤ 5×5 + cone ≈ 28 tiles) or a line
    id from the catalogue (lines with more than **200** tiles are built in route order up to
    that cap; the rest follows by the ring rule).
  - Per client IP (hashed, §9) and globally: request rate limits in the Durable Object and a
    **global build budget** (proposed: 5 000 tiles per day). Beyond it requests queue, and the
    client shows the queue position.
  - Tiles without land or OSM data in the shard are answered `refused` (sea) or built as
    cheap "empty" tiles where a ring touches the coast (decided by the importer).
  - Three failed builds of a tile under one recipe mark it `failed` until the next recipe;
    the failure opens (or comments on) one tracking issue per day, not one per tile.
  - **Turnstile** needs a browser widget that Godot does not have; it fits only a website
    form ("pre-build my region"). For the game, a small proof-of-work token per request can be
    added if floods appear (proposed: not at first).
  - Cloudflare **Workers Free** (100 000 requests/day, SQLite-backed Durable Objects) fails
    *closed* when exceeded — requests are refused, nothing is billed. Workers Paid
    (5 USD/month) only if the game outgrows it.

### 5. Source data per job

- **OSM:** the monthly **source job** (matrix over Geofabrik extracts, one country or
  sub-region per job — the whole planet does not fit a standard runner's disk) downloads each
  extract once, verifies its `.md5`, extracts the bus lines for the catalogue, and cuts
  **z8 source shards** (z8 bounds + 2 km buffer, complete ways and relations, `osmium extract
  --strategy=smart`) into R2 under `sources/osm/<snapshot>/<z8>/…`. A build job downloads only
  its shard (tens to a few hundred MB instead of a 4 GB country). The shards are also the
  **ODbL input** of the recipe (ADR 0012/0016 keep the OSM input per release) — stored once per
  snapshot instead of once per release.
- Option: shards for **all** regions every month (~80 GB per snapshot, simple, every region
  ready at once) or only for regions with requests in the last 90 days plus curated ones
  (cheaper; the first request in a new country waits for its shard, ~10–20 min).
- **DEM:** read only the tile window from cloud-optimised GeoTIFFs over `/vsicurl/`, as today
  for BEV: national 1 m DTMs where the recipe lists one (Austria: BEV ALS DTM), else
  Copernicus GLO-30 (AWS open data). GLO-30 is a *surface* model (buildings, trees); the
  importer must flatten it under building footprints and forests are a known artefact. The
  geoid grid (ADR 0007) is small and kept in the Actions cache.
- **Caching:** Actions cache (10 GB per repository) for the toolchain, the geoid and recently
  used shards; everything else from R2 (no egress fees).
- **Geofabrik fair use:** one download per extract per month from one job; no downloads per
  tile build.

### 6. Determinism and seams

On-demand building only works if a tile built alone today is **byte-identical** to the same
tile built next week in a batch on another runner — neighbours are built at different times,
and their shared edge vertices (ADR 0012 "Seams") must match.

- **Per-tile purity:** the importer's output for tile T is a function of (recipe, T) only.
  Every decision near T (road heights smoothed across the edge, junction outlines, terrain
  shaped to roads) may only use input within a fixed **influence radius** (e.g. 500 m), and
  the shard buffer (2 km) is larger than that. No state carries over between tiles of a batch.
- **Reproducible environment:** the build runs in a pinned container image (Python,
  numpy, GDAL, osmium versions); outputs are quantised integers (cm, ADR 0012); no
  order-dependent float reductions in decision code.
- **Tested:** CI builds sample tiles alone and in a batch, and the fold job re-builds a few
  random tiles per day and compares hashes; a mismatch blocks the next importer release.

### 7. Quality, overlays and ODbL

- **Auto-built regions are base layer only** (ADR 0004): generic or country styles (ADR 0014
  falls back from `at.ooe.linz` to `at` to the default), no landmarks. Overlays and POIs come
  where the community contributes them; such a region gets its own digest (§2) and is rebuilt
  when its overlay changes.
- The catalogue and the start screen mark a region **"generated automatically"** vs.
  **"curated"**, with a link to how to improve it (OSM upstream, `world` repo).
- **ODbL:** unchanged in substance (ADR 0012, 0016 §7). The release note names the recipe; the
  recipe's sources (`sources/world/<major>/r/<recipe>/`: release note, attribution, and the
  OSM shards it used) are kept as long as any release using that recipe is distributed.
  Attribution for OSM, the DEMs used (BEV, Copernicus with its required notice) ships with
  the release and is shown in the game.

### 8. Failure modes

| Failure | What the player sees |
|---|---|
| Build of a load-set tile fails | Message "this area could not be built" with the reason; the tile border acts as a soft barrier (the bus cannot leave built land). **No flat placeholder**: a flat plane at the wrong height makes cliffs at the seams. Optional later: a terrain-only fallback build (no roads/buildings), which almost never fails. |
| Build is late (queue, fast driving) | Countdown at the edge ("area ahead building, ~1 min"); the soft barrier until it is ready. |
| Worker or GitHub down | Everything already built keeps working (CDN only). New areas: message, retry with backoff. |
| CDN down | As ADR 0016: cached tiles keep working offline. |
| Determinism mismatch | Player sees nothing (first upload stays); maintainers get a failing check. |
| Line with OSM gaps | Listed with a warning; driving works, route guidance stops at the gap. |

### 9. Privacy

Requests reveal roughly **where a player is** (to ~1.6 km) and which line they picked; CDN
downloads do the same today (ADR 0016).

- No accounts, no client id, no telemetry in the request: centre tile or line id, kind,
  heading sector, game version.
- IP addresses are used only for rate limiting, as a hash with a daily rotating salt, kept
  in the Durable Object for at most 24 h. No request logs are stored beyond Cloudflare's
  defaults (Workers Logs off); the warm-set counters store tile ids and counts, not who asked.
- A setting **"Build new areas on request"** (default on, explained in the privacy notice);
  off = only already built tiles are used.

### 10. Costs (estimates, R2 and Cloudflare list prices of 2026-12, see ADR 0016 §3)

| Item | Linz/MVP | ~10 000 visited tiles (a country's worth) | ~200 000 visited tiles (popular cities worldwide) |
|---|---:|---:|---:|
| Tiles in R2 (~1 MB per urban tile, ×1.5–2 for recipes still in retention) | < 1 GB | 15–20 GB ≈ 0.10–0.15 USD/month | 300–400 GB ≈ 4.50–6 USD/month |
| OSM shards (all regions; ~3 snapshots retained) | — | ~240 GB ≈ 3.50 USD/month (only demanded regions: < 0.50 USD) | same |
| R2 operations (~6 Class A per tile) | free tier | free tier | ~1.2 M Class A once ≈ 1 USD |
| Workers + Durable Objects | free | free | free, or 5 USD/month (Paid) |
| GitHub Actions (public repo, standard runners) | 0 | 0 (~330 runner-hours) | 0 (~6 700 runner-hours, spread over time) |
| Monthly refresh of the warm set | 0 | 0 (~1 day of CI at full use per 10 000 tiles) | 0, but ~2 weeks of CI per month — the warm set needs a cap or a slower refresh cadence there |

So money is not the constraint for years; **CI throughput and GitHub's terms are**.

### 11. Dependencies and order of work

On-demand building needs tiles that can be built **one at a time**:

1. Tile format **0.5** (ADR 0012 step 2): zstd parts + manifests — the tile entry is the
   per-tile part of that manifest.
2. Tile format **0.7** (step 4): the real z14 grid with `enu-v1` frames and independent tiles;
   the importer gains `build-tile z/x/y --recipe …` from a shard, honouring §6.
3. Catalogue job + line browser (can start in parallel with 2: it needs only OSM).
4. CDN phase 1 live (ADR 0016) with the release job.
5. Build workflow (manual `workflow_dispatch` first — useful on its own for the maintainer),
   then the Worker and the client download/request manager, then the fold job.
6. Later: look-ahead tuning, far-view LOD, proof-of-work, alternative build backends.

## Consequences

- The world becomes playable wherever OSM has bus lines, without building it in advance;
  cost grows with what players actually visit.
- First visits of an area wait a few minutes once; the line browser and background
  pre-building hide most of it.
- The importer gets a hard **determinism contract** (§6), tested in CI; that also enables
  community build workers and mirrors later.
- ADR 0016's publishing model stays the single writer of releases; on-demand jobs only add
  immutable content and write-once entries, made visible to manifests and signatures by the
  daily fold.
- New moving parts: a Worker, a Durable Object, a GitHub App, two workflows (sources, build)
  and the fold job. Each fails "closed" (no build → message), never with wrong data.
- Dependence on GitHub Actions for builds (and on its terms); the build script stays portable.
- Release numbers rise daily (fold); with ADR 0016's limit of +100 per jump this is harmless.

## Relation to other ADRs (applied on acceptance)

- **ADR 0012:** "data release" is split into the **recipe** (inputs) and **releases** (which
  built tiles are listed); a release may list only part of a region. Region manifests grow
  with each fold.
- **ADR 0016:** new keys `tiles/<major>/r/<recipe>/<z>/<x>/<y>.json` (write-once),
  `catalogue/<major>/…`, `sources/osm/<snapshot>/…`; sources per recipe instead of per
  release number; release index fields `recipe`, `catalogue` and per-region digests; new host
  `build.omniabus.org` (Worker, no content). Phase 2: unfolded tile entries are accepted only
  over HTTPS from `cdn.omniabus.org`, never from a mirror; mirrors carry folded content only.
- **ADR 0006:** unchanged in spirit — the importer still builds tiles, on project
  infrastructure; the game still never reads raw sources.

## Decisions for the maintainer

1. **Approach:** on-demand building for the world + curated regions built in full (option
   D). *Recommendation: yes.* Alternatives: only pre-built countries (A), own VPS (C).
2. **Build backend:** Cloudflare Worker + GitHub Actions (`workflow_dispatch` via a GitHub App
   with only Actions: write), after the maintainer has checked GitHub's Actions terms.
   *Recommendation: yes, keep the build script portable;* fall back to a VPS or Cloudflare
   Containers if GitHub objects or throughput is too low.
3. **Request policy:** load 3×3, request 5×5, **plus a heading cone of the third ring above
   ~40 km/h**, line pre-build from the catalogue's tile list, start when the 3×3 is ready.
   *Recommendation: yes* — without the cone, fast roads in cold areas run into unbuilt land
   (§3 timing).
4. **Versioning:** recipe + write-once tile entries + daily fold into ADR 0016 releases;
   warm set (90 days) rebuilt before a new recipe goes live; per-session fallback to the
   previous recipe. *Recommendation: yes.*
5. **Recipe cadence:** monthly OSM snapshot (with the catalogue). *Recommendation: monthly;*
   an importer release may start a new recipe in between.
6. **Source shards:** all regions every month (~3.50 USD/month storage) vs. only demanded
   regions (cheaper, first request in a new country waits ~10–20 min). *Recommendation: only
   demanded + curated regions at first;* switch to all when there are players worldwide.
7. **Line catalogue** per country with stops and tile lists, linked from the release index,
   region path country → state → municipality. *Recommendation: yes.*
8. **Failed or late tiles:** soft barrier + message, no flat placeholder; terrain-only
   fallback later. *Recommendation: yes.*
9. **Abuse limits:** server-computed tile sets, per-IP and global budgets (5 000 tiles/day),
   200-tile cap per line, Workers Free plan as a hard cost cap; no Turnstile in the game,
   proof-of-work only if needed. *Recommendation: yes.*
10. **Privacy:** no accounts or ids, hashed IPs ≤ 24 h, setting to turn on-demand building
    off. *Recommendation: yes.*
