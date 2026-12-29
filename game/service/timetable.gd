class_name Timetable
extends RefCounted
## Scheduled departures of one run (ADR 0020 §3): the catalogue variant's `run_s` on top of the
## first departure = the game time at the start, rounded up to the next full minute. A variant
## without `run_s` runs "ohne Fahrplan": no times, no deviation, no score. The game invents none.
## Times are seconds on the caller's clock (Service: local game time).

const MINUTE := 60.0
const EARLY_BAND := 30.0  # s before / after the scheduled departure that still count as on time
const LATE_BAND := 180.0

var start := 0.0  # the first departure
var _run := PackedInt32Array()  # offset per stop from the first departure, empty = no timetable


## `run_s`: cumulative departure offset per stop, or empty; `stop_count`: stops of the variant.
func _init(run_s: PackedInt32Array, stop_count: int, now: float) -> void:
	start = ceilf(now / MINUTE) * MINUTE
	if stop_count > 0 and run_s.size() == stop_count:
		for s in run_s:
			_run.append(s - run_s[0])


func available() -> bool:
	return not _run.is_empty()


## Scheduled departure at stop `i` (at the last stop: arrival); NAN without a timetable.
func scheduled(i: int) -> float:
	return start + _run[i] if i >= 0 and i < _run.size() else NAN


## Seconds late (+) or early (−) at stop `i` at time `now`; NAN without a timetable.
func deviation(i: int, now: float) -> float:
	return now - scheduled(i)


## Moves the whole timetable: the player changed the game clock (jump or time lapse), which must
## make nobody late.
func shift(seconds: float) -> void:
	start += seconds


## Seconds beyond the on-time band: > 0 late, < 0 early, 0 on time (or no timetable).
static func beyond_band(deviation_s: float) -> float:
	if is_nan(deviation_s):
		return 0.0
	return maxf(deviation_s - LATE_BAND, 0.0) + minf(deviation_s + EARLY_BAND, 0.0)


## "+2:05", "−0:40", "0:00"; "" without a timetable.
static func deviation_text(deviation_s: float) -> String:
	if is_nan(deviation_s):
		return ""
	var s := roundi(deviation_s)
	return "%s%d:%02d" % ["+" if s > 0 else ("−" if s < 0 else ""), absi(s) / 60, absi(s) % 60]


## "14:07" for a time in local seconds; "" without a timetable.
static func clock_text(local_s: float) -> String:
	if is_nan(local_s):
		return ""
	var day := posmod(int(local_s), 86400)
	return "%02d:%02d" % [day / 3600, day % 3600 / 60]
