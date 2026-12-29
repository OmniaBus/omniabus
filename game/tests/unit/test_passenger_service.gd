extends "res://tests/framework/test_case.gd"
## PassengerService (node `Service`, ADR 0020 §1): one run on a straight road with a stand-in bus and
## world — serving, boarding, timetable, missed stops, Einfach's automatic doors, streaming.

const LANE := 2.0


class FakeRegion:
	var found := []
	var keys := ["at", "at.ooe", "at.ooe.linz"]
	var manifest := {"tiles": {}}

	func variant_stop_indices(_anchor: String, _stops: Array) -> Array:
		return found

	func meta(_tile: String) -> Dictionary:
		return {"region_keys": keys}


class FakeWorld:
	extends Node3D
	signal route_changed
	var store_start := {}
	var tile := {}
	var region := FakeRegion.new()
	var anchor := "a"
	var poles := {}
	var joined := []
	var missing := []
	var ground_hold_s := 0.0  # TileWorld._ground_guard holds the bus

	func joined_tiles() -> Array:
		return joined

	func stop_poles(osm: int) -> Array:
		return poles.get(osm, [])


class FakeBus:
	extends Node3D
	var speed := 0.0
	var open := false
	var deaf := false  # the package ignores door requests
	var log := []

	func get_speed() -> float:
		return speed

	func door_position(_name: String) -> float:
		return 1.0 if open else 0.0

	func request_doors(on: bool) -> void:
		log.append(["doors", on])
		if not deaf:
			open = on

	func request_stop() -> void:
		log.append(["stop"])

	func set_at_stop(on: bool) -> void:
		log.append(["at", on])

	func set_next_stop(name: String, i: int) -> void:
		log.append(["next", name, i])


var world: FakeWorld
var bus: FakeBus
var service: PassengerService
var events := []


func before_each() -> void:
	game().settings.service_realism = "normal"


func after_each() -> void:
	game().settings.service_realism = "normal"


## A road to the north with stops every 300 m from z = -20; `loaded` of them have their tile.
## `start`: what the start pose says; `lacks`: a stop the map data does not have.
func _start(n := 3, run_s := PackedInt32Array([0, 60, 120]), loaded := -1, start := {}, lacks := -1) -> void:
	events = []
	world = FakeWorld.new()
	bus = FakeBus.new()
	var table := []
	for i in n:
		table.append({"name": "Halt %d" % i, "osm_id": 100 + i, "lat": 0.0, "lon": 0.0})
	world.store_start = {"line": "r1", "ref": "38", "towards": "Halt %d" % (n - 1), "stops": table,
		"variant": {"relation": 9, "stops": PackedInt32Array(range(n)), "run_s": run_s, "stop_m": PackedInt32Array(),
			"stop_weight": PackedFloat32Array()}}
	_load(n if loaded < 0 else loaded, n)
	if lacks >= 0:
		world.region.found[lacks] = -1
		world.joined.append(NeededSet.id(StoreStart.lonlat_tile(0.0, 0.0)))  # its tile is there
	world.add_child(bus)
	service = PassengerService.new()
	service.setup(world, bus, start)
	service.set_physics_process(false)
	service.next_stop_changed.connect(func(i: int) -> void: events.append(["next", i]))
	service.stop_served.connect(func(i: int, _d: float) -> void: events.append(["served", i]))
	service.stop_missed.connect(func(i: int) -> void: events.append(["missed", i]))
	service.exchange_done.connect(func(i: int) -> void: events.append(["done", i]))
	service.run_finished.connect(func(_r: RunReport) -> void: events.append(["finished"]))
	world.add_child(service)
	add_to_tree(world)
	_place(0)
	service._physics_process(0.05)
	for i in n:
		service.flow._waiting[i] = []


func _load(loaded: int, n: int) -> void:
	world.tile = {"stops": range(loaded).map(func(i: int) -> Dictionary:
			return {"osm_id": 100 + i, "name": "Halt %d" % i, "tile": "a", "position": [0.0, 0.0, -20.0 - 300.0 * i]}),
		"routes": [{"points": [[0.0, 0.0, 0.0], [0.0, 0.0, -20.0 - 300.0 * (loaded - 1) - 40.0]], "lane_offsets": [LANE, LANE],
			"end": "end" if loaded == n else "open"}]}
	world.region.found = range(n).map(func(i: int) -> int: return i if i < loaded else -1)


