#!/bin/sh
# Uploads to the CDN bucket (ADR 0016) with rclone. DRY RUN unless --apply is given.
#
#   upload.sh [--apply] content DIR REMOTE     immutable content-addressed tree, e.g.
#                                              upload.sh content out/cdn cdn:omniabus-cdn
#   upload.sh [--apply] check LIST REMOTE      every key in LIST (a release's .objects file)
#                                              exists on REMOTE (read-only, always runs)
#   upload.sh [--apply] pointer FILE REMOTEKEY mutable pointer, e.g.
#                                              upload.sh pointer head/head.json cdn:omniabus-cdn/latest/world-1.json
#
# Order in a release (the pointer LAST, so a failure leaves the old release live):
#   content -> check -> pointer.  Re-running resumes: identical objects are skipped.
#
# The rclone remote comes from the environment, e.g. for a remote named "cdn":
#   RCLONE_CONFIG_CDN_TYPE=s3 RCLONE_CONFIG_CDN_PROVIDER=Cloudflare
#   RCLONE_CONFIG_CDN_ENDPOINT=https://<account id>.r2.cloudflarestorage.com
#   RCLONE_CONFIG_CDN_ACCESS_KEY_ID=… RCLONE_CONFIG_CDN_SECRET_ACCESS_KEY=…
# Never put credentials on the command line (they would show up in process lists and logs).
set -eu

IMMUTABLE="Cache-Control: public, max-age=31536000, immutable, no-transform"
MUTABLE="Cache-Control: public, max-age=60, no-transform"
DRY="--dry-run"
if [ "${1:-}" = "--apply" ]; then
	DRY=""
	shift
fi
[ $# -eq 3 ] || { sed -n '2,12p' "$0" >&2; exit 2; }
MODE="$1"
SRC="$2"
DEST="$3"
# Object-scoped R2 tokens cannot create or inspect buckets: --s3-no-check-bucket.
RCLONE_OPTS="--s3-no-check-bucket --retries 5 --low-level-retries 10 --stats-one-line --stats 30s"
[ -n "$DRY" ] && [ "$MODE" != check ] && echo "DRY RUN (pass --apply to upload)" >&2

case "$MODE" in
content)
	[ -d "$SRC" ] || { echo "not a directory: $SRC" >&2; exit 2; }
	# Content addressing: a file named <64 hex>.<ext> must hash to its name. (.objects lists
	# are named after the release index they belong to, sources/ after the release.)
	bad=$(find "$SRC" -type f ! -name '*.objects' -print | while IFS= read -r f; do
		hash=$(basename "$f" | sed -n 's/^\([0-9a-f]\{64\}\)\..*/\1/p')
		[ -n "$hash" ] || continue
		actual=$(sha256sum "$f" | cut -d' ' -f1)
		[ "$hash" = "$actual" ] || echo "hash mismatch: $f (content $actual)"
	done)
	if [ -n "$bad" ]; then
		echo "$bad" >&2
		echo "refusing to upload: content does not match its address" >&2
		exit 1
	fi
	# --immutable: identical objects are skipped, a different object under the same key is an
	# error and is never overwritten. --checksum compares MD5 (rclone stores it for multipart).
	# shellcheck disable=SC2086
	rclone copy $DRY $RCLONE_OPTS --immutable --checksum --transfers 16 --checkers 32 \
		--header-upload "$IMMUTABLE" "$SRC" "$DEST"
	;;
check)
	[ -f "$SRC" ] || { echo "no such objects list: $SRC" >&2; exit 2; }
	tmp=$(mktemp -d)
	trap 'rm -rf "$tmp"' EXIT
	# shellcheck disable=SC2086
	rclone lsf -R --files-only $RCLONE_OPTS "$DEST" | sort -u > "$tmp/have"
	grep -v '^$' "$SRC" | sort -u > "$tmp/need"
	comm -23 "$tmp/need" "$tmp/have" > "$tmp/missing"
	if [ -s "$tmp/missing" ]; then
		echo "missing on $DEST ($(wc -l < "$tmp/missing") objects):" >&2
		head -n 20 "$tmp/missing" >&2
		exit 1
	fi
	echo "all $(wc -l < "$tmp/need") objects present"
	;;
pointer)
	[ -f "$SRC" ] || { echo "no such file: $SRC" >&2; exit 2; }
	case "$DEST" in
	*/latest/*|*/index.sig|*/keys/revocations.json) ;;
	*) echo "not a mutable pointer key: $DEST (latest/*, index.sig, keys/revocations.json)" >&2; exit 2 ;;
	esac
	# shellcheck disable=SC2086
	rclone copyto $DRY $RCLONE_OPTS --header-upload "$MUTABLE" "$SRC" "$DEST"
	;;
*)
	echo "unknown mode: $MODE" >&2
	exit 2
	;;
esac
