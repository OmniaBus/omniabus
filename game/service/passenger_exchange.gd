class_name PassengerExchange
extends RefCounted
## Boarding and alighting at one served stop, and all of its timing (ADR 0020, WP-S2): a batch per
## open door, first the people getting off, then the ones getting on, one at a time. The visuals
## only animate within the announced durations and never report back.
##
## A batch starts with `alighting` and `boarding` for its door in the same step. `duration_s` counts
## from that moment: passenger k of n is through the door at duration_s − (n − k) × seconds per
## passenger. The boarding time includes the walk to the door and waiting for those getting off.
## When a door closes, or another one opens later, whoever is not through yet is shared out anew: a
## new signal for a door replaces the batch announced for it before.

signal boarding(i: int, door: int, n: int, duration_s: float)
signal alighting(i: int, door: int, n: int, duration_s: float)
signal waiting_changed(i: int, n: int)
signal done(i: int)

const WALK_SPEED := 1.3  # m/s
const SETTLE := 0.3  # s after the first door is open: the others get their share too

var stop := -1  # -1 = no exchange running
var boarded := 0
var alighted := 0
var finished := false
var alight_s := 1.5  # per passenger (BoardingRules)
var board_s := 1.5
var _flow: PassengerFlow
var _batches := {}  # door -> {t, off, off_s, off_at, on, on_s, on_at}: people still to go, s per person, time of the next
var _settle := 0.0
var _known := {}  # doors that got their share
var _walked := 0.0  # s since the first door opened: people are on their way


func _init(flow: PassengerFlow) -> void:
	_flow = flow


func begin(i: int) -> void:
	stop = i
	boarded = 0
	alighted = 0
	finished = false
	_batches.clear()
	_known.clear()
	_walked = 0.0
	_settle = SETTLE


## `doors`: {door index: {walk: metres from the waiting area, boards: bool}} of the usable open doors.
func update(dt: float, doors: Dictionary) -> void:
	if stop < 0:
		return
	for door: int in _batches.keys():
		if doors.has(door):
			_step(door, dt)
	if doors.is_empty():
		_settle = SETTLE
		_walked = 0.0
		_known.clear()
		_batches.clear()
		return
	_walked += dt
	# One more door or one less: share out anew.
	if not _known.is_empty() and not (_known.size() == doors.size() and _known.has_all(doors.keys())):
		_batches.clear()
		_known.clear()
		_settle = SETTLE
	_settle -= dt
	if _settle > 0.0:
		return
	_plan(doors)
	if _batches.is_empty() and not finished and _open_counts() == Vector2i.ZERO:
		finished = true
		done.emit(stop)


## The bus leaves: ends the exchange, whoever is left stays where they are.
func end() -> void:
	if stop >= 0 and not finished:
		finished = true
		done.emit(stop)
	stop = -1
	_batches.clear()


## People not in a batch yet: (getting off, getting on).
func _open_counts() -> Vector2i:
	var off := 0
	var on := 0
	for b: Dictionary in _batches.values():
		off += b.off
		on += b.on
	var free := _flow.capacity - _flow.total + _flow.alighting(stop)
	return Vector2i(_flow.alighting(stop) - off, mini(_flow.waiting(stop), free) - on)


func _plan(doors: Dictionary) -> void:
	_known = doors.duplicate()
	var idle: Array = doors.keys().filter(func(d: int) -> bool: return not _batches.has(d))
	idle.sort()
	var entries: Array = idle.filter(func(d: int) -> bool: return doors[d].boards)
	var open := _open_counts()
	var seats := _flow.capacity - _flow.total
	for b: Dictionary in _batches.values():
		seats -= b.on
	for k in idle.size():
		var door: int = idle[k]
		var off := _share(open.x, k, idle.size())
		var e := entries.find(door)
		var on := _share(open.y, e, entries.size()) if e >= 0 else 0
		if on > maxi(seats, 0) + off:  # full: the seats others are still leaving are not free yet
			on = maxi(seats, 0) + off if off > 0 else 0
		seats -= maxi(on - off, 0)
		if off + on == 0:
			continue
		var on_from := maxf(off * alight_s, float(doors[door].walk) / WALK_SPEED - _walked)
		_batches[door] = {"t": 0.0, "off": off, "off_s": alight_s, "off_at": alight_s,
			"on": on, "on_s": board_s, "on_at": on_from + board_s}
		if off > 0:
			alighting.emit(stop, door, off, off * alight_s)
		if on > 0:
			boarding.emit(stop, door, on, on_from + on * board_s)


func _step(door: int, dt: float) -> void:
	var b: Dictionary = _batches[door]
	b.t += dt
	while b.off > 0 and b.t >= b.off_at:
		b.off -= 1
		b.off_at += b.off_s
		if _flow.alight(stop):
			alighted += 1
	while b.on > 0 and b.t >= b.on_at:
		b.on -= 1
		b.on_at += b.on_s
		if _flow.board(stop):
			boarded += 1
			waiting_changed.emit(stop, _flow.waiting(stop))
	if b.off == 0 and b.on == 0:
		_batches.erase(door)


## Part `k` of `n` people split over `parts` doors; the first doors take the remainder.
static func _share(n: int, k: int, parts: int) -> int:
	return maxi(n, 0) / parts + (1 if k < maxi(n, 0) % parts else 0)
