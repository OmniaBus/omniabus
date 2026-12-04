class_name ObjectModels
extends RefCounted
## Procedural meshes of the built-in object models (ADR 0014 built-in fallback pack). Every mesh
## is built once and shared by all MultiMeshes. Local frame of every model: origin at the foot,
## +y up, the front faces -z (the heading convention of placed objects).

const SIGN_SHADER := preload("res://shaders/sign.gdshader")
const LAMP_SHADER := preload("res://shaders/signal_lamp.gdshader")
const ATLAS_PATH := "res://assets/textures/signs/atlas.png"
const GRID := 8.0

## Head geometry (m), shared with object_layer.gd for placing heads.
const VEHICLE_HEAD_HEIGHT := 0.95
const PEDESTRIAN_HEAD_HEIGHT := 0.62
const POLE_RADIUS := {"signal": 0.07, "sign": 0.038, "stop": 0.045, "bollard": 0.08}

static var _cache := {}


## Mesh `name` (see the match below), built on first use.
static func mesh(name: String) -> Mesh:
	if not _cache.has(name):
		_cache[name] = _build(name)
	return _cache[name]


static func _build(name: String) -> Mesh:
	match name:
		"pole":  # radius 1, height 1: scaled per pole (all poles share one MultiMesh per chunk)
			return _single(func(st: SurfaceTool) -> void: _cylinder(st, Vector3.ZERO, 1.0, 1.0, 8, Color(0.5, 0.51, 0.52)))
		"arm":  # unit length along +x, at its origin
			return _single(func(st: SurfaceTool) -> void: _box(st, Vector3(0.5, 0.0, 0.0), Vector3(1.0, 0.08, 0.08), Color(0.33, 0.34, 0.35)))
		"sign_plate":
			return _sign_plate()
		"head_vehicle":
			return _head(false)
		"head_pedestrian":
			return _head(true)
		"timetable_box":
			return _single(func(st: SurfaceTool) -> void:
				_box(st, Vector3(0.0, 0.0, -0.08), Vector3(0.5, 0.7, 0.06), Color(0.85, 0.86, 0.86)))
		"name_panel":
			return _single(func(st: SurfaceTool) -> void:
				_box(st, Vector3(0.0, 0.0, 0.0), Vector3(1.0, 0.22, 0.03), Color(0.95, 0.95, 0.95)))
		"bench":
			return _single(_bench)
		"waste_basket":
			return _single(_waste_basket)
		"bollard":
			return _single(func(st: SurfaceTool) -> void:
				_cylinder(st, Vector3.ZERO, 0.7, POLE_RADIUS.bollard, 8, Color(0.25, 0.26, 0.27))
				_cylinder(st, Vector3(0, 0.7, 0), 0.1, POLE_RADIUS.bollard + 0.002, 8, Color(0.9, 0.9, 0.88))
				_cylinder(st, Vector3(0, 0.8, 0), 0.1, POLE_RADIUS.bollard, 8, Color(0.25, 0.26, 0.27)))
		"post_box":
			return _single(func(st: SurfaceTool) -> void:
				_cylinder(st, Vector3.ZERO, 0.8, 0.03, 6, Color(0.35, 0.35, 0.35))
				_box(st, Vector3(0.0, 1.05, -0.05), Vector3(0.42, 0.55, 0.3), Color(0.98, 0.78, 0.0)))
		"bicycle_parking":
			return _single(_bicycle_parking)
	push_error("unknown object mesh %s" % name)
	return BoxMesh.new()


## Shelter of `length` x `depth` m (rounded by the caller so meshes can be shared).
static func shelter(length: float, depth: float) -> Mesh:
	var key := "shelter_%.1f_%.1f" % [length, depth]
	if not _cache.has(key):
		var frame := SurfaceTool.new()
		frame.begin(Mesh.PRIMITIVE_TRIANGLES)
		var glass := SurfaceTool.new()
		glass.begin(Mesh.PRIMITIVE_TRIANGLES)
		var metal := Color(0.5, 0.52, 0.55)
		var h := 2.35
		var hx := length * 0.5
		var hz := depth * 0.5
		for x in [-hx, hx]:
			for z in [-hz, hz]:
				_box(frame, Vector3(x, h * 0.5, z), Vector3(0.07, h, 0.07), metal)
		_box(frame, Vector3(0.0, h + 0.05, 0.0), Vector3(length + 0.25, 0.1, depth + 0.25), Color(0.3, 0.31, 0.33))
		_box(frame, Vector3(0.0, 0.45, hz - 0.25), Vector3(length * 0.7, 0.05, 0.38), Color(0.45, 0.32, 0.2))  # bench
		var g := Color(0.75, 0.85, 0.9, 0.22)
		_box(glass, Vector3(0.0, 1.2, hz), Vector3(length - 0.07, 2.0, 0.02), g)  # back wall
		for x in [-hx, hx]:
			_box(glass, Vector3(x, 1.2, hz - depth * 0.35), Vector3(0.02, 2.0, depth * 0.7), g)
		var m := ArrayMesh.new()
		frame.generate_normals()
		frame.commit(m)
		glass.commit(m)
		m.surface_set_material(0, solid_material())
		var gm := StandardMaterial3D.new()
		gm.vertex_color_use_as_albedo = true
		gm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		gm.roughness = 0.05
		gm.metallic_specular = 0.8
		gm.cull_mode = BaseMaterial3D.CULL_DISABLED
		m.surface_set_material(1, gm)
		_cache[key] = m
	return _cache[key]


