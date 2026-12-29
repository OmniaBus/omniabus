extends "res://tests/framework/test_case.gd"
## PassengerCrowd (ADR 0020 §2) with a mocked Service (its signals and readers) and a stand-in bus:
## who is drawn where, in step with the announced times, and that nobody is left over.

const Figures := preload("res://tests/framework/placeholder_figures.gd")
const DOORS := [{"name": "front", "side": "right", "z": -4.0}, {"name": "rear", "side": "right", "z": 3.0}]


class FakeService:
	extends Node
	signal waiting_changed(i: int, n: int)
	signal boarding(i: int, door: int, n: int, duration_s: float)
	signal alighting(i: int, door: int, n: int, duration_s: float)
	signal exchange_done(i: int)
	var counts := [8, 3]
	var areas := {0: {"position": Vector3(4.0, 0.0, 0.0), "heading": PI / 2}, 1: {"position": Vector3(4.0, 0.0, -400.0), "heading": PI / 2}}
	var next_stop := 0
	var at_stop := 0

	func stop_count() -> int:
		return counts.size()

	func stop_name(i: int) -> String:
		return "Stop %d" % i

	func waiting(i: int) -> int:
		return counts[i]

	func waiting_area(i: int) -> Dictionary:
		return areas.get(i, {})

	func board(i: int) -> void:
		counts[i] -= 1
		waiting_changed.emit(i, counts[i])


class FakePackage:
	func get_doors() -> Array:
		return DOORS


class FakeBus:
	extends Node3D
	var package := FakePackage.new()
	var open := {"front": true, "rear": true}

	func door_portal(name: String) -> Dictionary:
		for d: Dictionary in DOORS:
			if d.name == name:
				return {"outside": global_transform * Vector3(2.27, 0.0, d.z), "inside": global_transform * Vector3(0.9, 0.37, d.z), "open": open[name]}
		return {}


var world: Node3D
var bus: FakeBus
var service: FakeService
var crowd: PassengerCrowd


func before_each() -> void:
	game().settings.service_realism = "normal"


func _start(seats := 6, stands := 4) -> void:
	world = Node3D.new()
	add_to_tree(world)
	bus = FakeBus.new()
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
