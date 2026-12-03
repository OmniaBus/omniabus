# Template for the `OmniaBus/mod-index` repository

Draft of ADR 0015 (status *Proposed*). This directory is the intended content of the
`OmniaBus/mod-index` repository, kept here until the ADR is accepted and the repository is
created. Workflows under `tools/mod-index-template/.github/` are **inert** here (GitHub only
runs `.github/workflows/` at a repository root). The Python tools and their unit tests run in
this repository's CI (`tools/run_tests.sh`).

| Path | Purpose |
|------|---------|
| `packages/<publisher>/<id>/<version>.json` | One index entry per package version (schema: `docs/formats/mod-index-v0/entry.schema.json` in `omniabus`) |
| `withdrawals/<publisher>/<id>/<version>.json` | Withdrawal notices `{reason, date}` (maintainers only, final) |
| `namespaces/<publisher>.toml` | Which GitHub accounts may publish `<publisher>.*` |
| `policy/licenses.toml`, `policy/limits.toml` | Licence allow-list, size limits, file and package types |
| `tools/omnia_index.py` | Pack, check, fetch, generate/verify entries, build the index, mirror (stdlib only) |
| `.github/workflows/index-helper.yml` | Release → entry → pull request (dispatch, issue form, poll) |
| `.github/workflows/validate.yml` | Checks of every pull request (no secrets) |
| `.github/workflows/publish.yml` | After merge: archives to the CDN by hash, index (unsigned in phase 1) |
| `.github/workflows/poll-releases.yml` | Hourly: new releases of listed repositories |
| `action/action.yml` | Reusable action for package repositories (pack, check, attach to the release) |
| `examples/package-release.yml` | Release workflow for a package repository |
| `POLICY.md` | Listing rules, namespaces, yanking, withdrawal, reporting and takedown |

## Flow

```
package repo                     mod-index                                   CDN / game
------------                     ---------                                   ----------
release v1.2.0 ──action──► asset <id>-1.2.0.zip
                                 index-helper (dispatch | issue | poll)
                                   inspect: fetch, check, entry   (no secrets)
                                   open-pr: re-check, App token, PR
                                 validate (pull_request, no secrets)
                                   verify-changed, type validator, [load test]
                                 review + merge
                                 publish (main, env "publish")
                                   mirror + rclone --immutable ───────────►  v0/packages/<sha256>.zip
                                   build-index ───────────────────────────►  v0/index.json
                                                     game: index over HTTPS → archive sha256 check
```

## Setting up the repository (when the ADR is accepted)

1. Create `OmniaBus/mod-index` (public), copy this directory's content to its root, add a
   `LICENSE` (CC0-1.0 for entries and tools, like the mod templates in ADR 0010).
2. Teams `index-maintainers`, `index-reviewers`; labels `listing-request`, `report` (the
   bot creates `index-entry` and `new-namespace` itself).
3. Ruleset on `main`: pull request required, review from code owners, required check
   `validate / entries` and `validate / tools`, no force pushes, no bypass for the bot.
4. GitHub App `omniabus-index-bot`, installed only on `mod-index`, permissions contents
   (write), pull requests (write), issues (write), metadata (read). Environment `index-bot`
   (deployment branches: `main`) with variable `INDEX_BOT_APP_ID` and secret
   `INDEX_BOT_PRIVATE_KEY`.
5. Environment `publish` (deployment branches: `main`, optionally required reviewers) with the
   CDN variables/secrets (ADR 0016, Cloudflare R2: vars `CDN_PROVIDER` = `Cloudflare`,
   `CDN_ENDPOINT` = the R2 S3 endpoint, `CDN_BUCKET` = `omniabus-mods`; secrets
   `CDN_ACCESS_KEY_ID`, `CDN_SECRET_ACCESS_KEY` of an R2 token limited to that bucket). No
   signing key in phase 1. **No repository-level secrets**: pull requests from
   same-repository branches (the bot's) could read them.
6. Repository settings: Actions → "Require approval for all outside collaborators" for fork
   PRs, workflow permissions read-only by default, private vulnerability reporting on.
7. First entry: `OmniaBus/bus-linz-ag` — release `v0.1.0` with the action, then the issue form
   or `workflow_dispatch` (repository + tag).
