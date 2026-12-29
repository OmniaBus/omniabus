extends Node3D
## Street lamps from the tile: masts and cable-suspended lamps (with their cables), glowing
## heads for every lamp, and real light only from a small pool of spot lights moved to the
## lamps nearest to the camera. The light on the ground comes from the tile (baked).

const RECORD := 13  # floats per lamp, see docs/formats/tile-v0.md
const POOL_SIZE := 16
const UPDATE_INTERVAL := 0.3  # s between pool reassignments
const CHUNK := 256.0  # m
const RANGE := 900.0  # m, lamps fade out beyond this

var _lamps := PackedFloat32Array()
var _count := 0
var _pool: Array[SpotLight3D] = []
var _head_mat := StandardMaterial3D.new()
var _since := 0.0
var _level := -1.0


var _by_tile := {}  # key -> lamp records of that tile (add_tile); "" = setup()'s
var _meshes := {}  # shared meshes, built once


## All lamps at once (a region loaded as a whole).
func setup(data: PackedFloat32Array) -> void:
	add_tile("", data)


## The lamps of one tile (streaming, ADR 0019 §4.5): their meshes go below a child node of their
## own, so remove_tile() can drop them again.
func add_tile(key: String, data: PackedFloat32Array) -> void:
	remove_tile(key)
	_by_tile[key] = data
	_rebuild_records()
	var holder: Node3D = self
	if not key.is_empty():
		holder = Node3D.new()
		holder.name = "Lamps_" + key.replace("/", "_")
		add_child(holder)
	_build_meshes(data, holder)
	if _pool.is_empty():
		_make_pool()


## The meshes of one tile's lamps below a new node, outside the tree (worker-thread safe once the
## shared meshes exist: they are made by the first add_tile/setup on the main thread, or here).
## Hand the result to add_built() on the main thread.
func build_tile(key: String, data: PackedFloat32Array) -> Node3D:
	var holder := Node3D.new()
	holder.name = "Lamps_" + key.replace("/", "_")
	_build_meshes(data, holder)
	return holder


## The lamps of one tile with their meshes made by build_tile().
func add_built(key: String, data: PackedFloat32Array, holder: Node3D) -> void:
	remove_tile(key)
	_by_tile[key] = data
	_rebuild_records()
	add_child(holder)
	if _pool.is_empty():
		_make_pool()


## Drops the lamps of tile `key`.
func remove_tile(key: String) -> void:
	if not _by_tile.has(key):
		return
	_by_tile.erase(key)
	_rebuild_records()
	var holder := get_node_or_null("Lamps_" + key.replace("/", "_"))
	if holder and not key.is_empty():
		holder.queue_free()
	if _count == 0:
		for l in _pool:  # _process stops updating them when no lamp is left
			l.visible = false


func _rebuild_records() -> void:
	_lamps = PackedFloat32Array()
	for d: PackedFloat32Array in _by_tile.values():
		_lamps.append_array(d)
	_count = _lamps.size() / RECORD


func _build_meshes(data: PackedFloat32Array, holder: Node3D) -> void:
	if _meshes.is_empty():
		_meshes = _make_meshes()
	var pole: Mesh = _meshes.pole
	var arm: Mesh = _meshes.arm
	var cable: Mesh = _meshes.cable
	var mast_head: Mesh = _meshes.mast_head
	var hanging_head: Mesh = _meshes.hanging_head
	var parts := {}  # chunk -> {mesh: Array[Transform3D]}
	for i in data.size() / RECORD:
		var b := i * RECORD
		var head := Vector3(data[b], data[b + 1], data[b + 2])
		var key := Vector2i(floori(head.x / CHUNK), floori(head.z / CHUNK))
		if not parts.has(key):
			parts[key] = {pole: [], arm: [], cable: [], mast_head: [], hanging_head: []}
		var p: Dictionary = parts[key]
		var heading := data[b + 3]
		var a := Vector3(data[b + 5], data[b + 6], data[b + 7])
		if int(data[b + 4]) == 0:  # mast: anchor A is the foot of the pole
			var top := Vector3(a.x, head.y + 0.1, a.z)
			p[pole].append(_between(a, top))
			p[arm].append(_between(top, Vector3(head.x, top.y, head.z), true))
			p[mast_head].append(Transform3D(Basis(Vector3.UP, heading), head))
		else:  # suspended: cables to both anchors (house walls or poles)
			var bb := Vector3(data[b + 9], data[b + 10], data[b + 11])
			p[cable].append(_between(head + Vector3.UP * 0.25, a))
			p[cable].append(_between(head + Vector3.UP * 0.25, bb))
			for anchor in [[a, data[b + 8]], [bb, data[b + 12]]]:
				if anchor[1] > 0.5:
					p[pole].append(_between(Vector3(anchor[0].x, head.y - 7.5, anchor[0].z), anchor[0]))
			p[hanging_head].append(Transform3D(Basis(Vector3.UP, heading), head))
	for key in parts:
		var centre := Vector3((key.x + 0.5) * CHUNK, 0.0, (key.y + 0.5) * CHUNK)
		for mesh in parts[key]:
			var xfs: Array = parts[key][mesh]
			if xfs.is_empty():
				continue
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.mesh = mesh
			var local := []
			for xf: Transform3D in xfs:
				local.append(Transform3D(xf.basis, xf.origin - centre))
			MultiMeshBuffer.fill(mm, local)  # one upload, no per-instance calls (MultiMeshBuffer)
			var inst := MultiMeshInstance3D.new()
			inst.multimesh = mm
			inst.position = centre
			inst.visibility_range_end = RANGE
			if mesh == mast_head or mesh == hanging_head or mesh == cable:
				inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			holder.add_child(inst)


