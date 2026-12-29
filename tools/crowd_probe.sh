#!/bin/sh
# GPU cost of a full bus and waiting people at a stop (game/tests/crowd_probe.gd, ADR 0020).
# Usage: [CROWD_…=…] [OMNIABUS_START=…] tools/crowd_probe.sh   (default: Linz Hbf, line 77)
# Stop the watch/game service first: a second Godot instance skews every number.
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"
ulimit -c 0
export OMNIABUS_SETTINGS="${OMNIABUS_SETTINGS:+$OMNIABUS_SETTINGS,}vsync=false,fps_limit=0,auto_quality=false"
export OMNIABUS_START="${OMNIABUS_START:-line:r1147453/70224}" OMNIABUS_TIME="${OMNIABUS_TIME:-2026-06-15T13:00:00}"
export OMNIABUS_WEATHER="${OMNIABUS_WEATHER:-clear}"
DISPLAY="${DISPLAY:-:0}" exec "$GODOT" --path game --resolution "${CROWD_RESOLUTION:-1920x1080}" \
	--disable-vsync "$@" --script res://tests/crowd_probe.gd
