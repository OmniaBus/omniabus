#!/bin/sh
# Determines what is live (ADR 0016 §4): the newest validly signed head among
#   DIR/artifact/head.json   the last head this workflow signed (last_head.sh)
#   DIR/live/head.json       the head the bucket's pointer names
# and writes DIR/floor.json ({"file", "release", "generated"}; release 0 = none valid) and
# DIR/pointer ("1" if latest/world-<major>.sig exists, else "0"). A replayed older head can
# never win; a forged one is ignored. Needs keys/root.pub (+ keys/revocations.json if any).
#
#   live_head.sh DIR REMOTE      e.g. live_head.sh state cdn:omniabus-cdn
set -eu
[ $# -eq 2 ] || { echo "usage: live_head.sh DIR REMOTE" >&2; exit 2; }
DIR="$1"
REMOTE="$2"
MAJOR="${MAJOR:-1}"
here=$(dirname "$0")
mkdir -p "$DIR/live"
"$here/last_head.sh" "$DIR/artifact"
# Listing errors abort; only a pointer that is really absent counts as "nothing published".
# (S3 lists an absent prefix as empty, other backends report an error: list the top first.)
names=""
if rclone lsf --s3-no-check-bucket --dirs-only "$REMOTE" | grep -qx 'latest/'; then
	names=$(rclone lsf --s3-no-check-bucket --files-only "$REMOTE/latest/")
fi
if printf '%s\n' "$names" | grep -qx "world-$MAJOR.sig"; then
	echo 1 > "$DIR/pointer"
	rclone copyto --s3-no-check-bucket "$REMOTE/latest/world-$MAJOR.sig" "$DIR/live/head.json.sig"
	sha=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["sha256"])' "$DIR/live/head.json.sig" || true)
	case "$sha" in
	*[!0-9a-f]*|"") echo "::warning::live pointer is unreadable" ;;
	*) rclone copyto --s3-no-check-bucket "$REMOTE/heads/$MAJOR/$sha.json" "$DIR/live/head.json" \
		|| echo "::warning::live pointer names a missing head $sha" ;;
	esac
else
	echo 0 > "$DIR/pointer"
fi
set -- --root-key "$(cat keys/root.pub)"
[ -f keys/revocations.json ] && set -- "$@" --revocations keys/revocations.json
python3 "$here/omnia_cdn.py" head-floor "$DIR/artifact/head.json" "$DIR/live/head.json" "$@" > "$DIR/floor.json"
cat "$DIR/floor.json"
