#!/usr/bin/env python3
"""Publishing job of release.yml (ADR 0021 §3.4), in four steps that each see only their secrets:

  publish.py check    everything is set up, the files are complete, the build is newer (feed secrets)
  publish.py release  GitHub release: draft, upload, download again, compare, publish (GH_TOKEN)
  publish.py feed     sign and replace v1/<channel>.json: the switch for the players (feed secrets)
  publish.py prune    delete all but the newest 7 Test releases, and drafts of failed runs (GH_TOKEN)

with --channel --version --build --commit --dir PACKAGES --notes FILE. Every step can run again after
a failure: what is published is never changed, and the feed moves only when all files are there.
Python standard library, gh and openssl only.
"""

from __future__ import annotations

import argparse
import datetime
import hashlib
import http.client
import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import feed  # noqa: E402
import package  # noqa: E402
import plan  # noqa: E402
import s3  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
REPO = "OmniaBus/omniabus"
TRUSTED = ROOT / "game/updates/trusted_keys.json"
FEED_MAX_AGE = 300
KEEP_TEST = 7
SECRETS = ("FEED_SIGNING_KEY", "GAME_CDN_ENDPOINT", "GAME_CDN_BUCKET", "GAME_CDN_ACCESS_KEY_ID", "GAME_CDN_SECRET_ACCESS_KEY")


class PublishError(Exception):
    pass


def sha256(path: Path) -> str:
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def assets(a: argparse.Namespace) -> dict[str, Path]:
    """platform (or "source") -> file; the folder must hold exactly these four."""
    want = {p: package.zip_name(a.version, a.channel, a.build, p) for p in feed.PLATFORMS}
    want["source"] = package.source_name(a.version, a.channel, a.build) + ".tar.gz"
    have = {p.name for p in a.dir.iterdir()}
    if have != set(want.values()):
        raise PublishError(f"expected {sorted(want.values())}, found {sorted(have)}")
    return {k: a.dir / v for k, v in want.items()}


def bucket() -> s3.Bucket:
    return s3.Bucket(*(os.environ[n] for n in SECRETS[1:]))


def valid_keys(b: s3.Bucket, channel: str) -> dict[str, str]:
    """The channel's keys in the published key list, which is what the games out there accept."""
    trusted = json.loads(TRUSTED.read_text())
    if not trusted:
        raise PublishError("game/updates/trusted_keys.json is empty: the keys have not been made yet")
    live = b.get("v1/keys.json")
    if live is None:
        raise PublishError("v1/keys.json is not in the bucket")
    number, keys = feed.read_key_list(live, trusted["backup"])
    built_in = feed.read_key_list(json.dumps(trusted["list"]).encode(), trusted["backup"])[0]
    if number < built_in:  # the games take the newer one of the two
        raise PublishError(f"v1/keys.json has number {number}, the game has {built_in}: upload the newest keys.json")
    return keys[channel]


def live_feed(b: s3.Bucket, channel: str, keys: dict[str, str]) -> dict | None:
    data = b.get(f"v1/{channel}.json")
    if data is None:
        return None
    try:
        return feed.verify(data, keys)
    except feed.FeedError:
        # After a key was replaced the old feed is no longer valid: it must not block the new one.
        print("::warning::the live feed has no valid signature, it is replaced")
        return None


def step_check(a: argparse.Namespace) -> None:
    missing = [n for n in SECRETS if not os.environ.get(n)]
    if missing:
        raise PublishError(f"not set up, nothing was published: {', '.join(missing)} missing in the environment release-{a.channel}")
    assets(a)
    b = bucket()
    keys = valid_keys(b, a.channel)
    feed.key_id_of(os.environ["FEED_SIGNING_KEY"], keys)
    feed.check_replace(live_feed(b, a.channel, keys), a.channel, a.build, a.commit)


def gh(*args: str, check: bool = True) -> subprocess.CompletedProcess:
    r = subprocess.run(["gh", *args, "--repo", REPO], capture_output=True, text=True)
    if check and r.returncode:
        raise PublishError(f"gh {' '.join(args[:3])}: {r.stderr.strip()}")
    return r


def tag_commit(tag: str) -> str | None:
    """The commit of a tag on GitHub, None if there is no such tag."""
    r = subprocess.run(["gh", "api", f"repos/{REPO}/commits/tags/{tag}", "--jq", ".sha"], capture_output=True, text=True)
    if r.returncode:
        if "No commit found" in r.stderr or "HTTP 404" in r.stderr:
            return None
        raise PublishError(f"gh api: {r.stderr.strip()}")
    return r.stdout.strip()


def check_tag(tag: str, a: argparse.Namespace) -> None:
    """A release may wait for its approval for days: the tag must still be the commit that was built."""
    at = tag_commit(tag)
    if at != a.commit and not (at is None and a.channel == "test"):  # GitHub makes the Test tag
        raise PublishError(f"the tag {tag} is at {at}, but {a.commit} was built")


def check_order(a: argparse.Namespace) -> None:
    """Of the builds of both channels the higher number must have the later commit: who changes the channel
    is offered the higher one. plan.py looked too, but the other channel may have moved since."""
    others = {plan.announced("stable" if a.channel == "test" else "test")}
    if a.channel == "stable":
        # Not only the announced Test build: somebody may still play the last one before this release.
        listed = json.loads(gh("release", "list", "--limit", "100", "--json", "tagName,isDraft,isPrerelease").stdout)
        tag = plan.newest_test_tag([r["tagName"] for r in listed if r["isPrerelease"] and not r["isDraft"]], a.build)
        if tag:
            others.add((int(tag.removeprefix("test-")), tag_commit(tag)))
    for other in others - {None}:
        check_pair(a, *other)


