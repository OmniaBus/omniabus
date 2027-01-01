"""Tests of the release workflow's tools (ADR 0021): plan, signatures, key script, publishing.
Keys are made for each run and thrown away; GitHub and the bucket are fakes."""

import base64
import datetime
import http.client
import json
import os
import sys
import tempfile
import unittest
import urllib.error
from contextlib import redirect_stdout
from dataclasses import replace
from io import BytesIO, StringIO
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import feed  # noqa: E402
import keys  # noqa: E402
import package  # noqa: E402
import plan  # noqa: E402
import publish  # noqa: E402
import s3  # noqa: E402


def quiet(f, *args, **kwargs):
    with redirect_stdout(StringIO()) as out:
        return f(*args, **kwargs), out.getvalue()


class PlanTest(unittest.TestCase):
    night = plan.Facts("schedule", "refs/heads/main", "c2", 112, "0.4.0", True, True, last_test_commit="c1", titles=["A (#1)", "B (#2)"])
    tag = plan.Facts("push", "refs/tags/v0.4.0", "c2", 113, "0.4.0", True, True, stable_notes="Neu: Busse\n")

    def refused(self, facts, text):
        with self.assertRaisesRegex(plan.PlanError, text):
            plan.decide(facts)

    def test_night(self):
        p = plan.decide(self.night)
        self.assertEqual((p.run, p.publish, p.channel, p.notes), (True, True, "test", "- A (#1)\n- B (#2)"))
        self.assertFalse(plan.decide(replace(self.night, last_test_commit="c2")).run)
        self.assertFalse(plan.decide(replace(self.night, tests_green=False)).run)

    def test_tag(self):
        p = plan.decide(self.tag)
        self.assertEqual((p.run, p.publish, p.channel, p.notes), (True, True, "stable", "Neu: Busse"))
        self.refused(replace(self.tag, ref="refs/tags/v0.4.1"), "does not fit")
        self.refused(replace(self.tag, ref="refs/tags/v0.4.0-rc1"), "does not fit")
        self.refused(replace(self.tag, on_main=False), "not on main")
        self.refused(replace(self.tag, tests_green=False), "not green")
        self.refused(replace(self.tag, stable_notes=" \n"), "missing or empty")
        self.refused(replace(self.tag, has_newest=False), "later commit")

    def test_manual(self):
        dry = replace(self.night, event="workflow_dispatch", ref="refs/heads/x", on_main=False, tests_green=False)
        self.assertEqual((plan.decide(dry).run, plan.decide(dry).publish), (True, False))
        self.refused(replace(dry, wants_publish=True), "only main")
        main = replace(self.night, event="workflow_dispatch", wants_publish=True)
        self.assertTrue(plan.decide(main).publish)
        self.refused(replace(main, tests_green=False), "not green")
        self.refused(replace(main, last_test_commit="c2"), "already")

    def test_version_with_suffix_is_refused(self):
        self.refused(replace(self.night, config_version="0.4.0-test"), "X.Y.Z")
        self.refused(replace(self.night, event="pull_request"), "unexpected event")

    def test_newest_tag_by_number(self):
        self.assertEqual(plan.newest_test_tag(["test-9", "test-112", "test-20", "test-x", "test-0999"], 200), "test-112")
        self.assertEqual(plan.newest_test_tag(["test-9", "test-112"], 112), "test-9")
        self.assertEqual(plan.newest_test_tag([], 200), "")


class Gather(unittest.TestCase):
    """plan.py as the workflow runs it: a real git repository, a fake gh, a fake feed."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.repo = self.dir / "repo"
        (self.repo / "game").mkdir(parents=True)
        (self.repo / "docs/releases").mkdir(parents=True)
        (self.repo / "game/project.godot").write_text('config/version="0.4.0"\n')
        (self.repo / "docs/releases/0.4.0.md").write_text("Neu: Busse\n")
        cwd = os.getcwd()
        os.chdir(self.repo)
        self.addCleanup(os.chdir, cwd)
        (self.dir / "bin").mkdir()
        gh = self.dir / "bin/gh"
        # Like gh: applies the --jq filter (only its shape is checked) to the runs of the asked commit.
        gh.write_text("""#!/usr/bin/env python3
