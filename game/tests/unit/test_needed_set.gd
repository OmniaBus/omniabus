extends "res://tests/framework/test_case.gd"
## NeededSet (world/cdn/needed_set.gd): load / prefetch / corridor_rest of ADR 0019 §4.4.

const C := Vector2i(8842, 5674)  # Linz


func _corridor(n: int) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	for i in n:
		out.append(C + Vector2i(i, 0))
	return out


func _disjoint(r: Dictionary) -> bool:
	var seen := {}
	for key in ["load", "prefetch", "corridor_rest"]:
		for t: Vector2i in r[key]:
			if seen.has(t):
				return false
			seen[t] = true
	return true


func test_standing_bus_loads_3x3_and_prefetches_the_5x5_ring() -> void:
	var r := NeededSet.compute(C, C, 0.0, 0.0, [] as Array[Vector2i], 0)
	assert_eq(r.load.size(), 9)
	assert_eq(r.load[0], C, "the bus tile first")
	for t: Vector2i in r.load:
		assert_true(absi(t.x - C.x) <= 1 and absi(t.y - C.y) <= 1)
	assert_eq(r.prefetch.size(), 16, "5x5 ring; the 2-tile cone (north) lies inside it")
	assert_eq(r.corridor_rest.size(), 0)
	assert_true(_disjoint(r))


func test_fly_mode_loads_both_3x3() -> void:
	var focus := C + Vector2i(5, 0)
	var r := NeededSet.compute(C, focus, 0.0, 0.0, [] as Array[Vector2i], 0)
	assert_eq(r.load.size(), 18)
	assert_true(r.load.has(C) and r.load.has(focus))
	assert_true(r.prefetch.has(focus + Vector2i(2, 2)), "prefetch is around the focus")
	assert_false(r.prefetch.has(C + Vector2i(-2, 0)), "not around the held bus")


func test_heading_cone_grows_with_speed() -> void:
	var size := NeededSet.tile_size_m(C.y)
	assert_between(size, 1600.0, 1660.0, "z14 tile at Linz")
	# 25 m/s east: 25 * 300 / 1630 = 4.6 -> 5 tiles ahead, 3 wide.
	var r := NeededSet.compute(C, C, PI / 2.0, 25.0, [] as Array[Vector2i], 0)
	for k in range(3, 6):
		assert_true(r.prefetch.has(C + Vector2i(k, 0)), "cone %d tiles east" % k)
		assert_true(r.prefetch.has(C + Vector2i(k, 1)) and r.prefetch.has(C + Vector2i(k, -1)), "3 wide at %d" % k)
	assert_false(r.prefetch.has(C + Vector2i(-3, 0)), "nothing behind")
	assert_false(r.prefetch.has(C + Vector2i(6, 0)))
	# Sorted by distance from the focus.
	var last := 0
	for t: Vector2i in r.prefetch:
		var d := (t - C).length_squared()
		assert_true(d >= last, "prefetch sorted by distance")
		last = d
	assert_true(_disjoint(r))


func test_corridor_ahead_is_prefetched_and_the_rest_follows() -> void:
	var corridor := _corridor(40)
	var r := NeededSet.compute(C + Vector2i(3, 0), C + Vector2i(3, 0), PI / 2.0, 0.0, corridor, 3)
	# 3 * ceil(5000 / 1630) = 12 entries after index 3 -> up to corridor[15].
	assert_true(r.prefetch.has(corridor[15]))
	assert_false(r.prefetch.has(corridor[16]))
	assert_eq(r.corridor_rest[0], corridor[16], "the rest starts ahead")
	assert_true(r.corridor_rest.has(corridor[0]), "tiles behind come last")
	assert_eq(r.corridor_rest[r.corridor_rest.size() - 1], corridor[0])
	assert_true(_disjoint(r))
	for t in corridor:
		assert_true(r.load.has(t) or r.prefetch.has(t) or r.corridor_rest.has(t), "corridor tile %s listed" % t)


func test_route_index_follows_the_bus() -> void:
	var corridor: Array[Vector2i] = [C, C + Vector2i(1, 0), C + Vector2i(2, 0), C + Vector2i(1, 0), C]
	assert_eq(NeededSet.start_route_index(corridor, C + Vector2i(2, 0)), 2)
	assert_eq(NeededSet.advance_route_index(corridor, 0, C + Vector2i(1, 0)), 1)
	assert_eq(NeededSet.advance_route_index(corridor, 2, C + Vector2i(1, 0)), 3, "first at or after")
	assert_eq(NeededSet.advance_route_index(corridor, 4, C + Vector2i(2, 0)), 2, "loop: nearest anywhere")
	assert_eq(NeededSet.advance_route_index(corridor, 3, C + Vector2i(9, 9)), 3, "left the route: stays")


func test_ids() -> void:
	assert_eq(NeededSet.id(C), "14/8842/5674")
	assert_eq(NeededSet.tile("14/8842/5674"), C)
	assert_eq(NeededSet.tile("18/1/1"), Vector2i(-1, -1))


func test_cone_is_bounded() -> void:
	for speed in [500.0, INF, NAN, -3.0]:
		var r := NeededSet.compute(C, C, 0.3, speed, [] as Array[Vector2i], 0)
		assert_true(r.prefetch.size() <= 16 + 3 * NeededSet.MAX_CONE, "speed %s: %d tiles" % [speed, r.prefetch.size()])
