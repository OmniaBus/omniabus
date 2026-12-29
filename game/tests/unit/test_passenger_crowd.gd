extends "res://tests/framework/test_case.gd"
## PassengerCrowd (ADR 0020 §2) with a mocked Service (its signals and readers) and a stand-in bus:
## who is drawn where, in step with the announced times, and that nobody is left over.

const Figures := preload("res://tests/framework/placeholder_figures.gd")
const THREE_DOORS := [{"name": "front", "side": "right", "z": -4.0}, {"name": "middle", "side": "right", "z": -0.5}, {"name": "rear", "side": "right", "z": 3.0}]
const DOORS := [{"name": "front", "side": "right", "z": -4.0}, {"name": "rear", "side": "right", "z": 3.0}]


class FakeService:
	extends Node
	signal waiting_changed(i: int, n: int)
	signal boarding(i: int, door: int, n: int, duration_s: float)
	signal alighting(i: int, door: int, n: int, duration_s: float)
	signal exchange_done(i: int)
	var counts := [8, 3]
	var areas := {0: {"position": Vector3(4.0, 0.0, 0.0), "heading": PI / 2}, 1: {"position": Vector3(4.0, 0.0, -400.0), "heading": PI / 2}}
	var flow: PassengerFlow  # of the real exchange, see _exchange
	var next_stop := 0
	var at_stop := 0
	var clock := 0.0
	var leaving := 0  # without a flow: who still wants to get off, counted off in the announced times
	var _leave_at := {}  # door -> their times

	func _init() -> void:
		alighting.connect(func(_i: int, door: int, n: int, duration_s: float) -> void:
			leaving += n - _leave_at.get(door, []).size()
			_leave_at[door] = range(n).map(func(k: int) -> float: return clock + duration_s - (n - 1 - k) * duration_s / n))

	func tick(delta: float) -> void:
		clock += delta
		for door: int in _leave_at:
			while not _leave_at[door].is_empty() and clock >= _leave_at[door][0] - 1e-4:
				_leave_at[door].pop_front()
				leaving -= 1

	func stop_count() -> int:
		return counts.size()

	func stop_name(i: int) -> String:
		return "Stop %d" % i

	func waiting(i: int) -> int:
		return counts[i]

	func alighting_at(_i: int) -> int:
		return flow.alighting(0) if flow else leaving

	func waiting_area(i: int) -> Dictionary:
		return areas.get(i, {})

	func board(i: int) -> void:
		counts[i] -= 1
		waiting_changed.emit(i, counts[i])


class FakeWorld:
	extends Node3D
	var ground_hold_s := 0.0


class FakePackage:
	var doors := DOORS

	func get_doors() -> Array:
		return doors


class FakeBus:
	extends Node3D
	var package := FakePackage.new()
	var open := {"front": true, "middle": true, "rear": true}

	func door_portal(name: String) -> Dictionary:
		for d: Dictionary in package.doors:
			if d.name == name:
				return {"outside": global_transform * Vector3(2.27, 0.0, d.z), "inside": global_transform * Vector3(0.9, 0.37, d.z), "open": open[name]}
		return {}


var world: FakeWorld
var bus: FakeBus
var service: FakeService
var crowd: PassengerCrowd


func before_each() -> void:
	game().settings.service_realism = "normal"


func _start(seats := 6, stands := 4, bus_doors := DOORS) -> void:
	world = FakeWorld.new()
	add_to_tree(world)
	bus = FakeBus.new()
	bus.package.doors = bus_doors
	var model := Node3D.new()
	model.position.y = 0.1
	bus.add_child(model)
	for k in seats + stands:
		var place := Node3D.new()
		place.name = "Seat_%d" % (k + 1) if k < seats else "Stand_%d" % (k - seats + 1)
		place.position = Vector3(-0.8 if k < seats else 0.0, 0.72 if k < seats else 0.27, -2.0 + 0.8 * k)
		model.add_child(place)
	world.add_child(bus)
	service = FakeService.new()
	world.add_child(service)
	var figure := Figures.build(4, 1, 1.0)
	var body := {"near": figure.mesh, "near_material": figure.material, "far": figure.mesh, "far_material": figure.material, "clips": figure.clips}
	crowd = PassengerCrowd.new()
	crowd.setup(world, bus, service, [body, body])
	world.add_child(crowd)
	crowd.set_process(false)
	_run(0.05)