import json, os, sys
assert sys.argv[1] == "api" and "actions/workflows/tests.yml/runs?head_sha=" in sys.argv[2] and "event=push&branch=main" in sys.argv[2]
assert sys.argv[4] == "[.workflow_runs[] | {n: .run_number, c: .conclusion}]"
print(os.environ["FAKE_RUNS"])
""")
        gh.chmod(0o755)
        env = {"PATH": f"{self.dir / 'bin'}:{os.environ['PATH']}", "GITHUB_REPOSITORY": "o/r", "GITHUB_RUN_NUMBER": "120",
               "GITHUB_EVENT_NAME": "schedule", "GITHUB_REF": "refs/heads/main", "GITHUB_OUTPUT": str(self.dir / "out"),
               "FAKE_RUNS": '[{"n": 1, "c": "failure"}, {"n": 2, "c": "success"}]', "PUBLISH": "",
               "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"}
        self.told = ""
        for patch in (mock.patch.dict(os.environ, env), mock.patch.object(plan, "announced", lambda channel: (119, self.told) if self.told else None)):
            patch.start()
            self.addCleanup(patch.stop)
        plan.git("init", "-q", "-b", "main")
        self.first = self.commit("First (#1)")

    def commit(self, title):
        plan.git("-c", "user.name=t", "-c", "user.email=t@example.org", "add", "-A")
        plan.git("-c", "user.name=t", "-c", "user.email=t@example.org", "commit", "-q", "--allow-empty", "-m", title)
        sha = plan.git("rev-parse", "HEAD")
        plan.git("update-ref", "refs/remotes/origin/main", sha)
        return sha

    def run_plan(self, **env):
        (self.dir / "out").write_text("")
        with mock.patch.dict(os.environ, env):
            code, out = quiet(plan.main, ["--notes", str(self.dir / "notes.md")])
        return code, out, dict(line.split("=") for line in (self.dir / "out").read_text().splitlines())

    def test_night_lists_what_was_not_announced_yet(self):
        self.told = self.first
        plan.git("tag", "test-118")
        self.commit("Second (#2)")
        newest = self.commit("Third (#3)")
        plan.git("tag", "test-119")  # published, but the feed step failed: not known to the players
        code, _, out = self.run_plan()
        self.assertEqual(code, 0)
        self.assertEqual(out, {"run": "true", "publish": "true", "channel": "test", "version": "0.4.0", "build": "120", "commit": newest})
        self.assertEqual((self.dir / "notes.md").read_text(), "- Third (#3)\n- Second (#2)\n")
        self.told = newest
        self.assertEqual(self.run_plan()[2]["run"], "false")

    def test_newest_run_of_the_tests_counts(self):
        for runs in ('[{"n": 2, "c": "success"}, {"n": 3, "c": null}]', '[{"n": 3, "c": "failure"}, {"n": 2, "c": "success"}]', "[]"):
            self.assertEqual(self.run_plan(FAKE_RUNS=runs)[2]["run"], "false", runs)

    def test_tag(self):
        tag = {"GITHUB_EVENT_NAME": "push", "GITHUB_REF": "refs/tags/v0.4.0"}
        self.assertEqual(self.run_plan(**tag)[2]["channel"], "stable")
        self.assertEqual((self.dir / "notes.md").read_text(), "Neu: Busse\n")
        self.commit("Second (#2)")
        plan.git("tag", "test-119")
        self.assertEqual(self.run_plan(**tag)[2]["channel"], "stable")
        plan.git("checkout", "-q", self.first)
        self.assertIn("later commit", self.run_plan(**tag)[1])
        plan.git("tag", "-d", "test-119")
        plan.git("tag", "test-121", "main")  # published while this run waited
        self.assertEqual(self.run_plan(**tag)[0], 0)
        plan.git("tag", "v0.5.0", "main")
        self.assertIn("later commit", self.run_plan(**tag)[1])
        plan.git("tag", "-d", "v0.5.0")
        plan.git("tag", "v0.4.0", "main")  # the tag of this run itself does not count
        self.assertEqual(self.run_plan(**tag)[0], 0)
        plan.git("-c", "user.name=t", "-c", "user.email=t@example.org", "commit", "-q", "--allow-empty", "-m", "beside main")
        self.assertIn("not on main", self.run_plan(**tag)[1])

    def test_feed_names_an_unknown_commit(self):
        self.told = "a" * 40
        self.assertIn("not in this repository", self.run_plan()[1])

    def test_dry_run_needs_no_feed(self):
        with mock.patch.object(plan, "announced", side_effect=AssertionError):
            self.assertEqual(self.run_plan(GITHUB_EVENT_NAME="workflow_dispatch", PUBLISH="false")[2]["publish"], "false")


class LiveFeed(unittest.TestCase):
    def ask(self, answer):
        with mock.patch.object(plan, "RETRY", ()), mock.patch("urllib.request.urlopen", side_effect=answer if isinstance(answer, Exception) else None,
                        return_value=BytesIO(answer) if isinstance(answer, bytes) else None):
            return plan.announced("test")

    def test_answers(self):
        envelope = lambda d: json.dumps({"payload": base64.b64encode(json.dumps(d).encode()).decode()}).encode()  # noqa: E731
        self.assertEqual(self.ask(envelope({"build": 7, "commit": "a" * 40})), (7, "a" * 40))
        self.assertIsNone(self.ask(urllib.error.HTTPError("u", 404, "", {}, None)))
        for bad in (urllib.error.HTTPError("u", 503, "", {}, None), urllib.error.URLError("no network"), http.client.IncompleteRead(b""), b"<html>", envelope({"build": 7, "commit": "--all"}), envelope({"commit": "a" * 40}), b"[]"):
            with self.assertRaises(plan.PlanError):
                self.ask(bad)


class KeyedTest(unittest.TestCase):
    """One set of keys, made by the maintainer's script, for all tests that sign."""

    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.base = Path(tmp.name)
        cls.keys = cls.base / "keys"
        os.environ["OMNIA_TEST_PASS"] = "correct horse"
        cls.pass_in = ["-passin", "env:OMNIA_TEST_PASS"]
        cls.protect = ["-passout", "env:OMNIA_TEST_PASS"]
        quiet(keys.main, ["create", "--out", str(cls.keys)], cls.protect, cls.pass_in)
        cls.trusted = json.loads((cls.keys / "public/trusted_keys.json").read_text())
        cls.secret = {c: (cls.keys / f"secret/{c}-1.pem").read_text() for c in feed.CHANNELS}
        cls.valid = feed.read_key_list((cls.keys / "public/keys.json").read_bytes(), cls.trusted["backup"])[1]


