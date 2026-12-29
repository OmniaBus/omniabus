extends "res://tests/framework/test_case.gd"
## Pure logic of the passenger service (game/service/, ADR 0020): timetable, boarding rules, demand,
## boarding times, stop requests, comfort, score.

const Fixture := preload("res://tests/unit/fixtures/catalogue_fixture.gd")
const S := StopService.State


func before_each() -> void:
	DirAccess.remove_absolute(ProjectSettings.globalize_path(RunReport.PATH))


# --- Catalogue fields ------------------------------------------------------------------------

func test_catalogue_timetable_fields() -> void:
	var lines: Array = Fixture.parsed_testland().lines
	var v: Dictionary = {}
	for l: Dictionary in lines:
		for x: Dictionary in l.variants:
			v[x.relation] = x
	assert_eq(v[4002].stop_m, PackedInt32Array([0, 1400, 5100]))
	assert_eq(v[4002].run_s, PackedInt32Array([0, 170, 560]))
	assert_eq(v[4002].stop_weight, PackedFloat32Array([2.5, 1.0, 0.5]))
	assert_true(v[4001].run_s.is_empty() and v[4001].stop_m.is_empty() and v[4001].stop_weight.is_empty(), "absent")


func test_malformed_timetable_fields_only_lose_themselves() -> void:
	for bad: Array in [["run_s", [0, 170]], ["run_s", [0, 170, 160]], ["run_s", [0, 1.5, 3]], ["run_s", "x"],
			["stop_m", [-1, 2, 3]], ["stop_m", [0, null, 3]], ["stop_weight", [1, -1, 1]], ["stop_weight", [1, "a", 1]], ["stop_weight", [1e39, 1, 1]]]:
		var data := Fixture.testland()
		data.lines[1].variants[1][bad[0]] = bad[1]
		var parsed := Fixture.parsed_testland(data)
		assert_false(parsed.is_empty(), "%s: the country still loads" % [bad])
		var variant: Dictionary = {}
		for l: Dictionary in parsed.lines:
			for x: Dictionary in l.variants:
				if x.relation == 4002:
					variant = x
		assert_true(variant[bad[0]].is_empty(), "%s: unknown" % [bad])


# --- Timetable -------------------------------------------------------------------------------

func test_timetable_starts_at_the_next_full_minute() -> void:
	var t := Timetable.new(PackedInt32Array([0, 170, 560]), 3, 43201.0)
	assert_true(t.available())
	assert_near(t.scheduled(0), 43260.0, 1e-6)
	assert_near(t.scheduled(2), 43820.0, 1e-6)
	assert_near(t.deviation(1, 43440.0), 10.0, 1e-6)
	assert_near(Timetable.new(PackedInt32Array([0, 1]), 2, 43200.0).start, 43200.0, 1e-6, "already a full minute")
	t.shift(3600.0)
	assert_near(t.scheduled(0), 46860.0, 1e-6, "the clock was moved: the timetable moves along")


func test_run_without_timetable() -> void:
	for t: Timetable in [Timetable.new(PackedInt32Array(), 3, 0.0), Timetable.new(PackedInt32Array([0, 1]), 3, 0.0)]:
		assert_false(t.available())
		assert_true(is_nan(t.scheduled(0)) and is_nan(t.deviation(1, 50.0)))
	assert_eq(Timetable.deviation_text(NAN), "")
	assert_eq(Timetable.clock_text(NAN), "")
	assert_near(Timetable.beyond_band(NAN), 0.0, 0.0)


func test_deviation_band_and_texts() -> void:
	assert_near(Timetable.beyond_band(180.0), 0.0, 1e-6)
	assert_near(Timetable.beyond_band(240.0), 60.0, 1e-6)
	assert_near(Timetable.beyond_band(-30.0), 0.0, 1e-6)
	assert_near(Timetable.beyond_band(-90.0), -60.0, 1e-6)
	assert_eq(Timetable.deviation_text(125.0), "+2:05")
	assert_eq(Timetable.deviation_text(-40.0), "−0:40")
	assert_eq(Timetable.deviation_text(0.2), "0:00")
	assert_eq(Timetable.clock_text(86400.0 * 3 + 50820.0), "14:07")


# --- Boarding rules --------------------------------------------------------------------------

