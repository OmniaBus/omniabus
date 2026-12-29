class_name PassengerCrowd
extends Node3D
## Shows the passengers of a run (ADR 0020 §2): people waiting at the stops nearby, getting on and off,
## and sitting or standing inside. It only listens to the Service node and animates within the times
## announced there; it never reports back. When it cannot keep up (a door closes early, no free place
## inside) people simply go: the numbers of the Service are the truth.
##
## Paths are a few straight lines: spot at the stop -> queue -> door -> aisle -> seat, and back. People
## outside live in the frame of the world, people inside in the frame of the bus.

const SHOW_WITHIN := 150.0  # m from the camera or the bus: stops with people
const WALK := 1.3  # m/s, as in PassengerExchange
const HURRY := 3.2  # m/s at most, for whoever would be late at the door
const INSIDE_WALK := 1.1  # m/s
const TWINS_APART := 1.8  # m, between people with the same body inside
const QUEUE_GAP := 0.65  # m
const WALK_OFF := 15.0  # m
const FADE := 2.5  # m: the last bit of the walk
const LOOK_FROM := 70.0  # m: people look towards the bus from here on
const LOOK_TURN := 0.6  # rad at most
const TICK := 0.4  # s: who is shown, who looks where
const TURN_SPEED := 5.0  # rad/s
const MAX_PLACES := 200  # seats and standing places a model may bring (docs/formats/bus-package-v0.md)
const CUSHION := 0.45  # m, a seat above the floor in front of it
const PLATFORM := 0.15  # m: more than this above the door is a raised platform
const STEP_UP := 0.35  # m a spot may lie above the stop: more is a bench, a wall, a roof
const STEP_DOWN := 0.6
## What waiting people do: [clip, share].
const WAITING_CLIPS := [["idle", 0.34], ["wait", 0.32], ["phone", 0.26], ["talk", 0.08]]
const STANDING_CLIPS := [["idle", 0.4], ["hold", 0.25], ["phone", 0.2], ["wait", 0.15]]

enum { WAITING, TO_DOOR, TO_PLACE, INSIDE, TO_EXIT, LEAVING }

## Somebody who is drawn.
class Person:
	extends RefCounted
	var id := 0  # in the renderer of their side
	var body := 0
	var dye := Color.WHITE
	var mood := 0.0  # 0..1: what they do while waiting, their pace
	var state := WAITING
	var at := Vector3.ZERO
	var yaw := 0.0
	var walking := false
	var hidden := false
	var clip := "idle"
	var stop := -1
	var area := Vector3.ZERO  # the waiting area the spot belongs to
	var home := Transform3D()  # their spot at the stop
	var door := -1
	var due := 0.0  # s of _clock: through the door
	var path: Array[Vector3] = []
	var seat: Place
	var leaves := false  # on the way back to the seat because the door closed: first to get off next


## A seat or a place to stand inside.
class Place:
	extends RefCounted
	var at := Transform3D()  # frame of the bus
	var sit := false
	var who: Person


var _world: Node3D
var _bus: Node3D
var _service: Node
var _doors: Array = []
var _outside: PassengerRenderer
var _inside: PassengerRenderer
var _seats: Array[Place] = []
var _stops := {}  # stop index -> people waiting there (Array of Person)
var _batches := {}  # door -> people on their way in who are not through yet
var _exits := {}  # door -> people on their way out whom the service has not counted off yet
var _exit_stop := -1
var _to_go := 0  # as many as the service last said want to get off at _exit_stop
## Door -> _clock when its batch was announced. All doors of one sharing are announced in the same step:
## what was announced just now stands, only older batches may be taken apart for another door.
var _boarding_since := {}
var _alighting_since := {}
var _movers: Array[Person] = []
var _rng := RandomNumberGenerator.new()
var _clock := 0.0
var _tick := 0.0
var _portals := {}  # door -> its portal in this frame: finding the ground below a door costs a ray cast


