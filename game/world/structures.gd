class_name StructureLayer
extends Node3D
## Bridges and tunnels of a region (tile part `structures.bin`, docs/formats/tile-v0.md), meshed
## per tile by the C++ StructureBuilder: render meshes with the game's materials, collision
## (deck tops, parapets, supports, tunnel walls and portals), terrain holes at tunnel portals,
## the cover map (no rain, snow or sky light below decks and in tunnels; shaders/cover.gdshaderinc)
## and real lights at the tunnel lamps nearest to the camera.

const MAX_RAW_SIZE := 32 * 1024 * 1024
const ENCODING := "omniabus-structures-v1"
const COVER_CELLS := 512  # cover map: 512 x 512 cells of 1 m around the camera
const COVER_CELL := 1.0
const COVER_RECENTRE := 96.0  # m the camera may move from the map centre before it is redrawn
const NO_COVER := -10000.0
const COVER_FLOATS := 12  # per cover quad, StructureBuilder.COVER_FLOATS
const LIGHTS := 6  # pooled tunnel lights near the camera
const LIGHT_REACH := 70.0  # m: tunnel lamps farther from the camera get no real light
const MATERIAL_NAMES := ["concrete", "steel", "stone", "brick", "wood", "lining", "lamp"]
const LINING_NAMES := ["lining", "lamp"]  # drawn inside tunnels, by INSIDE_SHADER from outside
const LINING_GROUP := "tunnel_lining"  # the lining's meshes
## View distances (m) by mesh name prefix: whole structures are landmarks, details are small.
const RANGES := {"structures": 3000.0, "structdetail": 400.0}

const OUTSIDE_SHADER := preload("res://shaders/structure.gdshader")
const INSIDE_SHADER := preload("res://shaders/structure_inside.gdshader")

var _materials: Array[ShaderMaterial] = []
var _camera_in_tunnel := false
var _cover := PackedFloat32Array()  # cover quads of all tiles, COVER_FLOATS each, scene frame
var _lamps := PackedFloat32Array()  # tunnel lamps of all tiles, x, y, z, scene frame
var _lamp_cells := {}  # Vector2i cell (LIGHT_REACH wide) -> PackedInt32Array of offsets into _lamps
var _tile_cover := {}  # tile node instance id -> its cover quads (scene frame), for unregister_tile
var _tile_lamps := {}  # tile node instance id -> its tunnel lamps (x, y, z, scene frame)
var _cover_centre := Vector2(INF, INF)
## The cover_rect last published to the shaders (reading globals back is editor-only).
static var published_rect := Vector4(0.0, 0.0, 1.0, 0.0)
var _cover_image: Image
var _cover_texture: ImageTexture
var _cover_task := -1  # worker rasterizing the cover map
var _cover_drawn: Array = []  # [rgba, Vector2 x0/z0] from the worker
var _lights: Array[OmniLight3D] = []
var _light_tick := 0.0
var stats := {"decks": 0, "tunnels": 0, "holes": 0, "triangles": 0, "mesh_ms": 0.0, "upload_ms": 0.0}


## The tile's structures part parsed and checked against its tile.json header, or null (no
## part: null without error; `error` set when it is broken).
static func open_part(region: WorldRegion, id: String, meta: Dictionary, result: Dictionary) -> StructureBuilder:
	result.error = OK
	if region.legacy:
		return null
	var header: Variant = meta.get("structures")
	if header != null and not region.has_part(id, "structures.bin") \
			and region.manifest.tiles.get(id, {}).get("parts", {}).has("structures.bin"):
		return null  # a part_version this game cannot read: skipped (WorldRegion warned)
	var bytes := region.part(id, "structures.bin")
	if header == null and bytes.is_empty():
		return null
	if not header is Dictionary or header.get("encoding") != ENCODING:
		push_error("tile %s: structures encoding %s, expected %s" % [id, header, ENCODING])
		result.error = ERR_FILE_UNRECOGNIZED
		return null
	if bytes.is_empty():
		push_error("tile %s: tile.json lists structures but the part is missing or damaged" % id)
		result.error = ERR_FILE_CORRUPT
		return null
	var builder := StructureBuilder.new()
	if not builder.parse(bytes):
		push_error("tile %s: structures.bin: %s" % [id, builder.get_error()])
		result.error = ERR_FILE_CORRUPT
		return null
	var counts := builder.counts()
	for key in ["decks", "tunnels", "holes"]:
		if int(header.get(key, -1)) != int(counts[key]):
			push_error("tile %s: tile.json says %s %s, structures.bin has %d" % [id, header.get(key), key, counts[key]])
			result.error = ERR_FILE_CORRUPT
			return null
	return builder


