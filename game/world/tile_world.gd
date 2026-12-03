extends Node3D
## Loads one OmniaBus tile (format v0, docs/formats/tile-v0.md) and places the bus at its spawn point.
## Tile directory: environment variable OMNIABUS_TILE, default ~/OmniaBus/data/tiles/linz38-dev.

const SUPPORTED_FORMAT := "0.4"
const TERRAIN_ENCODING := "int16-le-pred2d-zstd"
const GROUNDCOVER_ENCODING := "uint8"
## Parts of a tile (tile.json keys); each names its file and sha256. Required unless optional.
const PARTS := ["terrain", "groundcover", "meshes", "lamps", "trees"]
const OPTIONAL_PARTS := ["lamps", "trees"]
const GroundCover := preload("res://world/ground_cover.gd")

@export var bus_path: NodePath

var tile: Dictionary
var _route_line: MeshInstance3D
var _heights: PackedFloat32Array  # decoded terrain.bin, kept until the terrain is meshed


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
	var parsed: Variant = JSON.parse_string(text)
	if not parsed is Dictionary or parsed.get("format") != "omniabus-tile":
		return ERR_FILE_UNRECOGNIZED
	tile = parsed
	var t0 := Time.get_ticks_usec()
	if tile.get("format_version") != SUPPORTED_FORMAT:
		push_error("tile format %s, expected %s" % [tile.get("format_version"), SUPPORTED_FORMAT])
		return ERR_FILE_UNRECOGNIZED
	var err := verify_parts(dir, tile)
	if err != OK:
		return err
	var t1 := Time.get_ticks_usec()
	err = _load_terrain(dir.path_join(tile.terrain.file))
	if err != OK:
		return err
	var t2 := Time.get_ticks_usec()
	err = _load_meshes(dir)
	if err != OK:
		return err
	var t3 := Time.get_ticks_usec()
	if tile.has("lamps"):
		var lights := preload("res://world/street_lights.gd").new()
		lights.name = "StreetLights"
		add_child(lights)
		lights.setup(_lamp_records(dir))
	if tile.has("trees"):
		_load_trees(dir.path_join(tile.trees.file), int(tile.trees.count))
	_build_stops()
	_build_route_line()
	print("tile %s loaded: %d roads, %d stops in %d ms (sha256 %d, terrain decode + collision %d, meshes %d)"
		% [tile.id, tile.roads.size(), tile.stops.size(), (Time.get_ticks_usec() - t0) / 1000, (t1 - t0) / 1000,
		(t2 - t1) / 1000, (t3 - t2) / 1000])
	return OK


## Checks that every part named in `t` (tile.json) is a plain file name in `dir` whose sha256
## matches. Fails loudly: a tile with a missing, renamed or damaged part must not load.
static func verify_parts(dir: String, t: Dictionary) -> Error:
	for key in PARTS:
		if not t.has(key):
			if key in OPTIONAL_PARTS:
				continue
			push_error("tile part '%s' missing in tile.json" % key)
			return ERR_FILE_CORRUPT
		var part: Variant = t[key]
		var file: String = str(part.get("file", "")) if part is Dictionary else ""
		if file.is_empty() or file != file.get_file() or file.begins_with(".") or file.contains("\\"):
			push_error("tile part '%s': invalid file name '%s'" % [key, file])
			return ERR_FILE_CORRUPT
		var path := dir.path_join(file)
		if not FileAccess.file_exists(path):
			push_error("tile part '%s': %s not found" % [key, path])
			return ERR_FILE_NOT_FOUND
		var expected := str(part.get("sha256", "")).to_lower()
		var actual := FileAccess.get_sha256(path)
		if expected != actual:
			push_error("tile part '%s': sha256 mismatch for %s (tile.json %s, file %s)"
				% [key, path, expected if not expected.is_empty() else "<none>", actual])
			return ERR_FILE_CORRUPT
		if key == "meshes" and not gltf_self_contained(path):
			push_error("tile part '%s': %s refers to external files (only data: URIs are covered by its sha256)"
				% [key, path])
			return ERR_FILE_CORRUPT
	return OK


