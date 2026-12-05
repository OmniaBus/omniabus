# ADR 0017: On-demand tiles and a worldwide line catalogue

- **Status:** Accepted (2026-12-04, by the maintainer: all ten recommendations; see
  "Decisions" at the end). Open action for the maintainer: read GitHub's current Actions
  terms (§4, "GitHub terms").
- **Partly superseded by [ADR 0019](0019-dumb-client-all-world-data-from-the-cdn.md)**
  (proposed 2026-12-05): §2 (recipes, entries, folds, warming), §4 (build service,
  client-triggered builds) and §5 (lazy shards) are replaced for now by one global tile index
  and build areas; §1 is kept with a weekly cadence, published through ADR 0019's head
  (`latest/index-1.json`); §3 is kept as amended by ADR 0019 §4.4 (prefetch instead of
  build requests, plus the line corridor); §6 stays.
- **Date:** 2026-12-03 (accepted 2026-12-04)
- **Builds on:** ADR 0006 (tiles via CDN), ADR 0011 (imagery via CDN), ADR 0012 (z14 grid,
  content-addressed parts, region manifests, releases, ODbL), ADR 0014 (regional styles,
  asset packs), ADR 0016 (Cloudflare R2, URL layout, publishing, GC, phases) — all accepted.
- **Amends:** ADR 0012 (a data release is split into a *recipe* and the *releases* that list
  tiles built from it) and ADR 0016 (new key types, a build host, sources stored per recipe).
  Details in "Relation to other ADRs"; both are marked *amended by 0017*.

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
| **Recipe** | The world-wide inputs a tile is built from: format version, importer version (tag + commit), OSM snapshot (timestamp / replication sequence), DEM source set and its version, the style rules. Identified by a sha256 (`recipe id`). |
| **Overlay digest** | Per tile: a sha256 over every overlay entry (ADR 0004) whose extent plus the importer's influence radius (§6) touches the tile; `base` if there is none. Pinned by the release's **overlay index** (§2). Recipe + tile id + overlay digest ⇒ the same bytes (§6). |
| **Tile entry** | A small JSON document for one tile: tile id, recipe id, overlay digest, and size + sha256 of every part (the same data a region manifest holds per tile, ADR 0012). Written **once**, after its parts. |
| **Release** (ADR 0016) | A head → release index → region manifests chain. In this ADR a release names one recipe and lists the tiles built from it *so far*; a **fold** (§2) publishes the same release again with more tiles. |
| **Warm set** | Tiles that were requested recently (last 90 days) or lie on lines players selected; rebuilt eagerly when the recipe changes (§2). |
| **Load set / request set** | The 3×3 tiles the client keeps loaded / the 5×5 (plus look-ahead) it asks the build service for (§3). |

## Options

