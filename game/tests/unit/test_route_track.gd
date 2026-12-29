extends "res://tests/framework/test_case.gd"
## RouteTrack and StopService (ADR 0020 §1): distances on the stitched route, stops bound in order
## on streets driven twice, and the state of every stop from ahead to served or missed.

const S := StopService.State


## A route along the given [x, z] corners, driven `lane` m right of the points.
func _track(corners: Array, lane := 0.0, end := "end") -> RouteTrack:
	var t := RouteTrack.new()
	t.set_route({"points": corners.map(func(c: Array) -> Array: return [float(c[0]), 0.0, float(c[1])]),
		"lane_offsets": corners.map(func(_c: Array) -> float: return lane), "end": end})
	return t


func _p(x: float, z: float) -> Vector3:
	return Vector3(x, 0.0, z)


func test_projection_on_the_lane() -> void:
	var t := _track([[0, 0], [0, -100], [0, -200]], 2.0)  # north, lane 2 m to the right (east)
	assert_near(t.length, 200.0, 1e-3)
	var q := t.project(_p(3.0, -150.0))
	assert_near(q.m, 150.0, 1e-3)
	assert_near(q.lateral, 1.0, 1e-3, "right of the lane centre")
	assert_near(t.project(_p(0.0, -20.0)).lateral, -2.0, 1e-3, "left of it")
	assert_near(t.project(_p(0.0, 30.0)).m, 0.0, 1e-3, "before the start")
	var a := t.at(50.0)
	assert_vec_near(a.position, _p(2.0, -50.0), 1e-3)
	assert_vec_near(a.forward, Vector3.FORWARD, 1e-5)
	assert_vec_near(a.right, Vector3.RIGHT, 1e-5)
	assert_near(t.project(_p(2.0, -150.0), 0.0, 100.0).m, 100.0, 1e-3, "limited to a window")


func test_lane_keeps_its_offset_through_a_bend() -> void:
	var t := _track([[0, 0], [0, -100], [100, -100]], 2.0)
	assert_near(t.project(_p(2.0, -95.0)).distance, 0.0, 1e-3)
	assert_near(t.project(_p(50.0, -98.0)).distance, 0.0, 1e-3)
	var u := _track([[0, 0], [0, -100], [0, 0]], 2.0)  # turning back on the spot
	assert_near(u.project(_p(2.0, -10.0)).distance, 0.0, 1.0)


func test_empty_route() -> void:
	var t := RouteTrack.new()
	t.set_route({})
	assert_true(t.is_empty())
	assert_true(is_nan(t.project_stops([_p(0, 0)])[0]))
	assert_eq(t.track(_p(0, 0)).distance, INF)
	t.at(5.0)


func test_tracking_keeps_the_pass() -> void:
	# Out and back on the same street, 3 m apart.
	var t := _track([[0, 0], [0, -500], [-3, -500], [-3, 0]])
	for z in range(0, 501, 10):
		assert_near(t.track(_p(-2.0, -z), Vector3.FORWARD).m, float(z), 5.0, "outbound, though nearer to the way back")
	for z in range(490, -1, -10):
		assert_near(t.track(_p(-1.4, -z), Vector3.BACK).m, 1003.0 - z, 5.0, "inbound")
	var jump := _track([[0, 0], [0, -500], [300, -500]])
	jump.track(_p(0, 0))
	assert_near(jump.track(_p(200.0, -501.0)).m, 700.0, 1e-3, "teleported: found again")
	assert_near(jump.track(_p(200.0, -400.0)).m, 780.0, 90.0)
	assert_near(jump.track(_p(190.0, -500.0)).m, 690.0, 1e-3, "beside the route for a while")


func test_growing_route_keeps_distances() -> void:
	var t := _track([[0, 0], [0, -100]], 0.0, "open")
	t.track(_p(0, -90))
	t.set_route({"points": [[0, 0, 0], [0, 0, -100], [0, 0, -300]], "lane_offsets": [0.0, 0.0, 0.0], "end": "end"})
	assert_near(t.track(_p(0, -110)).m, 110.0, 1e-3)
	assert_false(t.open_end)