## Runs the crowd for `s` seconds; `each` is called with the time after every step.
func _run(s: float, each := Callable()) -> void:
	for k in roundi(s / 0.05):
		if world.ground_hold_s <= 0.0:
			service.tick(0.05)
		crowd._process(0.05)
		if each.is_valid():
			each.call((k + 1) * 0.05)


## A batch as PassengerExchange runs it: passenger k of n is counted at duration - (n - k) * 1.5.
func _board(door: int, n: int, duration: float, seconds := -1.0) -> void:
	service.boarding.emit(0, door, n, duration)
	var done := [0]
	_run(duration + 0.05 if seconds < 0.0 else seconds, func(t: float) -> void:
		while done[0] < n and t >= duration - (n - 1 - done[0]) * 1.5:
			done[0] += 1
			service.board(0))


## The service's own exchange at stop 0, passed on through the fake's signals.
func _exchange(aboard: int) -> PassengerExchange:
	var flow := PassengerFlow.new(1, [1, 2], PackedFloat32Array(), "2026-12-29", 12)
	flow._waiting[0] = range(service.counts[0]).map(func(_k: int) -> int: return 1)
	flow._aboard[0] = aboard
	flow.total = aboard
	service.flow = flow
	var x := PassengerExchange.new(flow)
	x.boarding.connect(func(i: int, d: int, n: int, s: float) -> void: service.boarding.emit(i, d, n, s))
	x.alighting.connect(func(i: int, d: int, n: int, s: float) -> void: service.alighting.emit(i, d, n, s))
	x.waiting_changed.connect(func(i: int, n: int) -> void:
		service.counts[i] = n
		service.waiting_changed.emit(i, n))
	x.done.connect(func(i: int) -> void: service.exchange_done.emit(i))
	x.begin(0)
	return x


## Runs the exchange and the crowd in step for `s` seconds with the doors as the bus has them.
func _serve(x: PassengerExchange, s: float) -> void:
	for k in roundi(s / 0.05):
		var doors := {}
		for d in bus.package.doors.size():
			if bus.open[bus.package.doors[d].name]:
				doors[d] = {"walk": 3.0, "boards": true}
		x.update(0.05, doors)
		crowd._process(0.05)


## Puts people on board at the places with these indices.
func _seat(places: Array) -> void:
	for k: int in places:
		var p := crowd._person(k)
		p.seat = crowd._seats[k]
		p.seat.who = p
		p.id = crowd._inside.add(p.body, p.seat.at, p.dye, "sit")
		crowd._settle(p)


func test_places_come_from_the_model_nodes() -> void:
	_start()
	var places := PassengerCrowd.places_of(bus)
	assert_eq(places.size(), 10, "6 seats, 4 to stand")
	assert_true(places[0].sit and not places[9].sit, "seats first")
	assert_vec_near(places[0].at.origin, Vector3(-0.8, 0.82, -2.0), 1e-4, "in the frame of the bus")


func test_people_wait_only_at_stops_nearby() -> void:
	_start()
	assert_eq(crowd.waiting_shown(0), 8, "at the stop of the bus")
	assert_eq(crowd.waiting_shown(1), 0, "nobody 400 m away")
	bus.position.z = -390.0
	_run(0.5)
	assert_eq(crowd.waiting_shown(0), 0, "the stop behind is cleared")
	assert_eq(crowd.waiting_shown(1), 3, "the next one is there")
	assert_eq(crowd._outside.count(), 3, "nobody else is drawn")


func test_waiting_people_keep_apart_and_off_the_road() -> void:
	_start()
	service.counts[0] = 40
	service.waiting_changed.emit(0, 40)
	var people: Array = crowd._stops[0]
	assert_eq(people.size(), 40)
	for a in people.size():
		assert_true(people[a].at.x > 3.9, "on the side away from the road: %s" % people[a].at)
		for b in a:
			assert_true(people[a].at.distance_to(people[b].at) > 0.5, "%d and %d do not share a spot" % [a, b])
	var clips := {}
	for p: PassengerCrowd.Person in people:
		clips[p.clip] = true
	assert_true(clips.size() >= 3, "they do different things: %s" % [clips.keys()])