class Keys(KeyedTest):
    def test_create(self):
        self.assertEqual({p.name for p in (self.keys / "secret").iterdir()}, {"backup.pem", "test-1.pem", "stable-1.pem"})
        for p in (self.keys / "secret").iterdir():
            self.assertEqual(p.stat().st_mode & 0o077, 0, p)
        self.assertIn("ENCRYPTED", (self.keys / "secret/backup.pem").read_text())
        for p in (self.keys / "public").iterdir():
            self.assertNotIn("PRIVATE", p.read_text())
        self.assertEqual({c: list(k) for c, k in self.valid.items()}, {"test": ["test-1"], "stable": ["stable-1"]})

    def replace_key(self, channel, out, *, backup=None, trusted=None, current=None):
        quiet(keys.main, ["replace", "--channel", channel, "--backup", str(backup or self.keys / "secret/backup.pem"), "--trusted",
                          str(trusted or self.keys / "public/trusted_keys.json"), "--keys", str(current or self.keys / "public/keys.json"),
                          "--out", str(out)], None, self.pass_in)

    def test_backup_key_is_expensive_to_guess(self):
        shown = feed.openssl("asn1parse", "-in", str(self.keys / "secret/backup.pem")).decode()
        self.assertIn("scrypt", shown)

    def test_replace_refuses_an_outdated_list(self):
        newer = self.base / "newer"
        self.replace_key("stable", newer)
        with self.assertRaisesRegex(SystemExit, "not the newest"):
            self.replace_key("test", self.base / "back", trusted=newer / "public/trusted_keys.json")
        self.assertFalse((self.base / "back").exists())
        # The published list may be ahead of the game's, never the other way round.
        self.replace_key("test", self.base / "third", current=newer / "public/keys.json")

    def test_a_failed_passphrase_leaves_nothing(self):
        out = self.base / "typo"
        for protect, unlock in ((["-passout", "env:NOT_SET"], self.pass_in), (self.protect, ["-passin", "pass:wrong"])):
            with self.assertRaisesRegex(SystemExit, "start again"):
                quiet(keys.main, ["create", "--out", str(out)], protect, unlock)
            self.assertFalse(out.exists())

    def test_replace_refuses_a_foreign_backup_key(self):
        other = self.base / "other.pem"
        with redirect_stdout(StringIO()):
            keys.new_key(other, self.protect)
        with self.assertRaisesRegex(SystemExit, "not the backup key"):
            self.replace_key("test", self.base / "foreign", backup=other)
        self.assertFalse((self.base / "foreign").exists())

    def test_replace(self):
        out = self.base / "second"
        self.replace_key("test", out)
        number, now = feed.read_key_list((out / "public/keys.json").read_bytes(), self.trusted["backup"])
        self.assertEqual((number, list(now["test"]), now["stable"]), (2, ["test-2"], self.valid["stable"]))
        with self.assertRaises(feed.FeedError):
            feed.key_id_of(self.secret["test"], now["test"])

    def test_never_overwrites_and_never_in_the_repository(self):
        for out in (self.keys, package.ROOT / "my-keys"):
            with self.assertRaises(SystemExit), mock.patch("sys.stderr", StringIO()):
                keys.main(["create", "--out", str(out)], self.protect, self.pass_in)