func test_stops_in_order_on_a_street_driven_twice() -> void:
	var t := _track([[0, 0], [0, -500], [-6, -500], [-6, 0]])
	# Stop 1 lies nearer to the way back, stop 2 nearer to the way out; only this order fits both.
	var m := t.project_stops([_p(2, -5), _p(-3.5, -200), _p(-2.5, -300), _p(-7, -5)])
	assert_near(m[0], 5.0, 0.1)
	assert_near(m[1], 200.0, 0.1)
	assert_near(m[2], 300.0, 0.1)
	assert_near(m[3], 1001.0, 0.1)
	# Two orders fit: the catalogue's distances decide.
	var stops := [_p(2, -5), _p(-3.5, -300), _p(-2.5, -200), _p(-7, -5)]
	assert_near(t.project_stops(stops)[1], 706.0, 0.1, "nearest without them")
	m = t.project_stops(stops, PackedInt32Array([0, 310, 820, 1010]))
	assert_near(m[1], 300.0, 0.1)
	assert_near(m[2], 806.0, 0.1)
	# Or the poles: people wait on the right.
	m = t.project_stops(stops, PackedInt32Array(), [null, _p(3, -300), _p(-9, -200), null])
	assert_near(m[1], 300.0, 0.1)
	assert_near(m[2], 806.0, 0.1)


func test_open_route_does_not_bind_the_way_back_to_the_way_out() -> void:
	var t := _track([[0, 0], [0, -1500]], 0.0, "open")
	var m := t.project_stops([_p(0, -5), _p(0, -500), null, _p(-3, -700)])
	assert_near(m[1], 500.0, 0.1)
	assert_true(is_nan(m[2]) and is_nan(m[3]), "the tile in between is not loaded")
	m = t.project_stops([_p(0, -5), _p(0, -500), _p(-3, -700)], PackedInt32Array([5, 500, 5300]))
	assert_true(is_nan(m[2]), "far short of the catalogue's distance")
	m = t.project_stops([_p(0, -5), false, _p(0, -700)])
	assert_near(m[2], 700.0, 0.1, "a stop the loaded tile lacks blocks nothing")


func test_catalogue_distances_of_a_route_that_starts_later() -> void:
	# The first stop is not in the tiles: the route starts 1.5 km into the line.
	var t := _track([[0, 0], [0, -3000]], 0.0, "open")
	var stops := [false, _p(0, -5), _p(0, -500), _p(0, -1000)]
	var expected := PackedInt32Array([0, 1505, 2000, 2500])
	assert_near(t.project_stops(stops, expected)[3], 1000.0, 0.1)
	var back := _track([[0, 0], [0, -3000], [-6, -3000], [-6, 0]])
	var m := back.project_stops([false, _p(-3, -5), _p(-3, -1000)], PackedInt32Array([0, 4005, 5000]))
	assert_near(m[2], 1000.0, 0.1, "not the way back")
	m = back.project_stops([_p(-3, -1000)], PackedInt32Array([5000]), [], 5.0, 4000.0)
	assert_near(m[0], 1000.0, 0.1, "shift known from an earlier call")
	m = back.project_stops([false, _p(-2.5, -2200), _p(-3.5, -6)], PackedInt32Array([0, 3806, 6000]))
	assert_near(m[1], 3806.0, 0.5, "the pass that fits the next stop")
	assert_near(m[2], 6000.0, 0.5)
	var open := _track([[0, 0], [0, -1500]], 0.0, "open")
	m = open.project_stops([_p(3, -5), _p(-1, -700)], PackedInt32Array([5, 5300]))
	assert_near(m[0], 5.0, 0.1, "the first stop is not given up for the second")
	assert_true(is_nan(m[1]), "still to come")
	m = open.project_stops([_p(0, 0), _p(0, -700), _p(0, -1400)], PackedInt32Array([0, 1200, 1500]))
	assert_true(is_nan(m[1]) and is_nan(m[2]), "nothing binds behind a stop still to come")
	open = _track([[0, 0], [0, -1500], [-6, -1500], [-6, 0]], 0.0, "open")
	m = open.project_stops([_p(-5, -15), _p(4, -500)], PackedInt32Array([15, 500]))
	assert_eq([roundi(m[0]), roundi(m[1])], [15, 500], "an offset that gives up the rest never wins")
	var after := 300.1 + 1e-7
	for k in 50:
		assert_true(is_nan(open.project_stops([_p(-5, -280)], PackedInt32Array(), [], after + k / 7.0)[0]) \
			or open.project_stops([_p(-5, -280)], PackedInt32Array(), [], after + k / 7.0)[0] > 1000.0, "never at `after` itself")


