class_name PassengerRenderer
extends Node3D
## Draws people as MultiMeshes with vertex animation textures (shaders/passenger.gdshader,
## ADR 0020 §2): one near and one far draw call per body. Every frame it picks who is in the picture
## and who is close enough for the detailed figure; the buffers are only written when that changes or
## somebody moved. Positions are in this node's frame (a child of the bus for the people inside).

## Near figures: at most this many (the closest ones) and only within this distance (m).
var near_max := 10
var near_range := 8.0
## People further away than this are not drawn (m).
var draw_range := 150.0

# Per body: {near: MultiMeshInstance3D, far: MultiMeshInstance3D, clips: {name: [row, frames]}}
var _bodies: Array[Dictionary] = []
# id -> {body, at: Transform3D, color: Color, custom: Color, scale: float}
var _people := {}
var _next_id := 1
var _dirty := true
var _picked: Array = []  # the ids drawn now: per body [near ids, far ids]


## `bodies`: [{near: Mesh, near_material, far: Mesh, far_material, clips}] (assets or placeholders).
func setup(bodies: Array) -> void:
	for b: Dictionary in bodies:
		_bodies.append({ "near": _instance(b.near, b.near_material), "far": _instance(b.far, b.far_material), "clips": b.clips })
		_picked.append([PackedInt32Array(), PackedInt32Array()])


func body_count() -> int:
	return _bodies.size()


func count() -> int:
	return _people.size()


## Adds a person; returns the id. `clip` = clip name, `speed` = cycles per second, `phase` 0..1.
func add(body: int, at: Transform3D, dye: Color, clip: String, speed := 0.0, phase := 0.0) -> int:
	var id := _next_id
	_next_id += 1
	_people[id] = { "body": body, "at": at, "color": dye, "custom": _custom(body, clip, speed, phase) }
	_dirty = true
	return id


func move(id: int, at: Transform3D) -> void:
	_people[id].at = at
	_dirty = true


func play(id: int, clip: String, speed := 0.0, phase := 0.0) -> void:
	_people[id].custom = _custom(_people[id].body, clip, speed, phase)
	_dirty = true


func remove(id: int) -> void:
	_people.erase(id)
	_dirty = true


func _process(_delta: float) -> void:
	var camera := get_viewport().get_camera_3d() if is_inside_tree() else null
	if camera:
		refresh(camera)


## Picks the visible people for `camera` and writes the buffers that changed.
func refresh(camera: Camera3D) -> void:
	var eye := to_local(camera.global_position)
	var planes: Array[Plane] = camera.get_frustum()
	var to_here := global_transform.affine_inverse()
	for i in planes.size():
		planes[i] = to_here * planes[i]
	var close: Array = []  # [distance², id]
	var picked := []
	for b in _bodies.size():
		picked.append([PackedInt32Array(), PackedInt32Array()])
	for id: int in _people:
		var p: Dictionary = _people[id]
		var middle: Vector3 = p.at.origin + Vector3(0.0, 0.9, 0.0)
		var d := eye.distance_squared_to(middle)
		if d > draw_range * draw_range or not _in_picture(planes, middle):
			continue
		if d < near_range * near_range:
			close.append([d, id])
		else:
			picked[p.body][1].append(id)
	close.sort()
	for i in close.size():
		var id: int = close[i][1]
		picked[_people[id].body][0 if i < near_max else 1].append(id)
	for b in _bodies.size():
		for l in 2:
			if _dirty or picked[b][l] != _picked[b][l]:
				_write(_bodies[b].near if l == 0 else _bodies[b].far, picked[b][l])
	_picked = picked
	_dirty = false


static func _in_picture(planes: Array[Plane], at: Vector3) -> bool:
	for plane in planes:
		if plane.distance_to(at) > 1.1:  # a person fits into this radius around the middle
			return false
	return true


func _write(node: MultiMeshInstance3D, ids: PackedInt32Array) -> void:
	node.visible = not ids.is_empty()
	var mm := node.multimesh
	if mm.instance_count < ids.size():
		mm.instance_count = maxi(ids.size(), 16) if mm.instance_count == 0 else ids.size() + 16
	mm.visible_instance_count = ids.size()
	if ids.is_empty():
		return
	var box := AABB(_people[ids[0]].at.origin, Vector3.ZERO)
	for i in ids.size():
		var p: Dictionary = _people[ids[i]]
		mm.set_instance_transform(i, p.at)
		mm.set_instance_color(i, p.color)
		mm.set_instance_custom_data(i, p.custom)
		box = box.expand(p.at.origin)
	mm.custom_aabb = box.grow(2.2)


func _custom(body: int, clip: String, speed: float, phase: float) -> Color:
	var c: Array = _bodies[body].clips[clip]
	return Color(c[0], c[1], phase, speed)


func _instance(mesh: Mesh, material: Material) -> MultiMeshInstance3D:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = mesh
	var node := MultiMeshInstance3D.new()
	node.multimesh = mm
	node.material_override = material
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	node.visible = false
	add_child(node)
	return node
