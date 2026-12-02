#!/bin/sh
# Scripted test drive with the full vehicle on the test track.
# Headless by default (fast, fixed 120 Hz). Pass a directory to also render
# screenshots on a real display: tools/drive_test.sh /tmp/shots
# Headless runs may print a Jolt "job system exceeded the maximum number of
# jobs" warning: upstream bug godotengine/godot#110724 (--fixed-fps on few
# cores), harmless for the results.
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"
ulimit -c 0
if [ $# -ge 1 ]; then
	mkdir -p "$1"
	DISPLAY="${DISPLAY:-:0}" exec "$GODOT" --path game --resolution 1600x900 --fixed-fps 120 \
		--script res://tests/drive_test.gd -- "--shots=$(realpath "$1")"
fi
exec "$GODOT" --headless --path game --fixed-fps 120 --script res://tests/drive_test.gd
