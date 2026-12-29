class_name PassengerService
extends Node
## The passenger service of one run (ADR 0020 §1): binds the catalogue variant's stops to the loaded
## tiles, follows the bus, lets people on and off, keeps the timetable and writes the report. Node
## `Service` under TileWorld (group "service"), only for line starts. All rules live in the pure
## classes next to this file; stops are indices of the variant's stop list, doors indices of the
## package's door list.
##
## The visuals and the HUD listen to the signals. Durations count from the signal (see
## PassengerExchange); nothing that listens may influence the timing.

signal next_stop_changed(i: int)  ## the stop to head for, stop_count() at the end of a complete run
signal waiting_changed(i: int, n: int)
signal stop_served(i: int, dev_s: float)  ## doors open at the stop; deviation now (NAN: no timetable)
signal stop_missed(i: int)
signal boarding(i: int, door: int, n: int, duration_s: float)
signal alighting(i: int, door: int, n: int, duration_s: float)
signal exchange_done(i: int)
signal run_finished(report: RunReport)

const STEP := 1.0 / 30.0  # s: the service needs no physics rate (~0.16 ms per step)
const OPEN := 0.9  # door position people can walk through
const OPENING := 0.05  # door position that counts as opened
const DEFAULT_DOORS := [{"name": "front", "side": "right", "z": -5.2}]  # a bus without a package
const FALLBACK_SIDE := 3.0  # m beside the lane: waiting area without platform or pole
const AREA_REACH := 25.0  # m along the route: a pole or platform further from the stop point is not its place
const AREA_WIDTH := 15.0  # m beside the lane, likewise
const HOLD_SETTLE := 2.0  # s without comfort events after TileWorld's ground guard held the bus: put back, its wheels still spin
const OFF_ROUTE := Vector2(12.0, 20.0)  # m beside the lane: back on the route below x, off it above y
const BEYOND_STOP := 100.0  # m past the next stop a turn is already shown: nobody may want the stop
const WRONG_WAY := -0.5  # cosine between the bus and the route
const DOOR_RETRY := 3.0  # s: Einfach asks for the doors again
const DOOR_TRIES := 2  # requests before the driver is told to use the key (doors take a while to close)

var next_stop: int:
	get:
		return stops.next if stops else 0
var at_stop: int:
	get:
		return stops.at_stop if stops else -1
var finished := false
var report: RunReport
var stops: StopService
var flow: PassengerFlow
var timetable: Timetable
var track := RouteTrack.new()
var guide := RouteGuide.new()
var comfort := ComfortMeter.new()
## Metres of the front door along the route, NAN before the first step.
var route_m := NAN
## Einfach: "open" / "close" while the bus ignores the game's door request and the driver has to
## press the key, else "".
var door_hint := ""
## Seconds of this run's clock: local game time at the start, then driving time only. The player can
## move the game clock (F6–F8) without being late; display_time() converts back.
var now := NAN

var _world: Node3D
var _bus: Node3D
var _doors: Array = []
var _bus_sides: Array = []
var _door_rank: Array[int] = []  # per door: 0 = the front-most
var _front_z := -5.2
var _half_width := 1.275
var _variant := {}
var _stop_table: Array = []
var _areas := {}  # stop index -> {position, heading}
var _boarding := {}  # stop index -> BoardingRules rule of its region
var _bound := PackedFloat32Array()
var _missing := []  # tiles that could not be had at the last binding
var _start_m := NAN  # route metres of the stop the bus was placed at
var _to_place := false  # the bus stands where the game put it, StopService does not know the place yet
var _in_zone := false
var _bound_to := []  # [route points, end] the stops were last placed on
var _joined := []  # tiles that were there at the last check
var _exchange: PassengerExchange
var _request := StopRequest.new()
var _rng := RandomNumberGenerator.new()
var _rules := {}
var _was_open := false
var _door_wait := 0.0
var _door_want := ""  # what Einfach asks the bus for: "open", "close", "" = nothing
var _door_tries := 0
var _last_deviation := NAN
var _clock_offset := 0.0
var _pending := 0.0  # s since the last step
var _held := false  # by TileWorld's ground guard: the whole run waits, its clock too
var _route_grew := false
var _beside := 0.0  # m from the lane centre
var _off_route := false


