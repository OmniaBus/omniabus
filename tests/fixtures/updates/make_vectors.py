#!/usr/bin/env python3
"""Writes vectors.json: signed update files, good and bad, for game/tests/unit/test_update_check.gd.
They come from the tools that sign the real ones (tools/release/feed.py), with keys that are made
here and never written anywhere. So every run gives other signatures: run it only for a new case."""

import json
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[2] / "tools/release"))
import feed  # noqa: E402


def key() -> str:
    return subprocess.run(["openssl", "genrsa", "4096"], check=True, capture_output=True, text=True).stdout


backup, test1, test2, stable1, stranger = (key() for _ in range(5))
pub = {"test-1": test1, "test-2": test2, "stable-1": stable1}
pub = {i: feed.public_key(k) for i, k in pub.items()}


def key_list(number: int, test: str, signer: str = backup) -> str:
    return feed.make_key_list(number, {"test": {test: pub[test]}, "stable": {"stable-1": pub["stable-1"]}}, signer).decode()


def signed(build: int, channel: str = "test", key_id: str = "test-1", secret: str = test1, change: dict | None = None) -> str:
    version = f"0.4.0-test.{build}" if channel == "test" else "0.4.0"
    tag = f"test-{build}" if channel == "test" else "v0.4.0"
    files = {p: {"name": f"OmniaBus-{version}-{p}.zip", "size": 1, "sha256": "0" * 64} for p in feed.PLATFORMS}
    d = json.loads(feed.make_payload(channel=channel, version=version, build=build, commit="c" * 40, tag=tag,
                                     published="2027-01-10T02:40:00Z", notes="- Türen schließen leiser (#90)\n- Zweite Zeile", files=files))
    return feed.sign(json.dumps(d | (change or {})).encode(), key_id, secret).decode()


tampered = json.loads(signed(113))
tampered["payload"] = json.loads(signed(999))["payload"]
vectors = {
    "trusted": {"backup": feed.public_key(backup), "list": json.loads(key_list(1, "test-1"))},
    "keys": {"same": key_list(1, "test-1"), "newer": key_list(2, "test-2"), "foreign": key_list(3, "test-2", stranger)},
    "feeds": {
        "newer": signed(113), "same": signed(112), "older": signed(111),
        "new_key": signed(114, key_id="test-2", secret=test2),
        "stable_newer": signed(120, "stable", "stable-1", stable1), "stable_older": signed(100, "stable", "stable-1", stable1),
        "stable_by_test_key": signed(120, "stable", "test-1", test1), "stable_by_test_key_renamed": signed(120, "stable", "stable-1", test1),
        "wrong_channel": signed(120, "stable", "test-1", test1), "stranger": signed(113, secret=stranger),
        "tampered": json.dumps(tampered), "schema_2": signed(113, change={"schema": 2}),
        "foreign_page": signed(113, change={"page": "https://evil.example/releases/tag/test-113"}),
        "page_trick": signed(113, change={"page": feed.RELEASES + "tag/../../../../evil/x/releases/tag/v1"}),
        "build_text": signed(113, change={"build": "113"}), "build_fraction": signed(113, change={"build": 113.5}),
    },
}
(HERE / "vectors.json").write_text(json.dumps(vectors, indent=1) + "\n", encoding="utf-8")