## Another tile joined (poles, links and routes changed by the test came with it).
func _tile_joins() -> void:
	world.joined.append("t%d" % world.joined.size())
	world.route_changed.emit()


## The front door at stop `i` plus `past` metres.
func _place(i: int, past := 0.0) -> void:
	bus.position = Vector3(LANE, 0.0, -20.0 - 300.0 * i - past + 5.2)


func _wait(seconds: float) -> void:
	for k in roundi(seconds / 0.05):
		service._physics_process(0.05)


## Drives on to `m` metres past stop `i`.
func _drive(i: int, past := 0.0) -> void:
	bus.speed = 10.0
	bus.open = false
	var to := -20.0 - 300.0 * i - past + 5.2
	while bus.position.z > to + 0.01:
		bus.position.z = maxf(bus.position.z - 5.0, to)
		_wait(0.5)
	bus.speed = 0.0
	_wait(0.05)


func test_a_whole_run() -> void:
	_start()
	service.flow._waiting[0] = [1, 2, 2]
	service.flow._waiting[1] = [2]
	bus.open = true
	_wait(0.05)
	assert_eq(service.at_stop, 0)
	_wait(20.0)
	assert_eq(events, [["served", 0], ["done", 0]])
	assert_eq([service.aboard(), service.waiting(0)], [3, 0])
	_drive(1)
	assert_eq(service.at_stop, -1)
	assert_true(["stop"] in bus.log, "someone wants off at stop 1")
	bus.open = true
	_wait(20.0)
	assert_eq([service.aboard(), service.alighting_at(2)], [3, 3])
	_drive(2)
	bus.open = true
	_wait(20.0)
	assert_eq(events, [["served", 0], ["done", 0], ["next", 1], ["served", 1], ["done", 1], ["next", 2], ["served", 2],
		["done", 2], ["next", 3], ["finished"]])
	assert_eq([service.at_stop, service.next_stop], [-1, 3])
	var r := service.report
	assert_true(r.complete and r.timetable)
	assert_eq(r.stops.map(func(s: Dictionary) -> Array: return [s.boarded, s.alighted]), [[3, 0], [1, 1], [0, 3]])
	assert_eq(r.count(StopService.State.SERVED), 3)
	assert_eq(r.doors_outside, 0)
	assert_true(r.stops[1].departure > r.stops[1].arrival)
	assert_near(r.stops[1].deviation, r.stops[1].departure - r.stops[1].scheduled, 1e-6, "by departure")
	assert_near(r.stops[2].deviation, r.stops[2].arrival - r.stops[2].scheduled, 1e-6, "the last one by arrival")
	assert_true(["next", "Halt 1", 1] in bus.log)


func test_missed_stop_takes_people_along() -> void:
	_start()
	service.flow._aboard[1] = 2
	service.flow.total = 2
	_drive(1, 20.0)
	assert_eq(events, [["next", 1], ["missed", 1], ["next", 2]], "stop 0: nobody wanted it")
	assert_eq(service.alighting_at(2), 2, "they get off at the next one")
	bus.log.clear()
	_drive(2)
	assert_true(["stop"] in bus.log, "and press again")
	bus.open = true
	_wait(10.0)
	assert_eq(service.report.stops.map(func(s: Dictionary) -> int: return s.state),
		[StopService.State.PASSED, StopService.State.MISSED, StopService.State.SERVED])


func test_passing_the_last_stop_ends_the_run() -> void:
	_start(2, PackedInt32Array([0, 60]))
	_drive(1, 20.0)
	assert_eq(events.back(), ["finished"])
	assert_true(service.finished)
	service.abort()
	assert_eq(events.count(["finished"]), 1)


func test_first_stop_missing_in_the_map_data() -> void:
	_start(3, PackedInt32Array(), -1, {"stop_m": 319.0, "zone_end": 12.0}, 0)
	assert_eq([service.stops.states[0], service.next_stop], [StopService.State.UNAVAILABLE, 1])
	assert_near(service.stops.stop_m[1], 319.0, 1e-3, "where the bus was placed for it, not projected again")
	assert_near(service.stops.zone_of(1).y, 331.0, 1e-3, "reaches to the bus")
	assert_near(service.stops.stop_m[2], 620.0, 1e-3)
	_tile_joins()
	_wait(0.05)
	assert_near(service.stops.stop_m[1], 319.0, 1e-3)
	_place(1, 10.0)
	_wait(0.1)
	bus.open = true
	_wait(0.1)
	assert_eq(service.at_stop, 1)