## Prepares the run; call before the node enters the tree. `world`: TileWorld with a resolved line
## start, `start`: what StoreStart.pose_at_stop() returned: the first stop in the map data stays where
## the bus was placed for it.
func setup(world: Node3D, bus: Node3D, start := {}) -> void:
	name = "Service"
	_world = world
	_bus = bus
	_variant = world.store_start.variant
	_stop_table = world.store_start.stops
	_read_doors()
	var n: int = _variant.stops.size()
	stops = StopService.new(n)
	stops.start_zone_end = start.get("zone_end", 0.0)
	_start_m = start.get("stop_m", NAN)
	_to_place = not start.is_empty()
	stops.next_changed.connect(_on_next)
	stops.served.connect(_on_served)
	stops.missed.connect(_on_missed)
	stops.departed.connect(_on_departed)
	_bound.resize(n)
	_bound.fill(NAN)
	report = RunReport.new()
	report.line = str(world.store_start.line)
	report.ref = str(world.store_start.ref)
	report.towards = str(world.store_start.towards)
	report.level = str(Game.settings.service_realism)
	_apply_level()


func _ready() -> void:
	add_to_group("service")
	Game.settings_changed.connect(_apply_level)
	# In a step of its own: the frame in which a tile joins has enough to do.
	_world.route_changed.connect(func() -> void: _route_grew = true)
	_bind_stops()


func bus() -> Node3D:
	return _bus


## Einfach: the game asks the bus for the doors.
func auto_doors() -> bool:
	return _rules.get("auto_doors", false)


func stop_count() -> int:
	return stops.count()


func stop_name(i: int) -> String:
	return str(_stop_table[_variant.stops[i]].name) if i >= 0 and i < stop_count() else ""


## People waiting at stop `i` / on board / on board who get off at stop `i`.
func waiting(i: int) -> int:
	return flow.waiting(i) if flow else 0


func aboard() -> int:
	return flow.total if flow else 0


func alighting_at(i: int) -> int:
	return flow.alighting(i) if flow else 0


## Where people wait at stop `i`: {position, heading (rad about +Y, facing the road)} in the scene
## frame; {} while its tile is not loaded.
func waiting_area(i: int) -> Dictionary:
	return _areas.get(i, {})


## Whether the exchange at the current stop is over (people may still want to get off when it turns
## out only now that the line ends here).
func exchange_finished() -> bool:
	return _exchange != null and _exchange.finished and (at_stop < 0 or flow.alighting(at_stop) == 0)


## Scheduled time of stop `i` as the game clock shows it (local seconds, NAN: no timetable).
func scheduled(i: int) -> float:
	return display_time(timetable.scheduled(i)) if timetable else NAN


## Seconds late (+) or early (−): at a stop against its departure, on the way as at the last
## departure, or worse once the next stop's time has passed. NAN without a timetable.
func deviation() -> float:
	if timetable == null or not timetable.available() or finished:
		return NAN
	if at_stop >= 0:
		return timetable.deviation(at_stop, now)
	if is_nan(_last_deviation):
		return maxf(timetable.deviation(next_stop, now), 0.0)
	return maxf(_last_deviation, timetable.deviation(next_stop, now))


## A time of this run as the game clock shows it.
func display_time(t: float) -> float:
	return t + _clock_offset


## What the driver has to do next to stay on the route up to the next stop and just past it: {kind (RouteGuide.Kind), angle
## (rad, right positive; where the arrow points), distance (m, NAN: none to show)}, {} before and after the run.
func guidance() -> Dictionary:
	if finished or is_nan(route_m) or track.is_empty():
		return {}
	var here := track.at(route_m)
	var ahead := _world.global_basis.inverse() * -_bus.global_basis.z
	var heading := Vector2(ahead.x, ahead.z)
	if _off_route:
		var front := _world.to_local(_bus.global_transform * Vector3(0.0, 0.0, _front_z))
		var back: Vector3 = here.position - front
		return {"kind": RouteGuide.Kind.OFF_ROUTE, "angle": heading.angle_to(Vector2(back.x, back.z)), "distance": _beside}
	if heading.normalized().dot(Vector2(here.forward.x, here.forward.z)) < WRONG_WAY:
		return {"kind": RouteGuide.Kind.WRONG_WAY, "angle": -PI, "distance": NAN}
	var turn := guide.next(route_m, _next_stop_m() + BEYOND_STOP)
	if turn.is_empty():
		return {"kind": RouteGuide.Kind.STRAIGHT, "angle": 0.0, "distance": NAN}
	return {"kind": turn.kind, "angle": turn.angle, "distance": maxf(turn.m - route_m, 0.0)}


