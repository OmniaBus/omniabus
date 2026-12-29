#!/bin/sh
# Frame times while tiles join and leave (game/tests/join_probe.gd): glides the bus along a line
# and logs every frame with the streaming steps of the main thread in it.
# Usage: OMNIABUS_WORLD_SOURCE=file:///<dir> OMNIABUS_START=line:<line>/<relation> \
#        [JOIN_SPEED=12] [JOIN_LEGS=1] [JOIN_OUT=frames.csv] [JOIN_RESOLUTION=1600x900] tools/join_probe.sh [godot args]
# A fixed copy of the CDN (tools/cdn_mirror.py <dir>) keeps runs comparable and offline.
# Line 38 (Rudolfstraße -> Jäger im Tal): OMNIABUS_START=line:r1148642/32260.
# Stop the watch/game service first: a second Godot instance skews every number.
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"
ulimit -c 0
export OMNIABUS_SETTINGS="${OMNIABUS_SETTINGS:+$OMNIABUS_SETTINGS,}vsync=false,fps_limit=0"
DISPLAY="${DISPLAY:-:0}" exec "$GODOT" --path game --resolution "${JOIN_RESOLUTION:-1600x900}" \
	--disable-vsync "$@" --script res://tests/join_probe.gd
