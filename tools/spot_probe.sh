#!/bin/sh
# Frame cost at one spot per quality knob and per scene part (game/tests/spot_probe.gd).
# Usage: [OMNIABUS_START=line:<line>/<relation>] [OMNIABUS_WORLD_SOURCE=…] [SPOT_VARIANTS=…]
#        [SPOT_SHOTS=<dir>] [SPOT_RESOLUTION=1920x1080] tools/spot_probe.sh [extra godot args]
# Example (Linz Hbf, first stop of line 77): OMNIABUS_START=line:r1147453/70224 tools/spot_probe.sh
# Same start, the road along the freight yard south of the Hbf (sand and gravel ground, tracks):
#   OMNIABUS_START=line:r1147453/70224 SPOT_AT=-436,352,200 tools/spot_probe.sh
# Other spots: SPOT_ROUTE_M=<m>,… along the line (game/tests/spot_probe.gd).
# Stop the watch/game service first: a second Godot instance skews every number.
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"
ulimit -c 0
export OMNIABUS_SETTINGS="${OMNIABUS_SETTINGS:+$OMNIABUS_SETTINGS,}vsync=false,fps_limit=0"
DISPLAY="${DISPLAY:-:0}" exec "$GODOT" --path game --resolution "${SPOT_RESOLUTION:-1920x1080}" \
	--disable-vsync "$@" --script res://tests/spot_probe.gd
