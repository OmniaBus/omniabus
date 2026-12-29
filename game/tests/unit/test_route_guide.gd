extends "res://tests/framework/test_case.gd"
## The manoeuvres RouteGuide finds in the route's geometry.

const K := RouteGuide.Kind


## A route from legs [length m, turn in degrees after it (right +), radius of that turn].
func _track(legs: Array, noise := 0.0, step := 0.0) -> RouteTrack:
	var pts := [[0.0, 0.0, 0.0]]
	var at := Vector2.ZERO
	var dir := Vector2.UP  # north
	var rng := RandomNumberGenerator.new()
	rng.seed = 4
	for leg: Array in legs:
		var n := maxi(1, int(leg[0] / step)) if step > 0.0 else 1
		for i in n:
			at += dir * leg[0] / n
			var off := dir.orthogonal() * rng.randf_range(-noise, noise)
			pts.append([at.x + off.x, 0.0, at.y + off.y])
		if leg.size() > 1:
			var radius: float = leg[2] if leg.size() > 2 else 8.0
			var parts := maxi(2, int(absf(leg[1]) / 15.0))
			var a := deg_to_rad(leg[1]) / parts
			for i in parts:
				at += dir.rotated(a / 2.0) * 2.0 * radius * sin(absf(a) / 2.0)
				dir = dir.rotated(a)
				pts.append([at.x, 0.0, at.y])
	var t := RouteTrack.new()
	t.set_route({"points": pts, "lane_offsets": [], "end": "end"})
	return t


func _turns(t: RouteTrack) -> Array:
	var g := RouteGuide.new()
	g.update(t)
	return g.turns.map(func(e: Dictionary) -> Array: return [e.kind, roundi(rad_to_deg(e.angle) / 10.0) * 10, roundi(e.m / 10.0) * 10])


func test_turns_at_junctions() -> void:
	assert_eq(_turns(_track([[200.0, 90.0], [300.0, -90.0], [100.0]])), [[K.TURN, 90, 210], [K.TURN, -90, 520]])
	assert_eq(_turns(_track([[200.0, -50.0, 5.0], [300.0]])), [[K.TURN, -50, 200]])


func test_bends_and_noise_are_no_turns() -> void:
	assert_eq(_turns(_track([[200.0, 90.0, 40.0], [100.0, -120.0, 60.0], [100.0]])), [], "bends of the road")
	assert_eq(_turns(_track([[200.0, 25.0, 5.0], [300.0]])), [], "a slight curve")
	assert_eq(_turns(_track([[1000.0]], 0.8, 7.0)), [], "a wobbly polyline")


func test_two_turns_close_together_stay_two() -> void:
	assert_eq(_turns(_track([[200.0, -80.0, 5.0], [18.0, 80.0, 5.0], [100.0]])).map(func(e: Array) -> int: return signi(e[1])), [-1, 1])


func test_roundabout_is_one_manoeuvre() -> void:
	# In with a right bend, around the ring to the left, out with a right bend.
	assert_eq(_turns(_track([[200.0, 50.0, 6.0], [4.0, -100.0, 15.0], [4.0, 50.0, 6.0], [200.0]])), [[K.ROUNDABOUT, 0, 200]], "straight across")
	assert_eq(_turns(_track([[200.0, 50.0, 6.0], [4.0, -190.0, 15.0], [4.0, 50.0, 6.0], [200.0]])), [[K.ROUNDABOUT, -90, 200]], "third exit")


func test_left_at_a_corner_then_right_is_no_roundabout() -> void:
	# Line 192, Lärchenauerstraße: the road's own bend, a sharp left, 23 m later a right turn.
	assert_eq(_turns(_track([[200.0, 28.0, 20.0], [15.0, -74.0, 0.01], [23.0, 84.0, 3.0], [200.0]])),
		[[K.TURN, -70, 220], [K.TURN, 80, 250]])


func test_a_turning_loop_keeps_its_side() -> void:
	for side in [1, -1]:
		for angle in [150.0, 180.0, 195.0]:
			for radius in [6.0, 14.0]:
				var t := _turns(_track([[60.0, side * angle, radius], [100.0]]))
				assert_eq(t.map(func(e: Array) -> Array: return [e[0], signi(e[1])]), [[K.TURN, side]], "%d° r %d" % [side * angle, radius])
	assert_eq(_turns(_track([[60.0, 180.0, 0.01], [100.0]])).map(func(e: Array) -> int: return signi(e[1])), [-1], "on the spot: to the left")


func test_a_growing_route_gives_the_same_turns() -> void:
	var legs := [[200.0, 90.0], [150.0, -90.0], [90.0, 60.0], [200.0]]
	var g := RouteGuide.new()
	for n in range(1, 5):
		var part: Array = legs.slice(0, n).duplicate(true)
		g.update(_track(part))
	var whole := RouteGuide.new()
	whole.update(_track(legs))
	assert_eq(g.turns.size(), 3)
	assert_eq(g.turns, whole.turns)


## Tiles may end anywhere, also just before or after a corner.
func test_every_end_of_a_growing_route_gives_the_same_turns() -> void:
	var points := []
	var whole := _track([[100.0, 90.0], [50.0, -90.0], [60.0, 50.0, 6.0], [4.0, -100.0, 15.0], [4.0, 50.0, 6.0], [100.0]], 0.0, 5.0)
	for m in range(0, int(whole.length), 3):
		var p: Vector3 = whole.at(m).position
		points.append([p.x, p.y, p.z])
	var full := RouteTrack.new()
	full.set_route({"points": points, "end": "end"})
	var want := RouteGuide.new()
	want.update(full)
	assert_eq(want.turns.size(), 3)
	for step in [1, 2, 5]:
		var g := RouteGuide.new()
		for n in range(3, points.size() + step, step):
			var part := RouteTrack.new()
			part.set_route({"points": points.slice(0, n), "end": "open"})
			g.update(part)
		assert_eq(g.turns, want.turns, "%d points at a time" % step)


func test_next_turn() -> void:
	var g := RouteGuide.new()
	g.update(_track([[200.0, 90.0], [300.0, -90.0], [100.0]]))
	var first: float = g.turns[0].m
	assert_eq(g.next(0.0).m, first)
	assert_eq(g.next(0.0, 150.0), {}, "a stop comes first")
	assert_eq(g.next(first + 1.0), g.turns[1])
	assert_eq(g.next(600.0), {})