func test_boarding_rule_by_region() -> void:
	assert_eq(BoardingRules.rule(["at", "at.ooe", "at.ooe.linz"]), BoardingRules.ALL, "Linz: decision 5")
	assert_eq(BoardingRules.rule([]), BoardingRules.ALL, "builtin")
	var table := {"builtin": "all", "xx": "front", "xx.town": "all"}
	assert_eq(BoardingRules.rule(["xx", "xx.village"], table), "front", "inherited from the country")
	assert_eq(BoardingRules.rule(["xx", "xx.town"], table), "all", "the most specific key wins")
	assert_true(BoardingRules.boards_at("all", 2))
	assert_true(BoardingRules.boards_at("front", 0))
	assert_false(BoardingRules.boards_at("front", 1))


func test_seconds_per_passenger() -> void:
	assert_near(BoardingRules.board_seconds("all", "normal", false), 1.5, 1e-6)
	assert_near(BoardingRules.board_seconds("all", "easy", false), 0.75, 1e-6)
	assert_near(BoardingRules.board_seconds("all", "normal", true), 1.35, 1e-6, "kneeling")
	assert_near(BoardingRules.board_seconds("all", "realistic", false), 1.5, 1e-6, "Linz: no check at the door")
	assert_near(BoardingRules.board_seconds("front", "realistic", false), 2.5, 1e-6, "ticket check")
	assert_near(BoardingRules.board_seconds("front", "normal", false), 1.5, 1e-6)
	assert_near(BoardingRules.alight_seconds("realistic", false), 1.5, 1e-6)


# --- Demand ----------------------------------------------------------------------------------

func _flow(hour := 17, ids := [11, 12, 13, 14, 15], weights := PackedFloat32Array()) -> PassengerFlow:
	return PassengerFlow.new(38, ids, weights, "2026-12-29", hour)


func test_same_run_same_passengers() -> void:
	var a := _flow()
	var b := _flow()
	var other := 0
	for i in 5:
		assert_eq(a._waiting[i], b._waiting[i], "stop %d" % i)
		other += 1 if a._waiting[i] != _flow(16)._waiting[i] else 0
	assert_true(other > 0, "another hour, other people")
	var tomorrow := PassengerFlow.new(38, [11, 12, 13, 14, 15], PackedFloat32Array(), "2026-12-30", 17)
	assert_true(range(5).any(func(i: int) -> bool: return a._waiting[i] != tomorrow._waiting[i]), "another day")
	assert_eq(a.waiting(4), 0, "nobody gets on at the last stop")


func test_demand_follows_hour_and_weight() -> void:
	var ids := range(1, 401)
	var weights := PackedFloat32Array()
	for i in 400:
		weights.append(3.0 if i % 2 == 0 else 1.0)
	var f := PassengerFlow.new(1, ids, weights, "2026-12-29", 7)
	var night := PassengerFlow.new(1, ids, weights, "2026-12-29", 2)
	var heavy := 0
	var light := 0
	var at_night := 0
	for i in 399:
		if i % 2 == 0:
			heavy += f.waiting(i)
		else:
			light += f.waiting(i)
		at_night += night.waiting(i)
		for to: int in f._waiting[i]:
			if to <= i or to > 399:
				fail("destination %d from stop %d" % [to, i])
	assert_between(float(heavy) / light, 2.5, 3.6, "3:1 weights")
	assert_between((heavy + light) / 399.0, 4.5, 5.6, "2.8 × 1.8 at the morning peak")
	assert_true(at_night * 10 < heavy + light, "hardly anyone at night")


func test_board_alight_and_carry_over() -> void:
	var f := _flow()
	f._waiting[0] = [2, 2, 4]
	f.capacity = 2
	assert_true(f.board(0) and f.board(0))
	assert_false(f.board(0), "full")
	assert_eq([f.waiting(0), f.total, f.alighting(2)], [1, 2, 2])
	assert_true(f.alight(2))
	f.carry_over(2, 3)
	assert_eq([f.total, f.alighting(2), f.alighting(3)], [1, 0, 1], "missed the stop: off at the next one")
	assert_false(f.alight(2))
	f._aboard[4] = 3
	f.carry_over(4, 5)
	assert_eq(f.alighting(4), 3, "nowhere to go after the last stop")


# --- Exchange --------------------------------------------------------------------------------

func _log(x: PassengerExchange) -> Array:
	var out := []
	x.alighting.connect(func(i: int, d: int, n: int, s: float) -> void: out.append(["off", i, d, n, snappedf(s, 0.01)]))
	x.boarding.connect(func(i: int, d: int, n: int, s: float) -> void: out.append(["on", i, d, n, snappedf(s, 0.01)]))
	x.done.connect(func(i: int) -> void: out.append(["done", i]))
	return out


func _run(x: PassengerExchange, seconds: float, doors: Dictionary) -> float:
	var t := 0.0
	while t < seconds and not x.finished:
		x.update(0.05, doors)
		t += 0.05
	return t


