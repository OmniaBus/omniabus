#!/bin/sh
# Scripted reverse drive (R refused/accepted, 10 m backwards) on the test track, headless at 120 Hz.
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"
ulimit -c 0
exec timeout 120 "$GODOT" --headless --path game --fixed-fps 120 --script res://tests/reverse_test.gd
