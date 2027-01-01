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
	assert_true(_tightest(out) > 4.5, "tightest radius %.1f m" % _tightest(out))
	var near := INF
	for p in out:
		near = minf(near, Vector2(p.x, p.z).length())
		assert_true(p.y >= 0.0 and p.y <= 2.0)
	assert_true(near > 2.0 and near < 5.0, "it cuts the corner by %.1f m" % near)


func test_straight_lines_and_gentle_bends_stay_as_they_are() -> void:
	var line := _line([[0, 0, 0], [0, 0, -2], [0.3, 0, -4], [0.9, 0, -6], [1.8, 0, -8], [1.8, 0, -8], [2.7, 0, -10]])
	assert_eq(DRIVE.round_corners(line), line)


func test_corners_close_together_and_at_the_ends_keep_the_line_whole() -> void:
	var out := DRIVE.round_corners(_line([[0, 0, 0], [0, 0, -3], [3, 0, -3], [3, 0, -6], [40, 0, -6]]))
	assert_eq(out[0], Vector3.ZERO)
	assert_eq(out[out.size() - 1], Vector3(40, 0, -6))
	for i in range(1, out.size() - 1):
		assert_true(out[i].distance_to(out[i - 1]) < 4.0)
	var u_turn := DRIVE.round_corners(_line([[0, 0, 0], [0, 0, -50], [0.5, 0, 0]]))
	assert_true(u_turn.size() > 3 and u_turn[0] == Vector3.ZERO)
