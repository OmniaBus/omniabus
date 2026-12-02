#!/bin/sh
# GPU cost per rendering feature at two route positions (display :0, no VSync).
# Usage: [OMNIABUS_TIME=...] tools/perf_breakdown.sh
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"
ulimit -c 0
DISPLAY="${DISPLAY:-:0}" exec "$GODOT" --path game --resolution 1600x900 --disable-vsync ${RENDERER:+--rendering-method "$RENDERER"} \
	--script res://tests/perf_breakdown.gd
