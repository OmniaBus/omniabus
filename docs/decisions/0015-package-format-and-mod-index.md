# ADR 0015: One package concept and the mod index

- **Status:** Accepted (2026-12-03) — all recommendations, see *Decisions*
- **Date:** 2026-12-03
- **Refines:** ADR 0005 (decentralised mods, central `mod-index`). **Builds on:** ADR 0003
  (Lua sandbox), ADR 0010 (licences), ADR 0011 (asset storage), ADR 0012 (signed manifests,
  CDN layout), ADR 0013 (package format, accepted), ADR 0016 (content delivery, accepted),
  ADR 0014 (asset packs). ADR 0012 and 0014 are drafts written in parallel; where this ADR
  depends on them it says so.

## Context

ADR 0005 decided the shape: every modder keeps their own repository, a central `mod-index`
repository holds only entries (repo, tag, checksum, dependencies), pull requests add
versions, CI checks them, the community mirrors releases and the in-game browser reads the
index. It left open what a package *is* across content types, what an entry looks like, how
entries get written, what CI checks, how the game trusts what it downloads, and how
packages are removed again.

Three kinds of distributable content are on the way:

- **vehicle packages** — glTF + definition + Lua (ADR 0013, `docs/formats/bus-package-v0.md`:
  directory with `package.toml` + `vehicle.toml`, TOML, id `publisher.name`);
