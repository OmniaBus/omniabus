#!/bin/sh
# Autopilot drive along line 38 on the Linz tile (headless, fixed 120 Hz).
# With a directory argument: render views at a few stops on display :0 instead.
# With "--watch": drive in real time on display :0 so people can watch (e.g. via VNC).
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"
ulimit -c 0
if [ "${1:-}" = "--watch" ]; then
	DISPLAY="${DISPLAY:-:0}" exec "$GODOT" --path game --script res://tests/route_drive_test.gd -- --watch
fi
if [ $# -ge 1 ]; then
	mkdir -p "$1"
	DISPLAY="${DISPLAY:-:0}" exec "$GODOT" --path game --resolution 1600x900 --fixed-fps 120 \
		--script res://tests/route_drive_test.gd -- "--views=$(realpath "$1")" ${2:+"--at=$2"}
fi
exec "$GODOT" --headless --path game --fixed-fps 120 --script res://tests/route_drive_test.gd
