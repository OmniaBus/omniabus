#!/bin/sh
# Runs the automated tests. Usage: tools/run_tests.sh [--local-gpu] [--skip-cpp]
#
# Default (also what CI runs, no GPU and no local map data needed):
#   0. Python unit tests of the mod-index tools (tools/mod-index-template, ADR 0015)
#   1. C++ driving-simulation tests (scons tests), CDN tool tests (tools/cdn), package archive
#      tool tests
#   2. bus package schema check (tools/validate_bus_package.py --self-test, needs jsonschema)
#   3. Godot import (retried once: upstream crash #111645 on a cold import)
#   4. headless: smoke test, GDScript unit tests (game/tests/unit), sun/season tests,
#      date/time live test, scripted test drive with the full Jolt vehicle, tree MultiMesh
#      test on the fixture tile
# --local-gpu additionally runs what needs a real GPU on display :0 (serialised with
#   /tmp/omniabus-gpu.lock) and/or the local Linz region (~/OmniaBus/data/tiles/linz38, else the
#   0.4 tile linz38-dev, or OMNIABUS_LINZ_TILE):
#   unit tests on the real renderer, the tree MultiMesh test on the Linz tile, the menu flow
#   test, the start of every line (with OMNIABUS_WORLD_SOURCE) and the line 38 autopilot drive.
#
# GODOT overrides the Godot binary, PYTHON the Python 3.11+ interpreter with jsonschema
# (default: the workspace venv, else python3; `pip install jsonschema` once — without it the
# schema suite is skipped locally, CI always runs it). Godot's user data (settings.cfg, …) always goes to a fresh scratch
# XDG_DATA_HOME, so the real user settings stay untouched.
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"
PYTHON="${PYTHON:-$([ -x "$HOME/OmniaBus/.tools/venv/bin/python" ] && echo "$HOME/OmniaBus/.tools/venv/bin/python" || echo python3)}"
# Region (or 0.4 tile) for the --local-gpu Linz tests.
LINZ_TILE="${OMNIABUS_LINZ_TILE:-$([ -d "$HOME/OmniaBus/data/tiles/linz38" ] && echo "$HOME/OmniaBus/data/tiles/linz38" || echo "$HOME/OmniaBus/data/tiles/linz38-dev")}"
SCONS="${SCONS:-$(command -v scons || echo "$HOME/OmniaBus/.tools/venv/bin/scons")}"
LOCAL_GPU=0
CPP=1
for arg in "$@"; do
	case "$arg" in
		--local-gpu) LOCAL_GPU=1 ;;
		--skip-cpp) CPP=0 ;;
		*) echo "unknown option: $arg" >&2; exit 2 ;;
	esac
done
# Always a fresh scratch dir, even if XDG_DATA_HOME is set (it may be the real user data).
XDG_DATA_HOME="$(mktemp -d /tmp/omniabus-tests.XXXXXX)"
trap 'rm -rf "$XDG_DATA_HOME"' EXIT
trap 'exit 130' INT  # dash skips the EXIT trap on untrapped signals
trap 'exit 143' TERM HUP
OMNIABUS_TEST_SCRATCH=1
# The tests expect the built-in default bus.
OMNIABUS_BUS="${OMNIABUS_BUS:-res://vehicles/default}"
export XDG_DATA_HOME OMNIABUS_TEST_SCRATCH OMNIABUS_BUS
ulimit -c 0

FAILED=""
run() {  # run <name> <command...>
	name="$1"
	shift
	echo "=== $name"
	start=$(date +%s)
	if "$@"; then
		echo "--- $name: ok ($(( $(date +%s) - start )) s)"
	else
		echo "--- $name: FAILED ($(( $(date +%s) - start )) s)"
		FAILED="$FAILED $name"
	fi
}
godot_headless() {
	timeout 600 "$GODOT" --headless --path game "$@"
}

run mod-index env PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -q \
	-s tools/mod-index-template/tools -p 'test_*.py'

if [ "$CPP" = 1 ]; then
	run cpp-sim "$SCONS" -Q tests
fi
if [ -n "${CI:-}" ] || "$PYTHON" -c "import jsonschema" 2>/dev/null; then
	run bus-package-schema "$PYTHON" tools/validate_bus_package.py --self-test game/vehicles/default
else
	echo "=== bus-package-schema: SKIPPED ($PYTHON has no jsonschema: $PYTHON -m pip install jsonschema)"
fi
# CDN tools (ADR 0016); signature tests are skipped without the `cryptography` package,
# which CI installs (tools/cdn/requirements.txt) — there a skip fails the run.
cdn_tests() {
	status=0
	python3 -B -m unittest discover -s tools/cdn -p 'test_*.py' >"$XDG_DATA_HOME/cdn-tests.log" 2>&1 || status=$?
	cat "$XDG_DATA_HOME/cdn-tests.log"
	if [ -n "${CI:-}" ] && grep -q 'skipped=' "$XDG_DATA_HOME/cdn-tests.log"; then
		echo "CDN signature tests were skipped in CI (cryptography missing)"
		return 1
	fi
	return "$status"
}
run cdn-tools cdn_tests
run package-archive python3 -B -m unittest discover -s tools -p 'test_package_archive.py'
run release-tools python3 -B -m unittest discover -s tools/release -p 'test_*.py'

if ! ls game/bin/linux/libomniabus.linux.*.so >/dev/null 2>&1; then
	echo "GDExtension not built (game/bin/linux): run scons first" >&2
	exit 1