## Where the stop lies the bus drives to from here (at a stop: the one after it), INF if unknown.
func _next_stop_m() -> float:
	for i in range(at_stop + 1 if at_stop >= 0 else next_stop, stop_count()):
		if not is_nan(_bound[i]):
			return maxf(_bound[i], stops.pole_m[i]) if not is_nan(stops.pole_m[i]) else _bound[i]
	return INF


## Ends the run early (the player leaves); the report counts as incomplete.
func abort() -> void:
	_finish(false)


## The report as it stands now; run_finished delivers the final one.
func current_report() -> RunReport:
	if not finished and flow != null:
		if at_stop >= 0:
			_count_passengers(at_stop)
		for i in stop_count():
			report.stops[i].state = stops.states[i]
		if stops.states[stops.start_stop] == StopService.State.PASSED:  # people may have been left there
			report.stops[stops.start_stop].demanded = flow.demanded(stops.start_stop)
		report.clock_offset = _clock_offset
		report.comfort_events = comfort.events
	return report


# --- The run ------------------------------------------------------------------------------------

func _physics_process(delta: float) -> void:
	if _world.ground_hold_s > 0.0:  # map data is late, the bus is held: the driver cannot help it
		_held = true
		_pending = 0.0
		return
	if _held:
		_held = false
		comfort.interrupt(HOLD_SETTLE)
	_pending += delta
	if finished or _pending < STEP - 0.0001:
		return
	if _route_grew or _world.missing != _missing:
		_route_grew = false
		_bind_stops()
	_step(_pending)
	_pending = 0.0


func _step(delta: float) -> void:
	if is_nan(now):
		_begin()
	now += delta
	_follow_clock()
	var speed: float = _bus.get_speed() if _bus.has_method("get_speed") else 0.0
	var spin: Vector3 = _bus.angular_velocity if _bus is RigidBody3D else Vector3.ZERO
	comfort.update(delta, speed, spin.y)
	var front := _bus.global_transform * Vector3(0.0, 0.0, _front_z)
	var q := track.track(_world.to_local(front), _world.global_basis.inverse() * -_bus.global_basis.z)
	route_m = q.m
	_beside = q.distance
	_off_route = _beside > (OFF_ROUTE.x if _off_route else OFF_ROUTE.y)
	var open := _open_doors(OPEN)
	if q.distance <= RouteTrack.LOST:
		if _to_place:
			stops.placed = Vector2(q.m, q.lateral)
			_to_place = false
		stops.update(q.m, q.lateral, speed, open.map(func(d: int) -> String: return _doors[d].side), _bus_sides)
	if finished:
		return
	_announce_zone()
	_count_openings()
	_run_exchange(delta, open)
	if finished:
		return
	if at_stop < 0 and _request.update(delta, stops.distance_to_next(), speed) and _bus.has_method("request_stop"):
		_bus.request_stop()
	_auto_doors(delta, speed)


