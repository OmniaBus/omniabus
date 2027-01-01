# ADR 0021: Releases and self-update

- **Status:** Accepted (2027-01-01, maintainer)
- **Date:** 2026-12-29
- **Builds on:** 0008 (toolchain), 0010 (GPL), 0015 (mod index: `game_version`), 0016 (CDN,
  signing as a later phase), 0019 (`min_game` of the world index).
- **Differs from:** 0012/0016 for this one feed: signed from the first day, with RSA instead of
  the Ed25519 planned for tiles (§5).

## Context

Nobody can play OmniaBus without building it from source. There is no release, no export preset
and no package; CI builds and tests Linux only. The world, the line catalogue and the mods
already update themselves from the CDN, separately from the program, and both can ask for a
minimum game version. What is missing is the program itself: packages for Windows, Linux and
macOS, and a way to always play the newest version without effort.

**Goals:** packages for three platforms built by GitHub without a manual step; one click in the
main menu from "new version" to playing it; the maintainer and a few testers first, strangers
later without a redesign.

**Non-goals:** delta updates (a package is small: ~40 MB of game files plus the engine), stores
(Steam, itch.io), Flatpak/AppImage/installers, 32-bit, Windows and Linux on ARM.

**Constraints (maintainer, 2026-12-29):** no developer account with Microsoft or Apple, and no
costs. So packages are never signed for Windows or notarised for macOS, and both systems warn at
the first start (§6).

**Must not happen:** an update that is forced, starts during a drive, loses settings, mods or
tiles, leaves a game that does not start, or installs a file that we did not publish.

## Approaches considered

| Approach | For | Against |
|---|---|---|
| A. Hint in the menu with a download link | little work | every update is unpacked by hand |
| **B. The game updates itself** (chosen by the maintainer) | one click, no third party | most work; files of a running program are locked on Windows |
| C. A store does it | updates come for free | account, for Steam a fee; tied to a third party |

A is step 1 of B and stays the fallback wherever B cannot work.

## Decision

### 1. Two channels

| | **Test** | **Stabil** |
|---|---|---|
| When | every night, if `main` changed since the last Test build and the `tests` run of that commit is green | when the maintainer pushes a tag `v<X.Y.Z>` and approves the publish job |
| Version | `<X.Y.Z>-test.<build>` | `<X.Y.Z>` |
| GitHub | pre-release `test-<build>`; the newest 7 are kept, older ones are deleted with their tags | release, kept for ever |
| Notes | titles of the merged PRs since the last Test build | short German text, written for players, in `docs/releases/<X.Y.Z>.md` |

- `config/version` on `main` is always the **next** version. After a Stabil release a PR raises it.
- `build` is one number for both channels that only goes up (`GITHUB_RUN_NUMBER` of the release
  workflow). **Only `build` decides what is newer**, never the version text.
- Requirements (`game_version` of mods, `min_game` of the world) are compared with `X.Y.Z`
  without the `-test` part: a Test build of 0.4.0 counts as 0.4.0. Otherwise testers could not
  use what is made for the next version.
- `min_game` of the world index is never raised above the current Stabil version (once there is
  one): both channels read the same world, and players on Stabil must have an update to go to.
- Changing Test → Stabil never installs an older build. The game says that it waits for the
  next Stabil release and stays on its build until then: older code may not read newer data.

### 2. Packages

| Platform | File | Extension built on |
|---|---|---|
| Windows x86_64 | `OmniaBus-<version>-windows-x86_64.zip` | Windows runner |
| Linux x86_64 | `OmniaBus-<version>-linux-x86_64.zip` | the oldest Ubuntu runner offered (old glibc) |
| macOS universal (Intel + Apple) | `OmniaBus-<version>-macos-universal.zip` | macOS runner |

- Windows and Linux: one folder `OmniaBus/` with a small launcher (§7), `state.json`,
  `README.txt`, the licences (GPL, mod exception, credits, engine and third-party notices) and
  `versions/<build>/` = the game: executable, `.pck` beside it (not embedded), extension library,
  `install.json` (`build`, `channel`, `platform`). macOS: `OmniaBus.app` without the launcher;
  `install.json` goes in before the app is signed.
- `template_release` of engine and extension. Debug switches that hang on
  `OS.is_debug_build()` are therefore off, as intended.
