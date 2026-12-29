class_name StopService
extends RefCounted
## The state of every stop of the run (ADR 0020 §1): ahead → approach → in_zone → served | missed.
## A stop nobody needed is `passed` (no penalty), and so is the start if the bus leaves it unserved; one the map data lacks is `unavailable`. Stops are
## indices of the catalogue variant. Pure logic: Service feeds it the bus and binds the stops.

signal next_changed(i: int)  ## stop to head for; count() once the last one is behind the bus
signal served(i: int)
signal missed(i: int)  ## someone wanted this stop and it was not served
signal departed(i: int)  ## the bus left a served stop

enum State { AHEAD, APPROACH, IN_ZONE, SERVED, MISSED, PASSED, UNAVAILABLE }

const APPROACH_M := 150.0
const STANDSTILL := 0.3  # m/s
const DEPARTED := 0.8  # m/s
const MAX_LATERAL := 1.2  # m from the lane centre
const START_REACH := 25.0  # m along the route between the start stop and the bus placed for it
const START_LATERAL := 0.5  # m the bus may stand further beside the lane than where it was placed
const MISS_MARGIN := 10.0  # m beyond the zone before a stop is given up (the bus may still roll or back up)

var zone := Vector2(-8.0, 3.0)  # m the front door may stand before / past the stop point
var pole_margin := 3.0  # m it may stand before / past the pole
var stop_m := PackedFloat32Array()  # along the route (RouteTrack.project_stops), NAN = not bound
var pole_m := PackedFloat32Array()  # where the stop's pole stands along the route, NAN = no pole
var sides: Array[String] = []  # platform side per stop
var states: Array[int] = []
var next := 0
var at_stop := -1  # served and not left yet
var last_served := -1
var start_stop := 0  # where the bus was placed: the first stop the map data has
var start_zone_end := 0.0  # m past its stop point its zone reaches at least (see StoreStart)
var placed := Vector2(NAN, 0.0)  # where the game put the front door: m along the route, m beside the lane; NAN: nowhere
var demanded := Callable()  # (i) -> bool: someone wants to get on or off
var data_issues := {}  # stop index -> text: served although the data looks wrong
var _front := NAN
var _lateral := INF


func _init(stops: int) -> void:
	stop_m.resize(stops)
	stop_m.fill(NAN)
	pole_m.resize(stops)
	pole_m.fill(NAN)
	for i in stops:
		sides.append("right")
		states.append(State.AHEAD)


## The first stop the run has not dealt with; everything from here on may still get another place.
func first_open() -> int:
	for i in range(count() - 1, -1, -1):
		if states[i] in [State.SERVED, State.MISSED, State.PASSED]:
			return i + 1
	return 0


func count() -> int:
	return states.size()


func finished() -> bool:
	return next >= count()


## New distances after the route grew. `complete`: the route reaches its end, so stops that still
## have no place are missing in the data; before that only the ones before a bound stop are
## (RouteTrack binds nothing after a stop whose tile is still to come).
func bind(m: PackedFloat32Array, complete: bool) -> void:
	stop_m = m
	var last_bound := -1
	for i in m.size():
		if not is_nan(m[i]):
			last_bound = i
	for i in m.size():
		var gap := is_nan(m[i]) and (i < last_bound or complete)
		if gap and i >= next and i != at_stop:
			states[i] = State.UNAVAILABLE
		elif not is_nan(m[i]) and states[i] == State.UNAVAILABLE and i >= first_open():
			if i >= next:
				states[i] = State.AHEAD
			elif at_stop < 0 and not m[i] < _front:  # skipped too soon: the route now leads there
				states[i] = State.AHEAD
				next = i
				next_changed.emit(i)
	_skip_unavailable()


## One step: the front door at `front_m` along the route, `lateral` m beside the lane centre.
## `open_sides`: sides of the doors open now, one entry per door; `bus_sides`: of all doors.
func update(front_m: float, lateral: float, speed: float, open_sides: Array, bus_sides: Array) -> void:
	_front = front_m
	_lateral = lateral
	if at_stop >= 0:
		if absf(speed) > DEPARTED and open_sides.is_empty():
			_leave()
		return
	while not finished() and not is_nan(stop_m[next]) and front_m > _given_up_at(next):
		_give_up(next)
	if finished() or is_nan(stop_m[next]):
		return
	var i := next
	if not in_zone(i):
		states[i] = State.APPROACH if stop_m[i] - front_m < APPROACH_M else State.AHEAD
		return
	states[i] = State.IN_ZONE
	if absf(speed) >= STANDSTILL or open_sides.is_empty():
		return
	if not sides[i] in open_sides:
		if sides[i] in bus_sides:
			return  # the wrong side
		data_issues[i] = "platform on the %s, the bus has no door there" % sides[i]
	states[i] = State.SERVED
	at_stop = i
	last_served = i
	served.emit(i)