func test_route_that_turns_back_on_one_point() -> void:
	var t := _track([[0, 0], [0, -400], [0, -500], [0, -400], [0, 0]], 2.0)
	var m := t.project_stops([_p(2, -5), _p(-0.5, -440)], PackedInt32Array([5, 440]))
	assert_near(m[1], 440.0, 1.0, "on the way out, though nearer to the way back")
	m = t.project_stops([_p(2, -5), _p(-0.5, -440), _p(-0.5, -440), _p(-2, -5)], PackedInt32Array([5, 440, 560, 995]))
	assert_near(m[1], 440.0, 1.0)
	assert_near(m[2], 560.0, 5.0, "one stop point for both directions")
	assert_near(m[3], 995.0, 5.0)


func test_loop_line_starts_at_its_start() -> void:
	var t := _track([[0, 0], [0, -300], [300, -300], [300, 100], [0, 100], [0, 1]])
	t.start_at(0.0)
	assert_near(t.track(_p(0.0, 2.0), Vector3.FORWARD).m, 0.0, 1e-3, "not the end of the loop")
	assert_near(t.track(_p(0.0, -10.0), Vector3.FORWARD).m, 10.0, 1e-3)


func test_loop_line_first_stop_is_last_stop() -> void:
	var corners := [[0, 0], [0, -300], [300, -300], [300, 0], [1, 0]]
	var m := _track(corners).project_stops([_p(0, 0), _p(0, -290), _p(300, -100), _p(0, 0)])
	assert_near(m[0], 0.0, 0.1)
	assert_near(m[3], 1199.0, 0.1)
	var part := _track(corners.slice(0, 2), 0.0, "open").project_stops([_p(0, 0), _p(0, -290), null, _p(0, 0)])
	assert_near(part[1], 290.0, 0.1)
	assert_true(is_nan(part[2]) and is_nan(part[3]), "the way back is not loaded yet")


func test_stops_off_the_route() -> void:
	var t := _track([[0, 0], [0, -500]], 0.0, "open")
	var m := t.project_stops([_p(0, 80), _p(100, -200), _p(5, -400), _p(5, -540)])
	assert_near(m[0], 0.0, 1e-3, "the first stop may lie before the route")
	assert_true(is_nan(m[1]), "100 m beside it")
	assert_near(m[2], 400.0, 1e-3)
	assert_true(is_nan(m[3]), "beyond an open end: its road is not loaded yet")


# --- StopService -------------------------------------------------------------------------------

func _service(m: Array, wanted := [true, true, true, true]) -> StopService:
	var s := StopService.new(m.size())
	s.demanded = func(i: int) -> bool: return wanted[i]
	s.bind(PackedFloat32Array(m), true)
	return s


func _log(s: StopService) -> Array:
	var out := []
	s.next_changed.connect(func(i: int) -> void: out.append(["next", i]))
	s.served.connect(func(i: int) -> void: out.append(["served", i]))
	s.missed.connect(func(i: int) -> void: out.append(["missed", i]))
	s.departed.connect(func(i: int) -> void: out.append(["departed", i]))
	return out


const RIGHT := ["right", "right", "right"]


func test_serving_a_stop() -> void:
	var s := _service([0.0, 400.0])
	var log := _log(s)
	s.update(1.0, 0.2, 0.0, [], RIGHT)
	assert_eq(s.states[0], S.IN_ZONE)
	s.update(1.0, 0.2, 0.0, ["right"], RIGHT)
	assert_eq(s.states[0], S.SERVED)
	s.update(1.0, 0.2, 0.0, ["right"], RIGHT)
	assert_eq(s.at_stop, 0)
	s.update(1.5, 0.2, 1.0, ["right"], RIGHT)
	assert_eq(s.at_stop, 0, "rolling with an open door: not left yet")
	s.update(2.0, 0.2, 1.0, [], RIGHT)
	assert_eq(log, [["served", 0], ["departed", 0], ["next", 1]])
	s.update(100.0, 0.0, 10.0, [], RIGHT)
	assert_eq(s.states[1], S.AHEAD)
	assert_near(s.distance_to_next(), 300.0, 1e-3)
	s.update(260.0, 0.0, 10.0, [], RIGHT)
	assert_eq(s.states[1], S.APPROACH)
	s.update(395.0, 0.0, 0.0, ["right"], RIGHT)
	assert_eq(s.states[1], S.SERVED)
	assert_true(s.is_last(1))


