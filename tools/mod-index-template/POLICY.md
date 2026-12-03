# Mod index policy

Policy of the `OmniaBus/mod-index` repository (ADR 0015, accepted). Changes need maintainer review.

## What can be listed

- **Packages** in an OmniaBus package format (today: vehicles of kind `bus`, ADR 0013;
  asset packs once ADR 0014 has its validator), as one
  `<id>-<version>.zip` asset of a GitHub release in the author's own repository (ADR 0005).
- **Open licences only** (ADR 0010), stated as an SPDX expression in `package.toml`, with the
  licence text in the archive:
  - code (Lua): an OSI-approved licence or CC0-1.0;
  - assets (models, textures, sounds): CC0-1.0, CC-BY-3.0/4.0, CC-BY-SA-3.0/4.0;
  - data derived from OpenStreetMap: ODbL-1.0.

  **NonCommercial (NC) and NoDerivatives (ND) licences are never listed** — the index must
  be allowed to mirror every package and the community must be allowed to maintain it.
  Such packages can still be installed by hand; they just are not in the index.
- Only content the authors have the rights to. Logos and liveries of real operators: only
  with permission or where the law allows it; the reviewer may ask.
- **No executables, no Godot resources** (`.gd`, `.tscn`, `.tres`, `.res`, `.scn`, `.pck`), no
  nested archives, no Lua bytecode; only the file types in `policy/limits.toml`.
- Size limits in `policy/limits.toml` (today 256 MiB per archive).

## Namespaces

A package id is `<publisher>.<name>`. The first listing of a publisher creates
`namespaces/<publisher>.toml`, binding the publisher to GitHub accounts (by name and numeric
id). Afterwards only repositories of those accounts can publish under it. Maintainers may
refuse or reassign publisher names that impersonate someone (operators, manufacturers, other
modders). Transfers: a pull request signed off by the current owners.

## Versions are immutable

A listed version never changes: its archive is addressed by sha256 and copied to the CDN.
Fixes are new versions. Entries are never deleted; instead:

- **Yank** (`"yanked": {reason, date}`): a broken release. Not offered for new installs;
  installed copies and maps or multiplayer sessions pinned to it keep working. Authors or
  maintainers open a PR; a yank can be lifted by removing the field.
- **Withdraw** (a file `withdrawals/<publisher>/<id>/<version>.json` with `{reason, date}`):
  legal or security removal. The archive is deleted from the CDN, the game disables
  installed copies and shows the reason. Cannot be undone — the author publishes a fixed new
  version. Only maintainers withdraw (CODEOWNERS).

## Reporting and takedown

- **Security problems** (a package that escapes or attacks the Lua sandbox, crashes the
  game on purpose, exploits a parser): report privately through *Security → Report a
  vulnerability* of this repository or of `OmniaBus/omniabus`. Maintainers withdraw affected
  versions first and investigate afterwards. A sandbox escape is a bug in the game and
  gets top priority (ADR 0003).
- **Copyright or licence claims, missing attribution, offensive content:** the *Report a
  listed package* issue form, or e-mail to the maintainers (address in the repository
  profile) for claims that should not be public. A takedown request identifies the work,
  the claimed rights and the listed package. Maintainers yank the package while they look
  at the claim, inform the author through the package repository, and withdraw it if the
  claim holds. Authors may answer (counter-notice) in the same thread; a withdrawn package
  can come back as a new version once the problem is fixed.
- Withdrawals are public (the withdrawal file keeps the reason), so community mirrors can follow them;
  mirrors are expected to delete withdrawn archives.

## Reviews

Every entry pull request needs a green `validate` check and a review by an index reviewer
who is neither the requester nor an author of the package. Listing requests through the
issue form are accepted from the repository owner (or a public member of the owning
organisation); anyone else asks a maintainer.
The reviewer looks at what CI cannot: screenshots/README, plausibility of the licence and
authorship, names, content — and reads the Lua scripts in the check summary (they are taken
from the archive that ships, which the author's CI built). First listings and new namespaces need a maintainer.
