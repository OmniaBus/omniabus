extends "res://tests/framework/test_case.gd"
## DriveProgress: a line session counts as driven at half of the direction's stops or at its last
## stop (ADR 0019 §6), once.


func _stops(ids: Array) -> Dictionary:
	var out := {}
	for k in ids.size():
		out[ids[k]] = {"position": [k * 400.0, 0.0, 0.0]}
	return out


func test_half_of_the_stops() -> void:
	var ids := [11, 12, 13, 14, 15]
	var stops := _stops(ids)
	var p := DriveProgress.new(ids)
	assert_false(p.update(Vector3(0, 0, 0), stops), "the start stop never counts")
	assert_false(p.update(Vector3(200, 0, 0), stops), "between stops")
	assert_false(p.update(Vector3(405, 0, 10), stops), "second stop: 1 of the 4 after the start")
	assert_true(p.update(Vector3(800, 0, 0), stops), "third stop: half")
	assert_false(p.update(Vector3(1200, 0, 0), stops), "counted once")
	assert_true(p.done)


func test_last_stop_counts_alone() -> void:
	var ids := [1, 2, 3, 4, 5, 6]
	var p := DriveProgress.new(ids)
	assert_true(p.update(Vector3(2000, 0, 0), _stops(ids)), "the last stop")


func test_short_and_loop_lines_do_not_count_at_the_start() -> void:
	var two := DriveProgress.new([1, 2])
	var stops := _stops([1, 2])
	assert_false(two.update(Vector3(0, 0, 0), stops), "two stops: standing at the first is nothing")
	assert_true(two.update(Vector3(400, 0, 0), stops), "the second (last) stop counts")
	var loop := DriveProgress.new([5, 6, 7, 8, 5])
	var ring := _stops([5, 6, 7, 8])
	assert_false(loop.update(Vector3(0, 0, 0), ring), "a loop's start = its last stop: not counted at the start")
	assert_false(loop.update(Vector3(400, 0, 0), ring), "1 of 3")
	assert_true(loop.update(Vector3(800, 0, 0), ring), "2 of 3 others: half")
	assert_false(DriveProgress.new([9]).update(Vector3.ZERO, _stops([9])), "one stop: never")


func test_unknown_ids_and_far_bus() -> void:
	var p := DriveProgress.new([0, 0])
	assert_false(p.update(Vector3.ZERO, {0: {"position": [0, 0, 0]}}), "no known stop: never counts")
	var q := DriveProgress.new([7, 8, 9])
	assert_false(q.update(Vector3(0, 0, 100), _stops([7, 8, 9])), "100 m away")
	assert_eq(q.reached_count(), 0)
	assert_false(q.update(Vector3(5, 0, 0), {}), "stops not loaded yet")


func test_tile_world_records_the_drive_once() -> void:
	var path := ProjectSettings.globalize_path(LineHistory.PATH)
	DirAccess.remove_absolute(path)
	var start := {"kind": "line", "line": "r900", "variant": {"stops": PackedInt32Array([0, 1, 2])},
		"stops": [{"osm_id": 21}, {"osm_id": 22}, {"osm_id": 23}]}
	assert_eq(preload("res://world/tile_world.gd").drive_stop_ids(start), [21, 22, 23])
	var world: Node3D = preload("res://world/tile_world.gd").new()  # off the tree: no map load
	world.store_start = start
	world._progress = DriveProgress.new([21, 22, 23])
	world._route_stops = {21: {"position": [0, 0, 0]}, 22: {"position": [400, 0, 0]}, 23: {"position": [800, 0, 0]}}
	world.check_drive(Vector3(0, 0, 0))
	assert_eq(LineHistory.driven("r900").count, 0, "at the start stop: not driven")
	world.check_drive(Vector3(400, 0, 0))
	assert_eq(LineHistory.driven("r900").count, 1, "half of the stops after the start: driven")
	world.check_drive(Vector3(800, 0, 0))
	assert_eq(LineHistory.driven("r900").count, 1, "once per session")
	world.free()
	DirAccess.remove_absolute(path)
