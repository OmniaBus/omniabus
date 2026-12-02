extends Node3D
## Loads one OmniaBus tile (format v0, docs/formats/tile-v0.md) and places the bus at its spawn point.
## Tile directory: environment variable OMNIABUS_TILE, default ~/OmniaBus/data/tiles/linz38-dev.

const SUPPORTED_FORMAT := "0.3"

@export var bus_path: NodePath

var tile: Dictionary
var _route_line: MeshInstance3D


func _ready() -> void:
	var dir := OS.get_environment("OMNIABUS_TILE")
	if dir.is_empty() and Game.start_place.has("tile_dir"):
		dir = Game.start_place.tile_dir
	if dir.is_empty():
		dir = OS.get_environment("HOME").path_join("OmniaBus/data/tiles/linz38-dev")
	var err := load_tile(dir)
	if err != OK:
		push_error("could not load tile from %s (%s)" % [dir, error_string(err)])
		return
	_place_bus()


func load_tile(dir: String) -> Error:
	var text := FileAccess.get_file_as_string(dir.path_join("tile.json"))
	if text.is_empty():
		return ERR_FILE_NOT_FOUND
	tile = JSON.parse_string(text)
	if tile == null or tile.get("format") != "omniabus-tile":
		return ERR_FILE_UNRECOGNIZED
	if tile.format_version != SUPPORTED_FORMAT:
		push_error("tile format %s, expected %s" % [tile.format_version, SUPPORTED_FORMAT])
		return ERR_FILE_UNRECOGNIZED
	var err := _load_terrain(dir.path_join(tile.terrain.file))
	if err != OK:
		return err
	err = _load_meshes(dir.path_join(tile.meshes.file))
	if err != OK:
		return err
	if tile.has("lamps"):
		var lights := preload("res://world/street_lights.gd").new()
		lights.name = "StreetLights"
		add_child(lights)
		lights.setup(FileAccess.get_file_as_bytes(dir.path_join(tile.lamps.file)).to_float32_array())
	if tile.has("trees"):
		_load_trees(dir.path_join(tile.trees.file), int(tile.trees.count))
	_build_stops()
	_build_route_line()
	print("tile %s loaded: %d roads, %d stops" % [tile.id, tile.roads.size(), tile.stops.size()])
	return OK


func _load_terrain(path: String) -> Error:
	var t: Dictionary = tile.terrain
	var bytes := FileAccess.get_file_as_bytes(path)
	var width := int(t.width)
	var depth := int(t.depth)
	if bytes.size() != width * depth * 4:
		return ERR_FILE_CORRUPT
	var shape := HeightMapShape3D.new()
	shape.map_width = width
	shape.map_depth = depth
	shape.map_data = bytes.to_float32_array()
	var col := CollisionShape3D.new()
	col.shape = shape
	var s: float = t.spacing
	# HeightMapShape3D is centred on its origin with 1 m between samples.
	col.position = Vector3(t.min_x + (width - 1) * s * 0.5, 0.0, t.min_z + (depth - 1) * s * 0.5)
	col.scale = Vector3(s, 1.0, s)
	var body := StaticBody3D.new()
	body.name = "TerrainCollision"
	body.add_child(col)
	add_child(body)
	return OK


func _load_meshes(path: String) -> Error:
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	var err := doc.append_from_file(path, state)
	if err != OK:
		return err
	var scene := doc.generate_scene(state)
	scene.name = "Meshes"
	add_child(scene)
	_apply_materials(scene)
	# Road surfaces get their own collision so wheels ride on them, not on the terrain below.
	var body := StaticBody3D.new()
	body.name = "RoadCollision"
	add_child(body)
	var building_body := StaticBody3D.new()
	building_body.name = "BuildingCollision"
	add_child(building_body)
	for node in scene.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		var is_building := mi.name.begins_with("buildings")
		if is_building and OS.has_environment("OMNIABUS_DEBUG_NO_BUILDING_COLLISION"):
			continue
		if mi.name.begins_with("roads") or mi.name.begins_with("sidewalks") or mi.name.begins_with("kerbs") \
				or is_building:
			var col := CollisionShape3D.new()
			col.name = "col_" + mi.name
			col.shape = mi.mesh.create_trimesh_shape()
			col.transform = mi.global_transform
			(building_body if is_building else body).add_child(col)
	_apply_visibility_ranges(scene)
	return OK


