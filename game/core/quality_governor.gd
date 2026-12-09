class_name QualityGovernor
extends RefCounted
## Automatic graphics quality (setting `auto_quality`): watches the GPU time per frame while
## driving and steps the quality preset down when the GPU cannot keep up. Only ever down, one
## preset per decision, never below "low". Pure logic: Game feeds it frames and applies the result.
##
## Why GPU time: lowering graphics settings only helps when the GPU is the bottleneck. On a
## Radeon Vega 8 iGPU (1080p, Linz Hbf) Ultra needs ~39 ms of GPU time per frame, Medium ~15 ms,
## Low ~8 ms (docs/graphics-settings.md).

## GPU ms per frame above which a window counts as too slow: a little over the 60 fps budget, so
## a GPU that just makes 60 fps is left alone.
const LIMIT_MS := 20.0
const WARMUP := 5.0  ## s after a start, a load or a settings change before measuring
const WINDOW := 8.0  ## s of frames per decision
## Next lower preset; a custom mix steps to "medium" (to "low" once that is the current preset).
const LOWER := {"ultra": "high", "high": "medium", "medium": "low", "custom": "medium"}

## Median GPU ms of the last finished window (for the notice).
var last_median_ms := 0.0
var _wait := WARMUP
var _samples := PackedFloat32Array()
var _elapsed := 0.0


## Starts over (after a load, a pause or a settings change): wait, then measure a fresh window.
func reset() -> void:
	_wait = WARMUP
	_samples.clear()
	_elapsed = 0.0


## One rendered frame: `dt` its duration (s), `gpu_ms` the GPU time of the viewport. Returns the
## preset to switch to, or "" (keep). `preset` = Game.current_preset().
func feed(dt: float, gpu_ms: float, preset: String) -> String:
	if _wait > 0.0:
		_wait -= dt
		return ""
	if gpu_ms <= 0.0:  # not measured yet
		return ""
	_samples.append(gpu_ms)
	_elapsed += dt
	if _elapsed < WINDOW:
		return ""
	var sorted := _samples.duplicate()
	sorted.sort()
	var median: float = sorted[sorted.size() / 2]
	last_median_ms = median
	reset()
	if median <= LIMIT_MS or not LOWER.has(preset):
		return ""
	return LOWER[preset]


## The HUD message after a step to the preset labelled `preset_label`.
static func notice(preset_label: String, gpu_ms: float) -> String:
	return "Grafik automatisch auf „%s“ gesenkt (Grafikkarte %d ms pro Bild)" % [preset_label, roundi(gpu_ms)]
