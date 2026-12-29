class_name RunReport
extends RefCounted
## What happened on one run and what it is worth (ADR 0020 §1, end of run): one entry per stop, the
## totals, the score; one line per run in user://profile/runs.cfg.

const PATH := "user://profile/runs.cfg"
const KEEP := 500  # runs in the file
const POINTS := 100.0
const LATE_POINTS := 2.0  # per minute beyond the band at the latest stop: one delay counts once
const EARLY_POINTS := 4.0  # per minute, at every stop left early: each time the driver could wait
const MISSED_POINTS := 10.0
const OUTSIDE_POINTS := 5.0  # per time the doors opened outside a stop zone
const COMFORT_POINTS := 1.0

var line := ""  # catalogue line id
var ref := ""  # "38"
var towards := ""
var level := ServiceLevel.DEFAULT
var timetable := false  # the run had scheduled times
var complete := false  # driven to the last stop, not left before
## Per stop: {name, scheduled, arrival, departure, deviation (s, times on the Service clock; NAN = none),
## state (StopService.State), demanded, boarded, alighted}.
var stops: Array[Dictionary] = []
var doors_outside := 0
var comfort_events := 0
var clock_offset := 0.0  # s to add to the times above: what the game clock showed


func add_stop(name: String, scheduled: float) -> void:
	stops.append({"name": name, "scheduled": scheduled, "arrival": NAN, "departure": NAN, "deviation": NAN,
		"state": StopService.State.AHEAD, "demanded": false, "boarded": 0, "alighted": 0})


func passengers() -> int:
	var n := 0
	for s in stops:
		n += s.boarded
	return n


func count(state: StopService.State) -> int:
	var n := 0
	for s in stops:
		n += 1 if s.state == state else 0
	return n


## Whether the run gets points: not on Einfach, not without a timetable.
func scored() -> bool:
	return timetable and ServiceLevel.rules(level).scored


## Points lost per reason (ADR 0020 §1, tuned): {late, early, missed, doors, comfort}.
func penalties() -> Dictionary:
	var rules := ServiceLevel.rules(level)
	var late := 0.0
	var early := 0.0
	for s in stops:
		var beyond := Timetable.beyond_band(s.deviation) / 60.0
		late = maxf(late, beyond)
		if not is_nan(s.departure):  # early at the last stop is no fault: nobody leaves from there
			early += maxf(-beyond, 0.0)
	return {"late": late * LATE_POINTS, "early": early * EARLY_POINTS * rules.early_factor,
		"missed": count(StopService.State.MISSED) * MISSED_POINTS * rules.missed_factor,
		"doors": doors_outside * OUTSIDE_POINTS * rules.outside_factor, "comfort": comfort_events * COMFORT_POINTS}


## 0..100, or -1 if the run is not scored.
func score() -> int:
	if not scored():
		return -1
	var left := POINTS
	for p: float in penalties().values():
		left -= p
	return maxi(roundi(left), 0)


func summary() -> Dictionary:
	return {"line": line, "ref": ref, "towards": towards, "level": level, "complete": complete, "score": score(),
		"passengers": passengers(), "served": count(StopService.State.SERVED), "missed": count(StopService.State.MISSED),
		"stops": stops.size(), "doors_outside": doors_outside, "comfort_events": comfort_events}


## Adds the run to the file; `when`: unix seconds of the end of the run.
func save(when: int) -> void:
	var runs := load_runs()
	var entry := summary()
	entry.when = when
	runs.append(entry)
	var cfg := ConfigFile.new()
	cfg.set_value("runs", "list", runs.slice(-KEEP))
	DirAccess.make_dir_recursive_absolute(PATH.get_base_dir())
	if cfg.save(PATH) != OK:
		push_warning("RunReport: could not write %s" % PATH)


## The saved runs, oldest first (summary() + `when`).
static func load_runs() -> Array:
	var cfg := ConfigFile.new()
	if cfg.load(PATH) != OK:
		return []
	var v: Variant = cfg.get_value("runs", "list", [])
	return v.filter(func(e: Variant) -> bool: return e is Dictionary) if v is Array else []