static var _solid: StandardMaterial3D
static var _atlas: Texture2D


static func solid_material() -> StandardMaterial3D:
	if _solid == null:
		_solid = StandardMaterial3D.new()
		_solid.vertex_color_use_as_albedo = true
		_solid.roughness = 0.55
		_solid.metallic = 0.25
	return _solid


static func atlas() -> Texture2D:
	if _atlas == null:
		_atlas = load(ATLAS_PATH)
	return _atlas


static func _single(fill: Callable) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	fill.call(st)
	st.generate_normals()
	var m := st.commit()
	m.surface_set_material(0, solid_material())
	return m


## UV rect (position, size) of atlas cell `index`.
static func cell_rect(index: int) -> Rect2:
	return Rect2(Vector2(fmod(index, GRID), floorf(index / GRID)) / GRID, Vector2.ONE / GRID)


static func _sign_plate() -> ArrayMesh:
	# 1 x 1 quad facing -z, centred; the shader picks the atlas cell per instance.
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_normal(Vector3.FORWARD)
	var corners := [Vector3(-0.5, 0.5, 0), Vector3(0.5, 0.5, 0), Vector3(0.5, -0.5, 0), Vector3(-0.5, -0.5, 0)]
	# Seen from the front (-z), +x is on the left: u runs from +x to -x.
	var uvs := [Vector2(1, 0), Vector2(0, 0), Vector2(0, 1), Vector2(1, 1)]
	for k in [0, 2, 1, 0, 3, 2]:  # clockwise seen from the front (-z)
		st.set_uv(uvs[k])
		st.add_vertex(corners[k])
	var m := st.commit()
	var mat := ShaderMaterial.new()
	mat.shader = SIGN_SHADER
	mat.set_shader_parameter("atlas", atlas())
	mat.set_shader_parameter("grid", GRID)
	m.surface_set_material(0, mat)
	return m


## A traffic-light head: housing (surface 0) and lenses (surface 1). Origin = the pole axis at
## the bottom of the housing; the housing hangs in front of the pole (-z).
static func _head(pedestrian: bool) -> ArrayMesh:
	var housing := SurfaceTool.new()
	housing.begin(Mesh.PRIMITIVE_TRIANGLES)
	var lens := SurfaceTool.new()
	lens.begin(Mesh.PRIMITIVE_TRIANGLES)
	var dark := Color(0.07, 0.07, 0.075)
	var height := PEDESTRIAN_HEAD_HEIGHT if pedestrian else VEHICLE_HEAD_HEIGHT
	var width := 0.3 if pedestrian else 0.32
	var depth := 0.22
	var back := -0.08
	var front := back - depth
	_box(housing, Vector3(0.0, height * 0.5, back - depth * 0.5), Vector3(width, height, depth), dark)
	_box(housing, Vector3(0.0, height * 0.5, back + 0.02), Vector3(0.1, height * 0.6, 0.06), dark)  # bracket
	var slots: Array
	if pedestrian:
		slots = [[0.45, Color(1, 0, 0), "ped_stand"], [0.17, Color(0, 0, 1), "ped_walk"]]
	else:
		slots = [[0.795, Color(1, 0, 0), "lamp"], [0.475, Color(0, 1, 0), "lamp"], [0.155, Color(0, 0, 1), "lamp"]]
	for s: Array in slots:
		var y: float = s[0]
		var r := 0.11 if pedestrian else 0.1
		_lens(lens, Vector3(0.0, y, front - 0.004), r, s[1], cell_rect(ObjectStyles.cell_index(s[2])))
		if not pedestrian:  # visor over each lens
			_box(housing, Vector3(0.0, y + r + 0.01, front - 0.07), Vector3(2.0 * r + 0.04, 0.015, 0.14), dark)
	var m := ArrayMesh.new()
	housing.generate_normals()
	housing.commit(m)
	lens.commit(m)
	m.surface_set_material(0, solid_material())
	var mat := ShaderMaterial.new()
	mat.shader = LAMP_SHADER
	mat.set_shader_parameter("atlas", atlas())
	m.surface_set_material(1, mat)
	return m