class Signature(KeyedTest):
    def test_sign_and_verify(self):
        envelope = feed.sign(b'{"a":1}', "test-1", self.secret["test"])
        self.assertEqual(feed.verify(envelope, self.valid["test"]), {"a": 1})
        with self.assertRaises(feed.FeedError):
            feed.verify(envelope, self.valid["stable"])
        with self.assertRaises(feed.FeedError):  # the Test key under the name of the Stabil key
            feed.verify(feed.sign(b"{}", "stable-1", self.secret["test"]), self.valid["stable"])
        outer = json.loads(envelope)
        outer["payload"] = "eyJhIjoyfQ=="
        for bad in (json.dumps(outer).encode(), b"", b"<html>", b"[]", b'{"payload":"?","sigs":[]}'):
            with self.assertRaises(feed.FeedError):
                feed.verify(bad, self.valid["test"])

    def test_failure_does_not_show_the_key(self):
        broken = self.secret["test"].replace("A", "B")
        with self.assertRaises(feed.FeedError) as e:
            feed.sign(b"{}", "test-1", broken)
        self.assertNotIn("KEY", str(e.exception))

    def test_replace_only_by_newer(self):
        live = {"channel": "test", "build": 112, "commit": "c"}
        feed.check_replace(None, "test", 1, "x")
        feed.check_replace(live, "test", 113, "x")
        feed.check_replace(live, "test", 112, "c")  # the same run again
        for args in (("test", 111, "x"), ("test", 112, "x"), ("stable", 113, "x")):
            with self.assertRaises(feed.FeedError):
                feed.check_replace(live, *args)