func test_last_stop_missing_in_the_map_data() -> void:
	_start(3, PackedInt32Array())
	world.region.found[2] = -1
	service.stops.states[2] = StopService.State.UNAVAILABLE
	service.flow._aboard[1] = 1
	service.flow._aboard[2] = 3
	service.flow.total = 4
	service.flow._waiting[1] = [2]
	bus.log.clear()
	_drive(1)
	assert_true(["stop"] in bus.log, "they press for the last stop there is")
	assert_eq([service.alighting_at(1), service.waiting(1)], [4, 0])
	bus.open = true
	_wait(20.0)
	assert_eq([service.aboard(), service.finished], [0, true])
	assert_true(service.report.stops[1].demanded)
	assert_eq(service.report.stops[1].alighted, 4)


func test_missing_the_last_stop_there_is() -> void:
	_start(3, PackedInt32Array())
	service.stops.states[2] = StopService.State.UNAVAILABLE
	service.flow._aboard[2] = 3
	service.flow.total = 3
	_drive(1, 20.0)
	assert_true(["missed", 1] in events)
	assert_true(service.finished and service.report.stops[1].demanded)


func test_leaving_the_last_stop_early() -> void:
	_start(2, PackedInt32Array([0, 600]))
	service.flow._aboard[1] = 60
	service.flow.total = 60
	_drive(1)
	bus.open = true
	_wait(0.1)
	var dev: float = service.report.stops[1].deviation
	_wait(30.0)
	_drive(1, 30.0)
	assert_true(service.finished)
	assert_near(service.report.stops[1].deviation, dev, 1e-6, "by arrival")
	assert_true(is_nan(service.report.stops[1].departure))
	game().settings.service_realism = "easy"
	game().settings_changed.emit()
	assert_eq(service.report.level, "normal", "a finished report stays as it is")


func test_at_stop_for_the_displays() -> void:
	_start()
	bus.log.clear()
	_drive(0, 100.0)
	assert_eq(bus.log.filter(func(e: Array) -> bool: return e[0] == "at"), [["at", false]])
	bus.log.clear()
	_drive(1)
	assert_eq(bus.log.filter(func(e: Array) -> bool: return e[0] == "at"), [["at", true]], "in the zone, doors still closed")
	bus.open = true
	_wait(5.0)
	bus.open = false
	bus.speed = 2.0
	bus.log.clear()
	_wait(0.05)
	assert_eq(bus.log, [["next", "Halt 2", 2], ["at", false]], "the next stop is announced: not in its zone")
	_drive(2)
	bus.open = true
	bus.log.clear()
	_wait(10.0)
	assert_true(service.finished)
	assert_eq(bus.log.back(), ["at", false], "the run is over")


func test_line_turns_out_to_end_here() -> void:
	_start(3, PackedInt32Array())
	service.flow._aboard[1] = 1
	service.flow._aboard[2] = 5
	service.flow.total = 6
	_drive(1)
	bus.open = true
	_wait(10.0)
	assert_true(service.exchange_finished())
	world.region.found[2] = -1
	world.tile.routes[0].points[-1][2] -= 1.0
	service._bound[2] = NAN
	_tile_joins()
	_wait(0.05)
	assert_eq(service.stops.states[2], StopService.State.AHEAD, "its tile is not there yet")
	assert_eq(service.alighting_at(1), 0)
	world.missing = ["another"]
	_wait(0.1)
	world.missing = [service._tile_of(2)]  # as many as before
	_wait(0.1)
	assert_eq(service.stops.states[2], StopService.State.UNAVAILABLE, "its tile cannot be had")
	assert_false(service.exchange_finished() or service.finished, "five more want to get off")
	_wait(15.0)
	assert_eq([service.aboard(), service.finished, service.report.stops[1].alighted], [0, true, 6])
	assert_eq(events.count(["done", 1]), 1)


func test_abort() -> void:
	_start()
	service.flow._waiting[0] = [1, 2]
	bus.open = true
	_wait(3.0)
	service.abort()
	assert_eq(events, [["served", 0], ["done", 0], ["finished"]])
	assert_false(service.report.complete)
	assert_eq(service.report.stops[0].boarded, 1)


