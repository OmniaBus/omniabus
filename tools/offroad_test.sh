#!/bin/sh
# Off-road test (headless, fixed 120 Hz): the autopilot swerves the right wheels off the
# carriageway of line 38 at several positions and speeds and reports roll, the step under the
# wheels and wheel loads (game/tests/offroad_test.gd). OMNIABUS_TILE picks the region;
# OMNIABUS_DEBUG_NO_GROUND=1 draws a ground-mesh tile the old way for a before/after comparison.
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"
ulimit -c 0
exec "$GODOT" --headless --path game --fixed-fps 120 --script res://tests/offroad_test.gd
