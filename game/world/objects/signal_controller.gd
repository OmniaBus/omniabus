class_name SignalController
extends RefCounted
## Fixed-time traffic-light controller of one junction (ADR 0014 §3): which signal group shows
## what at a given time. Pure logic, no nodes (tests/unit/test_signal_controller.gd).
##
## A program is a cycle of stages {green: [group ids], duration_s}; a group is "green" during
## the stages that list it. The Austrian sequence is derived from those spans: the last 4 s of
## green flash (4 × 0.5 s on / 0.5 s off), then amber 3 s (vehicles), red, red-amber in the 1 s
## before green. Pedestrian heads only show red, green and flashing green.
## Without a program in the data the controller derives one from the groups (see derive_program).

enum State { RED, RED_AMBER, GREEN, GREEN_FLASH, AMBER, AMBER_FLASH, DARK }

const GREEN_FLASH_S := 4.0
const AMBER_S := 3.0
const RED_AMBER_S := 1.0
const INTERGREEN_S := 5.0  # amber 3 s + all-red 2 s between two stages
const STAGE_GREEN_S := 24.0
const PEDESTRIAN_GREEN_S := 12.0
const AXIS_TOLERANCE := deg_to_rad(30.0)
const MIN_STAGE_S := 1.0
const MAX_WAIT_S := 3600.0  # next_change() never returns more (a group that never changes)

var id := ""
var position := Vector3.ZERO  # junction centre, in the frame the controller was given in
var groups := {}  # group id -> {kind, heading}
var programs := {}  # program id -> {cycle_s, offset_s, spans: {group: [Vector2]}} or {flashing: {group: true}}
var schedule: Array = []  # [{from_s, program}] sorted by from_s; empty = always "day"
var offset_s := 0.0


## Controller from the JSON of objects.bin (already checked by PlacedObjects); `prefix` makes the
## id unique across tiles.
static func from_json(c: Dictionary, prefix := "") -> SignalController:
	var s := SignalController.new()
	s.id = prefix + str(c.id)
	s.position = Vector3(float(c.position[0]), float(c.position[1]), float(c.position[2]))
	for g: String in c.groups:
		s.groups[g] = {"kind": str(c.groups[g].kind), "heading": float(c.groups[g].heading)}
	# Junctions without an offset are spread over the cycle by their id, so they don't all switch together.
	s.offset_s = float(c.get("offset_s", posmod(hash(s.id), 60)))
	for p: Variant in c.get("programs", []):
		if p is Dictionary:
			s._add_program(p)
	if not s.programs.has("day"):
		s._add_program(s.derive_program())
	for e: Variant in c.get("schedule", []):
		if e is Dictionary and s.programs.has(str(e.get("program", ""))):
			var secs := _clock_seconds(str(e.get("from", "")))
			if secs >= 0.0:
				s.schedule.append({"from_s": secs, "program": str(e.program)})
	s.schedule.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.from_s < b.from_s)
	return s


## "HH:MM" -> seconds of the day, -1 if malformed.
static func _clock_seconds(text: String) -> float:
	var parts := text.split(":")
	if parts.size() != 2 or not parts[0].is_valid_int() or not parts[1].is_valid_int():
		return -1.0
	var h := parts[0].to_int()
	var m := parts[1].to_int()
	return h * 3600.0 + m * 60.0 if h >= 0 and h < 24 and m >= 0 and m < 60 else -1.0


