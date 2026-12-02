extends Node3D
## Procedurally built test track for driving-physics work:
## a 600 m straight with distance markers, a bus stop with kerb, an 8 % ramp,
## a roundabout with a 21 m turning-circle marking and a cone slalom.
## Coordinates: x = east, -z = north (ADR 0007). The bus starts at the origin facing -z.

const ROAD_WIDTH := 8.0
const ROAD_LENGTH := 620.0

var _asphalt: StandardMaterial3D
var _paint: StandardMaterial3D


func _ready() -> void:
	_asphalt = _material(Color(0.22, 0.22, 0.23), 0.9)
	_paint = _material(Color(0.95, 0.95, 0.95), 0.7)
	_build_ground()
	_build_straight()
	_build_bus_stop()
	_build_ramp(Vector3(40, 0, -50), 50.0, 20.0, 0.08)
	_build_roundabout(Vector3(-80, 0, -200))
	_build_slalom(Vector3(-25, 0, -40), 10, 24.0)
	_build_buildings()


func _build_ground() -> void:
	var body := StaticBody3D.new()
	var shape := BoxShape3D.new()
	shape.size = Vector3(4000, 2, 4000)
	var col := CollisionShape3D.new()
	col.shape = shape
	col.position.y = -1.0
	body.add_child(col)

	var mesh := PlaneMesh.new()
	mesh.size = Vector2(4000, 4000)
	var inst := MeshInstance3D.new()
	inst.mesh = mesh
	var mat := _material(Color.WHITE, 0.95)
	mat.albedo_texture = _grid_texture()
	mat.uv1_scale = Vector3(400, 400, 1)  # one texture tile = 10 m
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	inst.material_override = mat
	body.add_child(inst)
	add_child(body)


## 10 m x 10 m tile: faint 1 m grid, stronger 10 m lines.
func _grid_texture() -> ImageTexture:
	var size := 1000
	var img := Image.create(size, size, false, Image.FORMAT_RGB8)
	img.fill(Color(0.42, 0.46, 0.40))
	for i in size:
		if i % 100 < 2:
			for k in size:
				img.set_pixel(i, k, Color(0.48, 0.52, 0.46))
				img.set_pixel(k, i, Color(0.48, 0.52, 0.46))
	for i in 6:
		for k in size:
			img.set_pixel(i, k, Color(0.6, 0.62, 0.58))
			img.set_pixel(k, i, Color(0.6, 0.62, 0.58))
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


func _build_straight() -> void:
	var z0 := 20.0
	_flat_box(Vector3(ROAD_WIDTH, 0.02, ROAD_LENGTH), Vector3(0, 0.01, z0 - ROAD_LENGTH * 0.5), _asphalt)
	# Edge lines and dashed centre line.
	for x in [-ROAD_WIDTH * 0.5 + 0.2, ROAD_WIDTH * 0.5 - 0.2]:
		_flat_box(Vector3(0.15, 0.01, ROAD_LENGTH), Vector3(x, 0.025, z0 - ROAD_LENGTH * 0.5), _paint)
	var z := z0
	while z > z0 - ROAD_LENGTH:
		_flat_box(Vector3(0.12, 0.01, 3.0), Vector3(0, 0.025, z - 1.5), _paint)
		z -= 9.0
	# Start line and distance markers every 50 m.
	_flat_box(Vector3(ROAD_WIDTH, 0.01, 0.4), Vector3(0, 0.025, 0), _paint)
	for d in range(50, 601, 50):
		_flat_box(Vector3(ROAD_WIDTH, 0.01, 0.15), Vector3(0, 0.025, -d), _paint)
		_label("%d m" % d, Vector3(-ROAD_WIDTH * 0.5 - 1.5, 1.2, -d), 64)


func _build_bus_stop() -> void:
	var start := -100.0
	var length := 30.0
	var kerb := _material(Color(0.7, 0.7, 0.68), 0.8)
	var body := StaticBody3D.new()
	add_child(body)
	_static_box(body, Vector3(2.0, 0.16, length), Vector3(ROAD_WIDTH * 0.5 + 1.0, 0.08, start - length * 0.5), kerb)
	# Stop sign (Austrian style: green H on yellow).
	var pole := _material(Color(0.5, 0.5, 0.5), 0.5)
	_flat_box(Vector3(0.08, 2.6, 0.08), Vector3(ROAD_WIDTH * 0.5 + 1.6, 1.3, start - 2.0), pole)
	var sign_label := _label("H", Vector3(ROAD_WIDTH * 0.5 + 1.6, 2.75, start - 2.0), 160)
	sign_label.modulate = Color(0.1, 0.55, 0.2)
	sign_label.outline_modulate = Color(1.0, 0.85, 0.1)
	sign_label.outline_size = 40
	_label("Haltestelle", Vector3(ROAD_WIDTH * 0.5 + 1.6, 3.4, start - 2.0), 48)