func test_boarding_ends_inside_in_the_announced_time() -> void:
	_start()
	_board(0, 5, 9.5)
	assert_eq(crowd.waiting_shown(0), 3, "the others still wait")
	assert_eq(crowd._outside.count(), 3, "everybody of the batch is through the door by then")
	_run(15.0)
	assert_eq(crowd.inside_shown(), 5)
	assert_eq(crowd.moving(), 0, "all have their place")
	var seated := crowd._seats.filter(func(s: PassengerCrowd.Place) -> bool: return s.who != null)
	assert_eq(seated.size(), 5, "one place each")
	for s: PassengerCrowd.Place in seated:
		assert_vec_near(s.who.at, s.at.origin, 1e-4, "at the place")


func test_one_after_the_other_through_the_door() -> void:
	_start()
	service.boarding.emit(0, 0, 4, 9.0)
	var entered := []
	var last := [0]
	_run(9.5, func(t: float) -> void:
		if service.counts[0] > 4 and t >= 4.5 + 1.5 * (8 - service.counts[0]) - 1e-4:
			service.board(0)
		if crowd.inside_shown() > last[0]:
			last[0] = crowd.inside_shown()
			entered.append(t))
	assert_eq(entered.size(), 4)
	for k in entered.size():
		assert_near(entered[k], 4.5 + 1.5 * k, 0.6, "passenger %d in step with the service" % k)


func test_a_full_bus_shows_as_many_as_there_are_places() -> void:
	_start(2, 1)
	_board(0, 5, 9.5)
	_run(12.0)
	assert_eq(crowd.inside_shown(), 3)
	assert_eq(crowd.moving(), 0)


func test_nobody_sits_down_next_to_their_double() -> void:
	_start()
	crowd._seats.clear()
	for k in 3:  # two seats side by side, one further back
		var place := PassengerCrowd.Place.new()
		place.at.origin = Vector3(0.45 * (k % 2), 0.0, [0.0, 0.0, 3.0][k])
		place.sit = true
		crowd._seats.append(place)
	var there := PassengerCrowd.Person.new()
	there.body = 1
	crowd._seats[0].who = there
	for k in 20:
		assert_eq(crowd._free_place(-1.0, 1), crowd._seats[2], "the same body goes further back")
	crowd._seats[2].who = there
	assert_eq(crowd._free_place(-1.0, 1), crowd._seats[1], "better than no seat")
	crowd._seats.clear()


func test_a_new_signal_replaces_the_batch() -> void:
	_start()
	_board(0, 6, 12.0, 5.0)  # one is through at 4.5 s
	assert_eq(service.counts[0], 7)
	service.boarding.emit(0, 0, 3, 6.0)  # shared out anew over both doors
	service.boarding.emit(0, 1, 2, 5.0)
	assert_eq(crowd._batches[0].size(), 3)
	assert_eq(crowd._batches[1].size(), 2)
	var both: Array = crowd._batches[0].filter(func(p: PassengerCrowd.Person) -> bool: return p in crowd._batches[1])
	assert_true(both.is_empty(), "nobody at two doors")
	assert_eq(crowd.waiting_shown(0), 7)


func test_doors_closing_early_leave_nobody_on_the_way() -> void:
	_start()
	_board(0, 6, 12.0, 6.5)  # two are through
	bus.open.front = false
	service.exchange_done.emit(0)
	assert_eq(crowd.waiting_shown(0), 6)
	_run(15.0)
	assert_eq(crowd.moving(), 0)
	assert_eq(crowd._outside.count(), 6, "the others are back at their spots")
	assert_eq(crowd.inside_shown(), 2)
	for p: PassengerCrowd.Person in crowd._stops[0]:
		assert_true(p.at.distance_to(p.home.origin) < 0.05, "at the own spot")


