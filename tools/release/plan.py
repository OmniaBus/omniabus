#!/usr/bin/env python3
"""First job of release.yml (ADR 0021 §1/§3): is there something to release, and as what?

  plan.py --notes FILE     reads the GITHUB_* variables and PUBLISH, writes GITHUB_OUTPUT
                           (run, publish, channel, version, build, commit) and the notes

A tag v<X.Y.Z> is a Stabil release, everything else a Test build. Stops with an error if a tag
does not fit; a night without news or with red tests ends quietly with run=false.
"""

from __future__ import annotations

import argparse
import base64
import http.client
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.request
from dataclasses import dataclass, field
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import feed  # noqa: E402
import s3  # noqa: E402


class PlanError(Exception):
    pass


@dataclass
class Facts:
    event: str  # schedule | workflow_dispatch | push
    ref: str  # refs/heads/main, refs/tags/v0.4.0
    commit: str
    build: int
    config_version: str
    on_main: bool
    tests_green: bool
    wants_publish: bool = False  # the box of a manual run
    last_test_commit: str = ""  # of the live Test feed, so a build that was never announced does not count
    has_newest: bool = True  # the commit contains the newest Test build and the newest Stabil release
    titles: list[str] = field(default_factory=list)  # merged since the last Test build
    stable_notes: str = ""


@dataclass
class Plan:
    run: bool
    reason: str
    channel: str = "test"
    publish: bool = False
    notes: str = ""


def decide(f: Facts) -> Plan:
    if not re.fullmatch(r"\d+\.\d+\.\d+", f.config_version):
        raise PlanError(f"config/version must be X.Y.Z, not {f.config_version!r}")
    if f.event == "push":
        if f.ref != f"refs/tags/v{f.config_version}":
            raise PlanError(f"the tag {f.ref} does not fit config/version {f.config_version}")
        if not f.on_main:
            raise PlanError("the tagged commit is not on main")
        if not f.tests_green:
            raise PlanError("the tests of this commit are not green (yet): run this again when they are")
        if not f.has_newest:
            raise PlanError("the newest Test build or Stabil release is from a later commit: its players would be offered "
                            "older code as an update. Tag that commit or a later one")
        if not f.stable_notes.strip():
            raise PlanError(f"docs/releases/{f.config_version}.md is missing or empty")
        return Plan(True, "Stabil release", "stable", True, f.stable_notes.strip())
    notes = "\n".join(f"- {t}" for t in f.titles) or "- Neuer Test-Build"
    if f.event == "schedule":
        if f.commit == f.last_test_commit:
            return Plan(False, "nothing new since the last Test build")
        if not f.on_main or not f.tests_green:
            return Plan(False, "the tests of main are not green: no Test build tonight")
        return Plan(True, "nightly Test build", "test", True, notes)
    if f.event != "workflow_dispatch":
        raise PlanError(f"unexpected event {f.event}")
    if f.wants_publish:
        if f.ref != "refs/heads/main" or not f.on_main:
            raise PlanError("only main can be published as a Test build")
        if not f.tests_green:
            raise PlanError("the tests of this commit are not green")
        if f.commit == f.last_test_commit:
            raise PlanError("this commit is already the newest Test build")
    return Plan(True, "manual Test build", "test", f.wants_publish, notes)


def git(*args: str) -> str:
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout.strip()


def newest_test_tag(tags: list[str], before: int) -> str:
    """Builds after `before` do not count: nobody is offered a lower number as an update."""
    numbers = [int(t[5:]) for t in tags if re.fullmatch(r"test-[1-9]\d*", t) and int(t[5:]) < before]
    return f"test-{max(numbers)}" if numbers else ""


def newest_stable_tag(tags: list[str]) -> str:
    versions = [tuple(map(int, t[1:].split("."))) for t in tags if re.fullmatch(r"v\d+\.\d+\.\d+", t)]
    return "v" + ".".join(map(str, max(versions))) if versions else ""