## Level of detail: terrain chunks come in LODs (`_lod0` near … `_lod2` far); small road
## details fade out with distance. Ranges in metres from the camera.
const LOD_RANGES := {
	"lod0": Vector2(0.0, 220.0),  # finest terrain is the costliest layer: keep it close
	"lod1": Vector2(220.0, 1200.0),
	"lod2": Vector2(1200.0, 0.0),  # 0 = no upper limit
}
const DETAIL_RANGES := {"markings": 300.0, "kerbs": 300.0, "sidewalks": 700.0, "roads": 2500.0,
	"buildings": 1800.0}


func _apply_visibility_ranges(root: Node) -> void:
	for node in root.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		var n := String(mi.name)
		if n.begins_with("terrain"):
			var r: Vector2 = LOD_RANGES.get(n.get_slice("_", 3), Vector2.ZERO)
			mi.visibility_range_begin = r.x
			mi.visibility_range_end = r.y
			mi.visibility_range_begin_margin = 10.0
			mi.visibility_range_end_margin = 10.0
		else:
			for prefix in DETAIL_RANGES:
				if n.begins_with(prefix):
					mi.visibility_range_end = DETAIL_RANGES[prefix]
					mi.visibility_range_end_margin = 20.0


const TREE_CHUNK := 256.0  # m
const TREE_RANGE := 650.0  # m, trees fade out beyond this distance (forests stay dark green on the ground)


## Trees: one MultiMesh per chunk and kind (0 broadleaf, 1 conifer), unit-height models
## scaled per instance; colours vary slightly per tree (seeded by position, deterministic).
func _load_trees(path: String, count: int) -> void:
	var data := FileAccess.get_file_as_bytes(path).to_float32_array()
	if data.size() != count * 5:
		push_error("trees.bin has unexpected size")
		return
	var models := [_tree_model(false), _tree_model(true)]
	var buckets := {}
	for i in count:
		var b := i * 5
		var key := Vector3i(floori(data[b] / TREE_CHUNK), floori(data[b + 2] / TREE_CHUNK), int(data[b + 4]))
		if not buckets.has(key):
			buckets[key] = PackedInt32Array()
		buckets[key].append(b)
	for key in buckets:
		var idx: PackedInt32Array = buckets[key]
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.mesh = models[key.z]
		mm.instance_count = idx.size()
		var centre := Vector3((key.x + 0.5) * TREE_CHUNK, 0.0, (key.y + 0.5) * TREE_CHUNK)
		for j in idx.size():
			var b := idx[j]
			var h := data[b + 3]
			var rot := fposmod(data[b] * 12.9898 + data[b + 2] * 78.233, TAU)
			var basis := Basis(Vector3.UP, rot).scaled(Vector3(h, h, h))
			mm.set_instance_transform(j, Transform3D(basis, Vector3(data[b], data[b + 1], data[b + 2]) - centre))
			var shade := 0.85 + 0.3 * fposmod(data[b] * 0.731 + data[b + 2] * 0.377, 1.0)
			mm.set_instance_color(j, Color(shade, shade, shade * 0.95))
		var inst := MultiMeshInstance3D.new()
		inst.multimesh = mm
		inst.position = centre
		inst.visibility_range_end = TREE_RANGE
		inst.visibility_range_end_margin = 50.0
		inst.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
		add_child(inst)