func test_doors_outside_a_zone() -> void:
	_start()
	_drive(0, 100.0)
	bus.open = true
	_wait(1.0)
	bus.open = false
	_wait(1.0)
	assert_eq(service.report.doors_outside, 1)


func test_without_a_timetable() -> void:
	_start(3, PackedInt32Array())
	assert_true(is_nan(service.deviation()) and is_nan(service.scheduled(1)))
	bus.open = true
	_wait(2.0)
	_drive(2, 20.0)
	assert_false(service.report.timetable)
	assert_eq(service.report.score(), -1)
	assert_true(is_nan(service.report.stops[0].deviation))


func test_deviation_on_the_way() -> void:
	_start()
	bus.open = true
	_wait(70.0)
	assert_near(service.deviation(), 70.05, 0.2, "at the stop: against its departure")
	bus.open = false
	bus.speed = 5.0
	_wait(0.05)
	assert_near(service.deviation(), 70.1, 0.2)
	_wait(100.0)
	assert_near(service.deviation(), 110.1, 0.3, "the next stop's time has passed")


func test_automatic_doors_on_easy() -> void:
	game().settings.service_realism = "easy"
	_start()
	service.flow._waiting[0] = [1]
	service.timetable.shift(30.0)
	_wait(0.2)
	assert_true(["doors", true] in bus.log, "someone waits: opened")
	_wait(15.0)
	assert_true(service.exchange_finished())
	assert_false(["doors", false] in bus.log, "not before the departure time")
	_wait(20.0)
	assert_true(["doors", false] in bus.log)
	bus.log.clear()
	service.flow._aboard[1] = 0
	service.flow.total = 0
	_drive(1)
	_wait(2.0)
	assert_false(["doors", true] in bus.log, "nobody wants this stop")
	_drive(2)
	_wait(15.0)
	assert_true(service.finished)
	assert_eq(bus.log.filter(func(e: Array) -> bool: return e[0] == "doors"), [["doors", true], ["doors", false]],
		"closed again at the last stop")


func test_easy_opens_again_when_closed_too_soon() -> void:
	game().settings.service_realism = "easy"
	_start()
	service.flow._waiting[0] = [1, 2, 2, 2, 2]
	_wait(5.0)
	bus.open = false
	bus.log.clear()
	_wait(30.0)
	assert_eq(service.waiting(0), 0, "all of them got in")
	assert_eq(bus.log[0], ["doors", true])


func test_door_key_hint_when_the_bus_ignores_the_request() -> void:
	_start()
	bus.deaf = true
	game().settings.service_realism = "easy"
	game().settings_changed.emit()
	service.flow._waiting[0] = [1]
	_wait(1.0)
	assert_eq(service.door_hint, "", "doors may be slow")
	_wait(6.0)
	assert_eq(service.door_hint, "open")
	bus.open = true
	_wait(0.1)
	assert_eq(service.door_hint, "")
	_wait(70.0)
	assert_eq(service.door_hint, "close")
	bus.open = false
	_wait(0.1)
	assert_eq(service.door_hint, "")


## The map data below the bus is late: TileWorld holds the bus, the player cannot help it.
func test_the_run_waits_while_the_ground_guard_holds_the_bus() -> void:
	_start()
	_drive(0, 40.0)
	bus.speed = 10.0
	_wait(2.0)
	var now := service.now
	world.ground_hold_s = 0.05
	bus.speed = 0.0
	_wait(30.0)
	assert_near(service.now, now, 1e-6, "loading time is not lateness")
	world.ground_hold_s = 0.0
	bus.speed = 10.0  # released with its old speed
	_wait(2.0)
	assert_near(service.now, now + 2.0, 0.06)
	assert_eq(service.comfort.events, 0)


func test_no_comfort_event_from_a_hold() -> void:
	for level in ["normal", "realistic"]:
		for speed in [0.4, 0.9, 5.0, 14.0]:
			for put_back in [false, true]:
				game().settings.service_realism = level
				_start()
				_drive(0, 60.0)
				_wait(5.0)
				service.comfort.events = 0
				bus.speed = speed
				service.comfort.interrupt()  # the test's own jump to this speed
				_wait(3.0)
				world.ground_hold_s = 0.05
				bus.speed = 0.0
				_wait(3.0)
				world.ground_hold_s = 0.0
				if put_back:  # back on the last ground, standing; its wheels run down (get_speed)
					bus.position.z += 15.0
					bus.speed = speed
					for k in 10:
						bus.speed -= speed / 10.0
						_wait(0.1)
				else:
					bus.speed = speed
				_wait(5.0)
				assert_eq(service.comfort.events, 0, "%s, %.1f m/s, put back: %s" % [level, speed, put_back])
				world.free()