## Whether a glTF (text, or binary GLB — detected by content like GLTFDocument does, not by the
## file name) refers to no external files: every buffer/image `uri` must be a data: URI
## (a GLB's own BIN chunk has none). External files would bypass the part's sha256.
static func gltf_self_contained(path: String) -> bool:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return false
	var json_text := ""
	if f.get_length() >= 20 and f.get_32() == 0x46546C67:  # "glTF": GLB header, then the JSON chunk
		f.seek(12)
		var chunk_length := f.get_32()
		if f.get_32() != 0x4E4F534A or chunk_length > f.get_length() - 20:  # "JSON"
			return false
		json_text = f.get_buffer(chunk_length).get_string_from_utf8()
	else:
		f.seek(0)
		json_text = f.get_as_text()
	var doc: Variant = JSON.parse_string(json_text)
	if not doc is Dictionary:
		return false
	for list in [doc.get("buffers", []), doc.get("images", [])]:
		if not list is Array:
			return false
		for item: Variant in list:
			if item is Dictionary and item.has("uri") and not str(item.uri).begins_with("data:"):
				return false
	return true


func _load_terrain(path: String) -> Error:
	var t: Dictionary = tile.terrain
	if t.get("encoding") != TERRAIN_ENCODING:
		push_error("terrain encoding %s, expected %s" % [t.get("encoding"), TERRAIN_ENCODING])
		return ERR_FILE_UNRECOGNIZED
	if not TerrainBuilder.check_grid(t):  # before decoding or building collision
		return ERR_FILE_CORRUPT
	if not (t.get("offset") is float and t.get("step") is float):
		push_error("terrain: offset and step are required")
		return ERR_FILE_CORRUPT
	var width := int(t.width)
	var depth := int(t.depth)
	_heights = TerrainBuilder.decode_heights(FileAccess.get_file_as_bytes(path), width, depth,
		float(t.get("offset", 0.0)), float(t.get("step", 0.0)))
	if _heights.size() != width * depth:
		return ERR_FILE_CORRUPT
	var shape := HeightMapShape3D.new()
	shape.map_width = width
	shape.map_depth = depth
	shape.map_data = _heights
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


## lamps.bin as floats (13 per lamp), empty if the tile has none.
func _lamp_records(dir: String) -> PackedFloat32Array:
	if not tile.has("lamps"):
		return PackedFloat32Array()
	return FileAccess.get_file_as_bytes(dir.path_join(tile.lamps.file)).to_float32_array()


## Terrain render meshes from the heightfield (C++ TerrainBuilder): chunks of 256 m, LOD 0-2
## with skirts, ground-cover colours in the vertex RGB, street-light glow in the alpha (LOD 0-1).
## The chunks are added below `parent` as terrain_<row>_<col>_lod<lod>, like the 0.3 glb nodes.
func _build_terrain_meshes(dir: String, parent: Node3D) -> Error:
	var g: Dictionary = tile.groundcover
	if g.get("encoding") != GROUNDCOVER_ENCODING:
		push_error("ground cover encoding %s, expected %s" % [g.get("encoding"), GROUNDCOVER_ENCODING])
		return ERR_FILE_UNRECOGNIZED
	if not g.get("palette") is Array or g.palette.is_empty():
		push_error("ground cover without palette")
		return ERR_FILE_UNRECOGNIZED
	# The raster must cover the terrain exactly (format 0.4): same origin, last sample on the edge.
	var t: Dictionary = tile.terrain
	for axis: Array in [["width", "min_x"], ["depth", "min_z"]]:
		var span: float = (int(t[axis[0]]) - 1) * float(t.spacing)
		var spacing := float(g.get("spacing", 0.0))
		var expected := ceili(span / spacing - 1e-6) + 1 if spacing > 0.0 else -1
		if g.get(axis[1]) != t.get(axis[1]) or int(g.get(axis[0], 0)) != expected:
			push_error("ground cover %s %s / %s %s does not match the terrain (expected %s, %d)"
				% [axis[1], g.get(axis[1]), axis[0], g.get(axis[0]), t.get(axis[1]), expected])
			return ERR_FILE_CORRUPT
	var classes := FileAccess.get_file_as_bytes(dir.path_join(g.file))
	var lamps := _lamp_records(dir)
	var heads := PackedFloat32Array()
	for i in range(0, lamps.size() - 12, 13):
		heads.append_array([lamps[i], lamps[i + 1], lamps[i + 2]])
	var builder := TerrainBuilder.new()
	var chunks := builder.build(_heights, tile.terrain, classes, g, GroundCover.palette_colours(g.palette), heads)
	_heights = PackedFloat32Array()
	if chunks.is_empty():
		return ERR_FILE_CORRUPT
	for c: Dictionary in chunks:
		var mi := MeshInstance3D.new()
		mi.name = c.name
		mi.mesh = c.mesh
		mi.position = c.position
		parent.add_child(mi)
	var st := builder.get_last_stats()
	print("terrain: %d chunk LODs, %d vertices, %d triangles; meshed in %.1f ms (%d threads), uploaded in %.1f ms"
		% [st.chunks, st.vertices, st.triangles, st.mesh_ms, st.threads, st.upload_ms])
	return OK