func test_zone_limits() -> void:
	for c: Array in [[-7.9, 0.0, true], [-8.1, 0.0, false], [2.9, 0.0, true], [3.1, 0.0, false], [0.0, 1.1, true],
			[0.0, -1.3, false]]:
		var s := _service([100.0, 400.0])
		s.update(100.0 + c[0], c[1], 0.0, RIGHT, RIGHT)
		assert_eq(s.at_stop == 0, c[2], str(c))
	var easy := _service([100.0])
	easy.zone = ServiceLevel.rules("easy").zone
	easy.update(86.0, 0.0, 0.0, RIGHT, RIGHT)
	assert_eq(easy.at_stop, 0, "Einfach: from 15 m before")
	var start := _service([0.0, 400.0])
	start.start_zone_end = 12.0
	start.update(11.0, 0.0, 0.0, RIGHT, RIGHT)
	assert_eq(start.at_stop, 0, "no route behind the first stop: its zone reaches the bus")


func test_zone_covers_the_pole() -> void:
	for c: Array in [[-15.5, -18.4, -18.6, 2.9, 3.1], [12.0, -7.9, -8.1, 14.9, 15.1], [-2.0, -7.9, -8.1, 2.9, 3.1]]:
		for k in [0, 1, 2, 3, 4]:  # at the pole; inside, outside of both ends
			var s := _service([100.0, 400.0])
			s.pole_m[0] = 100.0 + c[0]
			s.update(100.0 + c[k], 0.0, 0.0, RIGHT, RIGHT)
			assert_eq(s.at_stop == 0, k in [0, 1, 3], "pole %+.1f, door %+.1f" % [c[0], c[k]])
			assert_eq(s.in_any_zone(), k in [0, 1, 3], "no penalty in the zone")
	var s := _service([100.0])
	s.pole_m[0] = 90.0
	s.update(50.0, 0.0, 5.0, [], RIGHT)
	assert_near(s.distance_to_next(), 40.0, 1e-3, "counts down to the pole")


func test_zones_of_neighbouring_stops_do_not_overlap() -> void:
	for easy in [false, true]:
		var s := _service([100.0, 120.0, 128.0])
		if easy:
			s.zone = Vector2(-15.0, 6.0)
			s.pole_margin = 6.0
		s.pole_m = PackedFloat32Array([108.0, 111.0, NAN])
		for i in 2:
			assert_true(s.zone_of(i).y < s.zone_of(i + 1).x, "stop %d: %s %s" % [i, s.zone_of(i), s.zone_of(i + 1)])
		for i in 2:
			assert_true(s.zone_of(i).x < s.pole_m[i] and s.pole_m[i] < s.zone_of(i).y, "its own pole stays inside")
	var close := _service([100.0, 115.0])
	close.update(109.0, 0.0, 5.0, [], RIGHT)
	assert_eq([close.next, close.states[1]], [1, S.IN_ZONE], "given up once in the next one's zone")


func test_moving_or_wrong_side_is_not_served() -> void:
	var s := _service([100.0])
	s.update(100.0, 0.0, 0.5, RIGHT, RIGHT)
	assert_eq(s.states[0], S.IN_ZONE, "still rolling")
	s.sides[0] = "left"
	s.update(100.0, 0.0, 0.0, ["right"], ["right", "left"])
	assert_eq(s.states[0], S.IN_ZONE, "doors on the wrong side")
	s.update(100.0, 0.0, 0.0, ["right"], RIGHT)
	assert_eq(s.states[0], S.SERVED, "the bus has no door on the left: any door counts")
	assert_true(s.data_issues.has(0))


func test_missed_and_passed() -> void:
	var s := _service([0.0, 100.0, 200.0, 300.0], [false, true, false, true])
	var log := _log(s)
	s.update(12.0, 0.0, 10.0, [], RIGHT)
	assert_eq(s.next, 0, "just past the zone: could still stop")
	s.update(14.0, 0.0, 10.0, [], RIGHT)
	s.update(114.0, 0.0, 10.0, [], RIGHT)
	s.update(400.0, 0.0, 10.0, [], RIGHT)
	assert_eq(s.states, [S.PASSED, S.MISSED, S.PASSED, S.MISSED] as Array[int])
	assert_eq(log, [["next", 1], ["missed", 1], ["next", 2], ["next", 3], ["missed", 3], ["next", 4]])
	assert_true(s.finished())
	assert_true(is_nan(s.distance_to_next()))
	s.update(410.0, 0.0, 10.0, [], RIGHT)