## A tree one metre high (scaled per instance): trunk plus a round (broadleaf) or conical
## (conifer) crown, low-poly to keep thousands of trees cheap.
func _tree_model(conifer: bool) -> ArrayMesh:
	var trunk_mat := StandardMaterial3D.new()
	trunk_mat.albedo_color = Color(0.33, 0.25, 0.18)
	trunk_mat.vertex_color_use_as_albedo = false
	var crown_mat := ShaderMaterial.new()
	crown_mat.shader = preload("res://shaders/tree_crown.gdshader")
	crown_mat.set_shader_parameter("conifer", conifer)
	crown_mat.set_shader_parameter("summer_color", Color(0.16, 0.30, 0.13) if conifer else Color(0.24, 0.40, 0.16))
	var trunk := CylinderMesh.new()
	trunk.top_radius = 0.025
	trunk.bottom_radius = 0.035
	trunk.height = 0.4
	trunk.radial_segments = 4
	trunk.rings = 1
	var crown: PrimitiveMesh
	var crown_y: float
	if conifer:
		var cone := CylinderMesh.new()
		cone.top_radius = 0.0
		cone.bottom_radius = 0.2
		cone.height = 0.85
		cone.radial_segments = 6
		cone.rings = 1
		crown = cone
		crown_y = 0.15 + 0.425
	else:
		var sphere := SphereMesh.new()
		sphere.radius = 0.3
		sphere.height = 0.6
		sphere.radial_segments = 6
		sphere.rings = 3
		crown = sphere
		crown_y = 0.65
	var mesh := ArrayMesh.new()
	for part in [[trunk, 0.2, trunk_mat], [crown, crown_y, crown_mat]]:
		var arrays: Array = part[0].get_mesh_arrays()
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		for v in verts.size():
			verts[v].y += part[1]
		arrays[Mesh.ARRAY_VERTEX] = verts
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		mesh.surface_set_material(mesh.get_surface_count() - 1, part[2])
	return mesh


func _texture(m: ShaderMaterial, name: String, tile_size: float, mean: Vector3, normal_strength: float) -> void:
	m.set_shader_parameter("use_texture", not OS.has_environment("OMNIABUS_DEBUG_NO_GROUND_TEXTURES"))
	m.set_shader_parameter("albedo_tex", load("res://assets/textures/%s/color.jpg" % name))
	m.set_shader_parameter("normal_tex", load("res://assets/textures/%s/normal.jpg" % name))
	m.set_shader_parameter("rough_tex", load("res://assets/textures/%s/roughness.jpg" % name))
	m.set_shader_parameter("tile_size", tile_size)
	m.set_shader_parameter("texture_mean", mean)
	m.set_shader_parameter("normal_strength", normal_strength)


func _surface(shader: Shader, colour: Color, vertex_rgb: bool, roughness: float) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = shader
	m.set_shader_parameter("albedo_color", colour)  # source_color: Godot converts sRGB itself
	m.set_shader_parameter("use_vertex_rgb", vertex_rgb)
	m.set_shader_parameter("roughness_value", roughness)
	return m


## Looks are decided by the game, not the tile: materials are assigned by mesh name.
func _apply_materials(root: Node) -> void:
	var surface := preload("res://shaders/lit_surface.gdshader")
	var building_shader := preload("res://shaders/building.gdshader")
	var grass := _surface(surface, Color.WHITE, true, 0.95)
	grass.set_shader_parameter("lamp_strength", 0.3)  # lamps light mainly the street, not the meadows
	_texture(grass, "grass", 3.0, Vector3(0.127, 0.161, 0.034), 0.6)
	var asphalt := _surface(surface, Color(0.27, 0.27, 0.28), false, 0.85)
	_texture(asphalt, "asphalt", 5.0, Vector3(0.195, 0.195, 0.195), 0.7)
	var paving := _surface(surface, Color(0.55, 0.54, 0.52), false, 0.9)
	_texture(paving, "paving", 2.5, Vector3(0.275, 0.268, 0.243), 0.6)
	paving.set_shader_parameter("detail_amount", 0.5)
	var kerb := _surface(surface, Color(0.68, 0.68, 0.66), false, 0.9)
	var paint := _surface(surface, Color(0.92, 0.92, 0.92), false, 0.6)
	var building := ShaderMaterial.new()
	building.shader = building_shader
	for map in ["color", "normal", "roughness"]:
		building.set_shader_parameter("plaster_" + map, load("res://assets/textures/plaster/%s.jpg" % map))
		building.set_shader_parameter("roof_" + map, load("res://assets/textures/roof_tiles/%s.jpg" % map))
	var by_name := {"terrain": grass, "roads": asphalt, "sidewalks": paving, "kerbs": kerb,
		"markings": paint, "buildings": building}
	for node in root.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		for prefix in by_name:
			if mi.name.begins_with(prefix):
				mi.material_override = by_name[prefix]
				if prefix != "terrain" and prefix != "buildings":
					mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				if prefix == "buildings":
					# Thin single-sided roofs self-shadow badly (acne) unless both sides
					# are rendered into the shadow map.
					mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED
				if OS.has_environment("OMNIABUS_DEBUG_NO_SHADOWS"):
					mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


