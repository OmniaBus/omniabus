#!/bin/sh
# Pictures of the passengers beside the bus (game/tests/passenger_views.gd).
# Usage: [PEOPLE=…] [VIEWS=…] [OMNIABUS_START=…] tools/passenger_views.sh <dir>
set -eu
export VIEWS_DIR="$(realpath "$1")"
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"
ulimit -c 0
export OMNIABUS_SETTINGS="${OMNIABUS_SETTINGS:-auto_quality=false}" OMNIABUS_PRESET="${OMNIABUS_PRESET:-high}"
export OMNIABUS_START="${OMNIABUS_START:-line:r1147453/70224}" OMNIABUS_TIME="${OMNIABUS_TIME:-2026-06-15T10:30:00}"
export OMNIABUS_WEATHER="${OMNIABUS_WEATHER:-clear}"
export PEOPLE="${PEOPLE:-0:2.6:-5.6:-80;1:3.5:-5.0:-60;2:2.7:-4.0:-100;3:3.6:-3.2:-85;4:2.8:-2.4:-70;5:3.7:-1.6:-110:talk}"
export VIEWS="${VIEWS:-waiting:0.6:1.65:-9.6:3.1:1.0:-3.6:55}"
DISPLAY="${DISPLAY:-:0}" exec "$GODOT" --path game --resolution "${VIEW_RESOLUTION:-1920x1080}" --script res://tests/passenger_views.gd
