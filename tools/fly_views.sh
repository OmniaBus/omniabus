#!/bin/sh
# Fly-over of the Linz region in fly mode, one frame every <step_m> metres along route 0, on :0.
# Usage: tools/fly_views.sh <out_dir> [shots=12] [step_m=300] [height_m=80]
# Region via OMNIABUS_TILE, time/weather via OMNIABUS_TIME / OMNIABUS_WEATHER.
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"
ulimit -c 0
mkdir -p "$1"
DISPLAY="${DISPLAY:-:0}" exec "$GODOT" --path game --resolution 1600x900 \
	--script res://tests/fly_views.gd -- "--out=$(realpath "$1")" "--shots=${2:-12}" "--step=${3:-300}" \
	"--height=${4:-80}"