func test_report_during_a_stop_counts_who_boarded_so_far() -> void:
	_start()
	service.flow._waiting[0] = [1, 2]
	bus.open = true
	_wait(10.0)
	assert_eq(service.at_stop, 0)
	assert_eq(service.current_report().stops[0].boarded, 2)


func test_hard_braking_after_a_hold_still_counts() -> void:
	_start()
	_drive(0, 60.0)
	world.ground_hold_s = 0.05
	_wait(1.0)
	world.ground_hold_s = 0.0
	bus.speed = 12.0
	_wait(3.0)
	while bus.speed > 0.5:
		bus.speed -= 0.25  # 5 m/s²
		_wait(0.05)
	assert_eq(service.comfort.events, 1)


func test_level_changed_on_the_way() -> void:
	_start()
	game().settings.service_realism = "easy"
	game().settings_changed.emit()
	game().settings.service_realism = "realistic"
	game().settings_changed.emit()
	assert_eq(service.report.level, "easy", "counts for the easiest level driven")
	assert_near(service.comfort.limit_long, 2.0, 1e-6, "the rules follow at once")


func test_stops_bind_while_tiles_stream_in() -> void:
	_start(3, PackedInt32Array(), 1)
	assert_true(is_nan(service.stops.stop_m[1]))
	assert_true(service.waiting_area(1).is_empty())
	_load(3, 3)
	world.route_changed.emit()
	_wait(0.05)
	assert_near(service.stops.stop_m[1], 320.0, 0.01)
	assert_near(service.stops.stop_m[2], 620.0, 0.01)
	var first := service.waiting_area(0)
	world.tile.stops = []  # its tile is gone: what is bound stays
	world.region.found = [-1, -1, -1]
	world.route_changed.emit()
	_wait(0.05)
	assert_near(service.stops.stop_m[2], 620.0, 0.01)
	assert_eq(service.waiting_area(0), first)


func test_stop_skipped_too_soon_comes_back() -> void:
	_start(4, PackedInt32Array(), 1)
	# Tile "a" is there but the road to stop 1 is not: "not in the map data" for now.
	service._variant.stop_m = PackedInt32Array([1000, 1300, 1600, 1900])
	service.stops.states[1] = StopService.State.UNAVAILABLE
	bus.open = true
	_wait(1.0)
	bus.open = false
	bus.speed = 5.0
	_wait(0.1)
	assert_eq(service.next_stop, 2)
	_load(4, 4)
	world.route_changed.emit()
	_wait(0.1)
	assert_eq(service.next_stop, 1)
	assert_near(service.stops.stop_m[3], 920.0, 0.1, "the catalogue counts from further back")


func test_waiting_area() -> void:
	_start()
	assert_vec_near(service.waiting_area(0).position, Vector3(LANE + 3.0, 0.0, -20.0), 1e-3, "3 m right of the lane")
	assert_near(service.waiting_area(0).heading, PI / 2.0, 1e-3, "facing the road (west)")
	assert_eq(service._boarding[0], BoardingRules.ALL)
	world.poles = {101: [Vector3(-6.0, 0.0, -320.0), Vector3(6.5, 0.0, -322.0)]}
	service._bound.fill(NAN)
	_tile_joins()
	_wait(0.05)
	assert_vec_near(service.waiting_area(1).position, Vector3(6.5, 0.0, -322.0), 1e-3, "the pole on the right side")
	assert_near(service.stops.pole_m[1], 322.0, 1e-3)
	assert_true(is_nan(service.stops.pole_m[0]), "no pole")
	# Tile data (WP-S1): platform and side per stop.
	world.tile.stops.append({"osm_id": 555, "name": "", "tile": "a", "position": [-4.0, 0.0, -621.0]})
	world.tile.routes[0].stop_links = {102: [-555, "left"]}
	service._bound.fill(NAN)
	_tile_joins()
	_wait(0.05)
	assert_eq(service.stops.sides[2], "left")
	assert_vec_near(service.waiting_area(2).position, Vector3(-4.0, 0.0, -621.0), 1e-3)