## The stretch of the route (from, to in m) where the front door serves stop `i`: around the stop
## point, widened to cover the pole, which is what the driver sees. It ends halfway to a neighbour's.
func zone_of(i: int) -> Vector2:
	var z := _wide_zone(i)
	var before := _neighbour(i, -1)
	if before >= 0 and _wide_zone(before).y > z.x:
		z.x = maxf(z.x, (_marks(before).y + _marks(i).x) * 0.5 + 0.01)
	var after := _neighbour(i, 1)
	if after >= 0 and _wide_zone(after).x < z.y:
		z.y = minf(z.y, (_marks(i).y + _marks(after).x) * 0.5 - 0.01)
	return z


func _wide_zone(i: int) -> Vector2:
	var z := Vector2(stop_m[i] + zone.x, stop_m[i] + (maxf(zone.y, start_zone_end) if i == start_stop else zone.y))
	if _placed_at(i):  # the game chose this place: it is the stop's, whatever the map data looks like
		z = Vector2(minf(z.x, placed.x - 1.0), maxf(z.y, placed.x + 1.0))
	if is_nan(pole_m[i]):
		return z
	return Vector2(minf(z.x, pole_m[i] - pole_margin), maxf(z.y, pole_m[i] + pole_margin))


## Whether the game placed the bus for stop `i`.
func _placed_at(i: int) -> bool:
	return i == start_stop and absf(placed.x - stop_m[i]) < START_REACH


## Stop point and pole of stop `i` in route order (the same twice without a pole).
func _marks(i: int) -> Vector2:
	var p := stop_m[i] if is_nan(pole_m[i]) else pole_m[i]
	return Vector2(minf(stop_m[i], p), maxf(stop_m[i], p))


## The nearest stop with a place before (−1) or after (+1) stop `i`, -1 if none.
func _neighbour(i: int, step: int) -> int:
	var k := i + step
	while k >= 0 and k < count() and is_nan(stop_m[k]):
		k += step
	return k if k >= 0 and k < count() else -1


## Whether the front door stands in the zone of stop `i` (at the last update()).
func in_zone(i: int) -> bool:
	if i < 0 or i >= count() or is_nan(stop_m[i]):
		return false
	if absf(_lateral) > (maxf(MAX_LATERAL, absf(placed.y) + START_LATERAL) if _placed_at(i) else MAX_LATERAL):
		return false
	var z := zone_of(i)
	return _front >= z.x and _front <= z.y


## Whether the bus still stands where the run starts and its doors were not open yet.
func at_start() -> bool:
	return at_stop < 0 and next == start_stop and in_zone(next)


## Whether doors may open here: in the zone of the next stop or of the one just served.
func in_any_zone() -> bool:
	return in_zone(next) or in_zone(last_served) or at_stop >= 0


## Metres from the front door to the pole of the next stop, else to its stop point (NAN if unknown,
## negative once past it).
func distance_to_next() -> float:
	if finished():
		return NAN
	return (stop_m[next] if is_nan(pole_m[next]) else pole_m[next]) - _front


func is_last(i: int) -> bool:
	for k in range(i + 1, count()):
		if states[k] != State.UNAVAILABLE:
			return false
	return true


## The run ends at the stop just served: everyone is through at the last one.
func end_run() -> void:
	at_stop = -1
	next = count()
	next_changed.emit(next)


func _given_up_at(i: int) -> float:
	var end := zone_of(i).y + MISS_MARGIN
	var after := _neighbour(i, 1)
	return end if after < 0 else minf(end, zone_of(after).x)


func _leave() -> void:
	var i := at_stop
	at_stop = -1
	departed.emit(i)
	_advance()


func _give_up(i: int) -> void:
	var wanted: bool = demanded.is_valid() and demanded.call(i) and not _placed_at(i)
	states[i] = State.MISSED if wanted else State.PASSED
	if wanted:
		missed.emit(i)
	_advance()


func _advance() -> void:
	next += 1
	while not finished() and states[next] == State.UNAVAILABLE:
		next += 1
	next_changed.emit(next)


func _skip_unavailable() -> void:
	if at_stop < 0 and not finished() and states[next] == State.UNAVAILABLE:
		_advance()