func _add_program(p: Dictionary) -> void:
	var pid := str(p.get("id", "day"))
	if p.get("flashing_amber") is Array:
		var flashing := {}
		for g: Variant in p.flashing_amber:
			flashing[str(g)] = true
		programs[pid] = {"flashing": flashing}
		return
	var stages: Array = []
	var t := 0.0
	for ph: Variant in p.get("phases", []):
		if not ph is Dictionary:
			continue
		var d := maxf(float(ph.get("duration_s", 0.0)) if PlacedObjects._finite(ph.get("duration_s")) else 0.0, MIN_STAGE_S)
		var green := {}
		for g: Variant in ph.get("green", []):
			if groups.has(str(g)):
				green[str(g)] = true
		stages.append({"green": green, "start": t, "end": t + d})
		t += d
	if stages.is_empty():
		return
	var off: Variant = p.get("offset_s")
	programs[pid] = {"cycle_s": t, "offset_s": float(off) if PlacedObjects._finite(off) else -1.0,
		"spans": _green_spans(stages, t)}


## Group id -> its green spans [Vector2(start, end)] within the cycle; consecutive stages that
## list a group merge into one span, and a span reaching the cycle end joins the one at 0.
static func _green_spans(stages: Array, cycle: float) -> Dictionary:
	var spans := {}
	for s: Dictionary in stages:
		for g: String in s.green:
			var list: Array = spans.get_or_add(g, [])
			if not list.is_empty() and is_equal_approx(list[-1].y, s.start):
				list[-1].y = s.end
			else:
				list.append(Vector2(s.start, s.end))
	for g: String in spans:
		var list: Array = spans[g]
		if list.size() > 1 and list[0].x <= 0.0 and is_equal_approx(list[-1].y, cycle):
			list[0] = Vector2(list[-1].x - cycle, list[0].y)  # wraps: starts before 0
			list.remove_at(list.size() - 1)
	return spans


## The default program: one stage per axis of the vehicle arms (groups whose headings differ by
## less than 30° modulo 180° share a stage), pedestrians green while the traffic on the arm
## they cross stands, plus a pedestrian stage for crossings that would never get green
## (a crossing on a straight road). Stages are separated by an all-red intergreen.
func derive_program() -> Dictionary:
	var ids: Array = groups.keys()
	ids.sort()
	var axes: Array = []  # [axis angle, [group ids]]
	for g: String in ids:
		if groups[g].kind != "vehicle":
			continue
		var a := fposmod(float(groups[g].heading), PI)
		var found := false
		for axis: Array in axes:
			if _axis_diff(axis[0], a) < AXIS_TOLERANCE:
				axis[1].append(g)
				found = true
				break
		if not found:
			axes.append([a, [g]])
	var phases: Array = []
	var served := {}
	for axis: Array in axes:
		var green: Array = axis[1].duplicate()
		for g: String in ids:
			if groups[g].kind == "pedestrian" and _axis_diff(axis[0], fposmod(float(groups[g].heading), PI)) >= AXIS_TOLERANCE:
				green.append(g)
				served[g] = true
		phases.append({"green": green, "duration_s": STAGE_GREEN_S})
		phases.append({"green": [], "duration_s": INTERGREEN_S})
	var waiting: Array = []
	for g: String in ids:
		if groups[g].kind == "pedestrian" and not served.has(g):
			waiting.append(g)
	if not waiting.is_empty():
		phases.append({"green": waiting, "duration_s": PEDESTRIAN_GREEN_S})
		phases.append({"green": [], "duration_s": INTERGREEN_S})
	return {"id": "day", "phases": phases}


static func _axis_diff(a: float, b: float) -> float:
	var d := absf(a - b)
	return minf(d, PI - d)


## The program running at local time `day_s` (seconds since local midnight).
func program_at(day_s: float) -> String:
	var current := "day"
	if schedule.is_empty():
		return current
	current = schedule[-1].program  # before the first entry of the day: the last one of yesterday
	for e: Dictionary in schedule:
		if e.from_s <= day_s:
			current = e.program
	return current