func test_pole_and_side_from_a_later_tile() -> void:
	_start(3, PackedInt32Array())
	assert_true(is_nan(service.stops.pole_m[1]))
	world.poles[101] = [Vector3(LANE + 3.0, 0.0, -310.0)]
	_tile_joins()
	_wait(0.05)
	assert_near(service.stops.pole_m[1], 310.0, 0.1)
	assert_near(service.waiting_area(1).position.z, -310.0, 0.1)
	world.poles.clear()
	world.tile.routes[0].stop_links = {102: [0, "left"]}
	_tile_joins()
	_wait(0.05)
	assert_near(service.stops.pole_m[1], 310.0, 0.1, "its tile left: the stop keeps the place")
	assert_eq(service.stops.sides[2], "left")
	assert_near(service.waiting_area(2).position.x, LANE - 3.0, 0.1)
	world.tile.routes[0].stop_links = {102: [0, "right"]}
	world.joined.erase("t0")
	world.route_changed.emit()
	_wait(0.05)
	assert_eq(service.stops.sides[2], "left", "nothing new was loaded: not even looked at")


func test_tile_that_joins_again() -> void:
	_start(3, PackedInt32Array())
	_tile_joins()
	_wait(0.05)
	var again: Array = world.joined.duplicate()
	world.joined.clear()
	world.route_changed.emit()
	_wait(0.05)
	world.poles[102] = [Vector3(LANE + 3.0, 0.0, -610.0)]
	world.joined = again
	world.route_changed.emit()
	_wait(0.05)
	assert_near(service.stops.pole_m[2], 610.0, 0.1)


func test_stop_request_when_the_line_ends_at_the_next_stop() -> void:
	_start(3, PackedInt32Array())
	service.flow._aboard[2] = 5
	service.flow.total = 5
	_drive(0, 100.0)
	assert_eq(service.next_stop, 1)
	world.region.found[2] = -1
	service._bound[2] = NAN
	world.missing = [service._tile_of(2)]
	_wait(0.05)
	assert_eq(service.alighting_at(1), 5)
	bus.log.clear()
	_drive(1)
	assert_eq(bus.log.count(["stop"]), 1)
	assert_eq(events.count(["missed", 1]), 0)


func test_only_the_stops_own_pole_counts() -> void:
	_start()
	world.poles = {100: [Vector3(6.5, 0.0, -46.0)],  # 26 m away
		101: [Vector3(-3.0, 0.0, -318.0)],  # the opposite direction's
		102: [Vector3(6.5, 0.0, -605.0)]}
	service._bound.fill(NAN)
	_tile_joins()
	_wait(0.05)
	assert_true(is_nan(service.stops.pole_m[0]) and is_nan(service.stops.pole_m[1]))
	assert_near(service.stops.pole_m[2], 605.0, 1e-3)
	# A pole nearer to the stop before is not this stop's.
	world.tile.stops[2].position = [0.0, 0.0, -340.0]
	world.poles = {102: [Vector3(6.5, 0.0, -325.0)]}
	service._bound.fill(NAN)
	_tile_joins()
	_wait(0.05)
	assert_true(is_nan(service.stops.pole_m[2]))


func test_serving_at_a_pole_before_the_stop_point() -> void:
	_start()
	world.poles = {101: [Vector3(6.5, 0.0, -304.5)]}
	service._bound.fill(NAN)
	_tile_joins()
	_wait(0.05)
	_drive(1, -15.5)
	bus.open = true
	_wait(1.0)
	assert_eq([service.at_stop, service.report.doors_outside], [1, 0])


func test_moved_game_clock_makes_nobody_late() -> void:
	_start()
	var clock := Node.new()
	var script := GDScript.new()
	script.source_code = "extends Node\nvar unix_utc := 0.0\n"
	script.reload()
	clock.set_script(script)
	clock.add_to_group("game_clock")
	add_to_tree(clock)
	service.now = service._game_clock()
	service.timetable = Timetable.new(PackedInt32Array([0, 60, 120]), 3, service.now)
	_wait(1.0)
	var before := service.deviation()
	var shown := service.scheduled(1)
	clock.unix_utc += 3600.0
	_wait(0.05)
	assert_near(service.deviation(), before, 0.1)
	assert_near(service.scheduled(1), shown + 3600.0, 1e-3, "the shown times move along")