func test_alighting_walks_off_and_fades() -> void:
	_start()
	_board(0, 5, 9.5)
	_run(15.0)
	service.alighting.emit(0, 1, 3, 4.5)
	var out := []
	var last := [5]
	_run(5.0, func(t: float) -> void:
		if crowd.inside_shown() < last[0]:
			last[0] = crowd.inside_shown()
			out.append(t))
	assert_eq(crowd.inside_shown(), 2)
	assert_eq(out.size(), 3, "one by one: %s" % [out])
	_run(1.0)
	assert_eq(crowd._outside.count(), 3 + 3)
	_run(16.0)
	assert_eq(crowd._outside.count(), 3, "gone after the walk; the waiting ones stay")
	assert_eq(crowd._seats.filter(func(s: PassengerCrowd.Place) -> bool: return s.who != null).size(), 2, "their places are free again")


func test_alighting_from_a_bus_with_more_people_than_places() -> void:
	_start(1, 0)
	_board(0, 3, 6.5)
	_run(10.0)
	assert_eq(crowd.inside_shown(), 1)
	service.alighting.emit(0, 0, 3, 4.5)
	_run(5.0)
	assert_eq(crowd._outside.count(), 5 + 3, "all three get off")
	_run(20.0)
	assert_eq(crowd._outside.count(), 5)
	assert_eq(crowd.inside_shown(), 0)


func test_people_look_towards_the_arriving_bus() -> void:
	_start()
	service.at_stop = -1
	bus.position = Vector3(0.0, 0.0, 40.0)
	_run(5.0)
	var turned := 0
	for p: PassengerCrowd.Person in crowd._stops[0]:
		if absf(angle_difference(p.yaw, p.home.basis.get_euler().y)) > 0.2:
			turned += 1
	assert_true(turned > 0 and turned < 8, "some look, not all: %d" % turned)


func test_the_stop_without_a_place_shows_nobody() -> void:
	_start()
	service.areas.erase(1)
	bus.position.z = -390.0
	_run(0.5)
	assert_eq(crowd.waiting_shown(1), 0)
	service.boarding.emit(1, 0, 2, 5.0)
	_run(6.0)
	assert_eq(crowd.inside_shown(), 0)


func test_leaving_the_scene_takes_the_people_inside_along() -> void:
	_start()
	var inside := crowd._inside
	world.remove_child(crowd)
	assert_true(inside.is_queued_for_deletion(), "the renderer in the bus goes too")
	crowd.free()


func test_a_closed_doors_people_go_to_the_open_door() -> void:
	_start()
	service.boarding.emit(0, 0, 4, 9.0)
	service.boarding.emit(0, 1, 4, 9.0)
	_run(2.0)
	bus.open.front = false
	service.boarding.emit(0, 1, 8, 13.0)  # before the crowd has seen the door closing
	assert_eq(crowd._batches[1].size(), 8, "all go to the rear door")
	assert_eq(crowd._batches[0].size(), 0)
	service.boarding.emit(0, 0, 0, 0.0)
	assert_eq(crowd._batches[1].filter(func(p: PassengerCrowd.Person) -> bool: return p.state == PassengerCrowd.TO_DOOR).size(), 8, "the old door has no say over them")


func test_two_doors_one_closes_with_the_real_exchange() -> void:
	_start(8, 4)
	var x := _exchange(0)
	_serve(x, 5.0)
	bus.open.front = false
	_serve(x, 40.0)
	assert_true(x.finished)
	assert_eq(x.boarded, 8)
	assert_eq(crowd.inside_shown(), 8, "everybody who got on is there")
	assert_eq(crowd._outside.count(), 0)
	assert_eq(crowd.moving(), 0)


func test_nobody_goes_through_closed_doors() -> void:
	_start(8, 4)
	var x := _exchange(0)
	_serve(x, 6.0)
	var on := x.boarded
	assert_true(on > 0 and on < 8, "in the middle of it: %d" % on)
	bus.open = {"front": false, "rear": false}
	_serve(x, 20.0)
	assert_false(x.finished, "the exchange waits for the doors")
	assert_eq(crowd.inside_shown(), on, "as many as the service counted")
	assert_eq(crowd.waiting_shown(0), 8 - on)
	assert_eq(crowd._outside.count(), 8 - on)
	assert_eq(crowd.moving(), 0, "back at their spots")
	bus.open = {"front": true, "rear": true}
	_serve(x, 40.0)
	assert_eq(crowd.inside_shown(), 8, "they get on once the doors open again")
	assert_eq(crowd._outside.count(), 0)