## `bodies`: tests pass placeholder figures; default = the baked people.
func setup(world: Node3D, bus: Node3D, service: Node, bodies := []) -> void:
	name = "PassengerCrowd"
	_world = world
	_bus = bus
	_service = service
	_rng.seed = 38
	_doors = PassengerService.doors_of(bus)
	if bodies.is_empty():
		bodies = PassengerBody.load_all()
	_outside = PassengerRenderer.new()
	_outside.draw_range = SHOW_WITHIN
	add_child(_outside)
	_outside.setup(bodies)
	_inside = PassengerRenderer.new()
	_inside.name = "Passengers"
	_inside.blobs = false
	_inside.draw_range = 40.0  # as far as the interior itself is drawn
	_inside.setup(bodies)
	bus.add_child(_inside)
	_seats = places_of(bus)
	service.waiting_changed.connect(_on_waiting_changed)
	service.boarding.connect(_on_boarding)
	service.alighting.connect(_on_alighting)
	service.exchange_done.connect(_on_exchange_done)
	tree_exiting.connect(_clear)


func _clear() -> void:
	_inside.queue_free()
	for s: Place in _seats:  # person and place hold each other
		s.who = null


## The places inside from the model's nodes Seat_<n> and Stand_<n>, in the frame of the bus.
static func places_of(bus: Node3D) -> Array[Place]:
	var out: Array[Place] = []
	for kind in ["Seat", "Stand"]:
		var n := 1
		while out.size() < MAX_PLACES:
			var node := bus.find_child("%s_%d" % [kind, n], true, false) as Node3D
			if node == null:
				break
			var at := node.transform
			var up := node.get_parent()
			while up != bus and up is Node3D:
				at = (up as Node3D).transform * at
				up = up.get_parent()
			var place := Place.new()
			place.at = at
			place.sit = kind == "Seat"
			out.append(place)
			n += 1
	return out


## People drawn waiting at stop `i`, inside, and on their way (tests, debugging).
func waiting_shown(i: int) -> int:
	return _stops.get(i, []).size()


func inside_shown() -> int:
	return _inside.count()


func moving() -> int:
	return _movers.size()


# --- What the service says --------------------------------------------------------------------------

func _on_waiting_changed(i: int, n: int) -> void:
	if not _stops.has(i):
		return
	# Those on their way to a door still count as waiting there.
	var here: Array = _stops[i]
	while here.size() > n:
		var p := _first_through(i)
		if p == null:
			p = here.back()
		here.erase(p)
		if p.state == WAITING:  # nobody saw them board: they are gone
			_outside.remove(p.id)
			_movers.erase(p)
	while here.size() < n:
		_add_waiting(i)


## Whoever of stop `i` is due at a door first: they have just been counted as on board.
func _first_through(i: int) -> Person:
	var best: Person
	for p: Person in _stops[i]:
		if p.state == TO_DOOR and (best == null or p.due < best.due):
			best = p
	return best


func _on_boarding(i: int, door: int, n: int, duration_s: float) -> void:
	_release(_batches.get(door, []))
	_batches[door] = []
	_boarding_since[door] = _clock
	_show_stop(i)
	if not _stops.has(i):
		return
	var portal := _portal(door)
	if portal.is_empty():
		return
	var free: Array = _stops[i].filter(func(p: Person) -> bool: return p.state == WAITING)
	# A closed door's people are shared out again before its own signal says so.
	for other: int in _batches:
		if free.size() < n and _boarding_since[other] < _clock:
			var late: Array = _batches[other].filter(func(p: Person) -> bool: return p in _stops[i])
			for p: Person in late:
				_batches[other].erase(p)
			free.append_array(late)
			_release(late)
	free.sort_custom(func(a: Person, b: Person) -> bool:
		return a.at.distance_squared_to(portal.outside) < b.at.distance_squared_to(portal.outside))
	var each := _seconds_each(n, duration_s, false)
	for k in mini(n, free.size()):
		var p: Person = free[k]
		p.state = TO_DOOR
		p.door = door
		p.due = _clock + duration_s - (n - 1 - k) * each
		_batches[door].append(p)
		_start(p)


