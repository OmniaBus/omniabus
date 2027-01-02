# Releases

How a version gets to the players. Reasons and design: [ADR 0021](../decisions/0021-releases-and-self-update.md).

| Channel | Comes from | Version | On GitHub |
|---|---|---|---|
| **Test** | every night, if `main` changed and its tests are green (or *Actions → release → Run workflow*, `publish`) | `0.4.0-test.112` | pre-release `test-112`, the newest 7 are kept |
| **Stabil** | tag `v0.4.0`, then the maintainer approves the job | `0.4.0` | release, kept for ever |

## Rules

- `config/version` in `game/project.godot` is always the **next** version, plain `X.Y.Z`. Right after a Stabil
  release a pull request raises it.
- Only the **build number** (run number of `release.yml`) decides what is newer. So `release.yml` is never renamed
  or replaced by another file: the numbers would start again at 1.
- Mods (`game_version`) and map data (`min_game`) are compared with `X.Y.Z`. The `min_game` of the world index is
  **never raised above the current Stabil version** once there is one.
- All three platforms or nothing. The feed is switched last; a failed run changes nothing for players.

## A Stabil release

1. `docs/releases/<X.Y.Z>.md`: short German text for players. It appears in the game and on GitHub.
2. `git tag v<X.Y.Z> <commit on main> && git push origin v<X.Y.Z>`; the tests of that commit must be green. It must
   contain the newest Test build and the newest Stabil release, because their players are offered it as an update: tag the
   commit of the newest Test build or a later one.
   **No hotfix from an older commit:** a fix goes to `main`, then into a Test build, then into the next Stabil release.
3. Look at the commit of the run: is it on `main`, and did nobody change `.github/` or `tools/release/` in between? The checks of
   the run come from the tagged commit itself. Then approve the job `publish` (within 30 days).
4. Pull request with the next `config/version`.

**A run failed while publishing?** *Re-run failed jobs*, never *all jobs*: those would build other files than the ones already
published. Every step can run again. A failed Test run may also be left alone: the next one announces the changes; after a
Stabil release of older code it is refused.

## Switches

Repository variables, both off while they are not set: `RELEASE_PUBLISH` = `true` (without it packages are only built
and kept as artifacts of the run) and `RELEASE_NIGHTLY` = `true`.
Environments `release-test` (branch `main`) and `release-stable` (tags `v*`, with approval) each hold the secrets
`FEED_SIGNING_KEY`, `GAME_CDN_ACCESS_KEY_ID`, `GAME_CDN_SECRET_ACCESS_KEY` and the variables `GAME_CDN_ENDPOINT`,
`GAME_CDN_BUCKET`. Create them **before** `RELEASE_PUBLISH`: GitHub creates a missing environment without protection.
A tag ruleset for `v*` must limit who creates, moves and deletes these tags, and `main` must be protected from force pushes:
whoever can push a tag brings the workflow file that runs for it.

## Keys

`tools/release/keys.py` makes them (`create`) and replaces a lost or stolen one (`replace`), always on the maintainer's
computer. Give `replace` the **newest** published `keys.json`; it refuses an older one than the game's. `v1/keys.json` in the bucket is the list of valid public keys, signed with the offline backup key;
`game/updates/trusted_keys.json` is the same list built into the game. A replaced key reaches everybody through
`v1/keys.json`, without a new version of the game.

## For step 2 (self-update)

`Game.restart()` starts the game program again and quits, so the launcher ends and the new process has no launcher as its
parent. Before the update relies on that parent, `restart()` in a package has to ask the launcher for a new start (an agreed
exit code).

## Trying it here

```sh
scons target=template_release && scons launcher
python3 tools/release/package.py --channel test --version <config/version> --build 1 --out /tmp/p \
  --godot "$(python3 tools/release/fetch_godot.py editor --dir ~/.cache/godot-dist)" \
  --template "$(python3 tools/release/fetch_godot.py template --dir ~/.cache/godot-dist)"
python3 tools/release/smoke.py /tmp/p/*.zip
```