func _begin() -> void:
	now = _game_clock()
	timetable = Timetable.new(_variant.run_s, stop_count(), now)
	report.timetable = timetable.available()
	var ids: Array = Array(_variant.stops).map(func(k: int) -> int: return int(_stop_table[k].osm_id))
	var day := Time.get_date_string_from_unix_time(int(now))
	var hour := posmod(int(now), 86400) / 3600
	flow = PassengerFlow.new(int(_variant.relation), ids, _variant.stop_weight, day, hour)
	_rng.seed = hash("%d/%s/%d" % [int(_variant.relation), day, hour])
	stops.demanded = flow.demanded
	_exchange = PassengerExchange.new(flow)
	_exchange.boarding.connect(func(i: int, d: int, n: int, s: float) -> void: boarding.emit(i, d, n, s))
	_exchange.alighting.connect(func(i: int, d: int, n: int, s: float) -> void: alighting.emit(i, d, n, s))
	_exchange.waiting_changed.connect(func(i: int, n: int) -> void: waiting_changed.emit(i, n))
	_exchange.done.connect(func(i: int) -> void: exchange_done.emit(i))
	for i in stop_count():
		report.add_stop(stop_name(i), timetable.scheduled(i))
		waiting_changed.emit(i, flow.waiting(i))
	_announce()


## The game clock in local seconds (without one, e.g. in tests: 0).
func _game_clock() -> float:
	var clock := get_tree().get_first_node_in_group("game_clock")
	if clock == null:
		return 0.0
	return clock.unix_utc + 3600.0 * SunPosition.vienna_utc_offset(clock.unix_utc)


## Whole minutes the game clock was moved against the driving time.
func _follow_clock() -> void:
	if get_tree().get_first_node_in_group("game_clock") == null:
		return
	var off := _game_clock() - now
	if absf(off - _clock_offset) > 45.0:
		_clock_offset = roundf(off / 60.0) * 60.0


func _apply_level() -> void:
	if finished:
		return
	var level := str(Game.settings.service_realism)
	_rules = ServiceLevel.rules(level)
	stops.zone = _rules.zone
	stops.pole_margin = _rules.pole_margin
	comfort.limit_long = _rules.comfort_long
	comfort.limit_lat = _rules.comfort_lat
	# Changed on the way: the run counts for the easiest level it was driven on.
	if ServiceLevel.NAMES.find(level) < ServiceLevel.NAMES.find(report.level):
		report.level = level


func _on_next(i: int) -> void:
	for k in i:  # whoever did not get off where they wanted leaves at the next stop
		if flow and flow.alighting(k) > 0:
			flow.carry_over(k, i)
	_end_at_last_stop()
	_request.arm(flow != null and i < stop_count() and flow.alighting(i) > 0, _rng.randf())
	next_stop_changed.emit(i)
	if flow:
		_announce()
		if stops.finished():
			_finish(true)


func _on_served(i: int) -> void:
	var e := report.stops[i]
	e.arrival = now
	_end_at_last_stop()
	e.demanded = flow.demanded(i)
	if stops.is_last(i):
		e.deviation = timetable.deviation(i, now)
	if stops.data_issues.has(i):
		push_warning("service: stop %d %s: %s" % [i, stop_name(i), stops.data_issues[i]])
	_exchange.begin(i)
	_announce()
	stop_served.emit(i, timetable.deviation(i, now))


func _on_missed(i: int) -> void:
	report.stops[i].demanded = true
	stop_missed.emit(i)


## The variant's last stops may be missing in the map data: then the line ends at the last one there is.
func _end_at_last_stop() -> void:
	var i := next_stop
	if flow == null or i >= stop_count() or not stops.is_last(i):
		return
	var waited := flow.waiting(i)
	flow.terminate(i)
	if waited > 0:
		waiting_changed.emit(i, 0)


func _on_departed(i: int) -> void:
	_close_stop(i)
	if stops.is_last(i):  # left before everybody was off: its arrival counts all the same
		return
	report.stops[i].departure = now
	report.stops[i].deviation = timetable.deviation(i, now)
	_last_deviation = report.stops[i].deviation


func _close_stop(i: int) -> void:
	_exchange.end()
	_count_passengers(i)


func _count_passengers(i: int) -> void:
	report.stops[i].boarded = _exchange.boarded
	report.stops[i].alighted = _exchange.alighted