- **world asset/style packs and landmark models** (ADR 0014: "one manifest format for
  vehicle packages and world packs", files by sha256, same signature scheme);
- later **map overlays**, sounds, trams.

Mods are **untrusted** content from strangers. The index pipeline handles their files, and
the game runs their Lua. ADR 0012 proposed signed manifests with an offline root key and
ADR 0014 asked that the index be signed with the same scheme; the maintainer decided
(2026-12-03, with ADR 0016) that **phase 1 has no signatures** — integrity comes from sha256
and HTTPS from omniabus.org domains, signing follows as phase 2 (section 6.1). The first real entry will be
`OmniaBus/bus-linz-ag` (the Linz AG city bus, task Q).

The maintainer's idea for the workflow: an **index helper** — a GitHub Actions job in
`mod-index`, started with a repository URL and a release tag (and callable from a modder's
own repository on release), that reads everything from the release itself (no hand-edited
entries), computes the hash and opens the pull request, which then triggers the validation
CI.

## Decision

### 1. One package concept for all content types

A **package** is a directory with a **`package.toml` manifest at its root** plus
type-specific files. All types share one manifest *core*; each type adds its own keys and
files and has its own format document and validator:

| Key | Req. | Meaning |
|-----|------|---------|
| `format_version` | yes | Format `"MAJOR.MINOR"` **of this package type** (bus: `0.1`). |
| `id` | yes | `<publisher>.<name>` (lowercase, digits, `-`, `_`; 3–128). The publisher segment is a namespace in the index (section 3). |
| `name` | yes | Display name. |
| `version` | yes | SemVer `MAJOR.MINOR.PATCH[-pre]`. The index refuses `+build` metadata (it does not order versions). |
| `type` | yes | `vehicle` or `asset-pack` (ADR 0014) — **decided** by the maintainer (2026-12-03); later `style`, `map-overlay`, `sound`, each with its ADR and validator. |
| `kind` | for `vehicle` | Vehicle class: `bus` now; later `tram`, `trolleybus`, each with its validator. Other types have no `kind`. (ADR 0013) |
| `license` | yes | SPDX expression for everything in the package. |
| `authors` | yes | 1–64 strings. |
| `description` | no | ≤ 4096 bytes, plain text. |
| `homepage`, `repository` | no | `https://` URLs. |
| `game_version` | no | Version requirement on the game, e.g. `">=0.3"` (matched against the game's SemVer version, decision 12). |
| `[dependencies]` | no | `"<package id>" = "<requirement>"` (as in ADR 0013). |

Requirements: comma-separated comparators that all must hold — `">=1.2, <2"`, `"^1.4"`
(also the meaning of a bare `"1.4"`), `"~1.4.2"`, `"=2.0.0"`, `"*"`; partial versions as in
Cargo (`"<=1.2"` = `<1.3.0`, `">1.2"` = `>=1.3.0`). Pre-releases match only a requirement
naming a pre-release of the same `MAJOR.MINOR.PATCH` (npm/Cargo rule).

This is ADR 0013's manifest; this ADR only adds `kind` and the three optional keys and moves the
manifest core into a common schema, `docs/formats/mod-index-v0/package-manifest.schema.json`.
The bus schema (`bus-package-manifest-v0.schema.json`) must accept those keys too
(**assumption:** sibling task P adds them, or ADR 0013 is amended on acceptance). ADR 0014's
asset-pack manifest uses the same core and adds its per-asset attribution and file list as
type-specific keys.

**Distribution form:** a **zip archive** `<id>-<version>.zip` with `package.toml` at the
archive root, attached to a **GitHub release** of the package repository (GitHub only in
index v0). The archive is addressed by its **sha256** everywhere after that (entry, CDN,
mirrors, game cache). Archives must be safe to unpack anywhere: relative `/` paths without
`..`, `\`, `:`, NUL or control characters, no names Windows refuses, no case-insensitive
collisions, regular files only (no symlinks), no encryption, stored/deflate only, per-file
compression ratio ≤ 200 (zip bombs), only the file types of the allow-list (`.toml .lua .glb
.gltf .bin .png .jpg .jpeg .webp .ktx2 .ogg .wav .md .txt .json` and licence/readme texts).
**Never Godot resources** (`.gd .tscn .tres .res .scn .pck`: they can embed GDScript, so
"loading a model" would become "running code") and nothing with an executable, nested-archive
or Lua-bytecode magic number. glTF files may reference only files inside the package (or
`data:` URIs). The index additionally requires a **licence text** at the root — `LICENSE`, `LICENCE` or
`COPYING`, optionally with a `-`/`.` suffix, without extension, as `.txt`/`.md` or ending
in an SPDX version (`LICENSE`, `LICENSE-MIT`, `COPYING.md`, `LICENSE-CC-BY-SA-4.0`;
`COPYING.LESSER` must be renamed, e.g. `COPYING-LESSER`), or files in a `LICENSES/`
directory named the same way (`LICENSES/Apache-2.0.txt`, `LICENSES/CC0-1.0`) — ADR 0013 only
recommends it. Limits (tunable in
`policy/limits.toml`): 256 MiB archive, 512 MiB unpacked, 256 MiB per file, 4096 files,
64 KiB manifest, 256 KiB per script.

### 2. The `mod-index` repository

```
mod-index/
  packages/<publisher>/<id>/<version>.json   one entry per package version
  withdrawals/<publisher>/<id>/<version>.json  withdrawal notices (maintainers only)
  namespaces/<publisher>.toml                 who may publish <publisher>.*
  policy/licenses.toml, policy/limits.toml    allow-list, limits, file and package types
  tools/omnia_index.py                         helper, validator, index builder (stdlib only)
  action/action.yml                            reusable action for package repositories
  .github/workflows/{index-helper,validate,publish,poll-releases}.yml
  .github/ISSUE_TEMPLATE/{listing-request,report}.yml, .github/CODEOWNERS
  POLICY.md, README.md
```

The complete template lives in `tools/mod-index-template/` of this repository until the
repository is created (its tools and tests run in our CI meanwhile).

- **One small file per package version** — parallel pull requests never conflict, history
  and blame are per version, and immutability is checkable per file.
- **Entries are JSON** (`docs/formats/mod-index-v0/entry.schema.json`), because a bot writes
  them and the standard libraries of Python and Godot read and write JSON; humans edit only
  `yanked`. A **withdrawal** is a separate file under `withdrawals/` (section 7), a path
  that only maintainers own. Manifest-derived keys (id, version, type, name, licence, authors,
  description, homepage, game_version, format_version, dependencies) plus `source`
  (repository, tag, the **commit** the tag pointed to, asset URL), `archive` (sha256, size,
  `zip`), `manifest_sha256`, `added`.
- **Namespaces:** `namespaces/<publisher>.toml` lists the GitHub accounts (`github`) and their
  **numeric account ids** (`github_ids`) that may publish under `<publisher>`. Ids defeat
  "repo-jacking" (a deleted account name registered again by someone else). The first
  listing of a new publisher creates the file in the same pull request (label
  `new-namespace`, maintainer review). `omniabus` is bound to the `OmniaBus` organisation.
- **CODEOWNERS + ruleset:** maintainers own everything except `packages/`, which index
  reviewers may approve too. Every merge needs a review (no auto-merge in v0) and the green
  `validate` checks. The requester and the package's authors never approve their own entry
  (policy; the PR names the requester).
- **Secrets only in environments** (`index-bot`, `publish`, both limited to `main`), never
  as repository secrets — `pull_request` runs from same-repository branches (the bot's) could
  read repository secrets.

### 3. Licence policy (ADR 0010)

`policy/licenses.toml` is the allow-list (SPDX ids): **code** — OSI-approved licences (a
curated list) and CC0-1.0; **assets** — CC0-1.0, CC-BY-3.0/4.0, CC-BY-SA-3.0/4.0; **data** —
ODbL-1.0; plus a few `WITH` exceptions. An expression is accepted if it can be satisfied with
listed ids (`AND`: every part; `OR`: one choice suffices, the index redistributes under that
choice). `LicenseRef-*` is refused. A package containing Lua must name at least one code
licence. NC and ND licences are never accepted; such packages remain installable by hand.

### 4. Index helper

`.github/workflows/index-helper.yml`, three triggers:

1. **`workflow_dispatch`** (maintainers): inputs *repository URL* + *tag*;
2. **issue form** "List a package release": the issue body is parsed as data; accepted only
   from the repository owner or a public member of the owning organisation (others ask a
   maintainer to dispatch) — strangers cannot list other people's work (an account that files
   requests for many repositories of its own is blocked by the maintainers; a per-requester
   limit can follow if that happens);
3. **hourly poll** (`poll-releases.yml`, via `workflow_call`): new releases of repositories
   that already have a listed package — at most 2 per repository and 10 per run, only
   releases younger than 14 days, none that already has an `index/<owner>/<repo>/<tag>`
   branch (open *or* rejected PR; delete the branch to retry) or a `listing-failed` issue
   (a failed attempt files one, so a broken release is not retried every hour); candidates
   of all repositories are taken newest first; a failing repository is skipped with a
   warning, never stops the poll.

and a **reusable action** for package repositories (`action/action.yml`, used from the
package's release workflow, example in `examples/package-release.yml`): it packs the
package directory into a **reproducible** zip (sorted entries, fixed timestamps and modes,
dot-files skipped), runs the same checks as the index, refuses a tag that is not
`<version>`/`v<version>`, attaches the archive to the release (never replacing an existing
asset) and links a pre-filled listing-request issue in the job summary. Modders need **no
token for the index**: already listed packages are picked up by the poll, a first listing is
one issue. (Pushing index PRs from the modder's side would need a personal access token in
every package repository — rejected.)

The helper then works in **two jobs**:

- **`inspect`** — `contents: read`, **no secrets**. Validates the inputs by regex (they reach
  the shell only through environment variables), resolves tag → commit through the GitHub
  API, downloads the single `<id>-<version>.zip` asset with a hard size cap (the token is
  never sent to the download host), checks the archive (section 1), the manifest and the
  licence, compiles each Lua script with `luac -p` (parse only) and reports globals outside
  the script API, checks the namespace owner id, and generates the entry. It **never runs
  package content**: no clone or checkout of the package repository, no build, no install.
- **`open-pr`** — environment `index-bot` (main only). Treats `inspect`'s artifact as
  untrusted data: re-validates the entry with the trusted tools from `main`, writes it to its
  canonical path (and the namespace file for a new publisher), and only then mints a
  **GitHub App** token limited to this repository (contents, pull requests, issues). A
  `GITHUB_TOKEN` would not do: pull requests it opens do not trigger workflows, so validation
  would not run. The bot pushes a branch `index/<owner>/<repo>/<tag>` and opens the PR
  (entry JSON in the body); for an issue request it comments the PR link — or the failure.

### 5. Validation CI

`.github/workflows/validate.yml` runs on **`pull_request`, never `pull_request_target`**:
no secrets, read-only token, also for the bot's own branches. For every new or changed
entry (`verify-changed`), with the **tools and policy of the base commit**:

- all entries valid; path matches id and version; publisher namespace exists and the
  repository owner may publish; published entries unchanged except `yanked`; withdrawal files final;
  no entry deleted; a withdrawal is never reverted; dependencies resolve to listed,
  non-yanked versions (for added or changed entries; for published ones it is a warning, so
  yanking or withdrawing a dependency is never blocked). Policy and namespace-owner rules
  are likewise strict only for added or changed entry files: a published entry that a later
  policy change or namespace transfer would refuse is a warning, so it can still be
  published, depended on or withdrawn;
- the release is **downloaded again**: the tag must still point to the recorded commit, the
  asset URL must match, the owner's account id must match the namespace;
- the entry is **regenerated from the archive** and must be identical (so the hash, size and
  every manifest-derived field are proven, not trusted);
- archive safety, licence allow-list, size limits, no executables (section 1); Lua static
  check (`luac -p` + global names; a review aid — `_ENV[x]` escapes it, the sandbox of ADR
  0003 is the boundary);
- a **review summary** in the check's job summary, generated from the re-downloaded archive:
  every file with size and sha256 and **every Lua script in full** — the archive is built by
  the modder's CI, so the reviewer reviews what ships, not what the repository shows
  (scripts with invisible bidi/format characters are refused, so the summary reads as the code
  runs; also uploaded as an artifact when it exceeds the step-summary limit);
- the **type-specific validator** of the game at a pinned commit (`vehicle`/`bus` →
  `tools/validate_bus_package.py`, ADR 0013);
- a **headless load test** with a pinned game build (glTF import, definition, Lua `on_init`
  inside the sandbox with its CPU/memory limits) — switched on once the game has a
  `--check-package` entry point and a downloadable headless build.

A pull request can modify `validate.yml` itself — inherent to `pull_request`. That is why
the protection of the index is the **review rule** (CODEOWNERS + ruleset), not the check
alone, and why the check uses no secrets: a malicious PR can at most make its own check
green, which a reviewer sees. No workflow passes caches or artifacts from pull requests to
a privileged job.

### 6. Publishing

`.github/workflows/publish.yml` on `main` (after merge, weekly, or manually), environment
`publish` (main only; CDN credentials, no signing key):

1. `check-entries`; download every listed archive **the CDN does not have yet** as opaque
   bytes and accept it only if size and sha256 equal the entry (`mirror`); no package content
   is parsed here. The CDN is the source of truth for published archives; an archive that
   cannot be fetched (repository deleted, asset replaced, outage) is **left out of the index
   with a warning** — one package must never block publishing (and withdrawals) for all.
2. Upload to the CDN **by hash**: `v0/packages/<sha256>.zip` (`rclone --immutable`:
   existing objects are never modified). Delete archives of withdrawn versions.
3. Build the **compact index** (`docs/formats/mod-index-v0/index.schema.json`): per package
   and version the hash, size, manifest hash, format version, name, type, licence, authors,
   dependencies, game version, flags `yanked`/`withdrawn` (withdrawn versions carry only
   hashes and the withdrawal reason). Canonical JSON (sorted keys, no whitespace, UTF-8).
   `release` = the generation time in Unix seconds (the game ignores an index older than the
   one it has cached).
4. Upload it as **`v0/index.json`** (one object, replaced atomically; short cache lifetime).

Community **mirrors** may copy `packages/<sha256>.zip`: archives are verified against the
sha256 in the index, so a mirror can serve them untrusted. In phase 1 the **index itself is
fetched only from `cdn-mods.omniabus.org` over HTTPS** (mirrors of the index need phase 2).
Mirrors are expected to drop withdrawn archives (`list-withdrawn`). **CDN (ADR 0016):** Cloudflare R2 bucket `omniabus-mods`,
served as `https://cdn-mods.omniabus.org/` (paths above are relative to it), separate from
the world bucket `omniabus-cdn` (`cdn.omniabus.org`) so the mod-index credentials cannot
touch world data. GitHub environment `publish`: vars `CDN_PROVIDER`, `CDN_ENDPOINT`,
`CDN_BUCKET`, secrets `CDN_ACCESS_KEY_ID`, `CDN_SECRET_ACCESS_KEY`. The workflow only
needs an rclone S3 remote, so the same layout works on any S3-compatible store.

#### 6.1 Phase 2: signing (later, not built now)

Reserved so it can be added **without a format break**: a detached signature
`v0/index.json.sig` next to the index (the ADR 0012/0016 envelope: Ed25519, offline root key
compiled into the game, short-lived role-bound key for role `mod-index`, `sha256` field
naming the signed bytes). Phase-1 clients never request it; phase-2 clients require it and
then also accept the index from untrusted mirrors, check an `expires` time (added as
`index_version` 0.2; 0.x clients ignore unknown top-level keys) and refuse a lower `release` than seen
(no rollback, `release` bounded by the signing time). The index bytes are already canonical
JSON, so nothing about the index changes when signing starts.

### 7. Yanking, withdrawal, reporting

- **Yank** (`"yanked": {reason, date}`): not offered for new installs; installed copies and
  pinned references (maps, multiplayer sessions) keep working. Reversible.
- **Withdraw** (file `withdrawals/<publisher>/<id>/<version>.json` = `{reason, date}`,
  CODEOWNERS: maintainers only): legal or security removal; the archive leaves the CDN; the
  game **disables installed copies** and shows the reason. Final — the file can never change
  or disappear; fixes come as a new version. Withdrawing a version that others depend on is
  never blocked (their dependency problem becomes a warning; new entries depending on it are
  refused).
- **Reporting** (`POLICY.md`): security problems privately (GitHub private vulnerability
  reporting); copyright/licence claims, attribution and content problems via an issue form or
  privately by e-mail. Maintainers yank while they examine a claim, withdraw if it holds;
  authors may answer. Namespace disputes are decided by the maintainers.

### 8. In the game

- The mod browser downloads `https://cdn-mods.omniabus.org/v0/index.json` (HTTPS with
  certificate validation, this host only in phase 1), validates it against the schema and
  keeps the cached one if the new `release` is lower. The last index is cached for offline
  use. Unknown top-level keys are ignored (room for phase 2).
- Strings from the index (names, descriptions, authors) are **plain text** — never BBCode or
  rich text (no clickable links or images from strangers).
- **Install:** resolve dependencies — one version per package id, the highest non-yanked,
  non-pre-release version that satisfies all requirements, the game version and the
  supported format versions; backtracking over candidates; a conflict is shown to the
  player with the requirement chain, never forced. Download each archive by hash (CDN, then
  mirrors), **verify sha256 before opening it**, unpack with the same safety rules as the
  index (the game repeats the checks; it does not trust that CI ran), check that
  `package.toml`'s hash, id and version match the index, then run the type's own validator
  (ADR 0013) and move the directory into place atomically:
  `user://packages/<id>/<version>/`. The downloaded archive is deleted after unpacking
  (cache by hash optional, size-limited).
- **Updates:** on each index refresh the browser lists newer compatible versions; the player
  updates explicitly (never during a session). The old version stays until the new one is
  installed and is removed when nothing pins it. Maps and multiplayer sessions may **pin**
  exact versions (yanked versions remain downloadable for them).
- **Withdrawn** installed versions are disabled at the next index refresh, with the reason.
- **Manual installs** (packages not in the index, e.g. NC-licensed) go to
  `user://packages/local/`, are marked *unverified*, and get the same unpack checks and the
  same Lua sandbox.

### 9. First entry: `OmniaBus/bus-linz-ag`

When the repository exists and has a first package (task Q): `package.toml` with id
`omniabus.bus-linz-ag`, `examples/package-release.yml` as its release workflow, release
`v0.1.0` → the action attaches `omniabus.bus-linz-ag-0.1.0.zip` → maintainer dispatches the
index helper with repository + tag → review → merge → publish. The `omniabus` namespace
(`OmniaBus`, account id 364124090) is part of the template.

## Security model (summary)

| Threat | Mitigation |
|--------|------------|
| Malicious archive (path traversal, symlinks, zip bomb, executables, Godot resources) | Checked in `inspect`, again in `validate`, again in the game before unpacking; allow-list of file types |
| Code injection through issue text or workflow inputs | Values only via env, regex-validated; no `${{ }}` of untrusted data in `run:` |
| Secrets exposed to untrusted content | `inspect` and `validate` have no secrets; the App token exists only after re-validation; `publish` parses no package content |
| PR changes the validation workflow | `pull_request` without secrets; CODEOWNERS + required review; base tools for entry checks |
| Release asset replaced or tag moved after review | Hash pinned in the entry; validate re-downloads and compares commit; publish accepts only the pinned hash; CDN copy is by hash |
| Archive differs from the reviewed repository | Review summary of the actual archive (files, hashes, full Lua sources) in the check |
| One package (deleted repo, outage) blocks publishing | CDN is the source of truth; unfetchable new archives are left out with a warning |
| Strangers list others' work | Issue requests only from the repository owner / public org members |
| Request spam from one account (many own repositories) | Maintainers block the account; per-requester limit later if needed |
| Reviewer approves their own package; reviewer withdraws | Policy forbids self-approval (requester named in the PR); withdrawals in a maintainer-only path |
| Name takeover (deleted account re-registered) | Namespaces pin numeric account ids |
| Archive tampering on CDN or mirror | sha256 + size from the index, verified before the archive is opened |
| Index tampering in transit | Phase 1: HTTPS from `cdn-mods.omniabus.org` only (no index mirrors) |
| Index tampering at the CDN (stolen R2 token, Cloudflare account takeover) | **Accepted risk in phase 1:** R2 token limited to the mods bucket and the `publish` environment, account 2FA; still sandboxed Lua and the game's own archive checks. Phase 2 signatures (6.1) close it |
| Malicious Lua at runtime | ADR 0003 sandbox (the boundary); static check is a review aid only |
| Malicious text in names/descriptions | Control/format characters refused; shown as plain text |

## Decisions (maintainer, 2026-12-03)

All recommendations accepted:

1. **One package concept** on ADR 0013's `package.toml` (ADR 0013 accepted: `type =
   "vehicle"` + `kind`, CC0 default package) as the common core, plus the optional
   `homepage`, `repository`, `game_version`.
2. **Distribution:** zip as a GitHub release asset `<id>-<version>.zip`; GitHub only in v0
   (Codeberg/GitLab later).
3. **Entries as JSON**, one file per version, under `packages/<publisher>/<id>/`.
4. **Listing triggers:** dispatch + issue form + hourly poll; modders need no tokens.
5. **Namespaces** bound to GitHub account names *and* ids; new publishers via maintainer
   review.
6. **Human review for every entry** in v0. (Later option: auto-merge new versions of an
   already listed package when CI is green and the namespace is unchanged.)
7. **Licence details:** scripts need a code licence (OSI or CC0); a licence text in the
   archive is required; `OR` expressions are accepted if one allowed choice includes a code
   licence where needed; the curated list in `policy/licenses.toml`.
8. **Limits:** 256 MiB per archive, 512 MiB unpacked, 4096 files, the file-type allow-list.
9. **Signing:** none in phase 1 (sha256 + HTTPS, ADR 0016); phase 2 per section 6.1 with
   the reserved detached `v0/index.json.sig`.
10. **Withdrawn = disabled** in the game (not only a warning).
11. **Pre-releases** are listed but installed only on opt-in.
12. **Game version:** the game gets a SemVer version number, starting at `0.1.0` in
    `project.godot` (`application/config/version`); `game_version` requirements are matched
    against it. The game change itself comes with task Q (first runtime package).
13. **CDN:** Cloudflare R2, bucket `omniabus-mods` at `cdn-mods.omniabus.org` (ADR 0016; no
    `mods/` prefix), via rclone (S3 API).
14. **Load test:** a headless `--check-package <dir>` entry point in the game; it comes with
    task Q, and the validate job's load-test step is switched on once a headless build is
    published.
15. **Archive provenance:** the review summary (files, hashes, all Lua) is enough for v0;
    rebuilding archives from the recorded commit stays a later option.
16. **Package types:** `type = "vehicle"` with a required `kind` (`"bus"`; later `"tram"`,
    `"trolleybus"`) and `type = "asset-pack"` (ADR 0014); `kind` is copied into the entry and
    the compact index; `policy/limits.toml` lists the accepted kinds per type.

**Follow-ups:** create `OmniaBus/mod-index` from `tools/mod-index-template/` (setup checklist
in its README); game version number and `--check-package` with task Q; enable `asset-pack` in
`policy/limits.toml` once ADR 0014 has a validator.

## Consequences

- A package is the same thing for every content type; the index, CDN and the game's
  installer are written once. New types need a format ADR, a schema and a validator.
- Entries are generated, never typed: mistakes in hashes or copied metadata cannot happen;
  every PR is reproducible from the release.
- The index is protected by review, not by CI alone; maintainers must keep the ruleset and
  CODEOWNERS in place. In phase 1 the CDN credentials are as sensitive as a signing key
  would be (whoever can write the bucket can change the index).
- Modders need a GitHub repository and a release; the reusable action makes that one
  workflow file. Index listing needs an open licence (some OMSI-scene modders will stay
  outside, as accepted in ADR 0010).
- The game needs: a package installer (verification, dependency resolution, atomic
  install, pins), HTTPS index download (signature verification in phase 2), a
  `--check-package` mode, and a version number.
- Running costs: CDN storage/bandwidth for all listed archives (limits in `policy/`), one
  GitHub App, two protected environments.
- `tools/mod-index-template/` moves to `OmniaBus/mod-index` when that repository is created;
  `docs/formats/mod-index-v0/` stays here as the format the game reads.
