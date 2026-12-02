#!/bin/sh
# Renders free camera views on the Linz tile without HUD (tree/vegetation screenshots) on :0.
# Usage: tools/tree_views.sh <out_dir> ["name:fraction:height:side:yaw:pitch[:fov];…"]
# Season/time via OMNIABUS_TIME, e.g. OMNIABUS_TIME=2026-01-15T12:00:00 for winter.
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"
ulimit -c 0
mkdir -p "$1"
DISPLAY="${DISPLAY:-:0}" exec "$GODOT" --path game --resolution 1600x900 \
	--script res://tests/tree_views.gd -- "--out=$(realpath "$1")" ${2:+"--views=$2"}