func _init() -> void:
	name = "Structures"
	_materials = _make_materials()


## Meshes and collision of one tile's structures below `tile_node` (placed by `xf` in the scene);
## `heights` + `terrain` (tile.json grid): the tile's ground, portal facades reach up to it.
func add_tile(tile_node: Node3D, builder: StructureBuilder, xf: Transform3D, heights := PackedFloat32Array(),
		terrain := {}) -> void:
	build_meshes(tile_node, builder, heights, terrain)
	register_tile(tile_node, builder, xf)


## The render meshes of add_tile() below `tile_node` (node "Structures"). Safe on a worker
## thread while `tile_node` is outside the tree: it only reads the shared materials.
func build_meshes(tile_node: Node3D, builder: StructureBuilder, heights := PackedFloat32Array(),
		terrain := {}) -> void:
	var root := Node3D.new()
	root.name = "Structures"
	tile_node.add_child(root)
	for part: Dictionary in builder.build(heights, terrain):
		var mi := MeshInstance3D.new()
		mi.name = part.name
		mi.mesh = part.mesh
		mi.position = part.position
		mi.material_override = _materials[int(part.material)]
		mi.visibility_range_end = RANGES["structdetail" if part.detail else "structures"]
		mi.visibility_range_end_margin = 20.0
		if part.detail or OS.has_environment("OMNIABUS_DEBUG_NO_SHADOWS"):
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		elif MATERIAL_NAMES[int(part.material)] == "lining":
			mi.add_to_group(LINING_GROUP)
		root.add_child(mi)


## The rest of add_tile() after build_meshes(), on the main thread: collision below `tile_node`,
## stats, cover quads and tunnel lamps (placed by `xf` in the scene). `queue_collision` (a
## Callable(faces: PackedVector3Array, body: StaticBody3D, name: String)): the collision shapes
## are handed to it instead of being made now (Jolt builds a trimesh shape on the main thread
## when it enters the tree: TileWorld builds them nearest to the bus first, within its budget).
func register_tile(tile_node: Node3D, builder: StructureBuilder, xf: Transform3D, queue_collision := Callable()) -> void:
	var body := StaticBody3D.new()
	body.name = "StructureCollision"
	tile_node.add_child(body)
	if _camera_in_tunnel:
		_set_lining_shadows(true)  # the new tile's too
	for c: Dictionary in builder.get_collision():
		if queue_collision.is_valid():
			queue_collision.call(c.faces, body, String(c.name))
			continue
		var shape := ConcavePolygonShape3D.new()
		shape.backface_collision = true  # thin parapets and walls: solid from both sides
		shape.set_faces(c.faces)
		var col := CollisionShape3D.new()
		col.name = c.name
		col.shape = shape
		body.add_child(col)
	var st := builder.get_last_stats()
	if st.get("truncated", false):
		push_warning("tile %s: structures exceed the meshing budget, the rest is left out" % tile_node.get_meta("tile_id", ""))
	var counts := builder.counts()
	for key in ["decks", "tunnels", "holes"]:
		stats[key] += int(counts[key])
	stats.triangles += int(st.triangles)
	stats.mesh_ms += float(st.mesh_ms)
	stats.upload_ms += float(st.upload_ms)
	var cover := transform_cover(builder.get_cover(), xf)
	_cover.append_array(cover)
	var lamps := builder.get_lamps()
	var own := PackedFloat32Array()
	for i in range(0, lamps.size() - 4, 5):
		var p := xf * Vector3(lamps[i], lamps[i + 1], lamps[i + 2])
		_add_lamp(p)
		own.append_array(PackedFloat32Array([p.x, p.y, p.z]))
	_tile_cover[tile_node.get_instance_id()] = cover
	_tile_lamps[tile_node.get_instance_id()] = own
	if _touches_map(cover):
		_cover_centre = Vector2(INF, INF)  # redraw with the new tile