- `game/export_presets.cfg` is versioned. Tests, tools and developer regions are not exported.
- User data stays in Godot's user directory. The package folder holds nothing a player made.
- GPL: every release also carries a full source archive (with submodules and LFS files, which
  GitHub's own archives lack).

### 3. Workflow `release.yml` (repo `omniabus`)

```
plan ──> source ──> build + smoke (windows | linux | macos) ──> publish
```

1. **plan** (no secrets): nightly or tag; checks "something new" and "tests green"; sets
   version and build. A tag must equal `config/version` and lie on `main`.
2. **source**: one checkout with submodules and LFS from the shared Actions cache, passed on as
   an artifact (it is also the source archive). The LFS allowance is ~1 GB per month, so the
   three build jobs never fetch LFS themselves.
3. **build**, one job per platform: extension, import, export with hash-pinned engine and
   templates. **Smoke test on the same platform from the unpacked package**: start headless with
   `--smoke`, which loads the extension, the main menu and the test track, drives a few seconds,
   loads the default bus with its scripts and exits 0. No log line with `SCRIPT ERROR`. Runners
   have no GPU: broken shaders are found by the local GPU tests, not here.
4. **publish** (the only job with secrets; standard library only next to them) runs in the
   environment `release-test` (no approval) or `release-stable` (the maintainer approves):
   creates the GitHub release, uploads, downloads again and compares hashes, then signs
   and replaces the channel's feed **last**.

All three platforms must pass. A failed night changes nothing for players: the feed still points
to the last good build. If one platform is broken for longer, that is a bug to fix, not a reason
to publish without it.

### 4. Update feed

One small object per channel in a **bucket of its own**, served as
`https://cdn-game.omniabus.org/v1/<channel>.json`: the token for it can touch neither tiles nor
mods. Packages are downloaded from GitHub Releases (no traffic cost for us, no API limit).

```json
{"payload": "<base64 of the JSON below>", "sigs": [{"key": "test-1", "sig": "<base64>"}]}
```
```json
{"schema": 1, "channel": "test", "version": "0.4.0-test.112", "build": 112,
 "commit": "…", "published": "2027-01-10T02:40:00Z", "notes": "…", "page": "https://github.com/…",
 "files": {"windows-x86_64": {"url": "https://github.com/…", "size": 0, "sha256": "…"}}}
```

Payload and signature are one object, so a switch is atomic. The feed gives a short cache time.
An unknown `schema`, or no signature by a known key, leads to the hint "Update kann nicht geprüft
werden" with the link to the download page.

### 5. Signature

A tile that was tampered with is a broken picture; a tampered program runs with the player's
rights. So this feed is signed from the start, although signing of tiles comes later.

- RSA 4096 with SHA-256, because Godot's `Crypto.verify` does it without a new library in the
  game. The client checks: signature over the payload bytes, channel, `build` higher than its
  own, URL below `https://github.com/OmniaBus/omniabus/releases/download/` (redirects only over
  HTTPS to `*.githubusercontent.com`), size, sha256.
- **One key per channel**, each the secret of its own environment. The Test key is never accepted
  for Stabil: a compromised nightly job cannot reach players on Stabil.
- **A backup key** whose private half exists only offline with the maintainer. It signs nothing
  but the key list `v1/keys.json` (number, valid public keys per channel). The game has the
  first list built in, fetches the current one before the feed and accepts only a higher number.
  So a lost or stolen channel key is replaced for everybody, also for players who skipped
  versions. Only if the backup key is lost too, players have to download by hand once.
- This signature is free and our own. It does **not** remove the warnings of §6.

### 6. First start on Windows and macOS

Accepted for good, because of the constraint above:

- **Windows:** SmartScreen shows "unknown publisher"; *More info → Run anyway* starts the game.
  Windows with *Smart App Control* switched on may refuse without such a button.
- **macOS:** the export carries Godot's built-in ad-hoc signature (free, no account; Apple
  processors start nothing without one). The first start is refused and has to be allowed under
  *System Settings → Privacy & Security → Open Anyway*.

The download page and `README.txt` say so plainly, with pictures, and give the sha256. The exact
steps are checked on real devices before the text is written. We never tell players to switch
the protection off for the whole system.

### 7. Update in the game

```
Main menu:  Version 0.4.1 ist da   [Was ist neu?]  [Aktualisieren]
            → lädt (Balken, Abbrechen) → prüft → startet neu
Settings:   Updates — Kanal: Stabil | Test · Automatisch nachsehen: an | aus · [Jetzt nachsehen]
```

