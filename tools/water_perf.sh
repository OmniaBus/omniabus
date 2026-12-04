#!/bin/sh
# GPU cost of the water per water_quality at fixed views (game/tests/water_perf.gd) on :0.
# Usage: tools/water_perf.sh [tile_dir]; WATER_PERF_VIEWS="x,z,height,yaw,pitch;…" other views.
# Stop the watch/game service first (a second Godot on :0 skews the numbers).
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"
[ $# -ge 1 ] && export OMNIABUS_TILE="$(realpath "$1")"
ulimit -c 0
DISPLAY="${DISPLAY:-:0}" exec "$GODOT" --path game --resolution 1600x900 --disable-vsync \
	--script res://tests/water_perf.gd