## Forgets the cover quads and tunnel lamps of `tile_node` (unloaded while streaming, ADR 0019
## §4.5); its meshes and collision go with the node.
func unregister_tile(tile_node: Node3D) -> void:
	var key := tile_node.get_instance_id()
	if not _tile_cover.has(key):
		return
	var gone: PackedFloat32Array = _tile_cover[key]
	_tile_cover.erase(key)
	_tile_lamps.erase(key)
	_cover = PackedFloat32Array()
	for c: PackedFloat32Array in _tile_cover.values():
		_cover.append_array(c)
	_lamps = PackedFloat32Array()
	_lamp_cells = {}
	for l: PackedFloat32Array in _tile_lamps.values():
		for i in range(0, l.size() - 2, 3):
			_add_lamp(Vector3(l[i], l[i + 1], l[i + 2]))
	if _touches_map(gone):
		_cover_centre = Vector2(INF, INF)


## Whether any of `quads` (scene frame) lies in the cover map drawn now (else no redraw: a tile
## joining or leaving far from the camera does not change it).
func _touches_map(quads: PackedFloat32Array) -> bool:
	if _cover_centre == Vector2(INF, INF) or _cover_image == null:
		return true
	var half := COVER_CELLS * COVER_CELL * 0.5
	var map := Rect2(_cover_centre - Vector2(half, half), Vector2(2.0 * half, 2.0 * half))
	for i in range(0, quads.size() - COVER_FLOATS + 1, COVER_FLOATS):
		var q := Rect2(quads[i], quads[i + 1], 0.0, 0.0)
		for k in range(1, 4):
			q = q.expand(Vector2(quads[i + k * 2], quads[i + k * 2 + 1]))
		if q.intersects(map, true):
			return true
	return false


func _add_lamp(p: Vector3) -> void:
	var cell := Vector2i(floori(p.x / LIGHT_REACH), floori(p.z / LIGHT_REACH))
	if not _lamp_cells.has(cell):
		_lamp_cells[cell] = PackedInt32Array()
	_lamp_cells[cell].append(_lamps.size())
	_lamps.append_array(PackedFloat32Array([p.x, p.y, p.z]))


## Cover quads of all tiles in the scene frame (COVER_FLOATS each, see transform_cover()).
func cover_world() -> PackedFloat32Array:
	return _cover


## Cover quads (COVER_FLOATS each: x, z of four corners, underside y, tunnel, light, tunnel
## height, negative where the ground buries the tube and its outside is not drawn) moved by `xf`.
static func transform_cover(quads: PackedFloat32Array, xf: Transform3D) -> PackedFloat32Array:
	if xf == Transform3D.IDENTITY:
		return quads
	var out := quads.duplicate()
	for i in range(0, out.size() - COVER_FLOATS + 1, COVER_FLOATS):
		var y := 0.0
		for k in 4:
			var p := xf * Vector3(out[i + k * 2], out[i + 8], out[i + k * 2 + 1])
			out[i + k * 2] = p.x
			out[i + k * 2 + 1] = p.z
			y += p.y * 0.25
		out[i + 8] = y
	return out


## The cover map is global: a region without structures (or the menu) must not see this one's.
func _exit_tree() -> void:
	if _cover_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_cover_task)
		_cover_task = -1
	if _cover_texture != null:
		_publish_rect(Vector4(0.0, 0.0, 1.0, 0.0))
		_cover_centre = Vector2(INF, INF)


static func _publish_rect(rect: Vector4) -> void:
	published_rect = rect
	RenderingServer.global_shader_parameter_set("cover_rect", rect)


func _process(delta: float) -> void:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var at := cam.global_position
	if _cover_task >= 0:
		if WorkerThreadPool.is_task_completed(_cover_task):
			WorkerThreadPool.wait_for_task_completion(_cover_task)
			_cover_task = -1
			_show_cover(_cover_drawn[0], _cover_drawn[1])
	elif _cover.size() > 0 and Vector2(at.x, at.z).distance_to(_cover_centre) > COVER_RECENTRE:
		_update_cover(Vector2(at.x, at.z), _cover_image != null)
	_set_camera_in_tunnel(in_tunnel(at))
	_light_tick -= delta
	if _light_tick <= 0.0 and _lamps.size() > 0:
		_light_tick = 0.2
		_update_lights(at)