## Stop poles stand at the right-hand road edge, next to the stop position on the route.
func _stop_pole_positions() -> Dictionary:
	var result := {}
	for route in tile.routes:
		var pts: Array = route.points
		for stop_index in route.stops:
			if result.has(stop_index):
				continue
			var sp: Array = tile.stops[stop_index].position
			var p := Vector3(sp[0], sp[1], sp[2])
			var best := 0
			var best_d := INF
			for i in pts.size():
				var d := Vector2(pts[i][0] - p.x, pts[i][2] - p.z).length_squared()
				if d < best_d:
					best_d = d
					best = i
			var a: Array = pts[maxi(best - 1, 0)]
			var b: Array = pts[mini(best + 1, pts.size() - 1)]
			var forward := Vector3(b[0] - a[0], 0.0, b[2] - a[2]).normalized()
			var right := forward.cross(Vector3.UP)
			result[stop_index] = p + right * 3.8
	return result


func _build_stops() -> void:
	var pole_mat := StandardMaterial3D.new()
	pole_mat.albedo_color = Color(0.55, 0.55, 0.55)
	var poles := _stop_pole_positions()
	for i in tile.stops.size():
		var stop: Dictionary = tile.stops[i]
		var p: Vector3 = poles.get(i, Vector3(stop.position[0], stop.position[1], stop.position[2]))
		var pole := MeshInstance3D.new()
		var mesh := CylinderMesh.new()
		mesh.top_radius = 0.04
		mesh.bottom_radius = 0.04
		mesh.height = 2.6
		pole.mesh = mesh
		pole.material_override = pole_mat
		pole.position = p + Vector3(0, 1.3, 0)
		add_child(pole)
		var sign_label := Label3D.new()
		sign_label.text = "H"
		sign_label.font_size = 140
		sign_label.pixel_size = 0.004
		sign_label.modulate = Color(0.1, 0.55, 0.2)
		sign_label.outline_modulate = Color(1.0, 0.85, 0.1)
		sign_label.outline_size = 36
		sign_label.billboard = BaseMaterial3D.BILLBOARD_FIXED_Y
		sign_label.position = p + Vector3(0, 2.75, 0)
		add_child(sign_label)
		var name_label := Label3D.new()
		name_label.text = stop.name
		name_label.font_size = 48
		name_label.pixel_size = 0.006
		name_label.outline_size = 10
		name_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		name_label.position = p + Vector3(0, 3.4, 0)
		add_child(name_label)


func _build_route_line() -> void:
	# Debug aid: the bus route as a yellow line slightly above the road.
	var im := ImmediateMesh.new()
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(1.0, 0.85, 0.1)
	for route in tile.routes:
		im.surface_begin(Mesh.PRIMITIVE_LINE_STRIP, mat)
		for p in route.points:
			im.surface_add_vertex(Vector3(p[0], p[1] + 0.15, p[2]))
		im.surface_end()
	_route_line = MeshInstance3D.new()
	_route_line.mesh = im
	_route_line.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_route_line)


func _place_bus() -> void:
	if bus_path.is_empty():
		return
	var bus := get_node(bus_path) as Node3D
	if Game.start_place.has("position") and Game.start_place.get("tile_dir", "") != "":
		bus.global_transform = Transform3D(Basis(Vector3.UP, Game.start_place.heading), Game.start_place.position)
		return
	var sp: Dictionary = tile.spawn
	var xf := Transform3D(Basis(Vector3.UP, deg_to_rad(sp.heading_deg)), Vector3(sp.position[0], sp.position[1], sp.position[2]))
	bus.global_transform = xf


func attribution_text() -> String:
	return "\n".join(tile.get("attribution", []))
