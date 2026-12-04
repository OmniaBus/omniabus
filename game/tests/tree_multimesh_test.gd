# Tree MultiMeshes: the packed buffer matches the per-instance transform/colour layout and every
# LOD of every chunk holds the same instances. Also fails on engine errors (see tools/ note below):
# run via tools/tree_multimesh_test.sh, which greps the log for "ERROR".
# Run: godot --headless --path game --script res://tests/tree_multimesh_test.gd
extends SceneTree

var _f := 0


func _initialize() -> void:
	_run()


func _run() -> void:
	var tw_script := load("res://world/tile_world.gd")

	# Layout: one tree at (10, 2, -5), height 4; chunk centre (8, 0, -8).
	var data := PackedFloat32Array([10.0, 2.0, -5.0, 4.0, 0.0])
	var centre := Vector3(8.0, 0.0, -8.0)
	var buf: PackedFloat32Array = tw_script.tree_buffer(data, PackedInt32Array([0]), centre)
	_ok(buf.size() == 16, "16 floats per instance (12 transform + 4 colour)")
	# Literal expectations for a simple case: x = z = 0 gives rotation 0, so the rows are
	# diag(h) | origin; origin = (0, 1, 0) - centre.
	var lit: PackedFloat32Array = tw_script.tree_buffer(PackedFloat32Array([0.0, 1.0, 0.0, 2.0, 0.0]), PackedInt32Array([0]), Vector3(1.0, 0.0, -1.0))
	var want := [2.0, 0.0, 0.0, -1.0, 0.0, 2.0, 0.0, 1.0, 0.0, 0.0, 2.0, 1.0]
	var ok := lit.size() == 16
	for i in 12:
		ok = ok and is_equal_approx(lit[i], want[i])
	_ok(ok, "transform rows: diag(height) | chunk-local origin (literal)")
	# Assigning the buffer must be accepted by the engine (a size mismatch logs an ERROR, which the
	# wrapper script turns into a failure) - independent of whether a tile is available.
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.instance_count = 1
	mm.buffer = buf
	_ok(buf[12] >= 0.85 and buf[12] <= 1.15 and is_equal_approx(buf[14], buf[12] * 0.95) and buf[15] == 1.0, "colour is shade, shade, shade*0.95, 1")

	# All LODs of a chunk hold the same number of instances (tile from OMNIABUS_TILE or the dev tile).
	var dir := OS.get_environment("OMNIABUS_TILE")
	if dir.is_empty():
		dir = tw_script.default_dir()
	if FileAccess.file_exists(dir.path_join("manifest.json")) or FileAccess.file_exists(dir.path_join("tile.json")):
		var world: Node3D = tw_script.new()
		OS.set_environment("OMNIABUS_TILE", dir)
		root.add_child(world)  # _ready loads the tile
		await process_frame
		_ok(not world.tile.is_empty(), "tile loads")
		var counts := {}
		var total := 0
		for inst in world.find_children("*", "MultiMeshInstance3D", true, false):
			var mmi := inst as MultiMeshInstance3D
			if mmi.has_meta("tree_lod"):  # trees only, not the lamps
				var key := "%s %d %d" % [mmi.get_parent().name, roundi(mmi.position.x), roundi(mmi.position.z)]
				if not counts.has(key):
					counts[key] = []
				counts[key].append(mmi.multimesh.instance_count)
		for key in counts:
			var c: Array = counts[key]
			# one chunk per kind at the same position; each adds its 3 LODs consecutively
			for k in range(0, c.size(), 3):
				total += c[k]
				if k + 2 >= c.size() or c[k] != c[k + 1] or c[k + 1] != c[k + 2]:
					_ok(false, "chunk %s: LOD instance counts %s" % [key, c])
		_ok(not counts.is_empty(), "tree chunks loaded (%d chunks, %d trees)" % [counts.size(), total])
		world.free()
	else:
		print("  [skip] no tile at ", dir, " (set OMNIABUS_TILE; per-LOD checks not run)")
	print("TREE MULTIMESH TEST ", "PASSED" if _f == 0 else "FAILED")
	quit(_f)


func _ok(c: bool, w: String) -> void:
	print("  [%s] %s" % [" ok " if c else "FAIL", w])
	if not c:
		_f += 1
