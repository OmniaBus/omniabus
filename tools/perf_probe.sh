#!/bin/sh
# Renders the Linz scene at a few route positions and reports triangles, draw calls, GPU time.
# Usage: tools/perf_probe.sh [tile_dir]
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"
[ $# -ge 1 ] && export OMNIABUS_TILE="$(realpath "$1")"
ulimit -c 0
DISPLAY="${DISPLAY:-:0}" exec "$GODOT" --path game --resolution 1600x900 --disable-vsync \
	--script res://tests/perf_probe.gd
