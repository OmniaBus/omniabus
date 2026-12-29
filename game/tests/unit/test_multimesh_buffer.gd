extends "res://tests/framework/test_case.gd"
## MultiMeshBuffer (world/multimesh_buffer.gd): MultiMeshes filled from one packed buffer with a
## CPU copy, custom data changed through the copy (the renderer's buffer is never read back).


func _mm(colors: bool, custom: bool) -> MultiMesh:
	var mm := MultiMesh.new()
	mm.mesh = BoxMesh.new()  # the real renderer refuses instance data without a mesh
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = colors
	mm.use_custom_data = custom
	return mm


func test_fill_keeps_transforms_and_custom_data() -> void:
	var xfs := [Transform3D(Basis(Vector3.UP, 0.7).scaled(Vector3(2, 3, 4)), Vector3(1, 2, 3)),
		Transform3D(Basis(Vector3.RIGHT, -1.2), Vector3(-5, 0.5, 9))]
	for flags: Array in [[false, false], [true, false], [false, true], [true, true]]:
		var mm := _mm(flags[0], flags[1])
		MultiMeshBuffer.fill(mm, xfs, [Color(0.1, 0.2, 0.3, 0.4), Color(1, 0, 1, 0)])
		assert_eq(mm.instance_count, 2)
		assert_eq(MultiMeshBuffer._data(mm).size(), 2 * MultiMeshBuffer.stride(mm))
		for i in 2:
			var got := MultiMeshBuffer.transform_of(mm, i)
			assert_true(got.is_equal_approx(xfs[i]), "transform %d with flags %s: %s" % [i, flags, got])
		if flags[1]:
			assert_eq(MultiMeshBuffer.custom_of(mm, 1), Color(1, 0, 1, 0), "custom data after the colours")


func test_buffer_layout_is_godots() -> void:
	# The same instance written by Godot's own setter must give the same buffer (real renderer
	# only: the dummy renderer keeps no instance data).
	if headless():
		return
	var xf := Transform3D(Basis(Vector3(0.3, 1, 0).normalized(), 0.9).scaled(Vector3(1, 2, 3)), Vector3(4, 5, 6))
	var ours := _mm(true, true)
	MultiMeshBuffer.fill(ours, [xf], [Color(0.25, 0.5, 0.75, 1)])
	var theirs := _mm(true, true)
	theirs.instance_count = 1
	theirs.set_instance_transform(0, xf)
	theirs.set_instance_color(0, Color(1, 1, 1, 1))
	theirs.set_instance_custom_data(0, Color(0.25, 0.5, 0.75, 1))
	var a := MultiMeshBuffer._data(ours)
	var b := theirs.buffer
	assert_eq(a.size(), b.size())
	for i in a.size():
		assert_near(a[i], b[i], 1e-5, "float %d" % i)


func test_set_custom_changes_the_copy_until_flushed() -> void:
	var mm := _mm(false, true)
	MultiMeshBuffer.fill(mm, [Transform3D(), Transform3D(Basis(), Vector3.ONE)])
	MultiMeshBuffer.set_custom(mm, 1, Color(0, 1, 0, 0))
	assert_eq(MultiMeshBuffer.custom_of(mm, 1), Color(0, 1, 0, 0))
	assert_eq(MultiMeshBuffer.custom_of(mm, 0), Color(0, 0, 0, 0), "the other instance unchanged")
	assert_true(MultiMeshBuffer.transform_of(mm, 1).origin.is_equal_approx(Vector3.ONE), "transform unchanged")
	MultiMeshBuffer.flush()
	assert_true(MultiMeshBuffer._dirty.is_empty(), "uploaded")
	MultiMeshBuffer.set_custom(mm, 7, Color.RED)  # out of range: ignored
	assert_true(MultiMeshBuffer._dirty.is_empty())
