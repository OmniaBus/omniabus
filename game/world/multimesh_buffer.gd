class_name MultiMeshBuffer
## MultiMeshes filled from one packed buffer, with a CPU copy kept on the MultiMesh (meta
## "cpu_buffer", a Copy: changed in place, ~1 µs per instance) for later changes. On the RenderingDevice renderers the first
## set_instance_transform / set_instance_custom_data of a MultiMesh reads its whole buffer back
## from the GPU (a full GPU stall, ~0.5 ms and more each; with a tile's ~100 object MultiMeshes it
## cost ~50 ms in one frame), and from a worker thread every single call is queued for the main
## thread. So instances are written here into the copy and the copy is uploaded as a whole:
## once when built, and once per frame for the ones changed (flush()). Never read back.
## Layout (Godot's): per instance 12 floats of transform rows (basis x/y/z column components +
## origin per row), then RGBA colour if use_colors, then RGBA custom data if use_custom_data.

static var _dirty := {}  # MultiMesh -> true: changed since the last flush()
static var _lock := Mutex.new()


## The CPU copy of a MultiMesh's buffer (an object, so a change does not copy the array).
class Copy extends RefCounted:
	var data: PackedFloat32Array
	var custom_at := 0  # offset of the custom data within an instance
	var stride := 12

	func set_custom(i: int, c: Color) -> bool:
		var o := i * stride + custom_at
		if o + 3 >= data.size():
			return false
		data[o] = c.r
		data[o + 1] = c.g
		data[o + 2] = c.b
		data[o + 3] = c.a
		return true


## Floats per instance of `mm`.
static func stride(mm: MultiMesh) -> int:
	return 12 + (4 if mm.use_colors else 0) + (4 if mm.use_custom_data else 0)


## Fills `mm` (transform format 3D, flags and mesh set) with `transforms` and, if it uses them,
## `customs` (Colors, one per instance; missing = transparent black). Worker-thread safe for a
## MultiMesh no other thread uses yet.
static func fill(mm: MultiMesh, transforms: Array, customs: Array = []) -> void:
	var n := transforms.size()
	var st := stride(mm)
	var buf := PackedFloat32Array()
	buf.resize(n * st)
	var custom_at := 12 + (4 if mm.use_colors else 0)
	for i in n:
		var xf: Transform3D = transforms[i]
		var o := i * st
		for r in 3:
			buf[o + r * 4] = xf.basis.x[r]
			buf[o + r * 4 + 1] = xf.basis.y[r]
			buf[o + r * 4 + 2] = xf.basis.z[r]
			buf[o + r * 4 + 3] = xf.origin[r]
		if mm.use_colors:
			buf[o + 12] = 1.0
			buf[o + 13] = 1.0
			buf[o + 14] = 1.0
			buf[o + 15] = 1.0
		if mm.use_custom_data and i < customs.size():
			var c: Color = customs[i]
			buf[o + custom_at] = c.r
			buf[o + custom_at + 1] = c.g
			buf[o + custom_at + 2] = c.b
			buf[o + custom_at + 3] = c.a
	mm.instance_count = n
	mm.buffer = buf
	var copy := Copy.new()
	copy.data = buf
	copy.stride = st
	copy.custom_at = custom_at
	mm.set_meta("cpu_buffer", copy)


## Sets the custom data of instance `i` in the CPU copy; uploaded by the next flush(). Main thread.
static func set_custom(mm: MultiMesh, i: int, c: Color) -> void:
	var copy := mm.get_meta("cpu_buffer", null) as Copy
	if copy == null or not mm.use_custom_data or not copy.set_custom(i, c):
		return
	_lock.lock()
	_dirty[mm] = true
	_lock.unlock()


## Uploads every MultiMesh changed by set_custom since the last call (whole buffers, no read-back).
static func flush() -> void:
	if _dirty.is_empty():
		return
	_lock.lock()
	var list := _dirty.keys()
	_dirty.clear()
	_lock.unlock()
	for mm: MultiMesh in list:
		if is_instance_valid(mm):
			mm.buffer = (mm.get_meta("cpu_buffer") as Copy).data


## Transform of instance `i` from the CPU copy (tests; the renderer's copy is never read).
static func transform_of(mm: MultiMesh, i: int) -> Transform3D:
	var buf := _data(mm)
	var o := i * stride(mm)
	if o + 11 >= buf.size():
		return Transform3D()
	return Transform3D(Vector3(buf[o], buf[o + 4], buf[o + 8]), Vector3(buf[o + 1], buf[o + 5], buf[o + 9]),
		Vector3(buf[o + 2], buf[o + 6], buf[o + 10]), Vector3(buf[o + 3], buf[o + 7], buf[o + 11]))


## Custom data of instance `i` from the CPU copy (tests).
static func custom_of(mm: MultiMesh, i: int) -> Color:
	var buf := _data(mm)
	var o := i * stride(mm) + 12 + (4 if mm.use_colors else 0)
	if not mm.use_custom_data or o + 3 >= buf.size():
		return Color(0, 0, 0, 0)
	return Color(buf[o], buf[o + 1], buf[o + 2], buf[o + 3])


## The CPU copy's floats (empty without one).
static func _data(mm: MultiMesh) -> PackedFloat32Array:
	var copy := mm.get_meta("cpu_buffer", null) as Copy
	return copy.data if copy else PackedFloat32Array()
