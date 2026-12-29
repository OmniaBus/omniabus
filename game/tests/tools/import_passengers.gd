# Turns the output of tools/models/make_passengers.py into game/assets/passengers/<name>.res:
#   godot --headless --path game --script res://tests/tools/import_passengers.gd -- <dir with *.bin>
# The atlases (<name>.png) must already lie in game/assets/passengers and be imported.
extends SceneTree


func _init() -> void:
	var dir := OS.get_cmdline_user_args()[0]
	for n: String in PassengerBody.NAMES:
		var body := _read(FileAccess.get_file_as_bytes(dir.path_join(n + ".bin")))
		body.albedo = load("%s/%s.png" % [PassengerBody.DIR, n])
		var err := ResourceSaver.save(body, "%s/%s.res" % [PassengerBody.DIR, n], ResourceSaver.FLAG_COMPRESS)
		print("%s: %s, %.2f m" % [n, error_string(err), body.height])
	quit()


func _read(data: PackedByteArray) -> PassengerBody:
	var head := data.decode_u32(0)
	var meta: Dictionary = JSON.parse_string(data.slice(4, 4 + head).get_string_from_utf8())
	var at := [4 + head]
	var take := func(size: int) -> PackedByteArray:
		at[0] += size
		return data.slice(at[0] - size, at[0])
	var count := int(meta.vertices)
	var rows := int(meta.rows)
	var uv: PackedFloat32Array = take.call(count * 8).to_float32_array()
	var dye: PackedFloat32Array = take.call(count * 4).to_float32_array()
	var near: PackedInt32Array = take.call(int(meta.near) * 4).to_int32_array()
	var far: PackedInt32Array = take.call(int(meta.far) * 4).to_int32_array()
	var positions: PackedByteArray = take.call(count * rows * 8)
	var normals: PackedByteArray = take.call(count * rows * 4)
	assert(at[0] == data.size())
	var body := PassengerBody.new()
	body.height = meta.height
	for m: String in meta.marks:
		body.marks[m] = PackedInt32Array(meta.marks[m]) if meta.marks[m] is Array else float(meta.marks[m])
	for c: String in meta.clips:
		var clip: Dictionary = meta.clips[c]
		body.clips[c] = [int(clip.row), int(clip.frames), float(clip.length), float(clip.speed)]
	var image := Image.create_from_data(count, rows, false, Image.FORMAT_RGBAH, positions)
	body.positions = ImageTexture.create_from_image(image)
	body.normals = ImageTexture.create_from_image(Image.create_from_data(count, rows, false, Image.FORMAT_RGBA8, normals))
	var box := AABB()
	for y in rows:
		for x in count:
			var c := image.get_pixel(x, y)
			box = AABB(Vector3(c.r, c.g, c.b), Vector3.ZERO) if x + y == 0 else box.expand(Vector3(c.r, c.g, c.b))
	body.near = _mesh(image, uv, dye, near, count, count, box)
	body.far = _mesh(image, uv, dye, far, int(meta.far_vertices), count, box)
	return body


# The first `used` of `count` vertices; the rest pose is the first row.
func _mesh(image: Image, uv: PackedFloat32Array, dye: PackedFloat32Array, index: PackedInt32Array, used: int, count: int,
		box: AABB) -> ArrayMesh:
	var v := PackedVector3Array()
	var t := PackedVector2Array()
	var t2 := PackedVector2Array()
	for i in used:
		var c := image.get_pixel(i, 0)
		v.append(Vector3(c.r, c.g, c.b))
		t.append(Vector2(uv[2 * i], uv[2 * i + 1]))
		t2.append(Vector2((i + 0.5) / count, dye[i]))
	for i in range(0, index.size(), 3):  # Godot's front faces are clockwise
		var a := index[i]
		index[i] = index[i + 1]
		index[i + 1] = a
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = v
	arrays[Mesh.ARRAY_TEX_UV] = t
	arrays[Mesh.ARRAY_TEX_UV2] = t2
	arrays[Mesh.ARRAY_INDEX] = index
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.custom_aabb = box
	return mesh
