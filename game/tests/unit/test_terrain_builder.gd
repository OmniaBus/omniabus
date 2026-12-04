extends "res://tests/framework/test_case.gd"
## TerrainBuilder (C++, src/terrain_builder.cpp): terrain.bin decoding and the chunk meshes,
## on the fixture tile (tests/fixtures/make_mini_tile.py). Geometry details (seams, skirts,
## glow model) are covered by the C++ tests in tests/sim/test_terrain.cpp.

const GroundCover := preload("res://world/ground_cover.gd")


func _h(x: float, z: float) -> float:
	return 0.05 * x - 0.02 * z  # fixture terrain


func _tile() -> Dictionary:
	return JSON.parse_string(FileAccess.get_file_as_string(fixture_tile_dir().path_join("tile.json")))


func _heights() -> PackedFloat32Array:
	var t: Dictionary = _tile().terrain
	var bytes := FileAccess.get_file_as_bytes(fixture_tile_dir().path_join(t.file))
	return TerrainBuilder.decode_heights(bytes, int(t.width), int(t.depth), t.offset, t.step)


func _build(builder: TerrainBuilder, lamp_heads := PackedFloat32Array()) -> Array:
	var tile := _tile()
	var g: Dictionary = tile.groundcover
	var classes := FileAccess.get_file_as_bytes(fixture_tile_dir().path_join(g.file))
	return builder.build(_heights(), tile.terrain, classes, g, GroundCover.palette_colours(g.palette), lamp_heads)


func test_decodes_the_fixture_heights() -> void:
	var h := _heights()
	assert_eq(h.size(), 33 * 33)
	var worst := 0.0
	for r in 33:
		for c in 33:
			worst = maxf(worst, absf(h[r * 33 + c] - _h(-64.0 + c * 4.0, -64.0 + r * 4.0)))
	assert_true(worst < 1e-4, "every sample within float precision of the fixture plane (%s m)" % worst)


func test_offset_and_step_apply() -> void:
	var t: Dictionary = _tile().terrain
	var bytes := FileAccess.get_file_as_bytes(fixture_tile_dir().path_join(t.file))
	var h := TerrainBuilder.decode_heights(bytes, 33, 33, 100.0, 0.02)
	assert_near(h[0], 100.0 + 2.0 * _h(-64.0, -64.0), 1e-4, "offset + q * step")


func test_bad_input_is_rejected() -> void:
	var t: Dictionary = _tile().terrain
	var bytes := FileAccess.get_file_as_bytes(fixture_tile_dir().path_join(t.file))
	expect_error("zstd data decodes to")
	assert_eq(TerrainBuilder.decode_heights(bytes, 33, 32, 0.0, 0.01).size(), 0, "wrong depth")
	expect_error("invalid size")
	assert_eq(TerrainBuilder.decode_heights(bytes, 1, 33, 0.0, 0.01).size(), 0, "too narrow")
	assert_eq(TerrainBuilder.decode_heights(bytes, 4098, 33, 0.0, 0.01).size(), 0, "too large")
	assert_eq(TerrainBuilder.decode_heights(bytes, 33, 33, 0.0, 0.0).size(), 0, "zero step")
	assert_eq(TerrainBuilder.decode_heights(bytes, 33, 33, 0.0, 5.0).size(), 0, "step above 1 m")
	assert_eq(TerrainBuilder.decode_heights(bytes, 33, 33, 1e9, 0.01).size(), 0, "absurd offset")
	assert_eq(TerrainBuilder.decode_heights(bytes, 33, 33, INF, 0.01).size(), 0, "infinite offset")
	expect_error("decodes to")
	assert_eq(TerrainBuilder.decode_heights(PackedByteArray([1, 2, 3, 4]), 33, 33, 0.0, 0.01).size(), 0, "not zstd")


func test_builds_three_lods_with_skirts() -> void:
	var builder := TerrainBuilder.new()
	var chunks := _build(builder)
	assert_eq(chunks.map(func(c): return c.name), ["terrain_0_0_lod0", "terrain_0_0_lod1", "terrain_0_0_lod2"])
	var st := builder.get_last_stats()
	# 4 / 16 / 64 m on a 4 m grid of 33 x 33: 33² + 128 skirt, 9² + 32, 3² + 8 vertices.
	assert_eq(st.vertices, 33 * 33 + 128 + 9 * 9 + 32 + 3 * 3 + 8)
	assert_eq(st.triangles, 2 * (32 * 32 + 128) + 2 * (8 * 8 + 32) + 2 * (2 * 2 + 8))
	assert_eq(st.chunks, 3)
	for c: Dictionary in chunks:
		assert_true(c.mesh is ArrayMesh and c.mesh.get_surface_count() == 1, "%s has one surface" % c.name)
		assert_vec_near(c.position, Vector3.ZERO, 1e-6, "centre of the 128 m grid")