## Redraws the cover map centred on `centre` (world x, z) and publishes it to the shaders;
## `async`: rasterized on a worker (~10-30 ms for 512² cells), shown when it is done (the old
## map stays meanwhile; it reaches COVER_CELLS / 2 - COVER_RECENTRE = 160 m beyond the camera).
func _update_cover(centre: Vector2, async := false) -> void:
	_cover_centre = centre
	var half := COVER_CELLS * COVER_CELL * 0.5
	var x0 := floorf(centre.x - half)
	var z0 := floorf(centre.y - half)
	if async:
		var quads := _cover.duplicate()  # register_tile appends to _cover in place meanwhile
		_cover_task = WorkerThreadPool.add_task(func() -> void:
			_cover_drawn = [StructureBuilder.rasterize_cover(quads, x0, z0, COVER_CELL, COVER_CELLS, NO_COVER),
				Vector2(x0, z0)], false, "cover map")
		return
	_show_cover(StructureBuilder.rasterize_cover(_cover, x0, z0, COVER_CELL, COVER_CELLS, NO_COVER), Vector2(x0, z0))


func _show_cover(rgba: PackedFloat32Array, at: Vector2) -> void:
	var x0 := at.x
	var z0 := at.y
	if _cover_image == null:
		_cover_image = Image.create_from_data(COVER_CELLS, COVER_CELLS, false, Image.FORMAT_RGBAF, rgba.to_byte_array())
		_cover_texture = ImageTexture.create_from_image(_cover_image)
		RenderingServer.global_shader_parameter_set("cover_map", _cover_texture)
	else:
		_cover_image.set_data(COVER_CELLS, COVER_CELLS, false, Image.FORMAT_RGBAF, rgba.to_byte_array())
		_cover_texture.update(_cover_image)
	_publish_rect(Vector4(x0, z0, COVER_CELL, COVER_CELLS))


## Whether `at` lies in a tunnel tube, from the cover map. The same test as tube_at() in
## cover.gdshaderinc (own cell, then the three next nearest: cells at slanted walls and at kinks are
## uncovered although part of them lies in the tube): keep the two alike.
func in_tunnel(at: Vector3) -> bool:
	if _cover_image == null:
		return false
	var p := Vector2(at.x - published_rect.x, at.z - published_rect.y) / COVER_CELL
	var cell := Vector2i(p.floor())
	var side := Vector2i(1 if p.x - cell.x >= 0.5 else -1, 1 if p.y - cell.y >= 0.5 else -1)
	for i in 4:
		var near := cell + Vector2i(side.x * (i & 1), side.y * (i >> 1))
		if not Rect2i(0, 0, COVER_CELLS, COVER_CELLS).has_point(near):
			continue
		var c := _cover_image.get_pixelv(near)
		if c.g > 0.5 and at.y <= c.r + 0.5 and at.y >= c.r - absf(c.a) - 1.0:
			return true
	return false


## Seen from inside a tunnel, lining and lamps take the plain shader: the test whether they are
## seen through missing skin costs ~5 ms there (UHD 630, High) even when it is skipped per pixel.
## The lining also stops the sun then, in place of the skin (from outside it would shade the ground that
## dips into the tube).
func _set_camera_in_tunnel(inside: bool) -> void:
	if inside == _camera_in_tunnel:
		return
	_camera_in_tunnel = inside
	for key: String in LINING_NAMES:
		_materials[MATERIAL_NAMES.find(key)].shader = OUTSIDE_SHADER if inside else INSIDE_SHADER
	_set_lining_shadows(inside)


## `both`: also the lining's back, which faces the sun, casts shadows.
func _set_lining_shadows(both: bool) -> void:
	get_tree().set_group(LINING_GROUP, "cast_shadow", GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED if both \
			else GeometryInstance3D.SHADOW_CASTING_SETTING_ON)


