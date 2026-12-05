#!/bin/sh
# Budget probe of the constrained ground: load time, video memory, RSS and frame times along
# route 0 (game/tests/ground_budget.gd). Runs twice on the same region: with the ground
# (OMNIABUS_DEBUG_NO_GROUND unset) and without (today's terrain + road meshes), and prints both.
# Stop the watch/game service first; takes the GPU lock.
# Usage: tools/ground_budget.sh [tile_dir]   (BUDGET_ONLY=ground|old runs one of the two)
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"
[ $# -ge 1 ] && export OMNIABUS_TILE="$(realpath "$1")"
ulimit -c 0
run() {
	flock /tmp/omniabus-gpu.lock env DISPLAY="${DISPLAY:-:0}" "$GODOT" --path game --resolution 1600x900 \
		--disable-vsync --script res://tests/ground_budget.gd 2>&1 | grep -E "^(BUDGET|start place|tile .*ground mesh)" || true
}
if [ "${BUDGET_ONLY:-ground}" != old ]; then
	echo "== ground"
	(unset OMNIABUS_DEBUG_NO_GROUND; run)
fi
if [ "${BUDGET_ONLY:-old}" != ground ]; then
	echo "== old (OMNIABUS_DEBUG_NO_GROUND=1)"
	OMNIABUS_DEBUG_NO_GROUND=1 run
fi