class S3(unittest.TestCase):
    def test_signature_of_the_aws_documentation(self):
        """GET Object example of "Signature Calculations for the Authorization Header"."""
        h = s3.signed_headers("GET", "https://examplebucket.s3.amazonaws.com/test.txt", b"", "AKIAIOSFODNN7EXAMPLE",
                              "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", {"Range": "bytes=0-9"},
                              datetime.datetime(2013, 5, 24), "us-east-1")
        self.assertTrue(h["authorization"].endswith("Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41"))


class Retry(unittest.TestCase):
    def test_only_trouble_is_tried_again(self):
        def answers(*codes):
            left = list(codes)

            def f():
                code = left.pop(0)
                if code != 200:
                    raise urllib.error.HTTPError("u", code, "", {}, None) if code else urllib.error.URLError("x")
                return len(codes) - len(left)
            return f
        self.assertEqual(s3.retry(answers(503, 0, 200), (0, 0, 0)), 3)
        with self.assertRaises(urllib.error.HTTPError):
            s3.retry(answers(403, 200), (0, 0))
        with self.assertRaises(urllib.error.URLError):
            s3.retry(answers(0, 0, 0), (0, 0))


FAKE_GH = """#!/usr/bin/env python3
import json, os, shutil, sys
from pathlib import Path
root = Path(os.environ["FAKE_GH"]); args = sys.argv[1:]
with open(root / "log", "a") as f: f.write(json.dumps(args) + "\\n")
if args[0] == "api" and "/compare/" in args[1]:
    old, new = (int(c[1:]) for c in args[1].split("/compare/")[1].split("..."))  # c1, c2, ...: one line of commits
    print("identical" if old == new else "ahead" if old < new else "behind"); sys.exit()
if args[0] == "api":
    tags = json.loads((root / "tags").read_text()) if (root / "tags").exists() else {}
    sha = tags.get(args[1].split("commits/tags/")[1])
    print(sha) if sha else sys.exit("gh: No commit found for SHA: tags/x (HTTP 422)")
    sys.exit()
assert args[0] == "release"; cmd = args[1]; tag = args[2]
if os.environ.get("FAKE_GH_FAIL") == cmd: sys.exit("boom")
d = root / tag
if cmd == "list":
    print(json.dumps([{"tagName": p.name, "isDraft": (p / ".draft").exists(), "isPrerelease": p.name.startswith("test-")} for p in root.iterdir() if p.is_dir()]))
elif cmd == "view":
    if not d.exists(): sys.exit("release not found")
    print(json.dumps({"isDraft": (d / ".draft").exists()}))
elif cmd == "create":
    d.mkdir(); (d / ".draft").touch(); shutil.copy(args[args.index("--notes-file") + 1], d / ".notes")
elif cmd == "upload":
    for a in args[3:]:
        if Path(a).is_file(): shutil.copy(a, d)
elif cmd == "download":
    for p in d.iterdir():
        if p.name[0] != ".": shutil.copy(p, args[args.index("--dir") + 1])
elif cmd == "edit": (d / ".draft").unlink()
elif cmd == "delete": shutil.rmtree(d)
"""


class FakeBucket(dict):
    def put(self, key, body, max_age):
        self[key] = body