fi
echo "=== import"
IMPORT_LOG="$XDG_DATA_HOME/import.log"
if ! godot_headless --import >"$IMPORT_LOG" 2>&1; then
	echo "first import exited non-zero (known upstream bug #111645), retrying ..."
	if ! godot_headless --import >"$IMPORT_LOG" 2>&1; then
		cat "$IMPORT_LOG"
		echo "--- import: FAILED"
		exit 1
	fi
fi

run smoke godot_headless --script res://tests/smoke_test.gd
# The importer's mini-CDN fixture (ADR 0019 work package 1) for test_cdn_fixture_sync.gd: generated
# when OMNIABUS_IMPORT (default: the workspace importer venv) knows `cdn-fixture`, else that test
# skips. OMNIABUS_CDN_FIXTURE=<dir> uses an existing one.
OMNIABUS_IMPORT="${OMNIABUS_IMPORT:-$HOME/OmniaBus/.tools/venv-importer/bin/omniabus-import}"
if [ -z "${OMNIABUS_CDN_FIXTURE:-}" ] && [ -x "$OMNIABUS_IMPORT" ] \
		&& "$OMNIABUS_IMPORT" cdn-fixture "$XDG_DATA_HOME/cdn-fixture" >/dev/null 2>&1; then
	OMNIABUS_CDN_FIXTURE="$XDG_DATA_HOME/cdn-fixture"
fi
[ -n "${OMNIABUS_CDN_FIXTURE:-}" ] && export OMNIABUS_CDN_FIXTURE
run unit godot_headless --script res://tests/run_unit_tests.gd
run sun godot_headless --script res://tests/sun_test.gd
run season godot_headless --script res://tests/season_test.gd
run datetime-live godot_headless --script res://tests/datetime_live_test.gd
run drive godot_headless --fixed-fps 120 --script res://tests/drive_test.gd
run reverse godot_headless --fixed-fps 120 --script res://tests/reverse_test.gd
# Headless package check (--check-package) of the bundled package(s).
check_packages() {
	status=0
	for pkg in game/vehicles/*/package.toml; do
		godot_headless -- --check-package "$(pwd)/$(dirname "$pkg")" || status=1
	done
	return "$status"
}
run check-packages check_packages
run tree-multimesh env GODOT="$GODOT" OMNIABUS_TILE="$(pwd)/tests/fixtures/tiles/mini" \
	timeout 600 tools/tree_multimesh_test.sh
run tree-multimesh-region env GODOT="$GODOT" OMNIABUS_TILE="$(pwd)/tests/fixtures/tiles/mini-region" \
	timeout 600 tools/tree_multimesh_test.sh
# Autopilot over the fixture bridge (deck cut at a tile edge) and through the fixture tunnel.
run route-drive-structures env OMNIABUS_TILE="$(pwd)/tests/fixtures/tiles/structures-region" timeout 600 \
	"$GODOT" --headless --path game --fixed-fps 120 --script res://tests/route_drive_test.gd
# A line drive with passenger service, every stop served (ADR 0020), on the mini-CDN fixture.
if [ -n "${OMNIABUS_CDN_FIXTURE:-}" ]; then
	# By day: at night hardly anybody waits at the stops.
	run route-drive-service env OMNIABUS_TIME=2026-12-02T12:00:00 OMNIABUS_WORLD_SOURCE="file://$OMNIABUS_CDN_FIXTURE/g2" OMNIABUS_START=line:r600/500 \
		timeout 600 "$GODOT" --headless --path game --fixed-fps 120 --script res://tests/route_drive_test.gd
fi

if [ "$LOCAL_GPU" = 1 ]; then
	gpu() {
		DISPLAY="${DISPLAY:-:0}" flock /tmp/omniabus-gpu.lock timeout 600 "$GODOT" --path game "$@"
	}
	run unit-gpu gpu --script res://tests/run_unit_tests.gd
	run ground-mask gpu --script res://tests/ground_mask_test.gd
	if [ -d "$LINZ_TILE" ]; then
		run tree-multimesh-linz env GODOT="$GODOT" OMNIABUS_TILE="$LINZ_TILE" \
			timeout 600 tools/tree_multimesh_test.sh
		run route-drive env OMNIABUS_TILE="$LINZ_TILE" timeout 600 "$GODOT" --headless --path game \
			--fixed-fps 120 --script res://tests/route_drive_test.gd
	else
		echo "no local Linz tile: skipping the Linz tree MultiMesh test and route drive"
	fi
	# Menu flow through the data layer (ADR 0019 §4.1): a world source with line 38, else the
	# importer's mini-CDN fixture (its line 99), else skipped.
	if [ -n "${OMNIABUS_WORLD_SOURCE:-}" ]; then
		run line-starts godot_headless --script res://tests/line_starts_test.gd
		run menu-flow env DISPLAY="${DISPLAY:-:0}" flock /tmp/omniabus-gpu.lock \
			timeout 600 "$GODOT" --path game --script res://tests/menu_flow_test.gd
	elif [ -n "${OMNIABUS_CDN_FIXTURE:-}" ]; then
		run menu-flow env OMNIABUS_WORLD_SOURCE="file://$OMNIABUS_CDN_FIXTURE/g2" MENU_FLOW_SEARCH=Westend \
			MENU_FLOW_REF=99 DISPLAY="${DISPLAY:-:0}" flock /tmp/omniabus-gpu.lock \
			timeout 600 "$GODOT" --path game --script res://tests/menu_flow_test.gd
	else
		echo "no OMNIABUS_WORLD_SOURCE or mini-CDN fixture: skipping the menu flow"
	fi
fi

if [ -n "$FAILED" ]; then
	echo "FAILED:$FAILED"
	exit 1
fi
echo "ALL TESTS PASSED"