def check_pair(a: argparse.Namespace, build: int, commit: str) -> None:
    old, new = (commit, a.commit) if build < a.build else (a.commit, commit)
    r = subprocess.run(["gh", "api", f"repos/{REPO}/compare/{old}...{new}", "--jq", ".status"], capture_output=True, text=True)
    if r.returncode:
        raise PublishError(f"gh api: {r.stderr.strip()}")
    if r.stdout.strip() not in ("ahead", "identical"):
        raise PublishError(f"build {build} of the other channel ({commit}) and this build {a.build} ({a.commit}): "
                           "the higher number does not contain the other one")


def step_release(a: argparse.Namespace) -> None:
    files = assets(a)
    tag = package.tag_of(a.version, a.channel, a.build)
    check_order(a)
    full = package.full_version(a.version, a.channel, a.build)
    check_tag(tag, a)
    found = gh("release", "view", tag, "--json", "isDraft", check=False)
    if found.returncode:
        if "release not found" not in found.stderr:
            raise PublishError(f"gh release view: {found.stderr.strip()}")
        sums = "\n".join(f"{sha256(p)}  {p.name}" for p in sorted(files.values()))
        text = f"{a.notes.read_text(encoding='utf-8').strip()}\n\nsha256:\n```\n{sums}\n```\n"
        kind = ["--prerelease", "--latest=false", "--target", a.commit] if a.channel == "test" else ["--verify-tag"]
        with tempfile.TemporaryDirectory() as tmp:
            notes = Path(tmp) / "notes.md"
            notes.write_text(text, encoding="utf-8")
            gh("release", "create", tag, "--draft", "--title", f"OmniaBus {full}", "--notes-file", str(notes), *kind)
        draft = True
    else:
        draft = json.loads(found.stdout)["isDraft"]
    if draft:
        gh("release", "upload", tag, "--clobber", *(str(p) for p in files.values()))
    with tempfile.TemporaryDirectory() as tmp:
        gh("release", "download", tag, "--dir", tmp)
        got = {p.name: sha256(p) for p in Path(tmp).iterdir()}
    if got != {p.name: sha256(p) for p in files.values()}:
        raise PublishError(f"the files of {tag} on GitHub differ from the ones built here")
    if draft:
        check_tag(tag, a)
        gh("release", "edit", tag, "--draft=false", *(["--prerelease"] if a.channel == "test" else ["--latest"]))


def check_public(url: str, size: int) -> None:
    """A player without an account gets the file."""
    request = urllib.request.Request(url, method="HEAD", headers={"User-Agent": "OmniaBus-release"})

    def length() -> int:
        with urllib.request.urlopen(request, timeout=60) as r:
            return int(r.headers["Content-Length"])

    if s3.retry(length, final=()) != size:  # a new file may be missing for a moment
        raise PublishError(f"{url} has another size")


def step_feed(a: argparse.Namespace) -> None:
    step_check(a)
    key = os.environ["FEED_SIGNING_KEY"]
    files = {p: {"name": f.name, "size": f.stat().st_size, "sha256": sha256(f)} for p, f in assets(a).items() if p != "source"}
    payload = feed.make_payload(
        channel=a.channel, version=package.full_version(a.version, a.channel, a.build), build=a.build, commit=a.commit,
        published=datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        notes=a.notes.read_text(encoding="utf-8").strip(), tag=package.tag_of(a.version, a.channel, a.build), files=files)
    for f in json.loads(payload)["files"].values():
        check_public(f["url"], f["size"])
    b = bucket()
    keys = valid_keys(b, a.channel)
    envelope = feed.sign(payload, feed.key_id_of(key, keys), key)
    feed.verify(envelope, keys)
    b.put(f"v1/{a.channel}.json", envelope, FEED_MAX_AGE)
    if b.get(f"v1/{a.channel}.json") != envelope:
        raise PublishError("the feed in the bucket is not the one just written")


def to_prune(tags: list[str], current: int) -> list[str]:
    """All but the newest KEEP_TEST Test builds; never one that is newer than this run's."""
    builds = sorted((int(t[5:]) for t in tags if re.fullmatch(r"test-[1-9]\d*", t)), reverse=True)
    return [f"test-{n}" for n in builds[KEEP_TEST:] if n < current]


def step_prune(a: argparse.Namespace) -> None:
    if a.channel != "test":
        return
    listed = json.loads(gh("release", "list", "--limit", "100", "--json", "tagName,isDraft,isPrerelease").stdout)
    for tag in to_prune([r["tagName"] for r in listed if r["isPrerelease"] and not r["isDraft"]], a.build):
        gh("release", "delete", tag, "--cleanup-tag", "--yes")
    for tag in (r["tagName"] for r in listed if r["isDraft"]):  # left by runs that failed
        m = re.fullmatch(r"test-([1-9]\d*)", tag)
        if m and int(m[1]) < a.build:
            gh("release", "delete", tag, "--yes")


STEPS = {"check": step_check, "release": step_release, "feed": step_feed, "prune": step_prune}


def main(argv: list[str]) -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("step", choices=STEPS)
    p.add_argument("--channel", choices=feed.CHANNELS, required=True)
    p.add_argument("--version", required=True)
    p.add_argument("--build", type=int, required=True)
    p.add_argument("--commit", required=True)
    p.add_argument("--dir", type=Path, required=True)
    p.add_argument("--notes", type=Path, required=True)
    a = p.parse_args(argv)
    try:
        STEPS[a.step](a)
    except (PublishError, plan.PlanError, feed.FeedError, OSError, http.client.HTTPException) as e:
        print(f"::error::{e}")
        return 1
    print(f"{a.step}: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