func _load_meshes(dir: String) -> Error:
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	var err := doc.append_from_file(dir.path_join(tile.meshes.file), state)
	if err != OK:
		return err
	var scene := doc.generate_scene(state)
	scene.name = "Meshes"
	add_child(scene)
	err = _build_terrain_meshes(dir, scene)
	if err != OK:
		return err
	var ground := _apply_materials(scene)
	if DisplayServer.get_name() != "headless":
		var b: Dictionary = tile.bounds
		var rect := Rect2(b.min_x + global_position.x, b.min_z + global_position.z,
			b.max_x - b.min_x, b.max_z - b.min_z)
		add_child(preload("res://world/ground_mask.gd").new(scene, rect, ground))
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
			if LOD_RANGES.has(n.get_slice("_", 3)):
				mi.set_meta("terrain_lod", int(n.get_slice("_", 3).trim_prefix("lod")))  # see Game.apply_terrain_quality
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
const TREE_LODS := [0.0, 100.0, 250.0]  # m, start of each tree LOD (see _tree_model)


## Packed MultiMesh buffer (TRANSFORM_3D + colours: 12 floats of transform rows, then RGBA, per
## instance) for the trees at `idx` (offsets into `data`, 5 floats each: x, y, z, height, kind).
## Built by hand and assigned to every LOD: reading `MultiMesh.buffer` back is empty on the
## headless dummy renderer, which made copying it between LODs fail there.
static func tree_buffer(data: PackedFloat32Array, idx: PackedInt32Array, centre: Vector3) -> PackedFloat32Array:
	var buf := PackedFloat32Array()
	buf.resize(idx.size() * 16)
	for j in idx.size():
		var b := idx[j]
		var h := data[b + 3]
		var rot := fposmod(data[b] * 12.9898 + data[b + 2] * 78.233, TAU)
		var basis := Basis(Vector3.UP, rot).scaled(Vector3(h, h, h))
		var origin := Vector3(data[b], data[b + 1], data[b + 2]) - centre
		var shade := 0.85 + 0.3 * fposmod(data[b] * 0.731 + data[b + 2] * 0.377, 1.0)
		var o := j * 16
		for r in 3:
			buf[o + r * 4] = basis[0][r]
			buf[o + r * 4 + 1] = basis[1][r]
			buf[o + r * 4 + 2] = basis[2][r]
			buf[o + r * 4 + 3] = origin[r]
		buf[o + 12] = shade
		buf[o + 13] = shade
		buf[o + 14] = shade * 0.95
		buf[o + 15] = 1.0
	return buf