func test_guidance_to_the_next_stop() -> void:
	var K := RouteGuide.Kind
	_start()
	service.track.set_route({"points": [[0, 0, 0], [0, 0, -200], [100, 0, -200], [100, 0, -700]], "lane_offsets": [], "end": "end"})
	service.guide = RouteGuide.new()
	service.guide.update(service.track)
	service._bound = PackedFloat32Array([20.0, 250.0, 700.0])
	bus.position = Vector3(0, 0, -100.0 + 5.2)
	service._step(0.05)
	assert_eq(service.next_stop, 1)
	var g := service.guidance()
	assert_eq(g.kind, K.TURN)
	assert_near(g.distance, 100.0, 1.0)
	assert_near(rad_to_deg(g.angle), 90.0, 2.0, "right")
	service._bound[1] = 180.0  # the stop comes shortly before the turn: nobody may want it
	assert_near(service.guidance().distance, 100.0, 1.0)
	service.guide.turns[0].m = 290.0
	service.guide.turns[0].end = 290.0
	assert_eq(service.guidance().kind, K.STRAIGHT, "far past the stop: later")
	service.guide.turns.clear()
	bus.rotation.y = PI
	bus.position = Vector3(0, 0, -100.0 - 5.2)
	service._step(0.05)
	assert_eq(service.guidance().kind, K.WRONG_WAY)
	bus.rotation.y = 0.0
	bus.position = Vector3(-25, 0, -100.0 + 5.2)
	service._step(0.05)
	g = service.guidance()
	assert_eq(g.kind, K.OFF_ROUTE)
	assert_near(rad_to_deg(g.angle), 90.0, 2.0, "the route is to the right")
	assert_near(g.distance, 25.0, 0.5)
	bus.position.x = -15.0
	service._step(0.05)
	assert_eq(service.guidance().kind, K.OFF_ROUTE, "not back yet")
	bus.position.x = -5.0
	service._step(0.05)
	assert_eq(service.guidance().kind, K.STRAIGHT)
	service.finished = true
	assert_eq(service.guidance(), {})


func test_stop_marker_only_near_the_next_stop() -> void:
	_start()
	assert_false(StopMarker.shown(service), "standing in the zone of the first stop")
	_place(1, -200.0)
	service._step(0.05)
	assert_false(StopMarker.shown(service), "too far")
	_place(1, -100.0)
	service._step(0.05)
	assert_true(StopMarker.shown(service))
	game().settings.route_guidance = "arrow"
	assert_true(StopMarker.shown(service))
	game().settings.route_guidance = "off"
	assert_false(StopMarker.shown(service))
	game().settings.route_guidance = "line"


## An arc of `turn` degrees (right +) and `radius`, with `before` m of straight road ahead of it.
func _arc(turn: float, radius: float, before := 0.0) -> Array:
	var pts := [[0.0, 0.0, 0.0]]
	var at := Vector2(0.0, -before)
	var dir := Vector2.UP
	if before > 0.0:
		pts.append([at.x, 0.0, at.y])
	for k in 12 if turn != 0.0 else 0:
		dir = dir.rotated(deg_to_rad(turn / 24.0))
		at += dir * radius * deg_to_rad(absf(turn)) / 12.0
		dir = dir.rotated(deg_to_rad(turn / 24.0))
		pts.append([at.x, 0.0, at.y])
	at += dir * 400.0
	pts.append([at.x, 0.0, at.y])
	return pts


## A line start on the route `pts` at its point `at`, as TileWorld does it; people wait there. The second
## stop lies at the end.
func _start_on(pts: Array, at := 0, lanes := LANE) -> void:
	_start(2)
	world.queue_free()
	var stops: Array = world.tile.stops
	stops[0].position = pts[at]
	stops[1].position = pts[-1]
	var tile := {"stops": stops, "routes": [{"points": pts, "lane_offsets": pts.map(func(_p: Array) -> float: return lanes), "end": "end"}]}
	var start := world.store_start
	world = FakeWorld.new()
	world.store_start = start
	world.tile = tile
	world.region.found = [0, 1]
	bus = FakeBus.new()
	world.add_child(bus)
	var pose := StoreStart.pose_at_stop(tile.routes[0], Vector3(pts[at][0], pts[at][1], pts[at][2]))
	bus.transform = Transform3D(Basis(Vector3.UP, pose.heading), pose.position)
	service = PassengerService.new()
	service.setup(world, bus, pose)
	service.set_physics_process(false)
	service.stop_served.connect(func(i: int, _d: float) -> void: events.append(["served", i]))
	service.stop_missed.connect(func(i: int) -> void: events.append(["missed", i]))
	world.add_child(service)
	add_to_tree(world)
	events = []


