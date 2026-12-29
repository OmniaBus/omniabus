class_name RouteGuide
extends RefCounted
## The manoeuvres along the route (RouteTrack), found in its geometry: places where the direction
## changes within a few metres, as at a junction. Bends of the road itself (radius above ~25 m) and
## the kinks of a coarse polyline are none. Pure logic; angles in radians, right positive.

enum Kind { STRAIGHT, TURN, ROUNDABOUT, OFF_ROUTE, WRONG_WAY }

const GAP := 4.0  # m before and after a place left out of the comparison: the corner itself
const CHORD := 10.0  # m over which the direction before and after is taken
const WIDE_GAP := 12.0  # m: the whole turn, also of a wide corner
const TURN := deg_to_rad(40.0)
const ENTRY := deg_to_rad(25.0)  # the way into and out of a roundabout may bend less than a turn
const KINK := deg_to_rad(3.0)  # route points with less are straight on
const SAME := 20.0  # m between places of one turn
const RING := 60.0  # m between the parts of a roundabout
const CORNER := deg_to_rad(65.0)  # more within 2 m is a street corner, not a piece of a ring
const STRAIGHT_ON := deg_to_rad(30.0)
const TURN_STEP := 2.0  # m the CHORD moves on while a turn is added up
const REVERSAL := deg_to_rad(150.0)  # more within one TURN_STEP: turned around on the spot
const REDO := 60.0  # m before the old end of a growing route are looked at again

## [{m, angle, kind}] in route order; m = the middle of the corner.
var turns: Array[Dictionary] = []
var _bends: Array[Dictionary] = []  # turns, and the smaller bends a roundabout may consist of
var _done := 0.0


## Reads the route; one that has only grown is read from its old end on.
func update(track: RouteTrack) -> void:
	if track.length < _done:
		_done = 0.0
	var from := _done - REDO
	while not _bends.is_empty() and _bends[-1].to + SAME >= from:
		from = minf(from, _bends.pop_back().from)
	_done = track.length
	var ahead := {}  # the place being looked at: the sharpest one of its turn so far
	for m in track.kinks(from, KINK):
		if m < maxf(from, 2.0) or m > track.length - 2.0:
			continue
		var a := _angle(track, m, GAP)
		if absf(a) < ENTRY:
			continue
		if not ahead.is_empty() and m - ahead.last < SAME and signf(a) == signf(ahead.angle):
			ahead.last = m
			ahead.to = m
			if absf(a) > absf(ahead.angle):
				ahead.angle = a
				ahead.m = m
		else:
			_add(track, ahead)
			ahead = {"m": m, "angle": a, "last": m, "from": m, "to": m}
	_add(track, ahead)
	_find_turns(track)


func _add(track: RouteTrack, bend: Dictionary) -> void:
	if bend.is_empty():
		return
	bend.sharp = absf(bend.angle)
	var whole := _angle(track, bend.m, WIDE_GAP)
	if signf(whole) == signf(bend.angle) and absf(whole) > bend.sharp:
		bend.angle = whole
	_bends.append(bend)


## Right, left around the ring, right again (right-hand traffic) is one manoeuvre: the roundabout.
func _find_turns(track: RouteTrack) -> void:
	turns = []
	var i := 0
	while i < _bends.size():
		var b := _bends[i]
		if i + 2 < _bends.size():
			var ring := _bends[i + 1]
			var out := _bends[i + 2]
			if b.angle > 0.0 and ring.angle < 0.0 and out.angle > 0.0 and ring.sharp >= TURN \
					and ring.from - b.to < RING and out.from - ring.to < RING and _is_arc(track, ring):
				var net := _between(track, b.from - GAP - CHORD, out.to + GAP)
				turns.append({"m": b.m, "angle": net if absf(net) > STRAIGHT_ON else 0.0, "kind": Kind.ROUNDABOUT, "end": out.m})
				i += 3
				continue
		if b.sharp >= TURN:
			turns.append({"m": b.m, "angle": b.angle, "kind": Kind.TURN, "end": b.m})
		i += 1


## Whether the bend is spread over an arc; a left turn at a corner is a turn of its own.
static func _is_arc(track: RouteTrack, bend: Dictionary) -> bool:
	for m in track.kinks(bend.from - 1.0, KINK):
		if m > bend.to + 1.0:
			break
		var into: Vector3 = track.at(m - 1.0).forward
		if into.angle_to(track.at(m + 1.0).forward) > CORNER:
			return false
	return true


## The first manoeuvre the bus has not finished at `m` and that starts before `until`; {} if none.
func next(m: float, until := INF) -> Dictionary:
	for t in turns:
		if t.end > m:
			return t if t.m < until else {}
	return {}


## Change of direction at `m`: of the pieces that end and start `gap` metres from it.
static func _angle(track: RouteTrack, m: float, gap: float) -> float:
	return _between(track, m - gap - CHORD, m + gap)


## The turn from the direction of the CHORD at `a` to that of the CHORD at `b`. A large one is added up on the
## way: a loop keeps its side, also beyond 180°. Turning around on the spot is to the left (right-hand traffic).
static func _between(track: RouteTrack, a: float, b: float) -> float:
	var into := _chord(track, a)
	var direct := into.angle_to(_chord(track, b))  # x east, y south: right is positive
	if absf(direct) < PI / 2.0:
		return direct
	var steps := ceili((b - a) / TURN_STEP)
	var sum := 0.0
	for i in range(1, steps + 1):
		var from := _chord(track, lerpf(a, b, float(i) / steps))
		var turn := into.angle_to(from)
		sum += turn - TAU if turn > REVERSAL else turn
		into = from
	return sum


## Near an end of the route the chord gets shorter, but not nothing.
static func _chord(track: RouteTrack, m: float) -> Vector2:
	var a := clampf(m, 0.0, track.length - 1.0)
	var b := clampf(m + CHORD, a + 1.0, track.length)
	var d: Vector3 = track.at(b).position - track.at(a).position
	return Vector2(d.x, d.z)
