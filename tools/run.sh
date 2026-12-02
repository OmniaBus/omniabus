#!/bin/sh
# Starts the game (test track) on the local display, e.g. to drive via VNC.
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"
DISPLAY="${DISPLAY:-:0}" exec "$GODOT" --path game "$@"