func _run_exchange(delta: float, open: Array) -> void:
	var i := at_stop
	if i < 0:
		return
	var rule: String = _boarding.get(i, BoardingRules.ALL)
	var kneeling: bool = _bus.has_method("get_kneel_position") and _bus.get_kneel_position() > 0.5
	_exchange.alight_s = BoardingRules.alight_seconds(str(Game.settings.service_realism), kneeling)
	_exchange.board_s = BoardingRules.board_seconds(rule, str(Game.settings.service_realism), kneeling)
	var any_side: bool = not stops.sides[i] in _bus_sides
	var area: Dictionary = _areas.get(i, {})
	var usable := {}
	for d: int in open:
		if any_side or _doors[d].side == stops.sides[i]:
			var walk := 0.0
			if not area.is_empty():
				var door := _world.to_local(_door_position(d))
				walk = Vector2(door.x - area.position.x, door.z - area.position.z).length()
			usable[d] = {"walk": walk, "boards": BoardingRules.boards_at(rule, _door_rank[d])}
	_exchange.update(delta, usable)
	if exchange_finished() and stops.is_last(i):
		_close_stop(i)
		if _rules.auto_doors and _bus.has_method("request_doors"):
			_bus.request_doors(false)
		stops.end_run()  # → _on_next → _finish


func _count_openings() -> void:
	var is_open := not _open_doors(OPENING).is_empty()
	if is_open and not _was_open and not stops.in_any_zone():
		report.doors_outside += 1
	_was_open = is_open


## Einfach: the game opens the doors at a stop someone wants and closes them when everyone is
## through and it is time to go. A package that ignores the request gets it again, then the HUD
## shows the door key.
func _auto_doors(delta: float, speed: float) -> void:
	var want := ""
	if not _rules.auto_doors:
		pass
	elif at_stop >= 0:
		if not exchange_finished():
			if not _was_open and absf(speed) < StopService.STANDSTILL:  # closed too soon
				want = "open"
		elif _was_open and not now < timetable.scheduled(at_stop):
			want = "close"
	elif not _was_open and stops.in_zone(next_stop) and absf(speed) < StopService.STANDSTILL \
			and (flow.demanded(next_stop) or stops.is_last(next_stop)):
		want = "open"
	if want != _door_want:
		_door_want = want
		_door_wait = 0.0
		_door_tries = 0
		door_hint = ""
	_door_wait -= delta
	if want.is_empty() or _door_wait > 0.0:
		return
	if _door_tries >= DOOR_TRIES or not _bus.has_method("request_doors"):
		door_hint = want
	if _bus.has_method("request_doors"):
		_bus.request_doors(want == "open")
	_door_tries += 1
	_door_wait = DOOR_RETRY


## Next stop for the package's displays.
func _announce() -> void:
	if _bus.has_method("set_next_stop"):
		_bus.set_next_stop(stop_name(next_stop), next_stop if not stops.finished() else -1)


## Whether the bus is inside the zone of the announced stop, for the same displays; on change only.
func _announce_zone() -> void:
	var inside := not finished and (at_stop >= 0 or stops.in_zone(next_stop))
	if inside != _in_zone and _bus.has_method("set_at_stop"):
		_bus.set_at_stop(inside)
	_in_zone = inside


func _finish(complete: bool) -> void:
	if finished or flow == null:
		return
	if at_stop >= 0 and not complete:
		_close_stop(at_stop)
	current_report()
	finished = true
	door_hint = ""
	_announce_zone()
	report.complete = complete
	run_finished.emit(report)


# --- Doors ----------------------------------------------------------------------------------------

## The doors of a bus ({name, side, z}); one without a package has the default front door.
static func doors_of(bus: Node) -> Array:
	var package: Variant = bus.get("package")
	var doors: Array = package.get_doors() if package else []
	return doors if not doors.is_empty() else DEFAULT_DOORS


## z of the front-most door's centre in the vehicle frame (negative = ahead of the origin).
static func front_door_z(bus: Node) -> float:
	return doors_of(bus).map(func(d: Dictionary) -> float: return d.z).min()


func _read_doors() -> void:
	_doors = doors_of(_bus)
	_front_z = front_door_z(_bus)
	var size: Variant = _bus.get("body_size")
	if size is Vector3:
		_half_width = size.x * 0.5
	for d: Dictionary in _doors:
		_bus_sides.append(d.side)
		_door_rank.append(_doors.filter(func(o: Dictionary) -> bool: return o.z < d.z).size())