## The service announces nobody by name: it counts off whoever is due first.
func _count_off() -> void:
	if _exit_stop < 0:
		return
	var left: int = _service.alighting_at(_exit_stop)
	while _to_go > left:
		_to_go -= 1
		var first: Person
		for door: int in _exits:
			for p: Person in _exits[door]:
				if first == null or p.due < first.due:
					first = p
		if first != null:
			_exits[first.door].erase(first)


func _on_alighting(i: int, door: int, n: int, duration_s: float) -> void:
	if i == _exit_stop:
		_count_off()
	_exit_stop = i
	_to_go = _service.alighting_at(i)
	for p: Person in _exits.get(door, []).duplicate():
		_sit_down_again(p)
	_exits[door] = []
	_alighting_since[door] = _clock
	# Shared out anew, a door may get nobody and then no signal either: its people must not get off as well.
	var others := 0
	for other: int in _exits:
		others += _exits[other].size()
	var too_many := others + n > _to_go
	for other: int in _exits:
		if too_many and _alighting_since[other] < _clock:
			for p: Person in _exits[other].duplicate():
				_sit_down_again(p)
	var portal := _portal(door)
	if portal.is_empty():
		return
	var z: float = _bus.to_local(_world.to_global(portal.inside)).z
	var each := _seconds_each(n, duration_s, true)
	var people: Array = _seats.filter(func(s: Place) -> bool:
		return s.who != null and (s.who.state == INSIDE or (s.who.state == TO_PLACE and s.who.leaves)))
	for other: int in _exits:
		if people.size() < n and _alighting_since[other] < _clock:
			for p: Person in _exits[other].duplicate():
				_sit_down_again(p)
				if p.seat != null:
					people.append(p.seat)
	# Near the door, but not strictly: who sits close is not always who gets off.
	var rank := {}
	for s: Place in people:
		rank[s.who.id] = absf(s.at.origin.z - z) + _rng.randf() * 3.0 - (100.0 if s.who.leaves else 0.0)
	people.sort_custom(func(a: Place, b: Place) -> bool: return rank[a.who.id] < rank[b.who.id])
	for k in n:
		var due := _clock + duration_s - (n - 1 - k) * each
		var p: Person
		if k < people.size():
			p = people[k].who
		else:  # more on board than there are places to show: they come from further back
			p = _person(_rng.randi())
			p.at = Vector3(0.0, _bus.to_local(_world.to_global(portal.inside)).y, z)
			p.id = _inside.add(p.body, Transform3D(Basis(), p.at), p.dye, "walk", 0.0)
			p.hidden = true
			_inside.fade(p.id, 0.0)
		p.state = TO_EXIT
		p.door = door
		p.stop = i
		p.due = due
		p.path = _way_out(p, portal)
		_exits[door].append(p)
		_start(p)


func _on_exchange_done(i: int) -> void:
	for door: int in _batches:
		_release(_batches[door])
	_count_off()
	_exit_stop = -1
	for door: int in _exits:
		for p: Person in _exits[door].duplicate():
			_sit_down_again(p)
	_batches.clear()
	_exits.clear()
	_on_waiting_changed(i, _service.waiting(i))


## Seconds per passenger of a batch; a boarding batch also holds the walk to the door.
func _seconds_each(n: int, duration_s: float, off: bool) -> float:
	if off:
		return duration_s / maxi(n, 1)
	var kneeling: bool = _bus.has_method("get_kneel_position") and _bus.get_kneel_position() > 0.5
	return minf(BoardingRules.board_seconds(BoardingRules.ALL, str(Game.settings.service_realism), kneeling), duration_s / maxi(n, 1))


# --- Every frame ------------------------------------------------------------------------------------