## Trees: per chunk and kind (0 broadleaf, 1 conifer) one MultiMesh per LOD, all sharing the
## instances; unit-height models scaled per instance; colours vary slightly per tree (seeded by
## position, deterministic).
func _load_trees(path: String, count: int) -> void:
	var data := FileAccess.get_file_as_bytes(path).to_float32_array()
	if data.size() != count * 5:
		push_error("trees.bin has unexpected size")
		return
	var models := []
	for conifer in [false, true]:
		models.append(range(TREE_LODS.size()).map(func(lod: int) -> ArrayMesh: return _tree_model(conifer, lod)))
	var buckets := {}
	for i in count:
		var b := i * 5
		var key := Vector3i(floori(data[b] / TREE_CHUNK), floori(data[b + 2] / TREE_CHUNK), int(data[b + 4]))
		if not buckets.has(key):
			buckets[key] = PackedInt32Array()
		buckets[key].append(b)
	for key in buckets:
		var idx: PackedInt32Array = buckets[key]
		var centre := Vector3((key.x + 0.5) * TREE_CHUNK, 0.0, (key.y + 0.5) * TREE_CHUNK)
		var buf := tree_buffer(data, idx, centre)
		for lod in TREE_LODS.size():
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_colors = true
			mm.instance_count = idx.size()
			mm.buffer = buf
			mm.mesh = models[key.z][lod]
			var inst := MultiMeshInstance3D.new()
			inst.multimesh = mm
			inst.position = centre
			inst.set_meta("tree_lod", lod)  # Game.apply_tree_quality sets the ranges below per quality level
			inst.visibility_range_begin = TREE_LODS[lod]
			inst.visibility_range_end = TREE_LODS[lod + 1] if lod + 1 < TREE_LODS.size() else TREE_RANGE
			if lod + 1 == TREE_LODS.size():
				# Only the outer edge fades: fading draws the chunk alpha-blended, far too
				# expensive for the switches between LODs.
				inst.visibility_range_end_margin = 50.0
				inst.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
			if lod > 0:
				inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF  # beyond the shadow distance
			add_child(inst)


## A tree one metre high (scaled per instance): a bark-textured trunk (plus a few branches for
## broadleaf trees, visible in winter) and a crown of alpha-tested foliage cards around a dark
## inner volume. LOD 0 has many small cards, LOD 1 a few large ones, LOD 2 only a full-size
## volume (foliage cards are mostly overdraw at that distance).
func _tree_model(conifer: bool, lod: int) -> ArrayMesh:
	var near := lod == 0
	var bark := StandardMaterial3D.new()
	bark.albedo_texture = load("res://assets/textures/bark/color.jpg")
	bark.normal_enabled = near
	bark.normal_texture = load("res://assets/textures/bark/normal.jpg")
	bark.albedo_color = Color(0.62, 0.58, 0.55)
	bark.roughness = 0.95
	bark.uv1_scale = Vector3(2.0, 8.0, 1.0) if conifer else Vector3(2.0, 3.0, 1.0)
	var crown_mat := ShaderMaterial.new()
	crown_mat.shader = preload("res://shaders/tree_crown.gdshader")
	crown_mat.set_shader_parameter("conifer", conifer)
	var tex: Texture2D = load("res://assets/textures/foliage/%s.png" % ("conifer" if conifer else "crown"))
	crown_mat.set_shader_parameter("foliage_tex", tex)
	crown_mat.set_shader_parameter("texture_size", Vector2(tex.get_width(), tex.get_height()))
	var core_mat: ShaderMaterial = crown_mat.duplicate()
	core_mat.shader = preload("res://shaders/tree_crown_core.gdshader")
	core_mat.set_shader_parameter("far", lod == 2)  # the volume is the whole crown: bare twigs in winter

	var rng := RandomNumberGenerator.new()
	rng.seed = 38 + int(conifer) * 3 + lod
	var wood := SurfaceTool.new()
	wood.begin(Mesh.PRIMITIVE_TRIANGLES)
	var cards := SurfaceTool.new()
	cards.begin(Mesh.PRIMITIVE_TRIANGLES)
	var core := SurfaceTool.new()
	core.begin(Mesh.PRIMITIVE_TRIANGLES)
	var sides := 6 if near else 4
	core_mat.set_shader_parameter("u_wrap", sides * 0.5)  # see _core: u = face index * 0.5
	if conifer:
		_limb(wood, Vector3.ZERO, Vector3(0.0, 0.92, 0.0), 0.017, 0.004, sides)
		if lod < 2:
			_conifer_cards(cards, rng, near)
			if not near:  # near sprays are dense enough; a core only showed as a dark cone
				_core(core, Vector3(0.0, 0.12, 0.0), 0.8, Vector2(0.15, 0.0), sides, Vector2(2.0, -8.0))
		else:
			_core(core, Vector3(0.0, 0.1, 0.0), 0.9, Vector2(0.22, 0.0), sides, Vector2(2.0, -6.0))
	else:
		_limb(wood, Vector3.ZERO, Vector3(0.0, 0.42, 0.0), 0.022, 0.015, sides)
		var centre := Vector3(0.0, 0.64, 0.0)
		if near:
			for k in 5:
				var a := TAU * (k + rng.randf_range(-0.2, 0.2)) / 5.0
				var tip := centre + Vector3(cos(a) * 0.2, rng.randf_range(-0.02, 0.18), sin(a) * 0.2)
				_limb(wood, Vector3(0.0, 0.38, 0.0), tip, 0.01, 0.003, 4)
		if lod < 2:
			_broadleaf_cards(cards, rng, centre, near)
			_core(core, centre - Vector3(0.0, 0.1, 0.0), 0.27, Vector2(0.12, 0.12), sides)
		else:
			_core(core, centre - Vector3(0.0, 0.26, 0.0), 0.55, Vector2(0.27, 0.27), sides)
	wood.generate_normals()
	var mesh := ArrayMesh.new()
	wood.commit(mesh)
	mesh.surface_set_material(0, bark)
	if lod < 2:
		cards.commit(mesh)
		mesh.surface_set_material(mesh.get_surface_count() - 1, crown_mat)
	core.commit(mesh)
	mesh.surface_set_material(mesh.get_surface_count() - 1, core_mat)
	return mesh


