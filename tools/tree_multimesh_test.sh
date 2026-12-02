#!/bin/sh
# Headless tree MultiMesh test; also fails if the engine logged any ERROR (e.g. buffer size mismatches).
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"
out=$(mktemp)
trap 'rm -f "$out"' EXIT
ulimit -c 0
"$GODOT" --headless --path game --script res://tests/tree_multimesh_test.gd >"$out" 2>&1 || { cat "$out"; exit 1; }
cat "$out"
if grep "ERROR" "$out" | grep -qv "leaked at exit"; then echo "engine errors in log"; exit 1; fi
