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
	var rot := fposmod(10.0 * 12.9898 + -5.0 * 78.233, TAU)
	var xf := Transform3D(Basis(Vector3.UP, rot).scaled(Vector3(4, 4, 4)), Vector3(2.0, 2.0, 3.0))
	var ok := true
	for r in 3:
		ok = ok and is_equal_approx(buf[r * 4], xf.basis[0][r]) and is_equal_approx(buf[r * 4 + 1], xf.basis[1][r])
		ok = ok and is_equal_approx(buf[r * 4 + 2], xf.basis[2][r]) and is_equal_approx(buf[r * 4 + 3], xf.origin[r])
	_ok(ok, "transform rows hold basis columns + chunk-local origin")
	_ok(buf[12] >= 0.85 and buf[12] <= 1.15 and is_equal_approx(buf[14], buf[12] * 0.95) and buf[15] == 1.0, "colour is shade, shade, shade*0.95, 1")

	# All LODs of a chunk hold the same number of instances (tile from OMNIABUS_TILE or the dev tile).
	var dir := OS.get_environment("OMNIABUS_TILE")
	if dir.is_empty():
		dir = OS.get_environment("HOME").path_join("OmniaBus/data/tiles/linz38-dev")
	if FileAccess.file_exists(dir.path_join("tile.json")):
		var world: Node3D = tw_script.new()
		OS.set_environment("OMNIABUS_TILE", dir)
		root.add_child(world)  # _ready loads the tile
		await process_frame
		_ok(not world.tile.is_empty(), "tile loads")
		var counts := {}
		var total := 0
		for inst in world.find_children("*", "MultiMeshInstance3D", false, false):
			var mmi := inst as MultiMeshInstance3D
			if mmi.multimesh.use_colors:  # trees only (lamps have no colours)
				var key := Vector2i(roundi(mmi.position.x), roundi(mmi.position.z))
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
		print("  [skip] no tile at ", dir)
	print("TREE MULTIMESH TEST ", "PASSED" if _f == 0 else "FAILED")
	quit(_f)


func _ok(c: bool, w: String) -> void:
	print("  [%s] %s" % [" ok " if c else "FAIL", w])
	if not c:
		_f += 1