func _process(delta: float) -> void:
	# While the ground guard holds the bus the service stands still, and so does everybody it counts.
	var held: bool = "ground_hold_s" in _world and _world.ground_hold_s > 0.0
	if not held:
		_clock += delta
	_tick -= delta
	if _tick <= 0.0:
		_tick = TICK
		_choose_stops()
		_look_at_bus()
	_portals.clear()
	_count_off()
	for p: Person in _movers.duplicate():
		if held and p.state in [TO_DOOR, TO_EXIT]:
			_halt(p)
			continue
		match p.state:
			WAITING:
				_walk_back(p, delta)
			TO_DOOR:
				_walk_to_door(p, delta)
			TO_PLACE:
				_walk_to_place(p, delta)
			TO_EXIT:
				_walk_out(p, delta)
			LEAVING:
				_walk_off(p, delta)


func _walk_to_door(p: Person, delta: float) -> void:
	var portal := _portal_now(p.door)
	if portal.is_empty():
		return
	if not portal.open:
		if _waits(p):  # the door closed on them: back to their spot until the next batch
			_batches.get(p.door, []).erase(p)
			p.state = WAITING
		else:
			_enter(p, portal)
		return
	var ahead := 0
	for other: Person in _batches.get(p.door, []):
		if other.due < p.due:
			ahead += 1
	var step: float = portal.outside.distance_to(portal.inside)
	var left: float = p.due - _clock
	var out: Vector3 = (portal.outside - portal.inside) * Vector3(1, 0, 1)
	out = out.normalized()
	var target: Vector3 = portal.inside
	if left > step / WALK or p.at.distance_to(portal.outside) > step + 0.3:
		# The queue stands along the bus, on the side people come from.
		var along := Vector3(-out.z, 0.0, out.x)
		along *= 1.0 if along.dot(p.home.origin - portal.outside) >= 0.0 else -1.0
		target = portal.outside + (along * 0.9 + out * 0.45).normalized() * QUEUE_GAP * ahead
		if ahead == 0 and p.at.distance_to(portal.outside) < 0.15 and left <= step / WALK:
			target = portal.inside
	var way: float = p.at.distance_to(target) + (step if target != portal.inside else 0.0)
	var speed := clampf(way / maxf(left, 0.05), WALK, HURRY)
	var there: bool = target == portal.inside and p.at.distance_to(target) < 0.08
	if not there:
		_go(_outside, p, target, speed, delta, _yaw(-out))
	elif not _waits(p):  # not before the service has counted them, however long that takes
		_enter(p, portal)
	else:
		_halt(p)


## Through the door: from here on they belong to the bus.
func _enter(p: Person, portal: Dictionary) -> void:
	_batches.get(p.door, []).erase(p)
	for i: int in _stops:
		_stops[i].erase(p)
	_outside.remove(p.id)
	var from := _bus.to_local(_world.to_global(portal.inside))
	var seat := _free_place(from.z, p.body)
	if seat == null:
		_movers.erase(p)
		return
	seat.who = p
	p.seat = seat
	p.state = TO_PLACE
	p.walking = true
	p.at = from
	p.yaw = PI / 2 if from.x > 0.0 else -PI / 2
	p.id = _inside.add(p.body, _pose(p), p.dye, "walk", _cadence(_inside, p.body, INSIDE_WALK), _rng.randf())
	p.path = _way_in(seat, from)


func _walk_to_place(p: Person, delta: float) -> void:
	if _go(_inside, p, p.path[0], INSIDE_WALK, delta, p.yaw):
		p.path.remove_at(0)
		if p.path.is_empty():
			_settle(p)


## Sits or stands at the place, as before.
func _settle(p: Person) -> void:
	_movers.erase(p)
	p.state = INSIDE
	var seat := p.seat
	p.at = seat.at.origin
	p.yaw = seat.at.basis.get_euler().y + (0.0 if seat.sit else (p.mood - 0.5) * 0.9)
	p.walking = false
	p.leaves = false
	_inside.fade(p.id, 1.0)
	_inside.move(p.id, _pose(p))
	var clip: String = ("sit_talk" if p.mood > 0.88 else "sit") if seat.sit else _pick(STANDING_CLIPS, p.mood)
	_play(_inside, p, clip)