func test_exchange_splits_over_the_doors() -> void:
	var f := _flow()
	f._waiting[1] = [2, 2, 3, 4]
	f._aboard[1] = 3
	f.total = 3
	var x := PassengerExchange.new(f)
	var events := _log(x)
	x.begin(1)
	var walk := 2.6  # m = 2 s
	var doors := {0: {"walk": walk, "boards": true}, 1: {"walk": walk, "boards": true}}
	var t := _run(x, 60.0, doors)
	assert_eq(events, [["off", 1, 0, 2, 3.0], ["on", 1, 0, 2, 6.0], ["off", 1, 1, 1, 1.5], ["on", 1, 1, 2, 4.65], ["done", 1]], "the walk starts when the doors open")
	assert_near(t, 0.3 + 6.0, 0.15, "settling + the slower door")
	assert_eq([x.boarded, x.alighted, f.total, f.waiting(1)], [4, 3, 4, 0])


func test_exchange_front_door_boarding() -> void:
	var f := _flow()
	f._waiting[1] = [2, 3]
	f._aboard[1] = 2
	f.total = 2
	var x := PassengerExchange.new(f)
	var events := _log(x)
	x.begin(1)
	_run(x, 60.0, {0: {"walk": 0.0, "boards": true}, 1: {"walk": 0.0, "boards": false}})
	assert_eq(events, [["off", 1, 0, 1, 1.5], ["on", 1, 0, 2, 4.5], ["off", 1, 1, 1, 1.5], ["done", 1]])


func test_exchange_door_closed_in_between() -> void:
	var f := _flow()
	f._waiting[1] = [2, 3, 4]
	var x := PassengerExchange.new(f)
	var events := _log(x)
	x.begin(1)
	var door := {0: {"walk": 0.0, "boards": true}}
	for k in 40:  # 2 s: one passenger is in
		x.update(0.05, door)
	assert_eq(x.boarded, 1)
	x.update(0.05, {})
	assert_false(x.finished, "two still wait")
	assert_eq(f.waiting(1), 2)
	_run(x, 30.0, door)
	assert_eq(events, [["on", 1, 0, 3, 4.5], ["on", 1, 0, 2, 3.0], ["done", 1]], "they queue again")
	assert_eq(x.boarded, 3)


func test_exchange_ends_when_the_bus_leaves_or_is_full() -> void:
	var f := _flow()
	f._waiting[1] = [2, 3, 4]
	f.capacity = 1
	var x := PassengerExchange.new(f)
	var events := _log(x)
	x.begin(1)
	_run(x, 30.0, {0: {"walk": 0.0, "boards": true}})
	assert_eq(events, [["on", 1, 0, 1, 1.5], ["done", 1]], "full: the others stay")
	x.begin(2)
	x.end()
	x.end()
	assert_eq(events.slice(2), [["done", 2]], "left early: told once")
	f._waiting[3] = []
	f._aboard[3] = 0
	x.begin(3)
	_run(x, 5.0, {0: {"walk": 0.0, "boards": true}})
	assert_eq(events.slice(3), [["done", 3]], "nobody there: done at once")


func test_exchange_door_opening_late_takes_its_share() -> void:
	var f := _flow()
	f._waiting[1] = [2, 2, 2, 2, 2, 2, 2, 2, 2, 2]
	f._aboard[1] = 10
	f.total = 10
	var x := PassengerExchange.new(f)
	var events := _log(x)
	x.begin(1)
	var one := {0: {"walk": 0.0, "boards": true}}
	for k in 20:
		x.update(0.05, one)
	var t := 1.0 + _run(x, 60.0, {0: {"walk": 0.0, "boards": true}, 1: {"walk": 0.0, "boards": true}})
	assert_eq(events.map(func(e: Array) -> Array: return e.slice(0, 4)), [["off", 1, 0, 10], ["on", 1, 0, 10],
		["off", 1, 0, 5], ["on", 1, 0, 5], ["off", 1, 1, 5], ["on", 1, 1, 5], ["done", 1]])
	assert_near(t, 1.0 + 0.3 + 15.0, 0.2)
	assert_eq([x.alighted, x.boarded], [10, 10])


func test_exchange_shares_out_anew_when_a_door_closes() -> void:
	var f := _flow()
	f._waiting[1] = range(41).map(func(_k: int) -> int: return 2)
	var x := PassengerExchange.new(f)
	var three := {0: {"walk": 0.0, "boards": true}, 1: {"walk": 0.0, "boards": true}, 2: {"walk": 0.0, "boards": true}}
	x.begin(1)
	for k in 20:
		x.update(0.05, three)
	three.erase(1)
	var t := 1.0 + _run(x, 60.0, three)
	assert_eq(x.boarded, 41)
	assert_near(t, 1.0 + 0.3 + 21 * 1.5, 0.3, "both open doors work to the end")


