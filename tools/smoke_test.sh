#!/bin/sh
# Runs the headless smoke test against the Godot project in ./game.
# GODOT defaults to the workspace-local editor binary; override if needed.
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"

# No core dumps from the known import crash below.
ulimit -c 0

# A cold import (no .godot/) of a project with a GDExtension crashes Godot at
# exit after the import has finished (upstream bug godotengine/godot#111645,
# fix pending in #123658). A second import run is clean, so retry once and only
# fail if that one fails too.
if ! "$GODOT" --headless --path game --import >/dev/null 2>&1; then
	echo "First import exited non-zero (known upstream bug #111645), retrying ..."
	"$GODOT" --headless --path game --import >/dev/null 2>&1
fi

exec "$GODOT" --headless --path game --script res://tests/smoke_test.gd