## A square lens facing -z at `c`, half size `r`; the mask (disc or figure) comes from the atlas.
static func _lens(st: SurfaceTool, c: Vector3, r: float, slot: Color, uv: Rect2) -> void:
	st.set_normal(Vector3.FORWARD)
	st.set_color(slot)
	var corners := [Vector3(-r, r, 0), Vector3(r, r, 0), Vector3(r, -r, 0), Vector3(-r, -r, 0)]
	var uvs := [uv.position + Vector2(uv.size.x, 0), uv.position, uv.position + Vector2(0, uv.size.y), uv.end]  # u mirrored, as the plate
	for k in [0, 2, 1, 0, 3, 2]:  # clockwise seen from the front (-z)
		st.set_uv(uvs[k])
		st.add_vertex(c + corners[k])


static func _bench(st: SurfaceTool) -> void:
	var wood := Color(0.42, 0.28, 0.16)
	var iron := Color(0.2, 0.21, 0.22)
	_box(st, Vector3(0.0, 0.45, 0.0), Vector3(1.8, 0.05, 0.42), wood)
	_box(st, Vector3(0.0, 0.78, 0.2), Vector3(1.8, 0.3, 0.04), wood)
	for x in [-0.75, 0.75]:
		_box(st, Vector3(x, 0.22, 0.0), Vector3(0.05, 0.45, 0.4), iron)
		_box(st, Vector3(x, 0.65, 0.19), Vector3(0.05, 0.45, 0.04), iron)


static func _waste_basket(st: SurfaceTool) -> void:
	_cylinder(st, Vector3.ZERO, 1.0, 0.03, 6, Color(0.3, 0.3, 0.3))
	_cylinder(st, Vector3(0.0, 0.45, -0.2), 0.5, 0.18, 10, Color(0.18, 0.33, 0.24))


static func _bicycle_parking(st: SurfaceTool) -> void:
	var steel := Color(0.6, 0.62, 0.64)
	for x in [-1.0, 0.0, 1.0]:
		for z in [-0.35, 0.35]:
			_cylinder(st, Vector3(x, 0.0, z), 0.8, 0.025, 6, steel)
		_box(st, Vector3(x, 0.8, 0.0), Vector3(0.05, 0.05, 0.75), steel)


## Axis-aligned box centred at `c`.
static func _box(st: SurfaceTool, c: Vector3, size: Vector3, color: Color) -> void:
	var h := size * 0.5
	st.set_smooth_group(0xFFFFFFFF)  # flat faces
	st.set_color(color)
	var faces := [  # normal, two tangent axes
		[Vector3.RIGHT, Vector3.BACK, Vector3.UP], [Vector3.LEFT, Vector3.FORWARD, Vector3.UP],
		[Vector3.UP, Vector3.RIGHT, Vector3.BACK], [Vector3.DOWN, Vector3.RIGHT, Vector3.FORWARD],
		[Vector3.BACK, Vector3.LEFT, Vector3.UP], [Vector3.FORWARD, Vector3.RIGHT, Vector3.UP],
	]
	for f: Array in faces:
		var n: Vector3 = f[0]
		var u: Vector3 = f[1]
		var v: Vector3 = f[2]
		var o := c + n * h
		var du := u * h
		var dv := v * h
		var q := [o - du - dv, o + du - dv, o + du + dv, o - du + dv]
		# Clockwise seen from outside: Godot's front faces.
		for k in [0, 1, 2, 0, 2, 3]:
			st.add_vertex(q[k])


## Vertical cylinder (open ends) from `base` up by `height`.
static func _cylinder(st: SurfaceTool, base: Vector3, height: float, r: float, sides: int, color: Color) -> void:
	st.set_color(color)
	st.set_smooth_group(1)  # round side
	for i in sides:
		var a0 := TAU * i / sides
		var a1 := TAU * (i + 1) / sides
		var p0 := base + Vector3(cos(a0) * r, 0.0, sin(a0) * r)
		var p1 := base + Vector3(cos(a1) * r, 0.0, sin(a1) * r)
		var up := Vector3(0.0, height, 0.0)
		for p: Vector3 in [p0, p1, p1 + up, p0, p1 + up, p0 + up]:  # clockwise from outside
			st.add_vertex(p)
	# Top cap.
	st.set_smooth_group(0xFFFFFFFF)
	var top := base + Vector3(0.0, height, 0.0)
	for i in sides:
		var a0 := TAU * i / sides
		var a1 := TAU * (i + 1) / sides
		for p: Vector3 in [top, top + Vector3(cos(a0) * r, 0, sin(a0) * r), top + Vector3(cos(a1) * r, 0, sin(a1) * r)]:
			st.add_vertex(p)