## A closed, dark inner crown volume from `base` up `height`: a cone or spindle with radius
## `radii.x` at the bottom ring and `radii.y` at the top ring (plus a pointed top). The atlas
## repeats every two faces and ring (times `uv_scale`; conifers: one spray per face, several
## sprays up the cone, pointing down).
func _core(st: SurfaceTool, base: Vector3, height: float, radii: Vector2, sides: int,
		uv_scale := Vector2.ONE) -> void:
	var rings := [[0.0, radii.x * 0.6], [0.25, radii.x], [0.7, lerpf(radii.x, radii.y, 0.6)], [1.0, 0.0]]
	var cone := radii.y < radii.x * 0.5
	if cone:  # conifer: straight cone
		rings = [[0.0, radii.x], [1.0, 0.0]]
	var centre := base + Vector3(0.0, height * 0.45, 0.0)
	for r in rings.size() - 1:
		for i in sides:
			var p := []
			for c in [[r, i], [r + 1, i], [r + 1, i + 1], [r, i + 1]]:
				var ring: Array = rings[c[0]]
				var ang := TAU * float(c[1]) / sides
				p.append(base + Vector3(cos(ang) * ring[1], height * ring[0], sin(ang) * ring[1]))
			var uv := [Vector2(i, r), Vector2(i, r + 1), Vector2(i + 1, r + 1), Vector2(i + 1, r)]
			for t in [0, 2, 1, 0, 3, 2]:
				var v: Vector3 = p[t]
				# Cones shade like their surface, tilted up a little (normals from the centre
				# pointed down on the tall thin cone: it was black below); spindles like a sphere.
				var n := (v - centre).normalized()
				if cone:
					var radial := Vector3(v.x - base.x, 0.0, v.z - base.z)
					n = (radial.normalized() + Vector3(0.0, radii.x / height + 0.3, 0.0)).normalized()
				st.set_normal(n)
				st.set_uv(uv[t] * 0.5 * uv_scale)
				st.set_uv2(Vector2(0.0, 0.5))
				st.add_vertex(p[t])


