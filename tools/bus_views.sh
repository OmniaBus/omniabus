#!/bin/sh
# Renders views of the parked bus without HUD (model screenshots) on :0.
# Usage: tools/bus_views.sh <out_dir> ["name:distance:height:azimuth[:fov[:x:y:z]];…"] [extra args]
# Extra args go to game/tests/bus_views.gd, e.g. --scene=res://linz.tscn --route-m=900
# --lights=on. Time of day via OMNIABUS_TIME.
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"
ulimit -c 0
if [ $# -lt 1 ]; then
	echo "usage: tools/bus_views.sh <out_dir> [\"name:distance:height:azimuth[:fov[:x:y:z]];…\"] [extra args]" >&2
	exit 2
fi
mkdir -p "$1"
OUT="$(realpath "$1")"
VIEWS="${2:-}"
[ $# -ge 2 ] && shift 2 || shift $#
DISPLAY="${DISPLAY:-:0}" exec "$GODOT" --path game --resolution 1600x900 \
	--script res://tests/bus_views.gd -- "--out=$OUT" ${VIEWS:+"--views=$VIEWS"} "$@"