## Ramp along -z: up with the given grade, flat top, down again.
func _build_ramp(origin: Vector3, ramp_len: float, top_len: float, grade: float) -> void:
	var height := ramp_len * grade
	var width := 8.0
	var profile := [
		Vector2(0, 0), Vector2(ramp_len, height), Vector2(ramp_len + top_len, height),
		Vector2(2 * ramp_len + top_len, 0),
	]
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in profile.size() - 1:
		var a: Vector2 = profile[i]
		var b: Vector2 = profile[i + 1]
		var l0 := origin + Vector3(-width * 0.5, a.y, -a.x)
		var r0 := origin + Vector3(width * 0.5, a.y, -a.x)
		var l1 := origin + Vector3(-width * 0.5, b.y, -b.x)
		var r1 := origin + Vector3(width * 0.5, b.y, -b.x)
		_quad(st, l0, r0, r1, l1)  # top surface
		# Side walls down to the ground.
		_quad(st, Vector3(r0.x, 0, r0.z), Vector3(r1.x, 0, r1.z), r1, r0)
		_quad(st, Vector3(l1.x, 0, l1.z), Vector3(l0.x, 0, l0.z), l0, l1)
	st.generate_normals()
	var mesh := st.commit()

	var body := StaticBody3D.new()
	var col := CollisionShape3D.new()
	col.shape = mesh.create_trimesh_shape()
	body.add_child(col)
	var inst := MeshInstance3D.new()
	inst.mesh = mesh
	inst.material_override = _asphalt
	body.add_child(inst)
	add_child(body)
	_label("%d %% Steigung" % roundi(grade * 100), origin + Vector3(0, 2.5, 4), 64)


func _quad(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, d: Vector3) -> void:
	# Counter-clockwise when seen from the front face.
	for v in [a, c, b, a, d, c]:
		st.add_vertex(v)


func _build_roundabout(center: Vector3) -> void:
	var road := CylinderMesh.new()
	road.top_radius = 18.0
	road.bottom_radius = 18.0
	road.height = 0.02
	var road_inst := MeshInstance3D.new()
	road_inst.mesh = road
	road_inst.material_override = _asphalt
	road_inst.position = center + Vector3(0, 0.01, 0)
	add_child(road_inst)

	# Central island with a kerb you can feel.
	var body := StaticBody3D.new()
	body.position = center
	var island_shape := CylinderShape3D.new()
	island_shape.radius = 6.0
	island_shape.height = 0.15
	var col := CollisionShape3D.new()
	col.shape = island_shape
	col.position.y = 0.075
	body.add_child(col)
	var island := CylinderMesh.new()
	island.top_radius = 6.0
	island.bottom_radius = 6.0
	island.height = 0.15
	var island_inst := MeshInstance3D.new()
	island_inst.mesh = island
	island_inst.material_override = _material(Color(0.3, 0.5, 0.25), 0.9)
	island_inst.position.y = 0.075
	body.add_child(island_inst)
	add_child(body)

	# Ring marking: a 21 m diameter circle (typical 12 m bus turning circle).
	var ring := TorusMesh.new()
	ring.inner_radius = 10.42
	ring.outer_radius = 10.58
	var ring_inst := MeshInstance3D.new()
	ring_inst.mesh = ring
	ring_inst.material_override = _paint
	ring_inst.scale = Vector3(1, 0.05, 1)
	ring_inst.position = center + Vector3(0, 0.025, 0)
	add_child(ring_inst)
	_label("Wendekreis 21 m", center + Vector3(0, 3, 0), 64)


func _build_slalom(start: Vector3, count: int, spacing: float) -> void:
	var cone_mat := _material(Color(1.0, 0.4, 0.05), 0.6)
	for i in count:
		var cone := RigidBody3D.new()
		cone.mass = 4.0
		cone.position = start + Vector3(0, 0.36, -i * spacing)
		var shape := CylinderShape3D.new()
		shape.radius = 0.18
		shape.height = 0.7
		var col := CollisionShape3D.new()
		col.shape = shape
		cone.add_child(col)
		var mesh := CylinderMesh.new()
		mesh.top_radius = 0.03
		mesh.bottom_radius = 0.2
		mesh.height = 0.7
		var inst := MeshInstance3D.new()
		inst.mesh = mesh
		inst.material_override = cone_mat
		cone.add_child(inst)
		add_child(cone)
	_label("Slalom", start + Vector3(0, 2, 5), 64)


func _build_buildings() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 4020  # Linz postcode, deterministic layout
	var body := StaticBody3D.new()
	add_child(body)
	var colors := [Color(0.85, 0.8, 0.7), Color(0.75, 0.72, 0.68), Color(0.8, 0.7, 0.6), Color(0.7, 0.75, 0.8)]
	var z := -160.0
	while z > -580.0:
		var depth := rng.randf_range(12.0, 25.0)
		var size := Vector3(rng.randf_range(10.0, 16.0), rng.randf_range(9.0, 22.0), depth)
		var mat := _material(colors[rng.randi() % colors.size()], 0.9)
		_static_box(body, size, Vector3(14.0 + size.x * 0.5, size.y * 0.5, z - depth * 0.5), mat)
		z -= depth + rng.randf_range(2.0, 8.0)


func _static_box(body: StaticBody3D, size: Vector3, pos: Vector3, mat: Material) -> void:
	var shape := BoxShape3D.new()
	shape.size = size
	var col := CollisionShape3D.new()
	col.shape = shape
	col.position = pos
	body.add_child(col)
	var mesh := BoxMesh.new()
	mesh.size = size
	var inst := MeshInstance3D.new()
	inst.mesh = mesh
	inst.material_override = mat
	inst.position = pos
	body.add_child(inst)


func _flat_box(size: Vector3, pos: Vector3, mat: Material) -> void:
	var mesh := BoxMesh.new()
	mesh.size = size
	var inst := MeshInstance3D.new()
	inst.mesh = mesh
	inst.material_override = mat
	inst.position = pos
	inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(inst)


func _label(text: String, pos: Vector3, font_size: int) -> Label3D:
	var l := Label3D.new()
	l.text = text
	l.font_size = font_size
	l.pixel_size = 0.01
	l.billboard = BaseMaterial3D.BILLBOARD_FIXED_Y
	l.outline_size = 12
	l.position = pos
	add_child(l)
	return l


func _material(color: Color, roughness := 0.5) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = roughness
	return m
