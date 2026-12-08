extends "res://tests/framework/test_case.gd"
## DriveProgress: a line session counts as driven at half of the direction's stops or at its last
## stop (ADR 0019 §6), once.


func _stops(ids: Array) -> Dictionary:
	var out := {}
	for k in ids.size():
		out[ids[k]] = {"position": [k * 400.0, 0.0, 0.0]}
	return out


func test_half_of_the_stops() -> void:
	var ids := [11, 12, 13, 14]
	var stops := _stops(ids)
	var p := DriveProgress.new(ids)
	assert_false(p.update(Vector3(0, 0, 0), stops), "first stop: 1 of 4")
	assert_false(p.update(Vector3(200, 0, 0), stops), "between stops")
	assert_true(p.update(Vector3(405, 0, 10), stops), "second stop within 30 m: half")
	assert_false(p.update(Vector3(800, 0, 0), stops), "counted once")
	assert_true(p.done)


func test_last_stop_counts_alone() -> void:
	var ids := [1, 2, 3, 4, 5, 6]
	var p := DriveProgress.new(ids)
	assert_true(p.update(Vector3(2000, 0, 0), _stops(ids)), "the last stop")


func test_unknown_ids_and_far_bus() -> void:
	var p := DriveProgress.new([0, 0])
	assert_false(p.update(Vector3.ZERO, {0: {"position": [0, 0, 0]}}), "no known stop: never counts")
	var q := DriveProgress.new([7, 8, 9])
	assert_false(q.update(Vector3(0, 0, 100), _stops([7, 8, 9])), "100 m away")
	assert_eq(q.reached_count(), 0)
	assert_false(q.update(Vector3(5, 0, 0), {}), "stops not loaded yet")