## Along the aisle from a door (frame of the bus) to `z`. The floor rises where every place from there
## to the end of the bus stands higher than the door: a platform. Single seats on a wheel housing do
## not lift the aisle.
func _aisle(door: Vector3, z: float) -> Array[Vector3]:
	var side := 1.0 if z >= door.z else -1.0
	var flat := 0.0  # distance of the last place that is not raised
	for s: Place in _seats:
		if _floor_of(s) <= door.y + PLATFORM:
			flat = maxf(flat, (s.at.origin.z - door.z) * side)
	var edge := INF
	var top := INF
	for s: Place in _seats:
		var far: float = (s.at.origin.z - door.z) * side
		if far > flat + 0.05:
			edge = minf(edge, maxf(far - 0.35, 0.3))  # they need room for their feet
			top = minf(top, _floor_of(s))
	var out: Array[Vector3] = [Vector3(0.0, door.y, door.z)]
	if (z - door.z) * side < edge:
		out.append(Vector3(0.0, door.y, z))
	else:
		out.append(Vector3(0.0, door.y, door.z + side * (edge - 0.3)))
		out.append(Vector3(0.0, top, door.z + side * edge))
		out.append(Vector3(0.0, top, z))
	return out


static func _floor_of(s: Place) -> float:
	return s.at.origin.y - (CUSHION if s.sit else 0.0)


func _way_in(seat: Place, door: Vector3) -> Array[Vector3]:
	var to: Vector3 = seat.at.origin
	var out := _aisle(door, to.z)
	out.append(Vector3(to.x, out.back().y if seat.sit else to.y, to.z))
	return out


func _way_out(p: Person, portal: Dictionary) -> Array[Vector3]:
	var door := _bus.to_local(_world.to_global(portal.inside))
	if p.seat == null:
		return [door]
	var out := _aisle(door, p.at.z)
	out.reverse()
	out.append(door)
	return out


func _walk_out(p: Person, delta: float) -> void:
	var portal := _portal_now(p.door)
	var counted: bool = not p in _exits.get(p.door, [])
	if portal.is_empty() or not portal.open:
		if counted or portal.is_empty():
			_leave_unseen(p)
		else:
			_sit_down_again(p)
		return
	var way: float = 0.0
	var from: Vector3 = p.at
	for q: Vector3 in p.path:
		way += from.distance_to(q)
		from = q
	# They stay seated until it is time to go, and come through one after the other.
	var left: float = p.due - _clock
	if way / INSIDE_WALK < left - (0.3 if p.walking else 0.0):
		_halt(p)
		return
	if p.hidden:
		p.hidden = false
		_inside.fade(p.id, 1.0)
	var early := p.path.size() == 1 and not counted  # not before the service has counted them off
	if early and p.at.distance_to(p.path[0]) < 0.08:
		_halt(p)
		return
	if p.seat != null and p.at == p.seat.at.origin:
		p.at.y = p.path[0].y
	if _go(_inside, p, p.path[0], clampf(way / maxf(left, 0.05), INSIDE_WALK * 0.6, HURRY), delta, p.yaw) and not early:
		p.path.remove_at(0)
		if p.path.is_empty():
			_step_out(p, portal)


func _step_out(p: Person, portal: Dictionary) -> void:
	var from := _world.to_local(_bus.to_global(p.at))
	_leave_unseen(p)
	var walk_off := _way_off(p.stop, portal)
	p.state = LEAVING
	p.at = from
	p.yaw = _yaw(portal.outside - portal.inside)
	p.path = [portal.outside, walk_off]
	p.walking = true
	p.id = _outside.add(p.body, _pose(p), p.dye, "walk", _cadence(_outside, p.body, WALK), _rng.randf())
	_movers.append(p)


func _walk_off(p: Person, delta: float) -> void:
	if p.path.size() == 1:
		var left: float = (p.at - p.path[0]).length()
		if left < FADE:
			_outside.fade(p.id, left / FADE)
	if _go(_outside, p, p.path[0], WALK, delta, p.yaw):
		p.path.remove_at(0)
		if p.path.is_empty():
			_outside.remove(p.id)
			_movers.erase(p)