## State of group `group` at local time `day_s` (DARK for an unknown group).
func state(group: String, day_s: float) -> State:
	if not groups.has(group):
		return State.DARK
	var p: Dictionary = programs.get(program_at(day_s), programs.get("day", {}))
	if p.has("flashing"):
		return State.AMBER_FLASH if p.flashing.has(group) else State.DARK
	if p.is_empty():
		return State.DARK
	var cycle: float = p.cycle_s
	var t := fposmod(day_s + (p.offset_s if p.offset_s >= 0.0 else offset_s), cycle)
	var spans: Array = p.spans.get(group, [])
	if spans.is_empty():
		return State.RED
	if spans.size() == 1 and spans[0].x <= 0.0 and spans[0].y >= cycle:
		return State.GREEN  # green all the time
	var since := INF  # s since the last green ended
	var until := INF  # s until the next green starts
	for span: Vector2 in spans:
		# A span may wrap the end of the cycle: look at it one cycle earlier and later too.
		for shift in [-cycle, 0.0, cycle]:
			var a: float = span.x + shift
			var b: float = span.y + shift
			if t >= a and t < b:
				return State.GREEN_FLASH if b - t <= GREEN_FLASH_S else State.GREEN
			if t >= b:
				since = minf(since, t - b)
			if a > t:
				until = minf(until, a - t)
	if groups[group].kind != "vehicle":
		return State.RED
	if since < AMBER_S:
		return State.AMBER
	if until <= RED_AMBER_S:
		return State.RED_AMBER
	return State.RED


## Seconds from `day_s` until the state of `group` (or its flashing lamps) can change next: callers
## need not ask again before then. At least 0.01 s.
func next_change(group: String, day_s: float) -> float:
	var best := _until_schedule_change(day_s)
	var p: Dictionary = programs.get(program_at(day_s), programs.get("day", {}))
	if not groups.has(group) or p.is_empty():
		return clampf(best, 0.01, MAX_WAIT_S)
	var to_blink := 0.5 - fposmod(day_s, 0.5)
	if p.has("flashing"):
		return clampf(minf(best, to_blink) if p.flashing.has(group) else best, 0.01, MAX_WAIT_S)
	var cycle: float = p.cycle_s
	var t := fposmod(day_s + (p.offset_s if p.offset_s >= 0.0 else offset_s), cycle)
	var spans: Array = p.spans.get(group, [])
	if spans.size() == 1 and spans[0].x <= 0.0 and spans[0].y >= cycle:
		spans = []  # green all the time: nothing changes within the program
	for span: Vector2 in spans:
		for shift in [-cycle, 0.0, cycle]:
			for e: float in [span.x - RED_AMBER_S, span.x, span.y - GREEN_FLASH_S, span.y, span.y + AMBER_S]:
				var d: float = e + shift - t
				if d > 0.0:
					best = minf(best, d)
	if state(group, day_s) == State.GREEN_FLASH:
		best = minf(best, to_blink)
	return clampf(best, 0.01, MAX_WAIT_S)


func _until_schedule_change(day_s: float) -> float:
	if schedule.is_empty():
		return INF
	for e: Dictionary in schedule:
		if e.from_s > day_s:
			return e.from_s - day_s
	return schedule[0].from_s + 86400.0 - day_s


## Lamps lit for `state` at time `day_s` as (red, amber, green), each 0 or 1 (flashing included).
static func lamps(s: State, day_s: float) -> Vector3:
	var blink := 1.0 if fposmod(day_s, 1.0) < 0.5 else 0.0
	match s:
		State.RED:
			return Vector3(1, 0, 0)
		State.RED_AMBER:
			return Vector3(1, 1, 0)
		State.GREEN:
			return Vector3(0, 0, 1)
		State.GREEN_FLASH:
			return Vector3(0, 0, blink)
		State.AMBER:
			return Vector3(0, 1, 0)
		State.AMBER_FLASH:
			return Vector3(0, blink, 0)
	return Vector3.ZERO


## Whether traffic of a group in state `s` may enter the junction (for AI traffic).
static func may_go(s: State) -> bool:
	return s == State.GREEN or s == State.GREEN_FLASH or s == State.AMBER_FLASH or s == State.DARK