func _open_doors(from: float) -> Array:
	if not _bus.has_method("door_position"):
		return []
	return range(_doors.size()).filter(func(d: int) -> bool: return _bus.door_position(_doors[d].name) >= from)


func standing() -> bool:
	return absf(_bus.get_speed()) < StopService.STANDSTILL if _bus.has_method("get_speed") else false


## No door is open or moving.
func doors_shut() -> bool:
	return _open_doors(0.01).is_empty()


## The door centre on the outside of the bus (global).
func _door_position(d: int) -> Vector3:
	return _bus.global_transform * Vector3(_half_width if _doors[d].side == "right" else -_half_width, 0.0, _doors[d].z)


# --- Stops on the loaded map --------------------------------------------------------------------------

## The route grew: places the stops still ahead (again: the missing part may have held the right
## pass of a street driven twice). Stops behind the bus stay, the route never moves.
func _bind_stops() -> void:
	var routes: Array = _world.tile.get("routes", [])
	if finished or routes.is_empty():
		return
	var route: Dictionary = routes[0]
	var first := track.is_empty()
	# Tiles that left, or came without a longer route, change nothing: skip the search (long lines: ms).
	var tiles: Array = _world.joined_tiles()
	var ends := [route.points.size(), str(route.get("end", "end"))]
	var nothing_new := not first and ends == _bound_to and tiles.all(func(id: String) -> bool: return id in _joined)
	_joined = tiles.duplicate()
	if nothing_new:
		if _world.missing != _missing:
			_apply_places()
		return
	_bound_to = ends
	track.set_route(route)
	guide.update(track)
	var links: Dictionary = route.get("stop_links", {})
	var found: Array = _world.region.variant_stop_indices(_world.anchor, _world.tile.stops)
	if first:
		stops.start_stop = maxi(found.find_custom(func(k: int) -> bool: return k >= 0), 0)
		if not is_nan(_start_m):
			_bound[stops.start_stop] = _start_m
	var from := stops.first_open()
	if not is_nan(_start_m):
		from = maxi(from, stops.start_stop + 1)
	var after := -1.0
	var shift := NAN
	for i in from:
		if not is_nan(_bound[i]):
			after = _bound[i]
			shift = _variant.stop_m[i] - after if i < _variant.stop_m.size() else NAN
	var positions := []
	var poles := []
	for i in range(from, found.size()):
		if found[i] >= 0:
			var stop: Dictionary = _world.tile.stops[found[i]]
			positions.append(_vec(stop.position))
			var places: Array = _world.stop_poles(int(stop.osm_id))
			poles.append(places[0] if places.size() == 1 and _side(i, stop, links) == "right" else null)
		else:
			positions.append(false if _tile_loaded(i) else null)
			poles.append(null)
	var m := track.project_stops(positions, _variant.stop_m.slice(from), poles, after, shift)
	var moved := []
	for k in m.size():
		var i := from + k
		if is_nan(m[k]):  # its tile was unloaded meanwhile: it keeps its place
			m[k] = _bound[i] if _bound[i] > after else NAN
		elif m[k] != _bound[i]:
			moved.append(i)
		_bound[i] = m[k]
		if not is_nan(m[k]):
			after = m[k]
	if first and not is_nan(_start_m):
		moved.append(stops.start_stop)
	for i in range(stops.first_open(), found.size()):  # once the neighbours have their places too
		if found[i] >= 0 and not is_nan(_bound[i]):
			_locate(i, _world.tile.stops[found[i]], links, i in moved)
	if first and not is_nan(_bound[stops.start_stop]):
		track.start_at(_bound[stops.start_stop])
	_apply_places()


## Tells StopService the places. A stop still without one is missing in the data only once its tile
## is there (or cannot be had).
func _apply_places() -> void:
	_missing = _world.missing.duplicate()
	var wanted := flow != null and flow.alighting(next_stop) > 0 if next_stop < stop_count() else false
	var heading_for := next_stop
	stops.bind(_bound, _bound_to[1] == "end" and range(stops.first_open(), _bound.size()).all(
		func(i: int) -> bool: return not is_nan(_bound[i]) or _tile_loaded(i) or _tile_of(i) in _world.missing))
	_end_at_last_stop()
	# The line ends at the stop the bus is heading for: now somebody wants to get off there.
	if at_stop < 0 and next_stop == heading_for and not wanted and flow != null and next_stop < stop_count() \
			and flow.alighting(next_stop) > 0:
		_request.arm(true, _rng.randf())