- Checks at the start in the main menu, at most every 6 hours, and on the button. Nothing is
  sent but the normal request. Offline or an invalid feed: silent, the button says why.
- Never during a drive, never forced. When the world needs a newer game (`min_game`), the
  existing message gets the same button.
- The first channel is the one of the downloaded package.
- Builds from source (`install.json` missing) have no updater.

**Launcher and versions side by side** (Windows and Linux). No file of a running or working
version is ever changed:

```
OmniaBus/
├── OmniaBus(.exe)     launcher: small C++ program, no window, no network
├── state.json         current, previous, trying, bad
└── versions/112/  versions/113/
```

1. The game downloads to the user directory, checks size and sha256, and unpacks to
   `versions/113.part`, then renames it to `versions/113`. Unpacking follows the safety rules of
   the mod installer (no absolute paths, no `..`, no links, size limits), but as a mode of its
   own: mods must go on refusing programs, and mod downloads must go on refusing redirects.
2. It writes `state.json` (new file + rename: `current` 113, `trying` 113, `previous` 112) and
   quits with an agreed exit code. The launcher, its parent, starts `current`.
3. The new version reports from the main menu that it runs (`trying` is cleared). **Before that
   it writes no user data**: no settings, no migration, no world or mod sync. So the old version
   finds everything as it left it.
4. If it ends before the report, or could not be started at all, the launcher marks 113 as
   `bad`, starts 112 again, and the player sees one sentence about it. 113 is not offered again.
   A version that hangs is not killed; the same happens when the player closes it.
5. After the report, all versions but the current and the previous one are deleted.

After a power cut at any moment, `state.json` names a complete version: either the old one, or
the new one, which gets one more try before the launcher goes back. If the folder is not
writable or space is short, nothing has changed and the game offers the download page.

The launcher is kept so small that it hardly ever changes. A release can carry a newer one; the
game replaces it by rename and keeps the old one until the next start has worked. If a running
launcher cannot be replaced, the old one stays: `state.json` has a `schema` and new launchers
read old files.

**macOS** gets the hint with the link. Self-update there waits until somebody with a Mac tests
regularly.

## Steps

1. **Packages + hint.** Export presets, `--smoke`, version rules of §1, `release.yml` with both
   channels, signed feed, menu hint with link, download page on the website.
   *Done when* a Test build has started on a real Windows, Linux and macOS computer and drove
   line 38 on Windows and Linux.
2. **Self-update** on Windows and Linux (step 1 already ships the launcher and the folders).
   Afterwards the maintainer's laptop runs the Test package instead of a source build.
   *Done when* these are tested on both systems: normal update, broken package, wrong signature,
   older build, crash of the new version (old one returns), read-only folder, cancelled
   download, a new version that cannot be started at all. Killed at every stage of the update,
   the next start must always bring up a working version.
3. **First Stabil release**, when the maintainer says so.

## What the maintainer has to do once

- Cloudflare: bucket, domain `cdn-game.omniabus.org`, token for this bucket only.
- GitHub: environments `release-test` and `release-stable` (themselves as reviewer), secrets.
- Run a small script that makes the three key pairs, and keep the backup key offline.
- Find a Windows and a macOS computer for the first start (own or a tester's).

Step-by-step instructions come with step 1. Nothing here costs money.

## Consequences

- Strangers can try the game; every merged change reaches testers the next morning.
- Compiler and platform differences of Windows and macOS show up every night. Expect fixes at
  the start: the code names both platforms, but was never built there in CI.
- `main` must stay playable, because it ships every night.
- The warnings of §6 will cost some players. A free programme that signs open-source software
  in its own name exists for Windows (SignPath Foundation). It is not part of this decision.
- Two versions on disk instead of one. In return no file is swapped in place. (An in-place swap
  by the new version itself was drafted first and dropped: it could not recover from a new
  version that does not start, from a lock halfway through, or from a power cut.)
- A fourth program part to maintain, the launcher. Virus scanners may look at it harder than at
  the game; checked on a real Windows computer in step 2.
- User data formats: a version may write a new format only after its report (§7.3).

## Left to the builder

File and class names, menu layout within `docs/ui/menu-guidelines.md`, how the game reports
to the launcher, compression level, retry rules of the download.
