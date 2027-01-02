"""The signed files of the update feed (ADR 0021 §4/§5): v1/<channel>.json and v1/keys.json.

Both are one JSON object {"payload": base64, "sigs": [{"key": id, "sig": base64}]}; the signature is
RSA 4096 / SHA-256 (PKCS #1 v1.5) over the payload bytes, which is what Godot's Crypto.verify checks.
Python standard library and the openssl program only: this runs next to the signing key.
The game's side is game/updates/update_feed.gd; tests/fixtures/updates holds vectors for both.
"""

from __future__ import annotations

import base64
import json
import re
import subprocess
import tempfile
from pathlib import Path

SCHEMA = 1
CHANNELS = ("test", "stable")
PLATFORMS = ("windows-x86_64", "linux-x86_64", "macos-universal")
RELEASES = "https://github.com/OmniaBus/omniabus/releases/"
BACKUP = "backup"
MAX_NOTES = 4000


class FeedError(Exception):
    pass


def openssl(*args: str, key: str = "", data: bytes | None = None) -> bytes:
    """Runs openssl. A private key goes in through stdin: never into a file or the process list."""
    with tempfile.TemporaryDirectory() as tmp:
        command = ["openssl", *args]
        if data is not None:
            (Path(tmp) / "data").write_bytes(data)
            command.append(str(Path(tmp) / "data"))
        r = subprocess.run(command, input=key.encode(), capture_output=True)
    if r.returncode:
        raise FeedError(f"openssl {args[0]} failed")  # no stderr: it may quote its input
    return r.stdout


def public_key(private_pem: str) -> str:
    return openssl("pkey", "-in", "/dev/stdin", "-pubout", key=private_pem).decode()


def sign(payload: bytes, key_id: str, private_pem: str) -> bytes:
    sig = openssl("dgst", "-sha256", "-sign", "/dev/stdin", key=private_pem, data=payload)
    return json.dumps({"payload": base64.b64encode(payload).decode(),
                       "sigs": [{"key": key_id, "sig": base64.b64encode(sig).decode()}]}).encode() + b"\n"


def verify(envelope: bytes, keys: dict[str, str]) -> dict:
    """The payload, if one of `keys` (id -> public PEM) signed it."""
    try:
        outer = json.loads(envelope)
        payload = base64.b64decode(outer["payload"], validate=True)
        sigs = [(s["key"], base64.b64decode(s["sig"], validate=True)) for s in outer["sigs"]]
    except (ValueError, KeyError, TypeError) as e:
        raise FeedError("not a signed file") from e
    for key_id, sig in sigs:
        if key_id in keys:
            with tempfile.NamedTemporaryFile() as f:
                f.write(sig)
                f.flush()
                try:
                    openssl("dgst", "-sha256", "-verify", "/dev/stdin", "-signature", f.name, key=keys[key_id], data=payload)
                except FeedError:
                    continue
                return json.loads(payload)
    raise FeedError("no signature by a known key")


def make_payload(*, channel: str, version: str, build: int, commit: str, published: str, notes: str, tag: str,
                 files: dict[str, dict]) -> bytes:
    """files: platform -> {name, size, sha256}."""
    if channel not in CHANNELS or set(files) != set(PLATFORMS) or build < 1:
        raise FeedError("a feed needs a known channel, a build number and all platforms")
    return json.dumps({
        "schema": SCHEMA, "channel": channel, "version": version, "build": build, "commit": commit,
        "published": published, "notes": notes[:MAX_NOTES], "page": f"{RELEASES}tag/{tag}",
        "files": {p: {"url": f"{RELEASES}download/{tag}/{f['name']}", "size": f["size"], "sha256": f["sha256"]}
                  for p, f in sorted(files.items())},
    }, ensure_ascii=False).encode()


def check_replace(live: dict | None, channel: str, build: int, commit: str) -> None:
    """Refuses to replace the live feed by an older build (a re-run of an old workflow run)."""
    if live is None:
        return
    if live["channel"] != channel:
        raise FeedError(f"the live feed belongs to {live['channel']}")
    if live["build"] > build or (live["build"] == build and live["commit"] != commit):
        raise FeedError(f"the live feed already has build {live['build']}, this is {build}")


PUBLIC_BASE = "https://cdn-game.omniabus.org/v1/"


# --- key list -------------------------------------------------------------------------------

def make_key_list(number: int, keys: dict[str, dict[str, str]], backup_pem: str) -> bytes:
    """keys: channel -> {id: public PEM}. Signed by the backup key."""
    payload = {"schema": SCHEMA, "number": number,
               "keys": {c: [{"id": i, "pem": pem} for i, pem in sorted(keys[c].items())] for c in CHANNELS}}
    return sign(json.dumps(payload).encode(), BACKUP, backup_pem)


def read_key_list(envelope: bytes, backup_public: str) -> tuple[int, dict[str, dict[str, str]]]:
    d = verify(envelope, {BACKUP: backup_public})
    if d.get("schema") != SCHEMA:
        raise FeedError("key list of an unknown schema")
    return d["number"], {c: {k["id"]: k["pem"] for k in d["keys"][c]} for c in CHANNELS}


def key_id_of(private_pem: str, keys: dict[str, str]) -> str:
    """Which of the valid keys this is; refuses one that no game would accept."""
    mine = re.sub(r"\s", "", public_key(private_pem))
    for key_id, pem in keys.items():
        if re.sub(r"\s", "", pem) == mine:
            return key_id
    raise FeedError("the signing key is not in the key list of this channel")