func test_doors_closing_on_people_getting_off() -> void:
	_start()
	_seat([0, 1, 2, 3, 4])
	service.counts[0] = 0
	service.waiting_changed.emit(0, 0)
	var x := _exchange(5)
	bus.open.rear = false
	_serve(x, 4.4)
	var off := x.alighted
	assert_true(off > 0 and off < 5, "in the middle of it: %d" % off)
	bus.open.front = false
	var before := {}
	for s: PassengerCrowd.Place in crowd._seats:
		if s.who != null:
			before[s.who] = s.who.at
	_serve(x, 0.05)
	for s: PassengerCrowd.Place in crowd._seats:
		if s.who != null:
			assert_true(s.who.at.distance_to(before[s.who]) < 0.2, "nobody jumps back to their seat")
	_serve(x, 20.0)
	assert_eq(crowd.inside_shown(), 5 - off, "the others are still on board")
	assert_eq(crowd.moving(), 0)
	bus.open.front = true
	_serve(x, 20.0)
	assert_eq(x.alighted, 5)
	assert_eq(crowd.inside_shown(), 0)


func test_the_last_one_off_does_not_come_back() -> void:
	_start(10, 0)
	service.counts[0] = 0
	service.waiting_changed.emit(0, 0)
	_seat([9])  # 9 m behind the front door
	bus.open.rear = false
	var x := _exchange(1)
	_serve(x, 2.0)
	assert_true(x.finished, "counted off after 1.5 s")
	assert_eq(crowd.inside_shown(), 1, "still in the aisle")
	_serve(x, 5.0)
	assert_eq(crowd.inside_shown(), 0, "and then out")
	assert_eq(crowd._seats[9].who, null, "the seat is free")


func test_somebody_taken_away_while_walking_back() -> void:
	_start()
	service.boarding.emit(0, 0, 5, 9.5)
	_run(3.0)
	service.exchange_done.emit(0)
	assert_true(crowd.moving() > 0, "on the way back")
	service.counts[0] = 0
	service.waiting_changed.emit(0, 0)
	assert_eq(crowd.moving(), 0)
	_run(1.0)
	assert_eq(crowd._outside.count(), 0)


func test_the_crowd_stands_still_while_the_bus_is_held() -> void:
	_start()
	_seat([0, 1])
	service.alighting.emit(0, 0, 2, 3.0)
	service.boarding.emit(0, 0, 4, 9.0)
	_run(1.0)
	var clock := crowd._clock
	world.ground_hold_s = 0.5
	_run(20.0)
	assert_eq(crowd._clock, clock)
	assert_eq(crowd.inside_shown(), 2, "nobody off")
	assert_eq(crowd.waiting_shown(0), 8, "nobody on")
	world.ground_hold_s = 0.0
	_run(8.5, func(t: float) -> void:
		if service.counts[0] > 4 and t >= 3.5 + 1.5 * (8 - service.counts[0]) - 1e-4:
			service.board(0))
	assert_eq(crowd.waiting_shown(0), 4, "as announced, later by the hold")
	assert_eq(crowd._outside.count() + crowd.inside_shown(), 2 + 8, "nobody is lost")
	assert_eq(crowd.inside_shown(), 4, "two off, four on")


func test_the_aisle_rises_to_a_platform_only() -> void:
	_start()
	crowd._seats.clear()
	for at: Array in [[Vector3(-0.9, 1.35, 2.4), true], [Vector3(0.0, 0.37, 4.42), false], [Vector3(-0.9, 1.17, 5.02), true], [Vector3(0.0, 1.17, 5.69), true]]:
		var place := PassengerCrowd.Place.new()
		place.at.origin = at[0]
		place.sit = at[1]
		crowd._seats.append(place)
	var door := Vector3(0.9, 0.37, -4.0)
	for v in crowd._aisle(door, 2.4):
		assert_near(v.y, 0.37, 1e-4, "level to a seat on a wheel housing")
	var way := crowd._aisle(door, 5.69)
	assert_vec_near(way[-1], Vector3(0.0, 0.72, 5.69), 1e-4)
	assert_vec_near(way[-2], Vector3(0.0, 0.72, 4.67), 1e-4, "up before the first row there")
	assert_near(way[-3].y, 0.37, 1e-4)
	assert_vec_near(crowd._way_in(crowd._seats[2], door)[-1], Vector3(-0.9, 0.72, 5.02), 1e-4, "on the platform to the seat")
	crowd._seats.clear()