## A tapered prism from `a` to `b` (trunk or branch); v runs along it, u around it.
func _limb(st: SurfaceTool, a: Vector3, b: Vector3, r0: float, r1: float, sides: int) -> void:
	var axis := (b - a).normalized()
	var side := axis.cross(Vector3.FORWARD if absf(axis.y) > 0.9 else Vector3.UP).normalized()
	var up := side.cross(axis)
	var length := a.distance_to(b)
	for i in sides:
		var quad := []
		for k in [i, i + 1]:
			var ang := TAU * float(k) / sides
			var dir := side * cos(ang) + up * sin(ang)
			quad.append([a + dir * r0, b + dir * r1, float(k) / sides])
		var p := [quad[0][0], quad[0][1], quad[1][1], quad[1][0]]
		var uv := [Vector2(quad[0][2], 0.0), Vector2(quad[0][2], length), Vector2(quad[1][2], length),
			Vector2(quad[1][2], 0.0)]
		for t in [0, 2, 1, 0, 3, 2]:
			st.set_uv(uv[t])
			st.add_vertex(p[t])


## One foliage card: `base` is the bottom centre (where the twigs start in the atlas), the card
## extends along `along` with the given width, `normal_centre` bends its normals outwards (with
## `cone`, each vertex bends away from the trunk axis instead, like the surface of a cone).
## `occlusion` is the ambient light at the base (x) and at the tip (y) of the card; `v_range` the
## atlas V at the base and at the tip (a part of the image for bent sprays made of segments).
func _card(st: SurfaceTool, base: Vector3, along: Vector3, across: Vector3, u0: float, u1: float,
		normal_centre: Vector3, card_rand: float, occlusion: Vector2, cone := false,
		v_range := Vector2(1.0, 0.0)) -> void:
	var p := [base - across * 0.5, base + along - across * 0.5, base + along + across * 0.5, base + across * 0.5]
	var uv := [Vector2(u0, v_range.x), Vector2(u0, v_range.y), Vector2(u1, v_range.y), Vector2(u1, v_range.x)]
	for t in [0, 1, 2, 0, 2, 3]:
		var v: Vector3 = p[t]
		var c := Vector3(0.0, v.y - Vector2(v.x, v.z).length() * 0.6, 0.0) if cone else normal_centre
		st.set_normal((v - c).normalized())
		st.set_uv(uv[t])
		st.set_uv2(Vector2(card_rand, occlusion.y if t == 1 or t == 2 else occlusion.x))
		st.add_vertex(v)


## Broadleaf crown: cards spread over an ellipsoid (Fibonacci sphere, jittered), each with its
## twigs pointing outwards from the crown centre and turned randomly around that direction.
func _broadleaf_cards(st: SurfaceTool, rng: RandomNumberGenerator, centre: Vector3, near: bool) -> void:
	var n := 24 if near else 7
	var size := 0.28 if near else 0.42
	var radii := Vector3(0.27, 0.27, 0.27)
	for i in n:
		var y := 1.0 - 2.0 * (i + 0.5) / n
		var r := sqrt(1.0 - y * y)
		var phi := i * 2.39996 + rng.randf_range(-0.3, 0.3)
		var dir := Vector3(cos(phi) * r, y * 0.85 + 0.1, sin(phi) * r).normalized()
		var depth := rng.randf_range(0.35, 0.8)
		var base := centre + dir * radii * depth - dir * size * 0.35
		var spin := rng.randf_range(0.0, TAU)
		var across := dir.cross(Vector3.UP if absf(dir.y) < 0.95 else Vector3.RIGHT).normalized()
		across = across.rotated(dir, spin) * size
		var along := (dir * 0.75 + across.normalized().cross(dir) * 0.25).normalized() * size
		var occlusion := clampf(0.35 + depth * 0.5 + dir.y * 0.25, 0.0, 1.0)
		# Twigs start inside the crown's shade, the leaves at the tip are in the light.
		_card(st, base, along, across, 0.0, 0.5, centre - Vector3(0.0, 0.1, 0.0), rng.randf(),
			Vector2(occlusion * 0.75, minf(occlusion + 0.15, 1.0)))