## Off the bus without being seen to walk (door closed on them, or a place is needed).
func _leave_unseen(p: Person) -> void:
	_inside.remove(p.id)
	_movers.erase(p)
	_exits.get(p.door, []).erase(p)
	if p.seat != null:
		p.seat.who = null
		p.seat = null


## Not off the bus after all: they go back to their place.
func _sit_down_again(p: Person) -> void:
	_exits.get(p.door, []).erase(p)
	if p.seat == null:
		_leave_unseen(p)
	elif p.at == p.seat.at.origin:  # had not got up yet
		p.state = INSIDE
		_movers.erase(p)
	else:
		p.state = TO_PLACE
		p.leaves = true
		var door := _bus.to_local(_world.to_global(_portal(p.door).inside))
		var way := _way_in(p.seat, door)
		var done := absf(p.at.z - door.z) - 0.1
		while way.size() > 2 and absf(way[0].z - door.z) < done:
			way.remove_at(0)
		p.path = way


func _walk_back(p: Person, delta: float) -> void:
	if _go(_outside, p, p.home.origin, WALK, delta, p.home.basis.get_euler().y):
		_movers.erase(p)
		p.walking = false
		p.yaw = p.home.basis.get_euler().y
		_outside.move(p.id, _pose(p))
		_play(_outside, p, p.clip)


## People of a batch who are not through yet wait again; a new batch may take them at once. Those the
## service has counted as on board go on to the door.
func _release(people: Array) -> void:
	for p: Person in people:
		if p.state == TO_DOOR and _waits(p):
			p.state = WAITING
	people.clear()


## Whether the service still counts them at a stop.
func _waits(p: Person) -> bool:
	return _stops.values().any(func(here: Array) -> bool: return p in here)


## Stands still where they are.
func _halt(p: Person) -> void:
	if p.walking:
		p.walking = false
		_play(_outside if p.state == TO_DOOR else _inside, p, "idle")


func _start(p: Person) -> void:
	if not p in _movers:
		_movers.append(p)


## One step towards `target`; walks or stands (facing `rest_yaw`). True when there.
func _go(r: PassengerRenderer, p: Person, target: Vector3, speed: float, delta: float, rest_yaw: float) -> bool:
	var to: Vector3 = target - p.at
	var flat := Vector3(to.x, 0.0, to.z)
	var far := flat.length()
	var there := far < 0.03
	if not there:
		var step := minf(speed * delta, far)
		p.at += flat / far * step
		p.at.y += to.y * step / far  # up the step at the door, along the slope
		there = step >= far - 0.001
	var walks := far > 0.08
	if walks != p.walking:
		p.walking = walks
		if walks:
			r.play(p.id, "walk", _cadence(r, p.body, speed), p.mood)
		else:
			_play(r, p, "idle")
	p.yaw = rotate_toward(p.yaw, _yaw(flat) if walks else rest_yaw, TURN_SPEED * delta)
	r.move(p.id, _pose(p))
	return there


# --- Who waits where -------------------------------------------------------------------------------

func _choose_stops() -> void:
	var camera := get_viewport().get_camera_3d() if is_inside_tree() else null
	for i in _service.stop_count():
		var area: Dictionary = _service.waiting_area(i)
		var near := false
		if not area.is_empty():
			var at := _world.to_global(area.position)
			near = at.distance_to(_bus.global_position) < SHOW_WITHIN or (camera != null and at.distance_to(camera.global_position) < SHOW_WITHIN)
		if near:
			_show_stop(i)
		elif _stops.has(i):
			for p: Person in _stops[i]:
				_outside.remove(p.id)
				_movers.erase(p)
			_stops.erase(i)


func _show_stop(i: int) -> void:
	var area: Dictionary = _service.waiting_area(i)
	if area.is_empty():
		return
	if _stops.has(i):
		# The place moved when the tile with the pole came.
		if _stops[i].is_empty() or _stops[i][0].area.is_equal_approx(area.position):
			return
		for p: Person in _stops[i]:
			if p.state == TO_DOOR:
				return
		for p: Person in _stops[i]:
			_outside.remove(p.id)
			_movers.erase(p)
	_stops[i] = []
	var cells := _cells(i)
	for k in _service.waiting(i):
		_add_waiting(i, cells)


