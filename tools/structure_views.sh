#!/bin/sh
# Renders free camera views anywhere in a region (bridges, tunnels, …) on :0, without HUD.
# Usage: tools/structure_views.sh <out_dir> "name|tile z/x/y|cam x,y,z|target x,y,z[|fov];…"
# (positions in that tile's frame; region from OMNIABUS_TILE, time via OMNIABUS_TIME).
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"
ulimit -c 0
mkdir -p "$1"
DISPLAY="${DISPLAY:-:0}" exec "$GODOT" --path game --resolution 1600x900 \
	--script res://tests/structure_views.gd -- "--out=$(realpath "$1")" "--views=$2"