func _make_meshes() -> Dictionary:
	var metal := StandardMaterial3D.new()
	metal.albedo_color = Color(0.40, 0.42, 0.44)
	metal.metallic = 0.6
	metal.roughness = 0.5
	var cable_mat := StandardMaterial3D.new()
	cable_mat.albedo_color = Color(0.1, 0.1, 0.1)
	_head_mat.albedo_color = Color(0.85, 0.85, 0.8)
	_head_mat.emission_enabled = true
	_head_mat.emission = Color(1.0, 0.85, 0.62)

	var pole := CylinderMesh.new()
	pole.top_radius = 0.06
	pole.bottom_radius = 0.09
	pole.height = 1.0  # scaled to the mast height
	pole.radial_segments = 6
	pole.rings = 1
	pole.material = metal
	var arm := BoxMesh.new()
	arm.size = Vector3(0.06, 0.06, 1.0)  # scaled to the arm length
	arm.material = metal
	var cable := CylinderMesh.new()
	cable.top_radius = 0.012
	cable.bottom_radius = 0.012
	cable.height = 1.0  # scaled to the cable length
	cable.radial_segments = 4
	cable.rings = 1
	cable.material = cable_mat
	var mast_head := BoxMesh.new()
	mast_head.size = Vector3(0.3, 0.1, 0.6)
	mast_head.material = _head_mat
	var hanging_head := SphereMesh.new()
	hanging_head.radius = 0.28
	hanging_head.height = 0.3
	hanging_head.radial_segments = 8
	hanging_head.rings = 3
	hanging_head.material = _head_mat

	return {"pole": pole, "arm": arm, "cable": cable, "mast_head": mast_head, "hanging_head": hanging_head}


func _make_pool() -> void:
	for i in POOL_SIZE:
		var light := SpotLight3D.new()
		light.spot_range = 14.0
		light.spot_angle = 65.0
		light.spot_attenuation = 1.2
		light.light_color = Color(1.0, 0.85, 0.62)
		light.rotation_degrees = Vector3(-90.0, 0.0, 0.0)  # straight down
		light.visible = false
		add_child(light)
		_pool.append(light)


## Transform that maps a unit-height mesh centred on its origin (Y axis, or -Z for `along_z`)
## onto the segment from `from` to `to`.
func _between(from: Vector3, to: Vector3, along_z := false) -> Transform3D:
	var d := to - from
	var length := maxf(d.length(), 0.01)
	var axis := d / length
	var basis: Basis
	if along_z:
		basis = Basis.looking_at(axis, Vector3.UP if absf(axis.y) < 0.99 else Vector3.RIGHT)
		basis = basis.scaled(Vector3(1.0, 1.0, length))
	else:
		var x := axis.cross(Vector3.FORWARD if absf(axis.z) < 0.99 else Vector3.RIGHT).normalized()
		var z := x.cross(axis).normalized()
		basis = Basis(x, axis * length, z)
	return Transform3D(basis, (from + to) * 0.5)


func _process(delta: float) -> void:
	if _count == 0:
		return
	var clock := get_tree().get_first_node_in_group("game_clock")
	var level: float = clock.night_level if clock else 0.0
	if absf(level - _level) > 0.01:
		_level = level
		_head_mat.emission_energy_multiplier = 5.0 * level
	_since += delta
	if _since < UPDATE_INTERVAL:
		return
	_since = 0.0
	var cam := get_viewport().get_camera_3d()
	if cam == null or level <= 0.01:
		for l in _pool:
			l.visible = false
		return
	var c := cam.global_position
	var dist := []
	for i in _count:
		var dx := _lamps[i * RECORD] - c.x
		var dz := _lamps[i * RECORD + 2] - c.z
		var d2 := dx * dx + dz * dz
		if d2 < 90000.0:  # 300 m
			dist.append(Vector2(d2, i))
	dist.sort_custom(func(a, b): return a.x < b.x)
	for k in POOL_SIZE:
		var light := _pool[k]
		if k >= dist.size():
			light.visible = false
			continue
		var b := int(dist[k].y) * RECORD
		light.global_position = Vector3(_lamps[b], _lamps[b + 1] - 0.2, _lamps[b + 2])
		light.light_energy = 2.5 * level
		light.visible = true