## Drives `m` metres along the route from where the front door is.
func _follow(m: float) -> void:
	bus.speed = 8.0
	var from := service.route_m
	for k in range(0, int(m), 2):
		var p := service.track.at(from + k)
		bus.transform = Transform3D(Basis.looking_at(p.forward), p.position - p.forward * 5.2)
		_wait(0.25)
	bus.speed = 0.0


## The maintainer's test drive, line 33 from Pleschinger See: the start lies in a turning loop.
func test_people_get_in_where_the_line_starts() -> void:
	for turn in [0.0, 200.0, -200.0, 90.0, -90.0]:
		for radius in [9.0, 14.0, 30.0]:
			for before in [0.0, 6.0, 300.0]:  # the last: the line starts at a stop in the middle of the route
				var what := "%d° r %d after %d m" % [turn, radius, before]
				_start_on(_arc(turn, radius, before), 1 if before > 0.0 else 0)
				service._physics_process(0.05)
				service.flow._waiting[0] = [1, 1]
				assert_eq(service.next_stop, 0, what)
				assert_near(service._beside, 0.0, 0.1, what + ": the front door is in the lane")
				bus.open = true
				_wait(15.0)
				assert_eq([service.at_stop, service.aboard()], [0, 2], what)
				bus.open = false
				_follow(60.0)
				assert_eq([events, service.next_stop], [[["served", 0]], 1], what)


func test_the_start_faces_along_the_route_wherever_the_front_door_is() -> void:
	for turn in [0.0, 90.0, -90.0]:
		for door_z in [-5.2, -2.0, -0.5, -0.05, 0.0, 0.05, 0.5, 2.5, 4.0]:  # behind the vehicle's origin: a bus with a centre door only
			var pts := _arc(turn, 30.0, 100.0)
			var route := {"points": pts, "lane_offsets": pts.map(func(_p: Array) -> float: return LANE)}
			var pose := StoreStart.pose_at_stop(route, Vector3(0.0, 0.0, -100.0), door_z)
			var what := "%d°, door at %.2f m" % [turn, door_z]
			var forward := Vector3.FORWARD.rotated(Vector3.UP, pose.heading)
			assert_true(forward.dot(Vector3.FORWARD) > 0.9, what + ": looks along the route")
			var track := RouteTrack.new()
			track.set_route(route)
			var q := track.project(pose.position - forward * door_z)
			assert_near(q.lateral, 0.0, 0.05, what + ": the door is in the lane")


func test_a_start_beside_the_zone_still_serves_the_first_stop() -> void:
	for off: Vector2 in [Vector2(2.5, 0.0), Vector2(-2.5, 0.0), Vector2(0.0, 14.0), Vector2(0.0, -8.0), Vector2(2.0, 9.0)]:
		_start_on(_arc(0.0, 30.0, 100.0), 1)
		bus.position += Vector3(off.x, 0.0, off.y)
		service._physics_process(0.05)
		service.flow._waiting[0] = [1]
		bus.open = true
		_wait(20.0)
		assert_eq([service.at_stop, service.aboard()], [0, 1], "%s m off" % off)


## Leaving the start without opening the doors: no message and no penalty, the people stay behind.
func test_driving_off_from_the_start_with_closed_doors() -> void:
	_start_on(_arc(90.0, 14.0))
	service._physics_process(0.05)
	service.flow._waiting[0] = [1]
	_follow(60.0)
	assert_eq([events, service.next_stop, service.waiting(0)], [[], 1, 1])
	service.abort()
	var first: Dictionary = service.report.stops[0]
	assert_eq([first.state, first.demanded], [StopService.State.PASSED, true])
	assert_eq(preload("res://menu/run_summary_screen.gd").stop_cells(service.report, first)[-1], "nicht bedient")
	assert_eq(service.report.count(StopService.State.MISSED), 0)
