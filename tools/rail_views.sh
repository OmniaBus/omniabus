#!/bin/sh
# Renders free camera views at scene coordinates without HUD (tracks, crossings, overhead wires) on :0.
# Usage: tools/rail_views.sh <out_dir> "name:x:z:height:yaw:pitch[:fov];…"
# Region via OMNIABUS_TILE; time/weather via OMNIABUS_TIME / OMNIABUS_WEATHER.
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"
ulimit -c 0
mkdir -p "$1"
DISPLAY="${DISPLAY:-:0}" exec "$GODOT" --path game --resolution 1600x900 \
	--script res://tests/rail_views.gd -- "--out=$(realpath "$1")" "--views=$2"