| | **A. Pre-generate per country** (ADR 0012/0016 as they are) | **B. On-demand: Worker + GitHub Actions** (maintainer's idea) | **C. On-demand: own build server (VPS)** | **D. Hybrid of A and B** |
|---|---|---|---|---|
| What is built | Every tile of the chosen countries, every release | Only requested tiles (+ warm set on recipe change) | Only requested tiles | Curated countries in full (Austria first), everything else on demand |
| Coverage | Only the chosen countries | Whole world (where OSM has data) | Whole world | Whole world |
| Wait for the player | None inside the countries; outside: nothing to drive | First visit of an area: ~4–5 min; then none | First visit: ~3–4 min (no CI start, sources on local disk) | None in curated countries; elsewhere as B |
| Build cost | Austria ~1 070 runner-hours per release (free on public repos, but ~2 days on 20 runners); world impossible | ~2 runner-minutes per requested tile; free on public repos | VPS ~5–15 EUR/month (4–8 vCPU, 160–240 GB disk) | as A for curated + as B |
| Storage (R2) | Austria ~25–40 GB per release (ADR 0016) | Grows with what players visit (~1 MB per urban z14 tile) | as B | as A + B |
| Infrastructure | Release job only (exists as template) | + Worker, Durable Object, GitHub App, `tile-builder` repository, fold job | + server to secure, patch, monitor; R2 credentials on a server; single point of failure | as B |
| Trust model of ADR 0016 | Unchanged | Unchanged in phase 1; phase 2 adds a `build` signing role for unfolded tiles (§4) | as B | as B |
| Main risk | Doesn't scale; stale data (monthly rebuilds too expensive) | GitHub's Actions terms (§4, "GitHub terms"); CI queue at peaks | Maintainer pays and operates a server | Two paths to maintain (but they share everything except the trigger) |

A worker on **Cloudflare Containers** (the importer as a container started by the Worker)
would remove the GitHub dependency without an own server; it is a paid, young product with
small disks — worth re-checking if B runs into the limits of §4. **Community build workers**
(volunteers run the importer) need a way to trust results that someone else built; that is
possible later by comparing two independent builds (determinism, §6), not now.

## Decision

**Option D:** on-demand building (B) as the general mechanism, with curated regions that are
built eagerly — first in line of the warm set at every recipe change (§2) — instead of only
on request (Linz now, Austria once the formats are stable).
Both write the same tile entries, so the client does not care how a tile was made.

### 1. Line catalogue

- **Source:** OSM `type=route` + `route=bus` relations (also `trolleybus`, later `tram` etc.
  under the same scheme), grouped into lines by their `route_master` (a line with its
  variants/directions). Fields: `ref`, `name`, `network`, `operator`, `from`, `to`,
  `colour`, length, number of stops, bbox, and the **stops** (name + position as integer
  micro-degrees) so the player can pick a start stop without any tile.
- **Cross-border lines:** a country extract keeps only the members of a relation that lie
  inside it. The job therefore unions partial relations by relation id across all extracts
  of the snapshot (second pass) before it computes length, stops, tiles and quality flags;
  a line is listed once (under every country it serves) and flagged incomplete only after
  that union.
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
- **Size (to be measured by the prototype):** a few hundred thousand route relations
  worldwide. A variant with ~25 stops is ~0.6–1.5 KB raw (stop names + positions + tile list);
  a per-country stop table shared by all variants cuts that roughly in half. Austria (a few
  thousand variants) is then ~2–4 MB raw, ~0.5–1 MB zstd; a game that only wants Austria
  downloads only Austria.
- **Delivery:** one content-addressed file per country
  (`catalogue/<major>/<sha256>.<cc>.json.zst`) and a small country list
  (`catalogue/<major>/<sha256>.index.json`: country code, names, line count, sha256). The
  **release index names the country list** (new field `catalogue`), so catalogue and tiles
  come from the **same OSM snapshot** and the tile lists in the catalogue match the tiles.
  The release index must list them in its `.objects` (ADR 0016 `check-objects`).
- **Per-line tile lists** are also written as tiny write-once objects
  (`catalogue/<major>/<snapshot>/lines/<line id>.json`), so the Worker resolves a line
  request with one small read instead of parsing a multi-MB country file (Workers Free has
  10 ms CPU per request). They are listed in the release's `.objects` like the country
  files, so GC keeps them (a few hundred thousand Class A writes per month, §10).
- **Cadence:** monthly, with the recipe change (§2). Timetables stay a separate layer
  (ADR 0012); the catalogue only says which lines exist.
- **In the game:** a line browser next to today's start-place list: country → city → line,
  free-text search over ref/name/from/to/operator, then a stop. Today's local start places
  stay (curated tiles, test track).

### 2. Recipes, releases, versioning and invalidation

- **Every tile is addressed by recipe + tile id + overlay digest.** The tile entry lives at a
  deterministic, listable path:
  `tiles/<major>/r/<recipe id>/<z>/<x>/<y>/<overlay digest>.json` (parts stay where ADR 0016
  puts them: `tiles/<major>/<z>/<x>/<y>/<sha256>.<part>.zst`). Headers as for immutable
  objects (ADR 0016 §2) — an entry never changes once written. A `404` must never be cached:
  when ADR 0016's optional cache rule is added, it gets a status-code TTL of 0 for `404` under
  `tiles/*/r/*`, otherwise a tile that was just built would stay invisible.
- **The release index names the recipe** (new field `recipe`, with its inputs in clear text
  for the ODbL note) and the **overlay index** (new field `overlay`: a map
  `"8/x/y" → {sha256, size}` like `regions`, listed in the release's `.objects`).
- **Overlay index:** per z8 region a content-addressed file (`overlay/<major>/<sha256>.json`)
  mapping every tile that has overlay entries to its digest, and each digest to the overlay
  entries (by sha256) it covers; every other tile uses `base`. Only the release job writes
  it, from a `world` commit. The Worker takes a tile's digest from the live overlay index and
  passes digest + entries to the build job, so a build never reads "the current overlay" —
  the digest in an entry path always matches what was built.
- **Overlay changes** are published like a fold (see "Fold" below): new overlay index, and
  region manifests from which every row whose digest no longer matches is **dropped** (the
  client also ignores a row whose digest differs from the overlay index). Curated regions
  are rebuilt by the release job before it publishes; elsewhere the dropped tiles are
  rebuilt on request. A change in Linz re-builds only the Linz tiles within the influence
  radius of the change, not the world — and because the digest covers the influence radius,
  two neighbours that share a seam always see the same overlay entries, also across z8
  borders.
- **Lookup order in the client:** the region manifest of the current release (one download
  per ~100 km region — fast for curated and already folded areas) → the tile entry path of
  the current recipe and the tile's overlay digest (from the overlay index) → ask the build
  service (§4).
- **Fold:** a scheduled workflow **in the release repository** (importer now, `world` later —
  the single writer of releases, ADR 0016; concurrency groups are per repository, so it
  shares `cdn-publish-<bucket>` with release and overlay publishing there; a fold dropped by
  GitHub's cancel-pending rule simply runs the next day) — daily, only when there are new
  entries — lists the new tile
  entries of the current recipe, writes new region manifests that include them, and
  publishes the **same release again** through ADR 0016's normal pipeline: a new release
  index and head with the same `release` number and a higher **`fold` serial** (new head
  field). Release numbers therefore still change only with a new recipe (~monthly), so ADR
  0016's "at most +100" bound means ~8 years offline, not ~100 days. No-rollback compares
  `(release, fold, generated)` (phase 2 re-signs keep `fold` and only advance `generated`);
  the +100 bound applies to `release` only. ADR 0016's publish check is amended accordingly:
  a fold needs the live `release` (same recipe) and a higher `fold`; a new recipe needs a
  higher `release`. A fold takes **only entries whose overlay digest matches the overlay
  index of the release it publishes** — at most one per tile, so rows dropped by an overlay
  change (and late builds for an old digest) never come back. Fold and overlay publishing
  run in the same concurrency group (ADR 0016's `cdn-publish-<bucket>`). Everything a fold
  references — parts *and* tile entries — is in its `.objects` list, so GC works as before
  and phase-2 signatures cover folded tiles.
- **Fold watchdog:** a job that does not run cannot fail, so the Worker's cron trigger (§4)
  checks once a day whether any tile reported `done` more than 3 days ago **for the live
  recipe and its current overlay digest** is still missing from the live region manifests,
  and if so sends an alert e-mail (and the daily status issue, §4, shows it) — well inside
  GC's 7-day grace period. A quiet week without builds raises nothing. This catches every
  reason the fold stopped, including GitHub disabling scheduled workflows in public
  repositories after 60 days without commits (ADR 0016).
- **Write-once:** tile entries and parts are uploaded with `rclone copy --immutable`. A second
  build of the same tile must produce identical bytes (§6); if it does not, the upload fails,
  the first version stays, and the mismatch is reported as a determinism bug. A wrong tile is
  never overwritten — it is fixed by a new recipe (importer patch release).
- **Entries never point to deleted parts.** `--immutable` skips a part that already exists,
  possibly an old one that GC is about to collect (GC runs in another repository). So the
  publish job checks after writing each entry that all its parts still exist and re-uploads
  any that vanished (it still has them); GC re-lists the tile entries of the root recipes
  right before deleting and skips every part an entry names. If a client still meets a
  missing part (`404` on a content-addressed key), it reports the tile; the Worker checks and
  schedules a rebuild, which re-uploads the identical parts — the entry stays valid.
- **Recipe change** (monthly OSM refresh, importer release, DEM set change, style change):
  1. The source job (§5) prepares the new snapshot and the catalogue.
  2. A short release-job run writes a mutable marker `warming/<major>.json` naming the new
     recipe and hands the **warm set** to the coordinator (§4) as lowest-priority work:
     curated regions first, then tiles requested in the last 90 days or on a line selected
     in that time (the Worker keeps these counters). It runs no build matrix of its own, so
     warming never takes the job slots reserved for players, and it does not wait (a job
     may run 6 h at most); folds of the live recipe keep running meanwhile.
  3. A scheduled check in the release repository (daily) publishes the new release (new
     recipe) and removes the marker once the coordinator reports the warm set complete —
     or after **7 days at most**: what is not built by then follows on request and keeps
     building in the background at lowest priority. Unchanged tiles cost upload nothing:
     identical bytes have identical hashes, so `rclone --immutable` skips them.
  Warming can take longer than GC's 7-day grace period (a large warm set, §10), so **GC keeps
  as roots** (amendment to ADR 0016 §3): every tile entry and the parts it names under the
  recipe of a live or retained release *and* under the recipe in `warming/<major>.json`
  (a marker older than 30 days is ignored and reported), the warming recipe's catalogue,
  overlay index and `sources/world/<major>/r/<recipe>/`, and the source snapshots (§5) those
  recipes name. Like `latest/` and `keys/`, GC never touches `warming/`.
- **Switching recipes during a session:** a client never mixes recipes inside its load set
  (seams would not match). If a tile of the new recipe is missing but the **whole** request
  set exists under the previous recipe (still on the CDN for 90 days, ADR 0012), the client
  keeps driving on the previous recipe and requests the **new** recipe's tiles in the
  background (the service builds only for the live or warming recipe). As soon as the new
  recipe covers the 3×3, the client swaps the whole load set — at the next stop, or behind a
  short fade. If the player outruns the old recipe's tiles first, it is the same situation
  as a cold area (§3, §8). A cold area therefore waits only when it was never built at all.
- **Multiplayer:** a session pins the recipe and the release (head hash, ADR 0012). After
  an overlay change the service builds only the live digests, so a pinned session meets a
  soft barrier (§8) at tiles that were never built under its digests — acceptable for a rare
  case; the session can move to the live release at its next start. Clients
  may also use write-once entries of the pinned recipe that are newer than the pinned
  release: an entry never changes, so everyone gets the same bytes.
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
  physically reached after **two** (hard deadline: ~3.3 km — 235 s at 50 km/h, 147 s at 80
  km/h). A cold tile needs: batching (≤ 5 s for start and ring requests) + CI start (30–60
  s) + job setup (container, shard download from R2: 30–60 s) + build (~120 s, today's baked
  format; compact formats are likely faster — to be measured) + upload, callback, client
  poll and download (20–40 s) ≈ **200–280 s**. (Measured 2026-12-04: the first real 0.7
  region build — 24 z14 tiles of the line-38 region — took ~6 min locally, ~15 s per tile,
  so the ~120 s build share is conservative; the policy stays as it is.) That holds only if
  every new tile gets **its own job** (§4) — 5–9 tiles of one z8 region in a single 4-vCPU
  job would take ~10 min. So on cold land the 5×5 misses the soft deadline at any speed (a
  tile appears late at the edge of the load set) and the hard deadline from ~50 km/h on.
  Therefore:
- **Look-ahead:** the client also requests tiles in a 3-tile-wide cone
  along its heading, as far as it drives in **~300 s** at its current speed (at least the
  5×5): 50 km/h → ~4.2 km, the third ring (hard deadline 352 s); 80 km/h → ~6.7 km, rings 3
  and 4 (hard deadline 294 s). Cost: 3–6 more requested tiles per crossing; only cold tiles
  cost a build. The soft deadline stays a known gap until the far-view LOD exists (below).
- **Selected line:** the client sends the **line id** (not a tile list); the service takes the
  route's tile list from the catalogue (§1) and builds it in route order, starting at the
  chosen stop. Driving the line then never waits once the start is ready, because every route
  tile already has its ring.
- **Start:** allowed once the 3×3 around the start stop is ready. A progress screen shows
  tiles ready / building / queued with an estimate; the rest of the line builds in the
  background.
- **Free driving** (no line): ring rule + look-ahead only.
- **First start in a brand-new region:** a one-time wait of ~4–5 min (9 tiles in parallel
  ≈ one build), with the same progress screen; longer if the region's OSM shard has to be
  cut first (§5).
- **Far view (future, not decided here):** a coarse terrain LOD (ADR 0012 z12/z10/z8
  pyramid) can be built and requested the same way, so the horizon is not empty while near
  tiles build.

### 4. Build service

```
game ──POST /v0/request──▶ Worker (build.omniabus.org) ──▶ Durable Object "coordinator"
                              │  R2 binding: entry exists?        │ dedupe, priorities,
                              │                                  │ budgets, batches
                              │                                  ▼
                              │       GitHub API: workflow_dispatch (ref main, opaque batch id)
                              ▼                                  ▼
game ◀── GET /v0/status ── Worker ◀── fetch batch / callback ── tile-builder: build-tiles.yml
game ──GET tiles──▶ cdn.omniabus.org ◀── rclone --immutable ── publish job (env "publish")
```

- **Worker on `build.omniabus.org`** (one-level subdomain, ADR 0016's certificate note).
  `POST /v0/request` with `{major, recipe, kind: "start"|"ring"|"line", centre tile | line
  id + start stop, heading, speed, game version}` — the client sends a **centre and a
  kind**, the Worker computes the tile set itself, so one request is bounded (any centre on
  land is allowed; the budgets below bound the total). Answer per tile: `ready`, `queued`
  (position, estimate), `building`, `failed` (reason) or `refused` (reason).
  `GET /v0/status` returns the same for a set of tiles; the client polls every ~10 s while it
  waits. The Worker never serves tile bytes — the CDN does, so the trust model of ADR 0016
  is unchanged.
- **Existence check:** the Worker reads the tile entry key through an R2 binding (a Class B
  read; no build if it exists).
- **One coordinator Durable Object** holds everything that must be counted in one place:
  in-flight tiles (dedupe: a tile requested by 50 players is built once), one priority queue
  across all regions (**start > ring > line > warm set**), the global budget and per-IP
  counters, the number of runs in flight, failure counts and the warm-set counters. One
  object handles far more requests than the game will send for years; it can be split by
  region later, with the budgets staying in one place.
- **Dispatch and priorities:** the coordinator dispatches as soon as a start or ring request
  arrives (other work every ~15 s). It counts **jobs**, not runs: the 20 concurrent jobs are
  shared by the whole organisation (the game's and importer's CI use them too), and GitHub's
  queue is FIFO and knows nothing of our priorities. So it keeps at most ~14 build jobs in
  flight and **reserves 9 of them for start and ring** — a whole 3×3 start fits at once.
  **Start and ring tiles get one matrix job each** (they must build in parallel, §3); a start
  dispatches its 3×3 first and the rest of its request set afterwards. Line and warm-set work
  is bundled per z8 shard, at most ~20 min per job, and no new bundle is dispatched while a
  start waits. The ~4–5 min first start of §3 holds when the reserved slots are free; under
  load (several starts at once, busy CI) the progress screen shows the queue.
- **Keeping tile ids out of public runs:** the dispatch input is only an **opaque batch
  id**, and matrix entries are indices with a fixed job name. Each build job fetches its
  tiles from the Worker with a **GitHub OIDC token** (`id-token: write`, no stored secret —
  ADR 0016's "build jobs have no secrets" holds); the Worker checks repository, workflow,
  `main` and that the run belongs to the batch. Tile ids therefore never appear in inputs,
  job names or logs. Artifacts between build and publish are encrypted with a per-batch key
  handed out the same way and kept for one day (artifacts of public repositories are
  downloadable).
- **Untrusted input:** the fetched list is still validated (regex, count,
  recipe = the live or warming one) and passed to scripts through `env:`, never
  interpolated into `run:`.
- **Own repository `tile-builder`.** `workflow_dispatch` needs the GitHub permission
  *Actions: write*, which can also cancel, re-run and disable workflows and delete runs and
  artifacts of the whole repository (`repository_dispatch` would even need *Contents:
  write*). The Worker's GitHub App is therefore installed only on a repository that holds
  nothing but the build workflow — not on the importer or release repository with the
  release, GC and (phase 2) re-sign workflows and the `world-head` artifact. A leaked App key
  can start, stop or disable on-demand builds, nothing else. The workflow checks out the
  importer at the tag the recipe names.
- **Workflow:** follows ADR 0016 §4 — build jobs without secrets (matrix with `fail-fast:
  false`), then one publish job in environment `publish` (`if: always()`, so one failed tile
  does not hold back the others) that uploads the parts of every tile whose build succeeded,
  then its entry (entry last, so an entry never points to missing parts), and reports
  `done`/`failed` per tile to the Worker (a failure counts only for that tile); the Worker
  double-checks the entry in R2. The `tile-builder` repository has its own R2 token (ADR
  0016: one token per publisher). Run logs never print tile ids.
- **GitHub limits:** standard runners for public repositories are free (4 vCPU, 16 GB RAM,
  14 GB SSD), up to **20 concurrent jobs** per free organisation, 6 h per job; more jobs wait
  in the queue. With ~14 jobs and ~3–4 min per tile including job overhead (one job per
  tile), that is roughly **~250 tiles per hour** for players. Warm-set and curated builds
  get only the ~5 unreserved slots: bundled (several tiles per job, 4 vCPUs) that is
  **~100–150 tiles per hour**, ~17 000–25 000 per week — the whole warm set, curated
  regions included, of one recipe change (§2: at most 7 days of warming). A curated Austria
  (~32 000 tiles) alone needs ~9–13 days, so it does not fit completely: its tiles go first
  and the rest follow after the switch. Keeping a whole country of that size rebuilt before
  every switch needs more build capacity for warming (a self-hosted runner or VPS, option
  C). Throughput, not money, is the limit (§10).
- **GitHub terms (risk):** GitHub's terms for Actions restrict it to producing, testing,
  deploying and publishing the repository's project and name "serverless computing" as not
  allowed. Building and publishing the project's own map data in batches is the former;
  but a build service triggered by players could be read as the latter. **Open action:
  the maintainer reads the current wording** (accepted 2026-12-04 on that condition, before
  the build service goes live). The design keeps an exit: the build
  workflow is a plain script, so the same jobs can run on a self-hosted runner, a VPS
  (option C) or Cloudflare Containers without changing the client or the Worker API.
- **Abuse and cost limits** (no accounts):
  - Requests are bounded by construction: a centre + kind (5×5 + look-ahead cone ≤ ~31
    tiles) or a line id from the catalogue (lines with more than **200** tiles are built in
    route order up to that cap; the rest follows by the ring rule).
  - Per client IP (hashed, §9) and globally, counted in the coordinator: request rate limits,
    at most ~3 line requests per IP and hour, a **per-IP daily cap of cold tiles per kind**
    (initial values: 300 ring/start, 400 line), and a **global build budget** for cold tiles
    (initial value: 5 000 per day, of which line pre-builds may use at most half, so a few long
    lines cannot starve players who drive). Beyond it requests queue and the client shows
    the queue position.
  - Tiles without land or OSM data in the shard are answered `refused` (sea) or built as
    cheap "empty" tiles where a ring touches the coast (decided by the importer).
  - Three failed builds of a tile under one recipe mark it `failed` until the next recipe;
    failures are summarised in one status issue per day (counts and error classes, no
    tile ids — see §9), opened by a scheduled workflow in `tile-builder` with its own
    `GITHUB_TOKEN` (`issues: write`), which reads the counts from the Worker via OIDC. The
    Worker's App keeps only *Actions: write*; the Worker itself alerts by e-mail.
  - **Turnstile** needs a browser widget that Godot does not have; it fits only a website
    form ("pre-build my region"). For the game, a small proof-of-work token per request can be
    added if floods appear (not at first).
  - Cloudflare **Workers Free** (100 000 requests/day, SQLite-backed Durable Objects) fails
    *closed* when exceeded — requests are refused, nothing is billed. Workers Paid
    (5 USD/month) only if the game outgrows it.
- **Cron trigger:** the Worker also runs the daily fold watchdog (§2).
- **Phase 2 (ADR 0016):** the publish job signs every tile entry with a key of its own role
  (`build`, certified by the root like `world`), stored next to it as `<entry>.json.sig`
  (ADR 0016 envelope). The client accepts an **unfolded** entry only with a valid `build`
  signature whose certificate is valid **now** (not only when the entry was written — no
  back-dating with a retired key); once folded, the signed head covers the entry and the
  build certificate no longer matters; the fold job re-verifies them before folding. A
  leaked R2 token alone can then plant an entry that blocks a tile (write-once) but cannot
  make clients accept it; the watchdog reports entries without a valid signature for
  deletion.

### 5. Source data per job

- **OSM:** the monthly **source job** (matrix over Geofabrik extracts of one date, one
  country or sub-region per job — the whole planet does not fit a standard runner's disk)
  downloads each extract once, verifies its `.md5` and extracts the bus lines for the
  catalogue. It **keeps every extract in R2** (`sources/osm/<snapshot>/extracts/…`):
  Geofabrik does not archive old extracts, and a shard cut later must come from the same
  snapshot as the recipe. It then cuts **z8 source shards** (z8 bounds + 2 km buffer,
  complete ways and relations, `osmium extract --strategy=smart`). A z8 region that crosses
  a border is cut from the **merge** of all extracts that touch it (`osmium merge`; extracts
  of the same day come from the same planet state, so objects agree) — never from one
  country alone, or a road would end at the border in one tile and continue in its
  neighbour. Shards go to R2 as `sources/osm/<snapshot>/<z8 x>/<z8 y>/<sha256>.osm.pbf`,
  each named by a write-once pointer `sources/osm/<snapshot>/shards/<z8 x>/<z8 y>.json` (a
  shard cut later adds a pointer; nothing has to grow). The extracts are listed with their
  hashes in an immutable `sources/osm/<snapshot>/<sha256>.index.json`. A build job downloads
  only its shard (tens to a few hundred MB instead of a 4 GB country). The shards are also
  the **ODbL input** of the recipe (§7) — stored once per snapshot instead of once per
  release.
- **Shards are cut lazily** (decision 6): only for regions with requests in the last 90 days
  plus curated ones, the rest **from the stored extracts** of the same snapshot when first
  requested (the first request in a new region waits for its shard, ~5–15 min). Shards for
  all regions every month come once there are players worldwide. The size of a full set is
  **to be measured**: the planet PBF is ~80 GB, and buffers plus complete relations
  duplicate data along every shard edge — estimate ~100–150 GB per snapshot.
- **DEM:** read only the tile window from cloud-optimised GeoTIFFs over `/vsicurl/`, as today
  for BEV: national 1 m DTMs where the recipe lists one (Austria: BEV ALS DTM), else
  Copernicus GLO-30 (AWS open data). GLO-30 is a *surface* model (buildings, trees); the
  importer must flatten it under building footprints and forests are a known artefact. The
  geoid grid (ADR 0007) is small and kept in the Actions cache.
- **Caching:** Actions cache (10 GB per repository) only for the toolchain and the geoid.
  Shards always come from R2 (no egress fees): an Actions cache key would print the z8
  region into the public log (§9).
- **Geofabrik fair use:** one download per extract per month from one job; no downloads per
  tile build.

### 6. Determinism and seams

On-demand building only works if a tile built alone today is **byte-identical** to the same
tile built next week in a batch on another runner — neighbours are built at different times,
and their shared edge vertices (ADR 0012 "Seams") must match.

- **Per-tile purity:** the importer's output for tile T is a function of (recipe, T, overlay
  digest of T) only.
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
  where the community contributes them; the affected tiles get an overlay digest (§2) and are
  rebuilt when their overlay changes.
- The catalogue and the start screen mark a region **"generated automatically"** vs.
  **"curated"**, with a link to how to improve it (OSM upstream, `world` repo).
- **ODbL:** unchanged in substance (ADR 0012, 0016 §7). The release note names the recipe.
  Per recipe, `sources/world/<major>/r/<recipe>/` holds the release note and attribution and
  names the OSM snapshot index (§5) by sha256; the extracts and shards stay under
  `sources/osm/<snapshot>/`, shared by all recipes of that snapshot. Both are kept as long as
  any release using the recipe is distributed (GC roots, §2).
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
downloads do the same today (ADR 0016). Building in a **public** repository adds a second,
public channel, so it is kept as coarse as possible:

- No accounts, no client id, no telemetry in the request: exactly the fields of §4 (major,
  recipe, kind, centre tile or line id + start stop, heading, speed, game version).
- IP addresses are used only for rate limiting, as a hash with a daily rotating salt, kept
  in the Durable Object for at most 24 h. No request logs are stored beyond Cloudflare's
  defaults (Workers Logs off); the warm-set counters store tile ids and counts, not who asked.
- Public GitHub runs show only an opaque batch id, the number of tiles and timing — no tile
  ids (§4); daily failure issues carry counts and error classes only. Still visible: *that*
  someone requested builds at a given time.
- Over time the folded region manifests show **which tiles exist** — an aggregate, a day
  late, without times or requesters. That is inherent to a shared CDN cache and is stated in
  the privacy notice.
- A setting **"Build new areas on request"** (default on, explained in the privacy notice);
  off = only already built tiles are used.

### 10. Costs (estimates, R2 and Cloudflare list prices of 2026-12, see ADR 0016 §3)

| Item | Linz/MVP | ~10 000 visited tiles (a country's worth) | ~200 000 visited tiles (popular cities worldwide) |
|---|---:|---:|---:|
| Tiles in R2 (~1 MB per urban tile, ×1.5–2 for recipes still in retention) | < 1 GB | 15–20 GB ≈ 0.10–0.15 USD/month | 300–400 GB ≈ 4.50–6 USD/month |
| OSM extracts (~80 GB per snapshot, kept for ODbL and lazy shards; ~3 snapshots retained) | — | ~240 GB ≈ 3.50 USD/month | same |
| OSM shards (all regions: ~100–150 GB per snapshot) | — | 300–450 GB ≈ 4.50–6.75 USD/month (only demanded regions: < 0.50 USD) | same |
| R2 operations (~6 Class A per tile; per-line catalogue objects ~0.3 M Class A per month worldwide) | free tier | free tier (+ catalogue: may reach the 1 M free Class A, then ≈ 0–1 USD/month) | ~1.2 M Class A once ≈ 1 USD |
| Workers + Durable Objects | free | free | free, or 5 USD/month (Paid) |
| GitHub Actions (public repo, standard runners) | 0 | 0 (~330 runner-hours) | 0 (~6 700 runner-hours, spread over time) |
| Monthly refresh of the warm set (~100–150 tiles/h, §4) | 0 | 0 (~3–4 days per 10 000 tiles) | 0, but far more than a month — the warm set needs a cap there |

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
- Release numbers still rise only with a new recipe (~monthly); folds raise the new `fold`
  serial instead, so ADR 0016's +100 bound keeps working for players who were offline.

## Relation to other ADRs (applied 2026-12-04)

- **ADR 0012:** "data release" is split into the **recipe** (inputs) and **releases** (which
  built tiles are listed); a release may list only part of a region. Region manifests grow
  with each fold.
- **ADR 0016:** new keys `tiles/<major>/r/<recipe>/<z>/<x>/<y>/<overlay digest>.json`
  (write-once, `404` never cached), `catalogue/<major>/…`, `overlay/<major>/…`,
  `sources/osm/<snapshot>/…` (extracts, shards, write-once shard pointers),
  `warming/<major>.json` (mutable marker); sources per recipe instead of per release number;
  release index fields `recipe`, `catalogue` and `overlay`; head field **`fold`**
  (no-rollback on `(release, fold, generated)`, the +100 bound on `release` only, publish
  check per §2); **GC roots** extended to the entries of live, retained and warming recipes
  and their source snapshots, re-listing entries before deleting (§2); the daily fold as a
  scheduled workflow of the release repository; a second publisher
  repository `tile-builder` with its own R2 token; new host `build.omniabus.org` (Worker, no
  content). Phase 2: a `build` signing role; unfolded entries are accepted only with a valid
  `build` signature.
- **ADR 0006:** unchanged in spirit — the importer still builds tiles, on project
  infrastructure; the game still never reads raw sources.

## Decisions (maintainer, 2026-12-04)

All ten recommendations accepted:

1. **Approach:** on-demand building for the world + curated regions built eagerly, first in
   the warm set (**option D**; not only pre-built countries (A), not an own VPS (C)).
2. **Build backend:** Cloudflare Worker with one coordinator Durable Object + GitHub Actions
   (`workflow_dispatch` via a GitHub App with only *Actions: write*, installed only on a
   separate **`tile-builder`** repository); the build script stays portable, with a VPS or
   Cloudflare Containers as fallback if GitHub objects or throughput is too low.
   **Open action:** the maintainer reads GitHub's current Actions terms before the build
   service goes live.
3. **Request policy:** load 3×3, request 5×5, plus a **heading cone reaching ~300 s of
   driving ahead**; one build job per start/ring tile; line pre-build from the catalogue's
   tile list; start when the 3×3 is ready.
4. **Versioning:** recipe + per-tile overlay digest + write-once tile entries + daily fold
   (same release number, new `fold` serial); warm set (90 days, curated tiles first) handed
   to the coordinator, protected from GC while warming, switch after completion or at most
   7 days; per-session fallback to the previous recipe with a swap once the new one covers
   the 3×3; a **warm-set cap** (e.g. 15 000 tiles) once a refresh no longer fits into that
   week (from ~20 000 tiles). A curated Austria needs more warming capacity than GitHub's
   hosted runners give (§4).
5. **Recipe cadence:** **monthly** OSM snapshot (with the catalogue); an importer release may
   start a new recipe in between.
6. **Source data:** extracts kept per snapshot (~3.50 USD/month); z8 shards cut **lazily**
   from them for demanded + curated regions (first request in a new region waits
   ~5–15 min); shards for all regions once there are players worldwide.
7. **Line catalogue** per country with stops and tile lists (+ per-line tile-list objects),
   linked from the release index, region path country → state → municipality.
8. **Failed or late tiles:** soft barrier + message, no flat placeholder; terrain-only
   fallback later.
9. **Abuse limits:** server-computed tile sets, per-IP and global budgets (5 000 cold
   tiles/day), 200-tile cap per line, Workers Free plan as a hard cost cap; no Turnstile in
   the game, proof-of-work only if needed.
10. **Privacy:** no accounts or ids, hashed IPs ≤ 24 h, no tile ids in public runs or issues,
    setting to turn on-demand building off.