func _add_waiting(i: int, cells := []) -> void:
	var area: Dictionary = _service.waiting_area(i)
	var here: Array = _stops[i]
	var p := _person(hash("%s/%d/%d" % [_service.stop_name(i), i, here.size()]))
	p.area = area.position
	p.home = _spot(area, here, cells if not cells.is_empty() else _cells(i))
	p.at = p.home.origin
	p.yaw = p.home.basis.get_euler().y
	p.clip = _pick(WAITING_CLIPS, p.mood)
	p.id = _outside.add(p.body, p.home, p.dye, "idle")
	_play(_outside, p, p.clip)
	here.append(p)


## The spots of a stop: rows behind the kerb line of the pole, nearest to it first. [rank, place, turn]
func _cells(i: int) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = hash("spots/%s/%d" % [_service.stop_name(i), i])
	var cells := []
	for row in 4:
		for column in range(-7, 8):
			var at := Vector3(column * 0.8 + 0.4 * (row % 2) + rng.randf_range(-0.16, 0.16), 0.0, 0.25 + row * 0.85 + rng.randf_range(-0.16, 0.16))
			cells.append([Vector2(at.x, at.z).length() + rng.randf() * 2.2, at, rng.randf_range(-0.5, 0.5)])
	cells.sort()
	return cells


## The first free one of the spots on open ground.
func _spot(area: Dictionary, here: Array, cells: Array) -> Transform3D:
	var face := Basis(Vector3.UP, area.heading)
	for cell: Array in cells:
		var at: Vector3 = area.position + face * (cell[1] as Vector3)
		if Vector2(cell[1].x, cell[1].z).length() < 0.4 or here.any(func(p: Person) -> bool: return p.home.origin.distance_to(at) < 0.55 + absf(p.home.origin.y - at.y)):
			continue
		var y := _ground(at, area.position.y)
		if is_nan(y):
			continue
		return Transform3D(Basis(Vector3.UP, area.heading + cell[2]), Vector3(at.x, y, at.z))
	return Transform3D(face, area.position)


## Height of the ground at a spot (world frame), `y` where nothing is known, NAN on furniture.
func _ground(at: Vector3, y: float) -> float:
	if not is_inside_tree():
		return y
	var w := _world
	var top := w.to_global(Vector3(at.x, y + 2.0, at.z))
	var ray := PhysicsRayQueryParameters3D.create(top, top + Vector3.DOWN * 3.5, 0xFFFFFFFF, [_bus.get_rid()] if _bus is CollisionObject3D else [])
	var hit := get_world_3d().direct_space_state.intersect_ray(ray)
	if hit.is_empty():
		return y
	var found := w.to_local(hit.position).y
	return found if found - y < STEP_UP and y - found < STEP_DOWN else NAN


## Where somebody walks off to: away from the road, or along the pavement where a wall is in the way.
func _way_off(i: int, portal: Dictionary) -> Vector3:
	var area: Dictionary = _service.waiting_area(i)
	var out: Vector3 = (portal.outside - portal.inside) * Vector3(1, 0, 1)
	if not area.is_empty():
		out = Basis(Vector3.UP, area.heading) * Vector3.BACK
	var side := 1.0 if _rng.randf() < 0.5 else -1.0
	var best := Vector3.ZERO
	for turn: float in [_rng.randf_range(-0.7, 0.7), 1.25 * side, -1.25 * side]:
		var dir := out.normalized().rotated(Vector3.UP, turn)
		var free := _free_way(portal.outside, dir)
		if free > best.length() + 0.5:
			best = dir * free
		if free >= WALK_OFF:
			break
	var end: Vector3 = portal.outside + best
	var y := _ground(end, portal.outside.y)
	return Vector3(end.x, portal.outside.y if is_nan(y) else y, end.z)


