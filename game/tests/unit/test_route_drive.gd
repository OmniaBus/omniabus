extends "res://tests/framework/test_case.gd"
## The path of the route drive autopilot (tests/route_drive_test.gd): corners become curves a bus can drive.

const DRIVE := preload("res://tests/route_drive_test.gd")


func _line(points: Array) -> PackedVector3Array:
	var out := PackedVector3Array()
	for p: Array in points:
		out.append(Vector3(p[0], p[1], p[2]))
	return out


## Radius (m) of the tightest place, from the bend between steps of about 1 m.
func _tightest(line: PackedVector3Array) -> float:
	var r := INF
	for i in range(1, line.size() - 1):
		var bend: float = DRIVE._bend(line[i - 1], line[i], line[i + 1])
		if bend > 0.001:
			r = minf(r, (line[i].distance_to(line[i - 1]) + line[i + 1].distance_to(line[i])) / 2.0 / bend)
	return r


func test_a_corner_becomes_a_curve_a_bus_can_drive() -> void:
	# Like Nißlstraße -> Aubergstraße (line 33): 98 degrees to the left in one point.
	var out := DRIVE.round_corners(_line([[0, 0, 30], [0, 1, 0], [-30, 2, 4.2]]))
	assert_eq(out[0], Vector3(0, 0, 30))
	assert_eq(out[out.size() - 1], Vector3(-30, 2, 4.2))
	assert_true(absf(_tightest(out) - DRIVE.CORNER_RADIUS) < 0.3, "tightest radius %.1f m" % _tightest(out))
	var near := INF
	for p in out:
		near = minf(near, Vector2(p.x, p.z).length())
		assert_true(p.y >= 0.0 and p.y <= 2.0)
	assert_true(near > 3.0 and near < 4.5, "it cuts the corner by %.1f m" % near)


func test_straight_lines_and_gentle_bends_stay_as_they_are() -> void:
	var line := _line([[0, 0, 0], [0, 0, -2], [0.3, 0, -4], [0.9, 0, -6], [1.8, 0, -8], [1.8, 0, -8], [2.7, 0, -10]])
	assert_eq(DRIVE.round_corners(line), line)


## The sharpest bend (degrees) left in the line.
func _sharpest(line: PackedVector3Array) -> float:
	var out := 0.0
	for i in range(1, line.size() - 1):
		out = maxf(out, rad_to_deg(DRIVE._bend(line[i - 1], line[i], line[i + 1])))
	return out


func test_a_sharp_corner_is_an_arc_too() -> void:
	for degrees: float in [30.0, 60.0, 90.0, 110.0]:
		var to := Vector2.UP.rotated(deg_to_rad(degrees)) * 40.0
		var out := DRIVE.round_corners(_line([[0, 0, 40], [0, 0, 0], [to.x, 0, to.y]]))
		assert_true(absf(_tightest(out) - DRIVE.CORNER_RADIUS) < 0.3, "%d degrees: %.1f m" % [degrees, _tightest(out)])


func test_corners_close_together_are_all_rounded() -> void:
	for line: Array in [
			[[0, 0, 0], [0, 0, -3], [3, 0, -3], [3, 0, -6], [40, 0, -6]],
			[[0, 0, 40], [0, 0, 0], [6, 0, 0], [6, 0, -40]],  # staggered
			[[0, 0, 40], [0, 0, 0], [6, 0, 0], [6, 0, 40]],  # a U
			[[0, 0, 40], [0, 0, 0], [3, 0, 0], [3, 0, -40]]]:
		var out := DRIVE.round_corners(_line(line))
		assert_true(_sharpest(out) < 20.0, "%s: %.0f degrees left" % [line, _sharpest(out)])
		assert_eq(out[0], _line(line)[0])
		assert_eq(out[out.size() - 1], _line(line)[-1])
		for i in range(1, out.size() - 1):
			assert_true(out[i].distance_to(out[i - 1]) < 40.0)


func test_small_bends_after_a_corner_leave_no_kink() -> void:
	for c: Array in [[60.0, 18.0, 1.0], [90.0, 15.0, 1.5], [60.0, -18.0, 1.0]]:  # corner, bend, metres apart
		var line := PackedVector3Array([Vector3(0, 0, 40), Vector3.ZERO])
		var heading := deg_to_rad(c[0])
		for i in 3:
			line.append(line[-1] + Vector3(sin(heading), 0, -cos(heading)) * float(c[2]))
			heading += deg_to_rad(c[1])
		line.append(line[-1] + Vector3(sin(heading), 0, -cos(heading)) * 40.0)
		assert_true(_sharpest(DRIVE.round_corners(line)) < 20.0, "%s: %.0f degrees left" % [c, _sharpest(DRIVE.round_corners(line))])


func test_the_bus_brakes_for_an_arc_however_close_its_points_are() -> void:
	# An arc of 7 m: sqrt(1.6 * 7) = 3.3 m/s.
	var arc := DRIVE.round_corners(_line([[0, 0, 40], [0, 0, 0], [40, 0, 0]]))
	assert_true(absf(DRIVE.curve_speed(DRIVE._resampled(arc), 0, 60.0) - 3.3) < 0.3, "%.1f m/s" % DRIVE.curve_speed(arc, 0, 60.0))
	for gap: float in [1.0, 3.0, 6.0]:  # two corners close together: tighter still
		var out := DRIVE.round_corners(_line([[0, 0, 40], [0, 0, 0], [gap, 0, 0], [gap, 0, -40]]))
		var v: float = DRIVE.curve_speed(DRIVE._resampled(out), 0, 60.0)
		assert_true(v < 3.3, "%.0f m apart: %.1f m/s" % [gap, v])
	assert_eq(DRIVE.curve_speed(_line([[0, 0, 0], [0, 0, 20], [0, 0, 40]]), 0, 60.0), INF)


func test_a_turn_back_in_one_point_stays() -> void:
	var line := _line([[0, 0, 0], [0, 0, -50], [0.5, 0, 0]])
	assert_eq(DRIVE.round_corners(line), line)


func test_a_stop_is_past_behind_its_zone_or_at_the_end_of_the_route() -> void:
	assert_true(not DRIVE.is_past(102.9, 103.0, INF))
	assert_true(DRIVE.is_past(103.1, 103.0, INF))
	# The route ends 1 m after the pole: the front door never gets to 103 m.
	assert_true(not DRIVE.is_past(100.9, 103.0, 101.0))
	assert_true(DRIVE.is_past(101.0, 103.0, 101.0))