func test_bad_build_input_is_rejected() -> void:
	var tile := _tile()
	var g: Dictionary = tile.groundcover
	var classes := FileAccess.get_file_as_bytes(fixture_tile_dir().path_join(g.file))
	var colours := GroundCover.palette_colours(g.palette)
	var builder := TerrainBuilder.new()
	expect_error("heights for a 33 x 33 grid")
	assert_eq(builder.build(PackedFloat32Array([1.0]), tile.terrain, classes, g, colours, PackedFloat32Array()).size(), 0)
	expect_error("ground-cover classes")
	assert_eq(builder.build(_heights(), tile.terrain, classes.slice(1), g, colours, PackedFloat32Array()).size(), 0)
	assert_eq(builder.build(_heights(), tile.terrain, classes, g, PackedColorArray(), PackedFloat32Array()).size(), 0,
		"empty palette")
	expect_error("invalid terrain grid")
	var bad: Dictionary = tile.terrain.duplicate()
	bad.spacing = 0.0
	assert_eq(builder.build(_heights(), bad, classes, g, colours, PackedFloat32Array()).size(), 0)
	var origin: Dictionary = tile.terrain.duplicate()
	origin.min_x = INF
	assert_eq(builder.build(_heights(), origin, classes, g, colours, PackedFloat32Array()).size(), 0, "infinite origin")
	var g_bad: Dictionary = g.duplicate()
	g_bad.min_z = NAN
	expect_error("invalid ground-cover grid")
	assert_eq(builder.build(_heights(), tile.terrain, classes, g_bad, colours, PackedFloat32Array()).size(), 0,
		"ground cover with a NaN origin")
	expect_error("vertices (limit")
	var huge: Dictionary = tile.terrain.duplicate()
	huge.width = 4097
	huge.depth = 4097
	assert_eq(builder.build(_heights(), huge, classes, g, colours, PackedFloat32Array()).size(), 0,
		"4097² samples at 4 m exceed the vertex budget before anything is allocated")
	# Without ground cover: default colour, still meshed.
	assert_eq(builder.build(_heights(), tile.terrain, PackedByteArray(), {}, PackedColorArray(),
		PackedFloat32Array()).size(), 3, "no ground cover")


func test_vertex_data() -> void:
	var chunks := _build(TerrainBuilder.new(), PackedFloat32Array([40.0, _h(40.0, 40.0) + 8.0, 40.0]))
	var arrays: Array = chunks[0].mesh.surface_get_arrays(0)
	if arrays.is_empty() or arrays[Mesh.ARRAY_VERTEX] == null:
		return  # the dummy renderer keeps no vertex data (runs with --local-gpu)
	var pos: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var nrm: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var col: PackedColorArray = arrays[Mesh.ARRAY_COLOR]
	var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	for k in [0, 32, 33 * 16 + 16, 33 * 33 - 1]:
		assert_near(pos[k].y, _h(pos[k].x, pos[k].z), 1e-4, "height at vertex %d" % k)
	var forest := GroundCover.COLOURS.forest as Color
	var water := GroundCover.COLOURS.water as Color
	var at := func(x: float, z: float) -> int: return int((z + 64.0) / 4.0) * 33 + int((x + 64.0) / 4.0)
	assert_near(col[at.call(40.0, -40.0)].r, floorf(forest.r * 255.0) / 255.0, 1e-6, "forest in the north-east")
	assert_near(col[at.call(-40.0, 40.0)].b, floorf(water.b * 255.0) / 255.0, 1e-6, "water in the south-west")
	assert_near(col[at.call(-40.0, -40.0)].g, floorf(GroundCover.DEFAULT.g * 255.0) / 255.0, 1e-6, "default")
	assert_near(col[at.call(40.0, 40.0)].a, floorf(255.0 / 1.5) / 255.0, 1.0 / 255.0, "glow under the lamp")
	assert_eq(col[at.call(-40.0, -40.0)].a, 0.0, "no glow far from the lamp")
	# Godot's own normal generation agrees with the winding (front faces up) and our normals.
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in 3:
		st.add_vertex(pos[idx[i]])
	st.generate_normals()
	var gen: Vector3 = st.commit_to_arrays()[Mesh.ARRAY_NORMAL][0]
	assert_true(gen.dot(nrm[idx[0]]) > 0.99, "front face up: generated %s, ours %s" % [gen, nrm[idx[0]]])


func test_flat_normals_are_per_face_and_point_out_of_clockwise_fronts() -> void:
	# A wall facing +Z (clockwise seen from +Z) and one facing +X, sharing the edge x=0,z=0.
	var v := PackedVector3Array([
		Vector3(0, 0, 0), Vector3(0, 1, 0), Vector3(1, 0, 0),
		Vector3(0, 0, 0), Vector3(0, 1, -1), Vector3(0, 0, -1)])
	var plain := TerrainBuilder.flat_normals(v, PackedInt32Array())
	assert_eq(plain.size(), 6, "one normal per vertex")
	for i in 3:
		assert_true(plain[i].is_equal_approx(Vector3(0, 0, 1)), "+Z wall, vertex %d: %s" % [i, plain[i]])
		assert_true(plain[3 + i].is_equal_approx(Vector3(1, 0, 0)), "+X wall, vertex %d: %s" % [i, plain[3 + i]])
	var indexed := TerrainBuilder.flat_normals(v, PackedInt32Array([0, 1, 2, 3, 4, 5]))
	assert_eq(indexed, plain, "an index buffer that lists the vertices in order changes nothing")
	var degenerate := TerrainBuilder.flat_normals(PackedVector3Array([Vector3.ZERO, Vector3.ZERO, Vector3.ZERO]), PackedInt32Array())
	assert_eq(degenerate[0], Vector3.UP, "degenerate triangle")
	var bad := TerrainBuilder.flat_normals(v, PackedInt32Array([0, 1, 99]))
	assert_eq(bad.size(), 6, "an out-of-range index is skipped, not read")
	for n: Vector3 in bad:
		assert_eq(n, Vector3.UP, "nothing written for the skipped triangle")