func test_unbound_stops() -> void:
	var s := StopService.new(4)
	s.bind(PackedFloat32Array([0.0, NAN, NAN, NAN]), false)
	assert_eq(s.states[1], S.AHEAD, "its tile is not loaded yet")
	s.update(500.0, 0.0, 10.0, [], RIGHT)
	assert_eq(s.next, 1)
	assert_true(is_nan(s.distance_to_next()))
	s.bind(PackedFloat32Array([0.0, NAN, 800.0, NAN]), false)
	assert_eq([s.states[1], s.next], [S.UNAVAILABLE, 2], "a later stop is there: this one is not in the data")
	s.bind(PackedFloat32Array([0.0, NAN, 800.0, NAN]), true)
	assert_eq(s.states[3], S.UNAVAILABLE)
	assert_true(s.is_last(2), "the run ends at the last stop there is")
	var lost := _service([0.0, 100.0, 400.0])
	lost.update(0.0, 0.0, 0.0, RIGHT, RIGHT)
	lost.bind(PackedFloat32Array([NAN, 100.0, 400.0]), true)
	assert_eq([lost.next, lost.states[0]], [0, S.SERVED], "standing at a stop: nothing is skipped")
	lost.update(1.0, 0.0, 1.0, [], RIGHT)
	lost.update(20.0, 0.0, 10.0, [], RIGHT)
	assert_eq(lost.states[1], S.APPROACH)
	lost.bind(PackedFloat32Array([0.0, NAN, 400.0]), true)
	assert_eq([lost.next, lost.states[1]], [2, S.UNAVAILABLE], "lost its place on the approach")
	var back := _service([5.0, NAN, 2000.0])
	back.update(5.0, 0.0, 0.0, RIGHT, RIGHT)
	var changes := []
	back.next_changed.connect(func(i: int) -> void: changes.append(i))
	back.update(6.0, 0.0, 1.0, [], RIGHT)
	assert_eq([back.next, back.first_open()], [2, 1])
	back.bind(PackedFloat32Array([5.0, 2350.0, 2500.0]), false)
	assert_eq([back.next, back.states[1]], [1, S.AHEAD], "the route grew to the stop skipped before")
	assert_eq(changes, [2, 1], "and says so")
	back = _service([5.0, NAN, 2000.0], [false, false, false])
	back.update(500.0, 0.0, 10.0, [], RIGHT)
	back.bind(PackedFloat32Array([5.0, 400.0, 2000.0]), false)
	assert_eq(back.next, 2, "but not to one behind the bus")
	back = _service([5.0, NAN, 100.0, 2000.0])
	back.update(5.0, 0.0, 0.0, RIGHT, RIGHT)
	back.update(6.0, 0.0, 1.0, [], RIGHT)
	back.update(100.0, 0.0, 0.0, RIGHT, RIGHT)
	back.update(101.0, 0.0, 1.0, [], RIGHT)
	back.bind(PackedFloat32Array([5.0, 1000.0, 100.0, 2000.0]), false)
	assert_eq([back.next, back.states[1]], [3, S.UNAVAILABLE], "nor once a later stop was served")
	var none := StopService.new(2)
	none.bind(PackedFloat32Array([NAN, NAN]), true)
	assert_true(none.finished(), "a complete route without any stop")


func test_in_any_zone() -> void:
	var s := _service([0.0, 100.0])
	s.update(0.0, 0.0, 0.0, RIGHT, RIGHT)
	s.update(1.0, 0.0, 1.0, [], RIGHT)
	assert_true(s.in_any_zone(), "once more at the stop just served")
	s.update(50.0, 0.0, 1.0, [], RIGHT)
	assert_false(s.in_any_zone())
	s = _service([0.0, NAN, 400.0])
	s.update(0.0, 0.0, 0.0, RIGHT, RIGHT)
	s.update(1.0, 0.0, 1.0, [], RIGHT)
	assert_eq(s.next, 2)
	assert_true(s.in_any_zone(), "the stop in between is not in the data")
