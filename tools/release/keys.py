#!/usr/bin/env python3
"""The signing keys of the updates (ADR 0021 §5). For the maintainer, on their own computer.

  keys.py create --out DIR
      Makes the backup key and one key per channel:
        DIR/secret/backup.pem       passphrase-protected; only offline, in two places
        DIR/secret/test-1.pem       -> GitHub secret FEED_SIGNING_KEY of environment release-test
        DIR/secret/stable-1.pem     -> the same of environment release-stable
        DIR/public/keys.json        -> bucket, v1/keys.json
        DIR/public/trusted_keys.json -> game/updates/trusted_keys.json (pull request)
  keys.py replace --channel test|stable --backup BACKUP.pem --trusted trusted_keys.json --keys keys.json --out DIR
      A channel key was lost or stolen: makes the next one and a key list without the old one.
      keys.json = the newest published list. The backup key is asked for its passphrase.

Nothing is sent anywhere. Needs Python 3.11+ and openssl.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import feed  # noqa: E402

BITS = "4096"


def new_key(path: Path, protect: list[str] | None = None) -> None:
    """Writes a private key only this user can read. `protect` (options of openssl pkcs8): with a
    passphrase; the key is never on the disk without it. scrypt, because genrsa -aes256 makes
    guessing the passphrase cheap."""
    os.close(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600))
    key = subprocess.run(["openssl", "genrsa", BITS], check=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout
    if protect is None:
        path.write_bytes(key)
    else:
        subprocess.run(["openssl", "pkcs8", "-topk8", "-scrypt", *protect, "-out", str(path)], check=True, input=key)


def unlock(backup: Path, passphrase: list[str]) -> str:
    """The backup key without its protection, in memory only."""
    r = subprocess.run(["openssl", "pkey", "-in", str(backup), *passphrase], stdout=subprocess.PIPE)
    if r.returncode:
        raise SystemExit("wrong passphrase, or not a key file")
    return r.stdout.decode()


def write_public(out: Path, number: int, keys: dict[str, dict[str, str]], backup_pem: str) -> None:
    public = out / "public"
    public.mkdir()
    signed = feed.make_key_list(number, keys, backup_pem)
    backup_public = feed.public_key(backup_pem)
    assert feed.read_key_list(signed, backup_public) == (number, keys)
    (public / "keys.json").write_bytes(signed)
    (public / "trusted_keys.json").write_text(
        json.dumps({"backup": backup_public, "list": json.loads(signed)}, indent=1) + "\n")


def create(out: Path, protect: list[str], passphrase: list[str]) -> None:
    try:
        make_all(out, protect, passphrase)
    except (subprocess.CalledProcessError, SystemExit, KeyboardInterrupt):
        shutil.rmtree(out, ignore_errors=True)  # made by this run: main() refuses a folder that exists
        raise SystemExit("Stopped (did the passphrases differ?). Nothing was kept: start again.") from None


def make_all(out: Path, protect: list[str], passphrase: list[str]) -> None:
    (out / "secret").mkdir(parents=True, mode=0o700)
    print("The backup key gets a passphrase: at least 20 characters, made by your password manager and kept there.")
    new_key(out / "secret/backup.pem", protect)
    print("Once more, to sign the first key list:")
    backup = unlock(out / "secret/backup.pem", passphrase)
    keys = {}
    for channel in feed.CHANNELS:
        path = out / f"secret/{channel}-1.pem"
        new_key(path)
        keys[channel] = {f"{channel}-1": feed.public_key(path.read_text())}
    write_public(out, 1, keys, backup)


def replace(out: Path, channel: str, backup: Path, trusted: Path, current: Path, passphrase: list[str]) -> None:
    known = json.loads(trusted.read_text())
    number, keys = feed.read_key_list(current.read_bytes(), known["backup"])
    built_in, built_in_keys = feed.read_key_list(json.dumps(known["list"]).encode(), known["backup"])
    if number < built_in or (number == built_in and keys != built_in_keys):
        raise SystemExit(f"{current} is not the newest key list: it has number {number}, {trusted} has {built_in}. "
                         "Continuing could bring a withdrawn key back.")
    last = max(int(re.fullmatch(rf"{channel}-(\d+)", i)[1]) for i in keys[channel])
    backup_pem = unlock(backup, passphrase)
    if re.sub(r"\s", "", feed.public_key(backup_pem)) != re.sub(r"\s", "", known["backup"]):
        raise SystemExit(f"{backup} is not the backup key the games know: no game would accept its key list")
    (out / "secret").mkdir(parents=True, mode=0o700)
    name = f"{channel}-{last + 1}"
    new_key(out / f"secret/{name}.pem")
    keys[channel] = {name: feed.public_key((out / f"secret/{name}.pem").read_text())}
    write_public(out, number + 1, keys, backup_pem)
    print(f"Key list {number} -> {number + 1}, valid now: {', '.join(i for c in feed.CHANNELS for i in keys[c])}")


def main(argv: list[str], protect: list[str] | None = None, passphrase: list[str] | None = None) -> int:
    """protect/passphrase: openssl options that replace the question (tests)."""
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="command", required=True)
    c = sub.add_parser("create")
    r = sub.add_parser("replace")
    for s in (c, r):
        s.add_argument("--out", type=Path, required=True)
    r.add_argument("--channel", choices=feed.CHANNELS, required=True)
    for name in ("--backup", "--trusted", "--keys"):
        r.add_argument(name, type=Path, required=True)
    a = p.parse_args(argv)
    if a.out.exists():
        p.error(f"{a.out} exists already: nothing is ever overwritten")
    if (Path(__file__).resolve().parents[2]) in a.out.resolve().parents:
        p.error("not inside the repository: keys must never be committed")
    if a.command == "create":
        create(a.out, protect or [], passphrase or [])
    else:
        replace(a.out, a.channel, a.backup, a.trusted, a.keys, passphrase or [])
    print(f"Done: {a.out}/secret (never share, never commit) and {a.out}/public.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
