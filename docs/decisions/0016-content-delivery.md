# ADR 0016: Content delivery — Cloudflare R2, URL layout, publishing, mirrors

- **Status:** Accepted (2026-12-03, by the maintainer: provider — domain `omniabus.org` at
  Cloudflare, CDN = Cloudflare R2 —, phasing (§0) and the decisions listed at the end),
  **amended by [ADR 0017](0017-on-demand-tiles-and-line-catalogue.md)** (on-demand tiles;
  see "Amendment by ADR 0017" at the end); the world chain of §2 (`latest/world-1.json` →
  release index → region manifests) is **superseded by
  [ADR 0019](0019-dumb-client-all-world-data-from-the-cdn.md)** (accepted 2026-12-07: head
  `latest/index-1.json` → one global tile index)
- **Date:** 2026-12-03
- **Builds on:** ADR 0006 (tiles via CDN), ADR 0011 (imagery via CDN, attribution),
  ADR 0012 (grid, manifests, phased signing — accepted), ADR 0014 (asset packs, tile parts —
  accepted), ADR 0015 (mod index publishing — accepted), ADR 0013 (vehicle packages —
  accepted).
- **Refines:** ADR 0012/0014 delivery: owns the CDN paths and the head / release-index
  documents that ADR 0014 §7 refers to (region manifests content-addressed; in phase 2 one
  signed head per release, see §2).

## Context