## The cover at a world position: {under: below a deck or tunnel ceiling, tunnel, light}.
func cover_at(world: Vector3) -> Dictionary:
	var quads := _cover
	var out := {"under": false, "tunnel": false, "light": 0.0}
	for i in range(0, quads.size() - COVER_FLOATS + 1, COVER_FLOATS):
		var poly := PackedVector2Array([Vector2(quads[i], quads[i + 1]), Vector2(quads[i + 2], quads[i + 3]),
			Vector2(quads[i + 4], quads[i + 5]), Vector2(quads[i + 6], quads[i + 7])])
		if world.y < quads[i + 8] and Geometry2D.is_point_in_polygon(Vector2(world.x, world.z), poly):
			out.under = true
			out.tunnel = out.tunnel or quads[i + 9] > 0.5
			out.light = maxf(out.light, quads[i + 10])
	return out


## Puts the pooled lights at the tunnel lamps nearest to the camera (none farther than
## LIGHT_REACH: outside tunnels they are all off).
func _update_lights(at: Vector3) -> void:
	var near: Array = []
	# Only the 3 x 3 grid cells around the camera (cells are LIGHT_REACH wide).
	var c := Vector2i(floori(at.x / LIGHT_REACH), floori(at.z / LIGHT_REACH))
	for dx in range(-1, 2):
		for dz in range(-1, 2):
			for i: int in _lamp_cells.get(c + Vector2i(dx, dz), PackedInt32Array()):
				var d := at.distance_squared_to(Vector3(_lamps[i], _lamps[i + 1], _lamps[i + 2]))
				if d < LIGHT_REACH * LIGHT_REACH:
					near.append([d, i])
	near.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	while _lights.size() < mini(near.size(), LIGHTS):
		var l := OmniLight3D.new()
		l.light_color = Color(1.0, 0.93, 0.8)
		l.light_energy = 1.6
		l.omni_range = 14.0
		l.omni_attenuation = 1.2
		l.shadow_enabled = false
		add_child(l)
		_lights.append(l)
	for k in _lights.size():
		var on := k < near.size()
		_lights[k].visible = on
		if on:
			var i: int = near[k][1]
			_lights[k].global_position = Vector3(_lamps[i], _lamps[i + 1], _lamps[i + 2])


func _make_materials() -> Array[ShaderMaterial]:
	var plaster: Texture2D = load("res://assets/textures/plaster/color.jpg")
	var paving: Texture2D = load("res://assets/textures/paving/color.jpg")
	# name: [colour, texture, tile size, texture mean, roughness, metallic, pattern, emissive]
	var looks := {
		"concrete": [Color(0.62, 0.61, 0.58), plaster, 4.0, Vector3(0.5, 0.48, 0.44), 0.9, 0.0, 0, 0.0],
		"steel": [Color(0.32, 0.38, 0.4), null, 1.0, Vector3.ONE, 0.45, 0.6, 0, 0.0],
		"stone": [Color(0.6, 0.56, 0.5), paving, 2.0, Vector3(0.275, 0.268, 0.243), 0.9, 0.0, 1, 0.0],
		"brick": [Color(0.55, 0.3, 0.22), plaster, 2.0, Vector3(0.5, 0.48, 0.44), 0.85, 0.0, 2, 0.0],
		"wood": [Color(0.42, 0.3, 0.2), null, 1.0, Vector3.ONE, 0.8, 0.0, 3, 0.0],
		"lining": [Color(0.66, 0.67, 0.68), plaster, 3.0, Vector3(0.5, 0.48, 0.44), 0.6, 0.0, 4, 0.0],
		"lamp": [Color(1.0, 0.95, 0.85), null, 1.0, Vector3.ONE, 0.3, 0.0, 0, 2.5],
	}
	var out: Array[ShaderMaterial] = []
	for key: String in MATERIAL_NAMES:
		var l: Array = looks[key]
		var m := ShaderMaterial.new()
		m.shader = INSIDE_SHADER if key in LINING_NAMES else OUTSIDE_SHADER
		m.set_shader_parameter("albedo_color", l[0])
		m.set_shader_parameter("use_texture", l[1] != null)
		if l[1] != null:
			m.set_shader_parameter("albedo_tex", l[1])
		m.set_shader_parameter("tile_size", l[2])
		m.set_shader_parameter("texture_mean", l[3])
		m.set_shader_parameter("roughness_value", l[4])
		m.set_shader_parameter("metallic_value", l[5])
		m.set_shader_parameter("pattern", l[6])
		m.set_shader_parameter("emissive", l[7])
		out.append(m)
	return out