## Whether the tile stop `i` lies in (by the catalogue's position) is loaded.
func _tile_loaded(i: int) -> bool:
	return _tile_of(i) in _world.joined_tiles()


func _tile_of(i: int) -> String:
	var s: Dictionary = _stop_table[_variant.stops[i]]
	return NeededSet.id(StoreStart.lonlat_tile(s.lon, s.lat))


## [platform, side] of stop `i` from the tile's route (WP-S1), [] if it has none.
func _link(i: int, stop: Dictionary, links: Dictionary) -> Array:
	return links.get(int(_stop_table[_variant.stops[i]].osm_id), links.get(int(stop.osm_id), []))


func _side(i: int, stop: Dictionary, links: Dictionary) -> String:
	var link := _link(i, stop, links)
	return link[1] if not link.is_empty() else "right"


## The platform of stop `i` as [position], [] if the tile's route names none.
func _platform(i: int, stop: Dictionary, links: Dictionary) -> Array:
	var link := _link(i, stop, links)
	if not link.is_empty() and link[0] != 0:
		for s: Dictionary in _world.tile.stops:
			if absi(int(s.osm_id)) == absi(link[0]):
				return [_vec(s.position)]
	return []


## Side, boarding rule and waiting area of stop `i`, just placed. The poles come with the tile's
## objects, which are in the scene before the route grows into the tile. The pole or platform may
## stand in a later tile than the stop, so this runs again; without `moved` it only ever improves
## the place (that tile may have left again).
func _locate(i: int, stop: Dictionary, links: Dictionary, moved: bool) -> void:
	var side := _side(i, stop, links)
	moved = moved or side != stops.sides[i]
	stops.sides[i] = side
	if not _boarding.has(i) or _world.region.manifest.tiles.has(stop.tile):  # else its tile left again
		var keys: Variant = _world.region.meta(stop.tile).get("region_keys", [])
		_boarding[i] = BoardingRules.rule(keys if keys is Array else [])
	var lane := track.at(_bound[i])
	var out: Vector3 = lane.right if stops.sides[i] == "right" else -lane.right
	var area: Vector3 = lane.position + out * FALLBACK_SIDE
	var pole := _nearest_beside(i, _world.stop_poles(int(stop.osm_id)))
	if not pole.is_empty():
		stops.pole_m[i] = pole.m
		area = pole.position
	elif not moved and not is_nan(stops.pole_m[i]):
		return
	else:
		stops.pole_m[i] = NAN
		var platform := _nearest_beside(i, _platform(i, stop, links))
		if not platform.is_empty():
			area = platform.position
		elif not moved:
			return
	lane = track.at(stops.pole_m[i]) if not pole.is_empty() else lane
	var to_road: Vector3 = lane.position - area
	_areas[i] = {"position": area, "heading": atan2(-to_road.x, -to_road.z)}


## The place of `places` nearest to stop `i` that belongs to it: {position, m}, or {}. It stands on
## the platform side (the other side is the opposite direction's), within reach, and no other
## stop of the run is nearer.
func _nearest_beside(i: int, places: Array) -> Dictionary:
	var best := {}
	var least := AREA_REACH
	for p: Vector3 in places:
		var q := track.project(p, _bound[i] - AREA_REACH - 5.0, _bound[i] + AREA_REACH + 5.0)
		var beside: float = q.lateral if stops.sides[i] == "right" else -q.lateral
		var along := absf(q.m - _bound[i])
		if beside <= 0.0 or q.distance > AREA_WIDTH or along > least:
			continue
		if range(_bound.size()).any(func(k: int) -> bool: return k != i and absf(_bound[k] - q.m) < along):
			continue
		least = along
		best = {"position": p, "m": q.m}
	return best


static func _vec(p: Array) -> Vector3:
	return Vector3(p[0], p[1], p[2])