func _free_way(from: Vector3, dir: Vector3) -> float:
	if not is_inside_tree():
		return WALK_OFF
	var w := _world
	var a := w.to_global(from + Vector3.UP * 1.1)
	var ray := PhysicsRayQueryParameters3D.create(a, a + w.global_basis * dir * WALK_OFF, 0xFFFFFFFF, [_bus.get_rid()] if _bus is CollisionObject3D else [])
	var hit := get_world_3d().direct_space_state.intersect_ray(ray)
	return WALK_OFF if hit.is_empty() else maxf(a.distance_to(hit.position) - 0.5, 0.0)


## The bus comes: some turn towards it, and back once it stands.
func _look_at_bus() -> void:
	var bus_at := _world.to_local(_bus.global_position)
	for i: int in _stops:
		var comes: bool = i == _service.next_stop and _service.at_stop < 0
		for p: Person in _stops[i]:
			if p.state != WAITING or p.walking or p.mood < 0.45:
				continue
			var home: float = p.home.basis.get_euler().y
			var to: Vector3 = bus_at - p.at
			var yaw := home
			if comes and to.length() < LOOK_FROM:
				yaw = home + clampf(angle_difference(home, _yaw(to)), -LOOK_TURN, LOOK_TURN)
			if absf(angle_difference(p.yaw, yaw)) > 0.02:
				p.yaw = rotate_toward(p.yaw, yaw, 0.12)
				_outside.move(p.id, _pose(p))


# --- Small things ----------------------------------------------------------------------------------

func _person(number: int) -> Person:
	var rng := RandomNumberGenerator.new()
	rng.seed = number
	var p := Person.new()
	p.body = rng.randi() % _outside.body_count()
	p.dye = PassengerBody.DYES[rng.randi() % PassengerBody.DYES.size()]
	p.mood = rng.randf()
	return p


## A place near the door, rather a seat, and rather not next to or opposite somebody with the same body.
func _free_place(z: float, body: int) -> Place:
	var best: Place
	var least := INF
	for s: Place in _seats:
		if s.who == null:
			var cost: float = absf(s.at.origin.z - z) + (0.0 if s.sit else 5.0) + _rng.randf() * 4.0
			for other: Place in _seats:
				if other.who != null and other.who.body == body and other.at.origin.distance_to(s.at.origin) < TWINS_APART:
					cost += 6.0
			if cost < least:
				least = cost
				best = s
	return best


static func _pick(clips: Array, share: float) -> String:
	for c: Array in clips:
		share -= c[1]
		if share < 0.0:
			return c[0]
	return clips[0][0]


## Plays a clip in place at its own pace, everybody at another moment of it.
func _play(r: PassengerRenderer, p: Person, clip: String) -> void:
	var known := r.clips(p.body)
	if not known.has(clip):
		clip = "idle"
	var c: Array = known[clip]
	var pace := 0.85 + 0.3 * fmod(p.mood * 7.0, 1.0)
	r.play(p.id, clip, pace / float(c[2]) if c.size() > 2 else 0.3, fmod(p.mood * 13.0, 1.0))


## Walk cycles per second at `speed`: the feet do not slide.
static func _cadence(r: PassengerRenderer, body: int, speed: float) -> float:
	var c: Array = r.clips(body).walk
	return speed / (float(c[3]) * float(c[2])) if c.size() > 3 and c[3] > 0.0 else 1.0


static func _pose(p: Person) -> Transform3D:
	return Transform3D(Basis(Vector3.UP, p.yaw), p.at)


static func _yaw(dir: Vector3) -> float:
	return atan2(-dir.x, -dir.z)


## The same, looked up once per frame for everybody on their way.
func _portal_now(door: int) -> Dictionary:
	if not _portals.has(door):
		_portals[door] = _portal(door)
	return _portals[door]


## Portal of a door in the world frame: {outside, inside, open}, {} without one.
func _portal(door: int) -> Dictionary:
	if door < 0 or door >= _doors.size() or not _bus.has_method("door_portal"):
		return {}
	var p: Dictionary = _bus.door_portal(_doors[door].name)
	if p.is_empty():
		return {}
	var w := _world
	return { "outside": w.to_local(p.outside), "inside": w.to_local(p.inside), "open": p.open }