RETRY = (2, 10, 30)  # seconds


def announced(channel: str) -> tuple[int, str] | None:
    """Build and commit the players of a channel are told about, None if there is none yet."""
    request = urllib.request.Request(feed.PUBLIC_BASE + f"{channel}.json", headers={"User-Agent": "OmniaBus-release"})

    def ask() -> bytes:
        with urllib.request.urlopen(request, timeout=30) as r:
            return r.read(100_000)

    try:
        # Not verified: it only decides whether there is news and whether a run stops.
        payload = json.loads(base64.b64decode(json.loads(s3.retry(ask, RETRY))["payload"]))
        build, commit = payload["build"], payload["commit"]
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return None
        raise PlanError(f"the live feed answers with {e.code}") from e
    except (OSError, http.client.HTTPException, ValueError, KeyError, TypeError) as e:
        raise PlanError(f"the live feed cannot be read: {e}") from e
    if type(build) is not int or not isinstance(commit, str) or not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise PlanError("the live feed names no build and commit")
    return build, commit


def is_ancestor(old: str, new: str) -> bool:
    return subprocess.run(["git", "merge-base", "--is-ancestor", old, new], stderr=subprocess.DEVNULL).returncode == 0


def gather(env: dict[str, str]) -> Facts:
    commit = git("rev-parse", "HEAD")
    runs = subprocess.run(
        ["gh", "api", f"repos/{env['GITHUB_REPOSITORY']}/actions/workflows/tests.yml/runs?head_sha={commit}&event=push&branch=main",
         "--jq", "[.workflow_runs[] | {n: .run_number, c: .conclusion}]"], check=True, capture_output=True, text=True).stdout
    newest = max(json.loads(runs), key=lambda r: r["n"], default={})
    version = re.search(r'^config/version="(.*)"$', Path("game/project.godot").read_text(encoding="utf-8"), re.M)
    notes = Path(f"docs/releases/{version[1] if version else ''}.md")
    last = newest_test_tag(git("tag", "--list", "test-*").split(), int(env["GITHUB_RUN_NUMBER"]))
    stable = newest_stable_tag([t for t in git("tag", "--list", "v*").split() if env["GITHUB_REF"] != f"refs/tags/{t}"])
    wants_publish = env.get("PUBLISH") == "true"
    live = announced("test") if env["GITHUB_EVENT_NAME"] == "schedule" or wants_publish else None
    told = live[1] if live else ""
    if told and subprocess.run(["git", "cat-file", "-e", f"{told}^{{commit}}"], stderr=subprocess.DEVNULL).returncode:
        raise PlanError(f"the live feed names the commit {told}, which is not in this repository")
    return Facts(
        event=env["GITHUB_EVENT_NAME"], ref=env["GITHUB_REF"], commit=commit, build=int(env["GITHUB_RUN_NUMBER"]),
        config_version=version[1] if version else "",
        on_main=is_ancestor(commit, "origin/main"),
        tests_green=newest.get("c") == "success", wants_publish=wants_publish,
        last_test_commit=told, has_newest=all(is_ancestor(f"{t}^{{commit}}", commit) for t in (last, stable) if t),
        titles=git("log", "--first-parent", "--format=%s", f"{told}..{commit}").splitlines() if told else [],
        stable_notes=notes.read_text(encoding="utf-8") if notes.is_file() else "")


def main(argv: list[str]) -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--notes", type=Path, required=True)
    a = p.parse_args(argv)
    try:
        facts = gather(dict(os.environ))
        plan = decide(facts)
    except PlanError as e:
        print(f"::error::{e}")
        return 1
    print(f"::notice::{plan.reason}")
    a.notes.write_text(plan.notes + "\n", encoding="utf-8")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
        for key, value in {"run": plan.run, "publish": plan.publish, "channel": plan.channel,
                           "version": facts.config_version, "build": facts.build, "commit": facts.commit}.items():
            out.write(f"{key}={str(value).lower() if isinstance(value, bool) else value}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