## Conifer crown: tiers of drooping sprays around the trunk, shorter towards the top, each
## tier turned randomly, plus a crossed pair of upright cards as the leader. Near trees bend
## every spray (a flatter inner and a hanging outer segment), so the tiers keep their volume
## (an extra upright card per spray cost up to 3 ms in the spruce group: overdraw).
## Normals follow the crown's cone; the sprays are dark at the trunk and light at the tips.
func _conifer_cards(st: SurfaceTool, rng: RandomNumberGenerator, near: bool) -> void:
	var tiers := 10 if near else 6
	for w in tiers:
		var t := (w + rng.randf_range(-0.2, 0.2)) / tiers
		var y := lerpf(0.12, 0.84, t)
		var length := lerpf(0.25, 0.06, t)
		var count := 7 if near else 5
		var offset := rng.randf_range(0.0, TAU)
		for k in count:
			var a := offset + TAU * k / count + rng.randf_range(-0.3, 0.3)
			var out := Vector3(cos(a), 0.0, sin(a))
			var l := length * rng.randf_range(0.8, 1.15)
			# Lower sprays droop more (heavier, older branches).
			var along := (out - Vector3(0.0, rng.randf_range(0.35, 0.6) + (1.0 - t) * 0.25, 0.0)).normalized() * l
			var side := Vector3(-out.z, 0.0, out.x)
			var across := (side + Vector3.UP * rng.randf_range(-0.35, 0.35)).normalized() * l * 0.8
			var start := Vector3(0.0, y, 0.0) - along * 0.1
			var occlusion := Vector2(0.4 + t * 0.25, clampf(0.8 + t * 0.2, 0.0, 1.0))
			if not near:
				_card(st, start, along, across, 0.0, 1.0, Vector3.ZERO, 0.0, occlusion, true)
				continue
			var droop := along.y / l
			var inner := (out + Vector3(0.0, droop * 0.6, 0.0)).normalized() * l * 0.5
			var outer := (out + Vector3(0.0, droop * 1.6, 0.0)).normalized() * l * 0.55
			var mid := (occlusion.x + occlusion.y) * 0.5
			for seg in [[start, inner, Vector2(occlusion.x, mid), Vector2(1.0, 0.5)],
					[start + inner, outer, Vector2(mid, occlusion.y), Vector2(0.5, 0.0)]]:
				_card(st, seg[0], seg[1], across, 0.0, 1.0, Vector3.ZERO, 0.0, seg[2], true, seg[3])
	for a in [0.0, PI * 0.5]:
		var across := Vector3(cos(a), 0.0, sin(a)) * 0.12
		_card(st, Vector3(0.0, 0.78, 0.0), Vector3(0.0, 0.22, 0.0), across, 0.0, 1.0,
			Vector3(0.0, 0.7, 0.0), 0.0, Vector2(0.8, 1.0))


## `roughness`: mean of the texture's roughness map (the shader varies it with the colour).
func _texture(m: ShaderMaterial, name: String, tile_size: float, mean: Vector3, roughness: float,
		normal_strength: float) -> void:
	m.set_shader_parameter("use_texture", not OS.has_environment("OMNIABUS_DEBUG_NO_GROUND_TEXTURES"))
	m.set_shader_parameter("albedo_tex", load("res://assets/textures/%s/color.jpg" % name))
	m.set_shader_parameter("normal_tex", load("res://assets/textures/%s/normal.jpg" % name))
	m.set_shader_parameter("tile_size", tile_size)
	m.set_shader_parameter("texture_mean", mean)
	m.set_shader_parameter("texture_roughness", roughness)
	m.set_shader_parameter("normal_strength", normal_strength)
	m.set_shader_parameter("ground_noise", preload("res://world/ground_noise.tres"))