func test_a_model_cannot_bring_endless_places() -> void:
	_start(260, 5)
	assert_eq(crowd._seats.size(), PassengerCrowd.MAX_PLACES)


func test_doors_opening_again_at_once_while_people_get_off() -> void:
	_start()
	_seat([0, 1, 2, 3, 4])
	service.counts[0] = 0
	service.waiting_changed.emit(0, 0)
	var x := _exchange(5)
	bus.open.rear = false
	_serve(x, 4.4)
	bus.open.front = false
	_serve(x, 0.1)
	var up := {}  # who stands in the aisle already
	for s: PassengerCrowd.Place in crowd._seats:
		if s.who != null and s.who.leaves:
			up[s.who] = true
	assert_false(up.is_empty(), "somebody had got up")
	bus.open.front = true
	_serve(x, 0.35)  # the exchange settles, then shares out anew
	var order: Array = crowd._exits[0].duplicate()
	order.sort_custom(func(a: PassengerCrowd.Person, b: PassengerCrowd.Person) -> bool: return a.due < b.due)
	assert_eq(order.size(), 5 - x.alighted, "everybody still on board, also those who walked back")
	for k in up.size():
		assert_true(up.has(order[k]), "who stood in the aisle goes first")
	_serve(x, 15.0)
	assert_eq(x.alighted, 5)
	assert_eq(crowd.inside_shown(), 0, "nobody is left behind")


func test_back_in_the_seat_nobody_is_first_any_more() -> void:
	_start()
	_seat([0, 1, 2])
	service.alighting.emit(0, 0, 3, 4.5)
	_run(1.5)
	bus.open.front = false
	_run(0.1)
	assert_true(crowd._seats.any(func(s: PassengerCrowd.Place) -> bool: return s.who != null and s.who.leaves), "on the way back")
	_run(25.0)  # whoever got off in time has walked away as well
	assert_eq(crowd.moving(), 0)
	assert_false(crowd._seats.any(func(s: PassengerCrowd.Place) -> bool: return s.who != null and s.who.leaves))


func test_counted_but_not_through_when_the_door_closes() -> void:
	_start()
	service.boarding.emit(0, 0, 4, 9.0)
	_run(3.0)
	service.board(0)
	bus.open.front = false
	service.exchange_done.emit(0)
	_run(30.0)
	assert_eq(crowd._outside.count(), 7)
	assert_eq(crowd.inside_shown(), 1, "the service has them on board")
	assert_eq(crowd.moving(), 0)


func test_who_waits_in_the_door_for_the_count_stands_still() -> void:
	_start()
	service.boarding.emit(0, 0, 1, 4.0)
	var on: PassengerCrowd.Person = crowd._batches[0][0]
	_run(12.0)
	assert_true(on.state == PassengerCrowd.TO_DOOR and not on.walking, "not counted: stands in the door")
	service.board(0)
	_run(0.1)
	assert_true(on.state == PassengerCrowd.TO_PLACE and on.walking, "counted: goes in")

	_start()
	_seat([0])
	var off := crowd._seats[0].who
	service.alighting.emit(0, 0, 1, 4.0)
	service._leave_at.clear()
	_run(12.0)
	assert_true(off.state == PassengerCrowd.TO_EXIT and not off.walking, "not counted: stands in the door")
	service.leaving = 0
	_run(0.1)
	assert_true(off.state == PassengerCrowd.LEAVING and off.walking, "counted: gets off")


func test_a_bus_without_places_shows_people_getting_off() -> void:
	_start(0, 0)
	service.alighting.emit(0, 0, 3, 4.5)
	_run(5.0)
	assert_eq(crowd._outside.count(), 8 + 3)
	assert_eq(crowd.inside_shown(), 0)
	_run(20.0)
	assert_eq(crowd._outside.count(), 8)