class Publish(KeyedTest):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        (self.dir / "bin").mkdir()
        (self.dir / "bin/gh").write_text(FAKE_GH)
        (self.dir / "bin/gh").chmod(0o755)
        self.github = self.dir / "github"
        self.github.mkdir()
        (self.dir / "trusted.json").write_text(json.dumps(self.trusted))
        (self.dir / "notes.md").write_text("- Neue Busse (#1)\n")
        self.bucket = FakeBucket({"v1/keys.json": (self.keys / "public/keys.json").read_bytes()})
        self.told = {}
        self.env = {"PATH": f"{self.dir / 'bin'}:{os.environ['PATH']}", "FAKE_GH": str(self.github), "FEED_SIGNING_KEY": self.secret["test"],
                    "GAME_CDN_ENDPOINT": "https://x", "GAME_CDN_BUCKET": "b", "GAME_CDN_ACCESS_KEY_ID": "i", "GAME_CDN_SECRET_ACCESS_KEY": "s"}
        for patch in (mock.patch.dict(os.environ, self.env), mock.patch.object(publish, "TRUSTED", self.dir / "trusted.json"),
                      mock.patch.object(plan, "announced", self.told.get),
                      mock.patch.object(publish, "bucket", lambda: self.bucket), mock.patch.object(publish, "check_public", self.public)):
            patch.start()
            self.addCleanup(patch.stop)

    def public(self, url, size):
        """What an anonymous player gets."""
        tag, name = url.removeprefix(feed.RELEASES + "download/").split("/")
        folder = self.github / tag
        if (folder / ".draft").exists() or (folder / name).stat().st_size != size:
            raise publish.PublishError("not public")

    def args(self, channel="test", build=112, commit="c1"):
        dist = self.dir / f"dist-{channel}-{build}"
        if not dist.exists():
            dist.mkdir()
            for name in [package.zip_name("0.4.0", channel, build, p) for p in feed.PLATFORMS] + [package.source_name("0.4.0", channel, build) + ".tar.gz"]:
                (dist / name).write_text(f"{name} {commit}")
        return ["--channel", channel, "--version", "0.4.0", "--build", str(build), "--commit", commit, "--dir", str(dist),
                "--notes", str(self.dir / "notes.md")]

    def step(self, name, *args, **kwargs):
        return quiet(publish.main, [name, *self.args(*args, **kwargs)])

    def all_steps(self, *args, **kwargs):
        for name in publish.STEPS:
            code, out = self.step(name, *args, **kwargs)
            self.assertEqual(code, 0, f"{name}: {out}")

    def live(self, channel="test"):
        return feed.verify(self.bucket[f"v1/{channel}.json"], self.valid[channel])

    def test_test_build(self):
        self.all_steps()
        d = self.live()
        self.assertEqual((d["version"], d["build"], d["channel"], d["notes"]), ("0.4.0-test.112", 112, "test", "- Neue Busse (#1)"))
        self.assertEqual(d["page"], "https://github.com/OmniaBus/omniabus/releases/tag/test-112")
        self.assertEqual(set(d["files"]), set(feed.PLATFORMS))
        self.assertIn(d["files"]["linux-x86_64"]["sha256"], (self.github / "test-112/.notes").read_text())

    def tags(self, **tags):
        (self.github / "tags").write_text(json.dumps({k.replace("_", "-"): v for k, v in tags.items()} | {"v0.4.0": tags.get("v", "c1")}))

    def test_higher_build_has_the_later_commit(self):
        self.tags()
        for channel, build, told, ok in (
                ("stable", 113, {"test": (112, "c1")}, True),
                ("stable", 113, {"test": (112, "c8")}, False),
                ("stable", 113, {"test": (114, "c8")}, True),  # a night passed before the approval
                ("test", 120, {"stable": (119, "c1")}, True),
                ("test", 120, {"stable": (121, "c0")}, False),  # tried again after a Stabil release of older code
                ("test", 120, {"stable": (121, "c2")}, True)):
            self.told.clear()
            self.told.update(told)
            code, out = self.step("release", channel, build)
            self.assertEqual(code, 0 if ok else 1, f"{channel} {build} {told}: {out}")
            if not ok:
                self.assertIn("does not contain", out)

    def test_stable_after_a_test_build_that_is_no_longer_announced(self):
        for build in (112, 114):
            (self.github / f"test-{build}").mkdir()
        self.told["test"] = (114, "c9")
        self.tags(test_112="c8", test_114="c9")
        self.assertIn("build 112", self.step("release", "stable", 113)[1])
        self.tags(test_112="c1", test_114="c9")
        self.assertEqual(self.step("release", "stable", 113)[0], 0)

    def test_moved_tag(self):
        self.tags(v="c9")
        self.assertIn("c1 was built", self.step("release", "stable", 113)[1])
        (self.github / "tags").unlink()
        self.assertIn("c1 was built", self.step("release", "stable", 113)[1])
        self.tags(test_112="c9")
        self.assertIn("c1 was built", self.step("release")[1])
        self.assertEqual([p for p in self.github.iterdir() if p.is_dir()], [])

    def test_key_list_older_than_the_one_in_the_game(self):
        number, valid = feed.read_key_list(self.bucket["v1/keys.json"], self.trusted["backup"])
        backup = keys.unlock(self.keys / "secret/backup.pem", self.pass_in)
        newer = json.loads(feed.make_key_list(number + 1, valid, backup))
        (self.dir / "trusted.json").write_text(json.dumps(self.trusted | {"list": newer}))
        self.assertIn("upload the newest", self.step("check")[1])

    def test_stable(self):
        self.tags()
        with mock.patch.dict(os.environ, {"FEED_SIGNING_KEY": self.secret["stable"]}):
            self.all_steps("stable", 113)
        self.assertEqual(self.live("stable")["version"], "0.4.0")
        self.assertIn('"--verify-tag"', (self.github / "log").read_text())

    def test_missing_secrets_touch_nothing(self):
        for name in publish.SECRETS:
            with mock.patch.dict(os.environ, {name: ""}):
                code, out = self.step("check")
            self.assertEqual(code, 1)
            self.assertIn(name, out)
        self.assertFalse((self.github / "log").exists())
        self.assertEqual(list(self.bucket), ["v1/keys.json"])

    def test_keys_that_do_not_fit(self):
        with mock.patch.dict(os.environ, {"FEED_SIGNING_KEY": self.secret["stable"]}):
            self.assertIn("not in the key list", self.step("check")[1])
        (self.dir / "trusted.json").write_text("{}")
        self.assertIn("have not been made yet", self.step("check")[1])

    def test_incomplete_packages(self):
        self.args()
        next((self.dir / "dist-test-112").glob("*macos*")).unlink()
        self.assertIn("expected", self.step("check")[1])

    def test_again_after_every_failure(self):
        for broken in ("create", "upload", "download", "edit"):
            with mock.patch.dict(os.environ, {"FAKE_GH_FAIL": broken}):
                self.assertEqual(self.step("release")[0], 1)
            self.assertEqual(self.step("feed")[0] if (self.github / "test-112").exists() else 1, 1)
            self.assertNotIn("v1/test.json", self.bucket)
        self.all_steps()
        self.all_steps()
        self.assertEqual((self.github / "log").read_text().count('"create"'), 2)

    def test_published_files_are_never_changed(self):
        self.all_steps()
        next((self.dir / "dist-test-112").glob("*linux*")).write_text("another build")
        self.assertIn("differ", self.step("release")[1])

    def test_older_build_does_not_replace_the_feed(self):
        self.all_steps(build=113)
        self.assertIn("already has build 113", self.step("check", build=112)[1])
        self.step("release", build=112)
        self.assertEqual(self.step("feed", build=112)[0], 1)
        self.assertEqual(self.live()["build"], 113)

    def test_feed_of_a_replaced_key_is_overwritten(self):
        self.bucket["v1/test.json"] = feed.sign(b'{"channel":"test","build":999,"commit":"evil"}', "test-1", self.secret["stable"])
        self.all_steps()
        self.assertEqual(self.live()["build"], 112)

    def test_prune(self):
        for n in [*range(103, 113), 200]:
            (self.github / f"test-{n}").mkdir()
        for draft in ("test-102", "test-201", "v0.5.0"):
            (self.github / draft).mkdir()
            (self.github / draft / ".draft").touch()
        (self.github / "v0.3.0").mkdir()
        self.step("prune", build=112)
        self.assertEqual({p.name for p in self.github.iterdir() if p.is_dir()}, {f"test-{n}" for n in [*range(107, 113), 200, 201]} | {"v0.3.0", "v0.5.0"})


if __name__ == "__main__":
    unittest.main()