func _surface(shader: Shader, colour: Color, vertex_rgb: bool, roughness: float) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = shader
	m.set_shader_parameter("albedo_color", colour)  # source_color: Godot converts sRGB itself
	m.set_shader_parameter("use_vertex_rgb", vertex_rgb)
	m.set_shader_parameter("roughness_value", roughness)
	return m


## Looks are decided by the game, not the tile: materials are assigned by mesh name.
## Returns the ground materials that use the road mask (world/ground_mask.gd).
func _apply_materials(root: Node) -> Array[ShaderMaterial]:
	var surface := preload("res://shaders/lit_surface.gdshader")
	var building_shader := preload("res://shaders/building.gdshader")
	var grass := _surface(surface, Color.WHITE, true, 0.95)
	grass.set_shader_parameter("lamp_strength", 0.3)  # lamps light mainly the street, not the meadows
	_texture(grass, "grass", 3.0, Vector3(0.127, 0.161, 0.034), 0.263, 0.6)
	grass.set_shader_parameter("macro_amount", 0.5)
	grass.set_shader_parameter("macro_hue", 1.0)
	grass.set_shader_parameter("edge_mode", 1)
	grass.set_shader_parameter("wet_response", 0.3)
	var asphalt := _surface(surface, Color(0.27, 0.27, 0.28), false, 0.85)
	_texture(asphalt, "asphalt", 5.0, Vector3(0.195, 0.195, 0.195), 0.524, 0.7)
	asphalt.set_shader_parameter("macro_amount", 0.15)
	asphalt.set_shader_parameter("edge_mode", 2)
	asphalt.set_shader_parameter("wet_response", 1.0)
	asphalt.set_shader_parameter("puddle_amount", 1.0)
	asphalt.set_shader_parameter("snow_from", 0.55)
	var paving := _surface(surface, Color(0.55, 0.54, 0.52), false, 0.9)
	_texture(paving, "paving", 2.5, Vector3(0.275, 0.268, 0.243), 0.517, 0.6)
	paving.set_shader_parameter("detail_amount", 0.5)
	paving.set_shader_parameter("macro_amount", 0.12)
	paving.set_shader_parameter("rotate_second_scale", false)
	paving.set_shader_parameter("wet_response", 0.9)
	paving.set_shader_parameter("puddle_amount", 0.6)
	paving.set_shader_parameter("snow_from", 0.3)
	var kerb := _surface(surface, Color(0.68, 0.68, 0.66), false, 0.9)
	kerb.set_shader_parameter("wet_response", 0.8)
	kerb.set_shader_parameter("snow_from", 0.3)
	var paint := _surface(surface, Color(0.92, 0.92, 0.92), false, 0.6)
	paint.set_shader_parameter("wet_response", 0.6)
	paint.set_shader_parameter("snow_from", 0.55)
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
	return [grass, asphalt]


## Stop poles stand at the right-hand road edge, next to the stop position on the route.
func _stop_pole_positions() -> Dictionary:
	var result := {}
	for route in tile.routes:
		var pts: Array = route.points
		for stop_ref in route.stops:
			var stop_index := int(stop_ref)  # JSON numbers are floats; the lookup in _build_stops() uses ints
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
		_set_destination(bus, Game.start_place.get("line", ""), Game.start_place.get("towards", ""))
		return
	if not tile.get("routes", []).is_empty():
		var route: Dictionary = tile.routes[0]
		var name := str(route.get("name", ""))
		var towards := name.get_slice("=>", 1).strip_edges() if name.contains("=>") else ""
		_set_destination(bus, PlaceCatalog.line_of(route), towards)
	var sp: Dictionary = tile.spawn
	var xf := Transform3D(Basis(Vector3.UP, deg_to_rad(sp.heading_deg)), Vector3(sp.position[0], sp.position[1], sp.position[2]))
	bus.global_transform = xf


static func _set_destination(bus: Node, line: String, towards: String) -> void:
	if bus.has_method("set_destination"):
		bus.set_destination(line, towards)


func attribution_text() -> String:
	return "\n".join(tile.get("attribution", []))