ADR 0006 decided that finished tiles go through a CDN, not git; ADR 0011 added baked imagery;
ADR 0012/0014 describe content-addressed tile parts, region manifests and asset packs, with
Ed25519 signing as a later phase; ADR 0015 publishes mod archives and a signed index to "the CDN" through any
S3-compatible store. None of them fixes the host, the URL layout, how uploads are secured, or
what the maintainer has to set up. The maintainer registered `omniabus.org` at Cloudflare and
chose **Cloudflare R2** (S3-compatible object storage, no egress fees, served through
Cloudflare's cache on a custom domain).

Expected volume (ADR 0012): Linz MVP < 1 GB; Austria with compact tiles ~25 GB per full data
release (alpine terrain up to ~40 GB), plus asset packs, mod archives and the ODbL sources.
Traffic is unknown but egress is free on R2; cost is storage and operation counts.

## Decision

### 0. Phases (maintainer decision 2026-12-03)

Signing, mirrors and edge tuning protect against threats that do not exist yet while only
the project's own CDN serves only its own world data. They start when those threats appear.

| | **Phase 1 — now (MVP, Linz)** | **Phase 2 — before community mirrors or the public mod index** |
|---|---|---|
| Integrity | HTTPS to `cdn.omniabus.org` + sha256 of every object, checked by the client (content addressing, §2) | + Ed25519 signatures (§4): offline root key, role-bound signing keys, revocation |
| Pointer | `latest/world-<major>.json` = the head itself | `latest/world-<major>.sig` = signed envelope over the head; daily re-sign with 7-day expiry |
| Sources | `cdn.omniabus.org` only | + mirrors listed in the signed head (§5) |
| Mods | own bucket and host `cdn-mods.omniabus.org`; unsigned `v0/index.json` (ADR 0015 phase 1, not yet the public mod browser) | + `v0/index.json.sig` (ADR 0015) |
| Cloudflare | custom domain, r2.dev off, Bot Fight Mode off; **no** cache rule, rate limit or transform rules (optional) | cache rule + rate limit once traffic grows (§3) |
| Maintainer | buckets, domain, one R2 token, one GitHub environment | + key ceremony (§4), 90-day signing-key rotation |

Phase 1 accepts one risk: whoever obtains the R2 upload token can replace the pointer and
serve other world data (not code — the public mod browser, and with it Lua, waits for phase 2). The token lives
only in a GitHub environment limited to `main`. Phase 2 must be in place before the first
mirror is listed or the mod index goes live; switching is a client change (accept only the
`.sig` pointer) and is free of migration cost before the first public game release, since no
old client needs the unsigned pointer. The URL layout, content addressing, upload order and GC
are the same in both phases.

### 1. What is delivered

| Content | Producer | Defined in | Mutable? |
|---|---|---|---|
| Tile parts (`terrain`, `network`, `buildings`, `instances`, `meta`, `source`) | importer release job | ADR 0012, 0014 | no — by sha256 |
| Region manifests (one per z8 region) | importer release job | ADR 0012, 0014 §7 | no — by sha256 |
| Release index (all region manifests + packs of one data release) | release job | §2 | no — by sha256 |
| Head (points to the current release index; phase 2: mirrors, expiry) | release job (phase 2: re-signed daily) | §2 | no — by sha256 |
| `latest/world-<major>.json` (phase 1) / `.sig` (phase 2) — pointer to the head | release job | §2 | **yes** (the only switch) |
| Asset-pack manifests and asset files (glTF, KTX2, …) | world-assets release job | ADR 0014 §4/§6 | no — by sha256 |
| Mod/vehicle package archives, compact mod index `v0/index.json` (phase 1 unsigned; signature `v0/index.json.sig` in phase 2) | mod-index `publish` job | ADR 0015 §6, ADR 0013 | archives no; index yes |
| Attribution and ODbL release notes, OSM input of a release | release job | §7 | no |
| Revocation list for signing keys (phase 2) | maintainer (offline root) | §4 | yes |

### 2. URL layout

Two buckets, each on its own hostname (why two: §3):

```
https://cdn.omniabus.org/                        bucket omniabus-cdn (official world data)
  tiles/<major>/<z>/<x>/<y>/<sha256>.<part>.zst    tile parts (ADR 0014 §7)
  manifests/<major>/<z8>/<x>/<y>/<sha256>.json     region manifests
  packs/<sha256>.pack.json                         asset-pack manifests (ADR 0014)
  assets/<sha256>.<ext>                            files listed by pack manifests
  releases/<major>/<sha256>.json                   release index
  releases/<major>/<sha256>.objects                every key that release needs (for GC, §3)
  heads/<major>/<sha256>.json                      head documents
  latest/world-<major>.json                        phase 1: the current head itself     [mutable]
  latest/world-<major>.sig                         phase 2: signed pointer to the head   [mutable]
  sources/world/<major>/<release>/                 release note, attribution, OSM input (§7)
  keys/revocations.json                            phase 2: root-signed revocation list [mutable]

https://cdn-mods.omniabus.org/                   bucket omniabus-mods (mod index, ADR 0015; own host, no mods/ prefix)
  v0/packages/<sha256>.zip                         package archives
  v0/index.json                                    compact index (phase 1: unsigned)    [mutable]
  v0/index.json.sig                                phase 2: signature of the index      [mutable]
```

- **Immutable objects** are named by the sha256 of their bytes and never change. Headers:
  `Cache-Control: public, max-age=31536000, immutable, no-transform`. `no-transform` stops
  Cloudflare from re-compressing (which would break `Range` resumes and ETags); `.zst` and
  `.zip` are already compressed. No `Content-Encoding` header — the client decompresses
  itself, the hash covers the stored bytes.
- **Mutable objects** (`latest/*`, `v0/index.json` and `v0/index.json.sig` in the mods bucket,
  `keys/revocations.json`) are tiny:
  `Cache-Control: public, max-age=60, no-transform`. R2 sends an `ETag`; the client
  revalidates with `If-None-Match` and gets `304` when nothing changed. A stale pointer is at
  most a minute old at the edge (phase 2: also bounded by the signed expiry).
- **Phase 1 pointer:** `latest/world-<major>.json` holds the head document itself; the client
  fetches it over HTTPS from `cdn.omniabus.org`, then everything else by hash.
- **Phase 2 — one signature per publish.** The pointer `latest/world-<major>.sig` is a signature
  envelope (§4) over the head; the head names the release index by sha256; the release index
  names every region manifest and pack manifest by sha256; those name every file by sha256.
  So one signature covers everything (ADR 0012's signing phase is satisfied
  transitively), there is never a window in which a client could pair a new manifest with an
  old signature, and switching a release is a **single object write**. (ADR 0015 signs its
  index the same way: `v0/index.json` + `v0/index.json.sig`.)
- **Head** (`head-v0`, canonical JSON):
  `{format, channel: "world", major, release, release_index: {sha256, size}, generated,
  expires, mirrors: [{url, operator, contact}]}`. `release` is the data release number (ADR
  0012, monotonic). Phase 1 uses the same document; clients ignore `expires` and `mirrors`
  stays empty. In phase 2 the release job
  re-signs a **new head every day** (same release, new
  `generated`, `expires` = +7 days), so a mirror or a cache cannot freeze a client on an old
  release for more than a week (ADR 0012 freshness, ADR 0015 uses the same 7 days).
- **Release index** (`release-v0`): `{format, major, release, generated, regions: {"8/x/y":
  {sha256, size}}, packs: {"<pack id>": {"<version>": {sha256, size}}}, attribution: {sha256,
  size}, sources: "<url>"}` — region manifests resolve pack ids + versions through it.
- **Format majors** live side by side (`tiles/1/…`, `tiles/2/…`, `latest/world-1.*`,
  `latest/world-2.*`) for the deprecation window of ADR 0012.
- **CORS:** not needed by the game. If a web tool on `omniabus.org` needs to fetch, add
  `Access-Control-Allow-Origin: *` with a Cloudflare response-header transform rule for the CDN
  hostnames (a static header, because R2's own CORS answer varies with the request's `Origin`
  while the cached copy does not). All content is public, so `*` exposes nothing.

### 3. Cloudflare R2 setup

- **Buckets:** `omniabus-cdn` (world data, packs, sources, keys) on `cdn.omniabus.org`;
  `omniabus-mods` (ADR 0015) on `cdn-mods.omniabus.org`; optional `omniabus-staging` on
  `cdn-staging.omniabus.org` (phase 2: signed with a separate `staging` role that release
  builds of the game do not accept). In phase 1 only `omniabus-cdn` is needed. Standard storage class, location *Automatic* (or the WEUR hint), no EU
  jurisdiction.
  **Why separate buckets:** R2 API tokens can be limited to buckets but not to key prefixes,
  and there is no write-only permission. The mod index runs a bot over third-party uploads;
  with its own bucket a leaked mod-index token cannot delete or overwrite world data. (Prefix-
  scoped *temporary* credentials exist, but minting them needs a broader parent token in CI,
  which gains nothing.) In phase 2 integrity no longer depends on bucket permissions —
  everything is hashed and signed — and the split protects **availability**.
- **Public access only through the custom domains** (proxied by Cloudflare, so cache, WAF and
  rate limiting apply). The `r2.dev` development URL stays **disabled**. One-level subdomains
  because the free Universal SSL certificate covers `*.omniabus.org`, not deeper names.
- **Cache rule** (optional at first; the maintainer skipped it for phase 1): eligible for
  cache, edge TTL from `Cache-Control` (Cloudflare caches `.json`, `.zst`, `.sig` only with
  such a rule). Without it every download is an R2 read (Class B) — free up to 10 million per
  month, far more than the MVP needs; add it once traffic grows. Cache hits never reach R2.
  The free plan caches files up to 512 MB; larger objects (the OSM input of a release) are
  served from R2 uncached.
- **Lifecycle rules:** none for content. Keep R2's default "abort incomplete multipart uploads
  after 7 days". Age-based deletion would break pinned releases and offline packs; deletion is
  done by **garbage collection** instead: a scheduled job (weekly, in the release
  repository's publishing concurrency group) lists the bucket with upload times
  (`--use-server-modtime`), keeps the head every live pointer names, every head of the newest
  release of each format major, and every release **superseded** less than the **retention
  period (90 days, ADR 0012)** ago (counted from the first head of a higher release, not from
  its own publication) — each with everything its `.objects` list names — and deletes the
  rest under the content prefixes if older than a 7-day grace period (an upload in progress
  has no head yet). `latest/` and `keys/` are never touched. The planner refuses to run
  without heads, with a missing `.objects` list or pinned head, or when it would delete more
  than half of the objects (`tools/cdn/omnia_cdn.py gc-plan`). Deletes are free on R2. The mod bucket is
  cleaned by ADR 0015's own rules (withdrawals).
- **Abuse** (rate limit optional at first): a rate-limiting rule on the CDN hostnames (free plan: one rule, 10 s period;
  proposed 1000 requests / 10 s per IP → block 10 s; the client backs off on `429`). Bot Fight
  Mode, Browser Integrity Check and challenges must be **off** for the CDN hostnames — the
  game is not a browser and cannot solve challenges. The real cost risk is not traffic (egress
  is free) but floods of uncached requests (Class B reads); a billing notification watches it,
  R2 has no hard spending cap (a Cloudflare budget alert notifies at a threshold).
- **Cost** (R2 list prices, 2026-12: storage 0.015 USD/GB-month, Class A 4.50 USD/million,
  Class B 0.36 USD/million, egress free; free tier per month: 10 GB, 1 M Class A, 10 M
  Class B):

  | Phase | Stored | Monthly |
  |---|---:|---:|
  | MVP: Linz lines 38/33 | < 1 GB | 0 |
  | Linz area + first mods | 1–5 GB | 0 |
  | Austria compact + 90-day releases + packs + sources + mods | 70–100 GB | ~1–1.50 USD |

  A full Austria publish is ~32 000 z14 tiles × ~5 parts ≈ 0.2 M Class A operations, inside
  the free tier. Listings are Class A too (1 000 keys per request): uploads and checks use
  recursive `--fast-list` listings, ~200 requests for a 200 000-object bucket. Downloads served from the cache cost nothing; misses cost 0.36 USD per
  million.

### 4. Publishing pipeline and keys (keys: phase 2)

- **Only GitHub Actions on `main`** (push, `workflow_dispatch`, `schedule`) publish — never a
  `pull_request` run, never a developer machine. Producers: the importer release job (later
  in the `world` repo) for tiles, manifests, releases and heads; the world-assets job for
  official packs; ADR 0015's `publish` job for mods. The **release index and head are written
  by one job only** (importer now, `world` later): other producers upload immutable content,
  only the release job makes it visible.
- **Build and publish are separate jobs.** The build job has no secrets and produces an
  artifact; the publish job runs in the GitHub **environment `publish`** (deployment branch
  policy: `main` only) and is the only job that sees the R2 credentials (phase 2: and the
  signing key). The environment gets **no required reviewer**: in phase 2 the daily re-sign
  uses it unattended (who may dispatch a release is limited by write access to the
  repository). No job consumes artifacts or caches from
  `pull_request` runs. `concurrency: cdn-publish-<bucket>` without cancelling, so two
  publishers never race the pointer.
- **Credentials:** one R2 API token **per publisher** (Object Read & Write, one bucket, one
  year TTL), stored as **environment secrets** `CDN_ACCESS_KEY_ID` / `CDN_SECRET_ACCESS_KEY`
  with variables `CDN_PROVIDER` (`Cloudflare`), `CDN_ENDPOINT`
  (`https://<account id>.r2.cloudflarestorage.com`), `CDN_BUCKET` — the names ADR 0015's
  template already uses. Not organisation or repository secrets: those reach every workflow of
  the repository, including `pull_request` runs from same-repository branches.
- **Upload order** (`tools/cdn/upload.sh`): (1) verify every content-addressed file's name
  against its sha256; (2) upload immutable objects with `rclone copy --immutable --checksum`
  — idempotent: identical objects are skipped, an existing object with different content is an
  error, never overwritten — including the release's `.objects` list and release index;
  (3) check that every key in the `.objects` list exists; (4) write the head
  (`heads/<major>/<sha256>.json`, immutable), whose `release` must equal the release index's;
  (5) **last**, the pointer `latest/world-<major>.json` (phase 2: `.sig`) — one object write
  switches atomically. Before uploading, the job refuses a `release` that is not higher than
  the live one (phase 1: the release in the live pointer; phase 2: see the next point). A
  failure at any step leaves the old release live; re-running the *same build* resumes
  (already uploaded objects are skipped). A rebuilt release needs a new release number:
  `sources/world/<major>/<release>/` is keyed by the number and immutable.
- **Phase 2 — what is live is decided by signatures, not by the bucket.** After each successful switch
  the job keeps the signed head as a GitHub artifact (`world-head`, 90 days). Before publishing
  or re-signing, it takes the **newest head that verifies** against the root public key
  (`keys/root.pub`, revocations from `keys/revocations.json`) among two sources: that
  artifact from the workflow's last `schedule` or `workflow_dispatch` run of this repository
  on `main` (never a `pull_request` run, which runs the PR's version of the workflow) —
  accepted if its certificate was valid when the head was generated, so an expired head can
  be renewed — and the head the bucket's pointer names — accepted only if its certificate is
  also valid *now*, so a leaked retired key cannot back-date a head into renewal. A forged head
  fails verification and a replayed older one never wins, so neither an R2 token nor a pull
  request can get a stale or planted head renewed with the current key; a lost artifact
  upload cannot roll back either, because the live pointer still counts. The release floor
  for publishing is that newest head; the daily **re-sign** renews it, restores the pointer
  if it names anything else and fails visibly. API or listing errors abort instead of falling
  back to older data; "nothing published yet" is accepted only when the pointer is really
  absent, and the first release must say so explicitly (`first_release`). The certificate
  expiry warning runs after the re-sign, so a warning never stops it.
- **Revoking the key that signed the live head** leaves no valid head to renew. The daily job
  publishes the revocation list first (verified against the root key and never older than
  the published one), independently of the head; it then fails visibly, and the maintainer
  publishes the next release with the new key by dispatching with `recover` and
  `seen_release` (the highest release players saw) — the one case in which the release number
  is compared with a number the maintainer enters instead of a valid live head; it must not
  be below the workflow's own last head (the bucket's unverified phase-1 pointer only warns).
  Once a valid signed head is live, the phase-1 pointer no longer counts. The rules are one
  unit-tested function (`omnia_cdn.py release-check`).
- **Bounded release numbers.** Clients refuse a head whose `release` is more than 100 above the
  highest they have seen; the workflows refuse such a jump and numbers outside 1…2·10⁹. A
  planted or mistyped huge number therefore never becomes a client's no-rollback mark.
- **The objects list must be complete:** before uploading, the job checks that every sha256
  the release index and the region and pack manifests reference is in the release's
  `.objects` list (`check-objects`) — GC keeps nothing else.
- **Phase 2 — signing (ADR 0012 scheme, shared with ADR 0015):** Ed25519. An **offline root key** —
  public half compiled into the game — certifies **signing keys** for exactly one **role**
  (`world`, `mod-index`, `staging`) with a validity of at most 366 days (proposed: **90 days**);
  messages are domain-separated by role (`omniabus-sig-v0\0<role>\0<bytes>`), so the mod-index
  key cannot sign world releases. Signature envelope: `{sig_version, key_id, sha256,
  signature, certificate}` (ADR 0015's `v0/index.json.sig` uses the same format with the field named
  `index_sha256`; aligning the name is a follow-up for ADR 0015). Signed files (heads, the
  mod index) are signed as raw bytes; certificates and revocation lists, which are signed as
  JSON values, use one canonical form: sorted keys, no whitespace, ASCII only with `\uXXXX`
  escapes — reproducible by any JSON library.
  - The root key is created on an **offline machine** as a passphrase-encrypted PKCS#8 file,
    kept on two separate media; it never touches CI, a repository or an online machine.
  - A signing key is generated on the online machine (`keygen`); its seed goes straight into
    the environment secret (`OMNIA_WORLD_SIGNING_KEY`, `OMNIA_INDEX_SIGNING_KEY`) and is
    shredded; only its **public** key travels to the offline machine to be certified
    (`certify`); the certificate (public) is committed (`keys/<role>-cert.json`).
  - **Rotation** every ~90 days: new key id, new secret, new certificate; a scheduled job warns
    21 days before expiry (`cert-status`). The old certificate simply expires.
  - **Revocation:** a root-signed list with a monotonic serial (`keys/revocations.json` on the
    CDN, also built into each game release); the client refuses certificates on it and never
    accepts a list with a lower serial than it has seen. The tool only extends an existing list
    (the first one needs `--new`), so revoking from an outdated copy cannot drop entries. A
    compromised key is never used to revoke itself. A leak of a signing key or of an R2 token
    is handled together: revoke the key, rotate the token, check the live pointer. Losing the
    root key requires a game release with a new root. The maintainer commits the signed list
    to the release repository; the daily job publishes it, so R2 write credentials never sit
    on the maintainer's machine.
  - Reference implementation: `tools/cdn/omnia_cdn.py` (`root-init`, `keygen`, `certify`,
    `revoke`, `head`, `head-floor`, `sign`, `verify`, `cert-status`, `gc-plan`), unit-tested;
    `tools/cdn/publish-world-signed.yml` is the phase-2 workflow template.

In phase 1 a leaked R2 token is handled by rotating it (new token, new secrets, delete the
old one) and re-publishing the last release under a new number above the one players saw
(if the bucket's pointer was replaced, dispatch with `recover` and `seen_release` = the
highest release players saw; a planted number more than 100 above the real one was refused by
clients anyway).

### 5. Mirrors (phase 2)

No mirrors in phase 1: without signatures a mirror would have to be trusted.

- **Mirrors are untrusted transport.** Everything a client accepts is checked against hashes
  that chain up to a root-signed head, so a mirror needs no trust and no review of its
  operator — it can only fail to serve (and is then skipped).
- **Mirror list inside the signed head** (`mirrors: [{url, operator, contact}]`, `https` base
  URLs with the same layout as `cdn.omniabus.org/`), maintained as `mirrors.json` in the
  release repo via pull request; a change takes effect with the next daily head. Players may
  add their own mirrors (e.g. a LAN cache) in the settings.
- **Sync:** mirror operators get a personal **read-only** R2 token for `omniabus-cdn` (and
  `omniabus-mods` if they mirror mods), revocable one by one, and run rclone in two passes —
  content first, pointers last — so they never serve a pointer to content they lack:
  `rclone sync omnia:omniabus-cdn mirror: --exclude 'latest/**'` then
  `rclone copy omnia:omniabus-cdn/latest mirror:latest`. Mods are mirrored per ADR 0015
  (withdrawn archives must disappear). Later a credential-free sync tool can walk the signed
  head over HTTPS instead — the same logic the client needs for offline packs.
- **Client failover order:** per file: primary CDN → signed mirrors (shuffled, so load
  spreads) → user mirrors; on a timeout, `5xx`, `429` (after its `Retry-After`) or a hash
  mismatch the next source is tried, and a mirror that served a wrong hash is skipped for the
  rest of the session. The pointer and head may also come from a mirror: the signature, expiry
  and no-rollback rules make that safe.

### 6. Client download manager (requirements, high level)

Details stay with ADR 0012 ("Delivery, cache and sessions"); the CDN side needs:

- **Bootstrap, phase 1:** fetch `latest/world-<major>.json` from `cdn.omniabus.org` over
  HTTPS (with `If-None-Match`), refuse a `release` lower than the highest seen or more than
  100 above it, then the release index and region manifests by hash.
- **Bootstrap, phase 2:** fetch `latest/world-<major>.sig` (with `If-None-Match`), fetch the head by
  hash, verify certificate chain, role, revocation, signature, then the head rules: not
  expired, `generated` within the certificate validity and at most one day in the future, and
  `(release, generated)` not lower than the highest the client has seen (**no rollback**; a
  leaked key cannot push that mark into the future, and `release` may rise by at most 100). The
  client stores the mark with the key id that set it; when that key is revoked, the mark falls
  back to the highest one set by a key that is still valid. Then the release index and region
  manifests by hash. A multiplayer session pins a release by the head hash (allowed within the
  retention period).
- **Downloads:** HTTP keep-alive, 4–8 parallel requests, exponential backoff with jitter,
  honour `429`/`Retry-After`; `Range` resume for large files (partial files kept by expected
  hash); stream into sha256 and move into the content-addressed cache only on a match; never
  open (decompress, parse) unverified bytes; plain `User-Agent: OmniaBus/<version>`.
- **Cache:** content-addressed store with a user-set budget (ADR 0012: default ~5 GB, LRU
  weighted by distance; tiles of the running session and pinned **offline packs** are never
  evicted). Offline packs are lists of hashes and share files with streaming.
- **Offline:** the last verified head and everything it references keep working without a
  network until the player goes online again (expiry only blocks *new* updates through an old
  head, not playing with installed data).

### 7. Legal: ODbL, attribution

- Tiles are a derivative database of OpenStreetMap and are released under the **ODbL**
  (ADR 0010, ADR 0012 "Open data obligations"). Per data release the release job publishes
  under `https://cdn.omniabus.org/sources/world/<major>/<release>/`:
  `release-note.json` (importer tag and commit, OSM replication sequence/timestamp, `world`
  overlay commit, DEM and imagery sources with versions and licences — the "method of making
  the alterations, including any additional contents" of ODbL §4.6(b)), the **OSM input
  extract** itself (Geofabrik does not archive old extracts), and `ATTRIBUTION.md` +
  `attribution.json`. The release index links the attribution by hash, so the game shows it
  (settings → credits, and a short notice on the map). These objects are retained as long as
  the release is distributed (they are in the release's `.objects` list).
- **Attribution texts** (ADR 0011, workspace data sources):
  "© OpenStreetMap contributors — Open Database License (ODbL) 1.0,
  https://www.openstreetmap.org/copyright";
  "Datenquelle: BEV – Bundesamt für Eich- und Vermessungswesen, ALS DTM Höhenraster 1m,
  CC BY 4.0"; "Datenquelle: basemap.at, CC BY 4.0" (once imagery is baked); Copernicus DEM
  with its required notice where it is used. Asset packs and mod packages carry their own
  attribution (ADR 0014, ADR 0015); the game shows the attribution of everything loaded.

### 8. Maintainer setup

Step-by-step instructions (Cloudflare dashboard, tokens, GitHub environments, key
ceremony, costs) are in `tools/cdn/README.md`. Templates: `tools/cdn/upload.sh` (rclone,
dry-run by default), `tools/cdn/publish-world.yml` (phase-1 GitHub Actions template, not
wired into any workflow), `tools/cdn/publish-world-signed.yml` (phase 2), `tools/cdn/mirrors.json`.

## Consequences

- R2 is reached only through the S3 API and rclone; nothing in the pipeline or the client is
  R2-specific except the endpoint. Moving to another S3-compatible store or adding a second
  origin is an rclone remote and a DNS change; content-addressed objects copy 1:1.
- The release job is the single writer of what players see; producers of packs and tiles can
  upload in advance without effect — but content that no release references within the 7-day
  GC grace period is collected again. Concurrency groups are per repository: GC runs in the
  release repository's group; producers in other repositories upload only content a release
  will reference within the grace period.
- Phase 1 keeps the maintainer's setup to buckets, a domain, one token and one GitHub
  environment, at the price of trusting the R2 token and the CDN for integrity (§0).
- Phase 2: the maintainer holds the root key and must certify a signing key every ~90 days (a few
  minutes offline; a job warns in time). Losing both root copies means a game release with a
  new root.
- Phase 2: a daily scheduled job re-signs the head; if it stops, clients keep playing installed data
  but stop accepting updates after 7 days — a visible failure instead of a silent freeze.
  It also renews a head that has already expired. GitHub disables scheduled workflows in
  public repositories after 60 days without commits; the release repository must stay active
  (or the workflow be re-enabled), otherwise heads expire.
- Phase 2: publishing and re-signing share one concurrency group; GitHub cancels a *pending* run when
  another queues behind it, so a release dispatched while a run is active may need a second
  dispatch.
- Storage grows with retention (90 days of superseded releases); GC keeps it bounded.
- ADR 0014 §7's example layout (`manifests/1/8/138/88.json` + `.sig`) is replaced by §2 on
  acceptance; ADR 0015 can adopt the field name `sha256` in its envelope.

## Decisions (maintainer, 2026-12-03)

1. **Two buckets and hostnames:** `omniabus-cdn` on `cdn.omniabus.org` (world data) and
   `omniabus-mods` on `cdn-mods.omniabus.org` (mod index, ADR 0015).
2. **Staging bucket later:** `omniabus-staging` (and the `staging` role) are created when they
   are needed.
3. **Retention:** superseded releases stay available for **90 days** after they were
   superseded.
4. **Phase-2 details are decided when phase 2 starts.** Current leaning: 90-day signing keys
   and no manual approval step (write access to the release repository is the gate).
5. **Cache rule and rate limit later,** once traffic grows (1000 requests / 10 s per IP as the
   starting value).

## Amendment by ADR 0017 (2026-12-04)

Details and rationale in ADR 0017; in short:

- **New keys** in `omniabus-cdn`: `tiles/<major>/r/<recipe>/<z>/<x>/<y>/<overlay digest>.json`
  (write-once tile entries, immutable headers, `404` never cached), `catalogue/<major>/…`,
  `overlay/<major>/…`, `sources/osm/<snapshot>/…` (extracts, shards, write-once shard
  pointers), `sources/world/<major>/r/<recipe>/` (sources per recipe instead of per release
  number) and the mutable marker `warming/<major>.json`.
- **Release index** fields `recipe`, `catalogue` and `overlay`; **head** field `fold`.
  No-rollback orders by `(release, fold, generated)`; the +100 bound applies to `release`
  only. Publish check: a fold needs the live `release` (same recipe) and a higher `fold`; a
  new recipe needs a higher `release`.
- **GC roots** also cover the tile entries (and the parts they name) of live, retained and
  warming recipes, the warming recipe's catalogue, overlay index and sources, and the source
  snapshots those recipes name; GC re-lists entries right before deleting and never touches
  `warming/`.
- The daily **fold** is a scheduled workflow of the release repository (single writer).
  A second publisher repository, **`tile-builder`**, has its own R2 token. New host
  **`build.omniabus.org`** (Worker; serves no content).
- **Phase 2:** a `build` signing role; unfolded tile entries are accepted only with a valid
  `build` signature whose certificate is valid now.