func test_who_had_got_up_gets_off_before_people_near_the_door() -> void:
	_start(10, 0)
	_seat([9])  # far back
	service.alighting.emit(0, 0, 1, 10.0)
	_run(4.0)
	bus.open.front = false
	_run(0.1)
	var up := crowd._seats[9].who
	assert_true(up.leaves, "on the way back")
	_seat([0])  # right at the door
	bus.open.front = true
	service.alighting.emit(0, 0, 1, 8.0)
	assert_true(crowd._exits[0].size() == 1 and crowd._exits[0][0] == up, "they go first")


func test_another_door_opening_lets_nobody_else_off() -> void:
	for gap: float in [0.6, 1.2]:
		_start()
		_seat([0, 1, 2, 3])
		service.counts[0] = 0
		service.waiting_changed.emit(0, 0)
		var x := _exchange(1)
		x._flow.total = 4
		bus.open.front = false
		_serve(x, gap)
		bus.open.front = true
		_serve(x, 20.0)
		assert_eq(x.alighted, 1)
		assert_eq(crowd.inside_shown(), 3, "front door %.1f s later: only one gets off" % gap)


func test_a_door_opening_between_two_open_ones() -> void:
	# Every door is shared out anew in one step; which door comes last must not matter.
	for late: String in ["front", "middle", "rear"]:
		for off: int in [1, 2, 4, 6]:
			_start(8, 0, THREE_DOORS)
			_seat([0, 1, 2, 3, 4, 5])
			service.counts[0] = 0
			service.waiting_changed.emit(0, 0)
			var x := _exchange(off)
			x._flow.total = 6
			bus.open[late] = false
			_serve(x, 0.6)
			bus.open[late] = true
			_serve(x, 20.0)
			assert_eq(x.alighted, off)
			assert_eq(crowd.inside_shown(), 6 - off, "%s door last, %d get off" % [late, off])
		_start(8, 4, THREE_DOORS)
		var boarding := _exchange(0)
		bus.open[late] = false
		_serve(boarding, 0.6)
		bus.open[late] = true
		_serve(boarding, 30.0)
		assert_eq(boarding.boarded, 8)
		assert_eq(crowd.inside_shown(), 8, "%s door last, 8 get on" % late)
		assert_eq(crowd._outside.count(), 0)


func test_more_getting_off_at_two_doors_than_are_drawn() -> void:
	_start(2, 0)
	_seat([0, 1])
	service.counts[0] = 0
	service.waiting_changed.emit(0, 0)
	var x := _exchange(6)
	_serve(x, 2.0)
	assert_eq(crowd._exits[0].size() + crowd._exits[1].size(), 6 - x.alighted, "both doors keep their people")
	_serve(x, 30.0)
	assert_eq(crowd.inside_shown(), 0)


func test_any_order_of_doors_ends_with_the_people_the_service_counts() -> void:
	for run in 40:
		var rng := RandomNumberGenerator.new()
		rng.seed = run
		_start(14, 6, THREE_DOORS)
		var aboard := rng.randi_range(0, 8)
		_seat(range(aboard))
		service.counts[0] = rng.randi_range(0, 8)
		service.waiting_changed.emit(0, service.counts[0])
		var x := _exchange(rng.randi_range(0, aboard))
		x._flow.total = aboard
		var story := []
		for k in 8:
			var door: String = THREE_DOORS[rng.randi() % 3].name
			bus.open[door] = not bus.open[door]
			story.append(door)
			_serve(x, rng.randf_range(0.1, 2.5))
		bus.open = {"front": true, "middle": true, "rear": true}
		_serve(x, 30.0)
		assert_true(x.finished, "run %d ends" % run)
		assert_eq(crowd.inside_shown(), x._flow.total, "run %d inside, doors moved: %s" % [run, story])
		assert_eq(crowd.waiting_shown(0), 0, "run %d: nobody waits any more" % run)
		_run(15.0)
		assert_eq(crowd._outside.count(), 0, "run %d: nobody is left outside" % run)
		assert_eq(crowd.moving(), 0, "run %d: everybody has a place" % run)
		world.queue_free()
