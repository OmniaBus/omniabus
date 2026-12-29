#!/bin/sh
# Renders the bus sound of a scripted drive (game/tests/sound_drive.gd) to WAV files and measures
# them (tools/sound_report.py): peaks, clipping, clicks, loudness, spectrograms against the rpm.
#   tools/sound_drive.sh <out_dir> [camera …]
# Without cameras only the headless part runs: telemetry + the engine/road voices rendered
# offline (stem_*.wav). Each camera (chase, driver, roadside) adds a Movie Maker run on display
# :0 that records the real mix (3D positions, cab muffling, all effects) as mix_<camera>.wav.
# OMNIABUS_BUS=<package dir> drives another bus (e.g. the Linz AG package: kneeling, warning
# sounds). PYTHON = an interpreter with numpy, scipy and matplotlib for the report.
set -eu
cd "$(dirname "$0")/.."
GODOT="${GODOT:-$HOME/OmniaBus/.tools/godot/Godot_v4.7.2-stable_linux.x86_64}"
PYTHON="${PYTHON:-python3}"
ulimit -c 0
[ $# -ge 1 ] || { echo "usage: $0 <out_dir> [chase|driver|roadside …]" >&2; exit 2; }
OUT="$(realpath -m "$1")"
shift
mkdir -p "$OUT"
timeout 300 "$GODOT" --headless --path game --fixed-fps 120 --script res://tests/sound_drive.gd -- "--out=$OUT"
for cam in "$@"; do
	CAMERA_ENV=""
	[ "$cam" = driver ] && CAMERA_ENV=driver
	# Movie Maker mixes the audio in lockstep with the frames (deterministic, no sound card).
	OMNIABUS_CAMERA="$CAMERA_ENV" DISPLAY="${DISPLAY:-:0}" timeout 900 flock /tmp/omniabus-gpu.lock \
		"$GODOT" --path game --resolution 640x360 --write-movie "$OUT/mix_$cam.avi" \
		--script res://tests/sound_drive.gd -- "--camera=$cam"
	"$PYTHON" tools/sound_report.py --extract "$OUT/mix_$cam.avi" "$OUT/mix_$cam.wav"
	rm -f "$OUT/mix_$cam.avi"
done
"$PYTHON" tools/sound_report.py "$OUT"