func test_exchange_in_a_nearly_full_bus() -> void:
	var f := _flow()
	f.capacity = 10
	f._aboard[1] = 3
	f._aboard[3] = 6
	f.total = 9
	f._waiting[1] = range(12).map(func(_k: int) -> int: return 2)
	var x := PassengerExchange.new(f)
	var announced := []
	x.boarding.connect(func(_i: int, d: int, n: int, _s: float) -> void: announced.append([d, n]))
	x.begin(1)
	_run(x, 60.0, {0: {"walk": 0.0, "boards": false}, 1: {"walk": 0.0, "boards": true}, 2: {"walk": 0.0, "boards": true}})
	assert_eq([x.alighted, x.boarded, f.total], [3, 4, 10])
	assert_eq(announced.slice(0, 2), [[1, 2], [2, 1]], "one seat is free: the one door 0 is still leaving is not yet")


func test_exchange_walk_starts_again_after_closing() -> void:
	var f := _flow()
	f._waiting[1] = [2]
	var x := PassengerExchange.new(f)
	var events := _log(x)
	x.begin(1)
	var door := {0: {"walk": 13.0, "boards": true}}
	for k in 100:
		x.update(0.05, door)
	x.update(0.05, {})
	for k in 8:
		x.update(0.05, door)
	assert_eq(events.size(), 2)
	assert_near(events[1][4], events[0][4], 0.01, "all 10 s of it")


func test_exchange_does_not_promise_taken_seats() -> void:
	var f := _flow()
	f._waiting[1] = [2, 2, 2, 2]
	f._aboard[1] = 4
	f._aboard[3] = 2
	f.total = 6
	f.capacity = 6
	var x := PassengerExchange.new(f)
	var events := _log(x)
	x.begin(1)
	_run(x, 60.0, {0: {"walk": 0.0, "boards": true}, 1: {"walk": 0.0, "boards": false}, 2: {"walk": 0.0, "boards": false}})
	assert_eq([x.alighted, x.boarded, f.total], [4, 4, 6])
	var announced := 0
	for e: Array in events:
		announced += e[3] if e[0] == "on" else 0
	assert_eq(announced, 4, "everyone announced got on: %s" % [events])


func test_exchange_settles_again_after_all_doors_closed() -> void:
	var f := _flow()
	f._waiting[1] = [2, 2]
	var x := PassengerExchange.new(f)
	var events := _log(x)
	var doors := {0: {"walk": 0.0, "boards": true}, 1: {"walk": 0.0, "boards": true}}
	x.begin(1)
	for k in 8:
		x.update(0.05, doors)
	x.update(0.05, {})
	events.clear()
	x.update(0.05, {0: doors[0]})
	assert_eq(events, [], "waits for the other door")
	for k in 8:
		x.update(0.05, doors)
	assert_eq(events, [["on", 1, 0, 1, 1.5], ["on", 1, 1, 1, 1.5]])


# --- Stop request, comfort ---------------------------------------------------------------------

func test_stop_request_time() -> void:
	var r := StopRequest.new()
	r.arm(true, 0.0)
	var t := 0.0
	while not r.update(0.1, 5000.0, 10.0) and t < 100.0:
		t += 0.1
	assert_near(t, 5.0, 0.2, "earliest")
	assert_false(r.update(100.0, 5000.0, 10.0), "only once")
	r.arm(true, 1.0)
	assert_near(StopRequest.notice_distance(10.0), 100.0, 1e-4, "50 + 30 + 20")
	assert_false(r.update(0.1, 101.0, 10.0))
	assert_true(r.update(0.1, 99.0, 10.0), "the last moment to stop comfortably")
	r.arm(true, 1.0)
	assert_true(r.update(0.1, 15.0, 0.0), "too close from the start: at the departure")
	r.arm(true, 1.0)
	assert_false(r.update(0.1, NAN, 10.0), "distance unknown: by time only")
	r.arm(false, 0.0)
	assert_false(r.update(100.0, 0.0, 0.0), "nobody gets off")


