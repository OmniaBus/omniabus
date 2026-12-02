#!/bin/sh
# Renders a scene on a real display and saves a screenshot.
# Usage: tools/screenshot.sh [scene] [output.png] [frames]
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"
SCENE="${1:-res://main.tscn}"
OUT="$(realpath -m "${2:-/tmp/omniabus_screenshot.png}")"
FRAMES="${3:-60}"
ulimit -c 0
DISPLAY="${DISPLAY:-:0}" exec "$GODOT" --path game --resolution 1600x900 \
	--script res://tests/screenshot.gd -- "$SCENE" "$OUT" "$FRAMES"