func test_comfort_events() -> void:
	var c := ComfortMeter.new()
	c.limit_long = 1.5
	c.limit_lat = 2.0
	var v := 14.0
	c.update(0.01, v, 0.0)
	for k in 300:  # 3 s at 2.5 m/s²
		v -= 0.025
		c.update(0.01, v, 0.0)
	assert_eq(c.events, 1, "one hard brake = one event")
	for k in 300:
		c.update(0.01, v, 0.0)
	for k in 300:
		c.update(0.01, v, 2.4 / v)
	assert_eq(c.events, 2, "a fast bend")
	for k in 300:
		c.update(0.01, v, 0.0)
	for k in 300:
		v = maxf(v - 0.012, 0.0)
		c.update(0.01, v, 0.0)
	assert_eq(c.events, 2, "1.2 m/s² is comfortable")
	c.update(0.01, 20.0, 0.0)
	c.update(0.01, 20.0, 0.0)
	assert_eq(c.events, 2, "a teleport is no jolt")
	c.events = 0
	for k in 800:  # hard for 1 s, soft for 0.6 s, hard again
		var a := 2.5 if k < 200 or (k >= 260 and k < 400) else (0.5 if k < 260 else 0.0)
		v = 20.0 if k == 0 else v - a * 0.01
		c.update(0.01, v, 0.0)
	assert_eq(c.events, 1, "easing off for a moment is the same brake")
	var off := ComfortMeter.new()
	assert_false(off.update(0.01, 0.0, 0.0) or off.update(0.01, -0.1, 0.0), "Einfach: off")


## Keys know only full throttle: pulling away with it (peak 3.1 m/s² with the default bus) must not
## cost a point at every stop.
func test_comfort_limits_fit_the_pedals() -> void:
	for spec in [["normal", 3.1, 0], ["normal", -2.9, 0], ["normal", -3.4, 1], ["realistic", 3.1, 1],
			["realistic", -1.7, 0]]:
		var c := ComfortMeter.new()
		c.limit_long = ServiceLevel.rules(spec[0]).comfort_long
		c.limit_lat = ServiceLevel.rules(spec[0]).comfort_lat
		var v := 12.0
		for k in 300:
			c.update(0.01, v, 0.0)
			v += spec[1] * 0.01
		assert_eq(c.events, spec[2], "%s, %.1f m/s²" % [spec[0], spec[1]])


# --- Report ------------------------------------------------------------------------------------

func _report(level := "normal", deviations := [0.0, 60.0, 240.0, 300.0]) -> RunReport:
	var r := RunReport.new()
	r.level = level
	r.timetable = true
	for k in deviations.size():
		r.add_stop("Stop %d" % k, k * 100.0)
		r.stops[k].deviation = deviations[k]
		r.stops[k].departure = k * 100.0 + deviations[k]
		r.stops[k].state = S.SERVED
		r.stops[k].boarded = 2
	return r


func test_score() -> void:
	var r := _report()
	assert_near(r.penalties().late, 4.0, 1e-4, "2 min beyond the band at the latest stop, once")
	assert_eq(r.score(), 96)
	r.stops[1].state = S.MISSED
	r.stops[2].state = S.PASSED
	r.doors_outside = 1
	r.comfort_events = 3
	assert_eq(r.score(), 96 - 10 - 5 - 3)
	r.level = "realistic"
	assert_eq(r.score(), 96 - 20 - 10 - 3)
	r.doors_outside = 50
	assert_eq(r.score(), 0, "never below 0")
	assert_eq(_report("normal", [-90.0, -90.0]).score(), 92, "a minute early twice")
	assert_eq(_report("realistic", [-90.0, -90.0]).score(), 84)
	var last := _report("normal", [0.0, -150.0])
	last.stops[1].departure = NAN
	assert_eq(last.score(), 100, "early at the terminus costs nothing")


func test_unscored_runs() -> void:
	assert_eq(_report("easy").score(), -1)
	var r := _report()
	r.timetable = false
	assert_eq(r.score(), -1, "ohne Fahrplan")


func test_runs_are_saved() -> void:
	assert_eq(RunReport.load_runs(), [])
	var r := _report()
	r.ref = "38"
	r.save(1000)
	r.save(2000)
	var runs := RunReport.load_runs()
	assert_eq(runs.size(), 2)
	for k in RunReport.KEEP:
		runs.append({"when": k})
	var cfg := ConfigFile.new()
	cfg.set_value("runs", "list", runs)
	cfg.save(RunReport.PATH)
	r.save(3000)
	assert_eq(RunReport.load_runs().size(), RunReport.KEEP, "the oldest are dropped")
	assert_eq(RunReport.load_runs().back().when, 3000)
	assert_eq([runs[1].when, runs[1].ref, runs[1].passengers, runs[1].score], [2000, "38", 8, 96])
