extends "res://tests/framework/test_case.gd"
## Water (format 0.8 part water.bin, world/water.gd + C++ WaterBuilder) on the synthetic fixture
## region tests/fixtures/tiles/mini-water: a river piece in each of two tiles across their shared
## edge (flowing east), a pond with an island and a stream cut at the shared edge.

const TILE_WORLD := preload("res://world/tile_world.gd")
const Water := preload("res://world/water.gd")
const REGION_TEST := preload("res://tests/unit/test_world_region.gd")
const WEST := "18/141475/90765"
const EAST := "18/141476/90765"
const COPY := "user://test_water_region"


func before_each() -> void:
	game().start_place = {}
	set_env("OMNIABUS_TILE", fixture_tile_dir("mini-water"))


func after_each() -> void:
	game().start_place = {}
	REGION_TEST.new()._remove_tree(ProjectSettings.globalize_path(COPY))


func _world() -> Node3D:
	var root := Node3D.new()
	var bus := Node3D.new()
	bus.name = "Bus"
	root.add_child(bus)
	var world: Node3D = TILE_WORLD.new()
	world.name = "World"
	world.bus_path = NodePath("../Bus")
	root.add_child(world)
	add_to_tree(root)
	return world


## Copies the fixture to COPY; `edit` gets the parsed manifest, `edit_meta` (optional) the
## west tile's tile.json (the manifest is fixed up for it).
func _copy(edit: Callable, edit_meta := Callable()) -> String:
	var src := fixture_tile_dir("mini-water")
	for id in [WEST, EAST]:
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(COPY.path_join(id)))
		for f in DirAccess.get_files_at(src.path_join(id)):
			DirAccess.copy_absolute(src.path_join(id).path_join(f), ProjectSettings.globalize_path(COPY.path_join(id).path_join(f)))
	var manifest: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(src.path_join("manifest.json")))
	edit.call(manifest)
	if edit_meta.is_valid():
		var path := COPY.path_join(WEST).path_join("tile.json.zst")
		var raw := FileAccess.get_file_as_bytes(path).decompress(int(manifest.tiles[WEST].parts["tile.json"].raw_size),
			FileAccess.COMPRESSION_ZSTD)
		var meta: Dictionary = JSON.parse_string(raw.get_string_from_utf8())
		edit_meta.call(meta)
		raw = JSON.stringify(meta).to_utf8_buffer()
		var stored := raw.compress(FileAccess.COMPRESSION_ZSTD)
		var f := FileAccess.open(path, FileAccess.WRITE)
		f.store_buffer(stored)
		f.close()
		var p: Dictionary = manifest.tiles[WEST].parts["tile.json"]
		p.sha256 = FileAccess.get_sha256(path)
		p.size = stored.size()
		p.raw_size = raw.size()
	var out := FileAccess.open(COPY.path_join("manifest.json"), FileAccess.WRITE)
	out.store_string(JSON.stringify(manifest))
	out.close()
	return COPY


func _water(world: Node3D, tile_id: String, prefix: String) -> Array:
	var node := world.get_node("Tile_" + tile_id.replace("/", "_"))
	# Without the opaque far copies of the area chunks (same mesh).
	return node.find_children(prefix + "_*", "MeshInstance3D", true, false).filter(
		func(mi: MeshInstance3D) -> bool: return not mi.get_meta("water_far", false))


## Vertices of the given meshes in the scene frame.
func _vertices(meshes: Array) -> PackedVector3Array:
	var out := PackedVector3Array()
	for mi: MeshInstance3D in meshes:
		for v: Vector3 in mi.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]:
			out.append(mi.global_transform * v)
	return out


func test_region_08_loads_with_water() -> void:
	var region := WorldRegion.open(fixture_tile_dir("mini-water"))
	assert_eq(region.format_version, "0.8")
	assert_true(region.has_part(WEST, "water.bin") and region.has_part(EAST, "water.bin"), "both tiles have water")
	assert_false(region.has_part(WEST, "nonsense.bin"))
	var world := _world()
	for id in [WEST, EAST]:
		assert_true(_water(world, id, "water").size() > 0, "river meshes in " + id)
	assert_true(_water(world, WEST, "stream").size() > 0 and _water(world, EAST, "stream").size() > 0,
		"stream strips in both tiles")
	for mi: MeshInstance3D in world.get_tree().get_nodes_in_group(Water.GROUP):
		assert_eq(mi.cast_shadow, GeometryInstance3D.SHADOW_CASTING_SETTING_OFF, "water casts no shadow")
		assert_true(mi.material_override is ShaderMaterial, "water material")
		assert_eq(mi.find_children("*", "CollisionObject3D", true, false).size(), 0, "no collision")


func test_region_07_still_loads_without_water() -> void:
	set_env("OMNIABUS_TILE", fixture_tile_dir("mini-region"))
	var world := _world()
	assert_eq(world.region.format_version, "0.7")
	assert_eq(world.get_tree().get_nodes_in_group(Water.GROUP).size(), 0)


## The river pieces of the two tiles meet: the same vertices on the shared edge on both sides
## (within 1 cm in the scene frame, after both frame transforms), none added by the mesher.
func test_river_pieces_meet_at_the_tile_edge() -> void:
	var world := _world()
	var west := _vertices(_water(world, WEST, "water"))
	var east := _vertices(_water(world, EAST, "water"))
	var edge_x := -INF
	for v in west:
		edge_x = maxf(edge_x, v.x)
	var west_edge: Array[Vector3] = []
	for v in west:
		if v.x > edge_x - 0.05:
			west_edge.append(v)
	var east_edge: Array[Vector3] = []
	for v in east:
		if v.x < edge_x + 0.05:
			east_edge.append(v)
	assert_eq(west_edge.size(), 3, "the importer's three edge vertices in the west tile")
	assert_eq(east_edge.size(), 3, "and in the east tile (no extra vertices on the tile edge)")
	east_edge.sort_custom(func(a: Vector3, b: Vector3) -> bool: return a.z < b.z)
	var worst := 0.0
	for v in west_edge:
		var best := INF
		for i in east_edge.size() - 1:
			var p := Geometry3D.get_closest_point_to_segment(v, east_edge[i], east_edge[i + 1])
			best = minf(best, p.distance_to(v))
		worst = maxf(worst, best)
	assert_between(worst, 0.0, 0.01, "west edge vertices on the east edge")
	# Both ends of the edge are shared vertices.
	var west_z: Array = west_edge.map(func(v: Vector3) -> float: return v.z)
	assert_near(west_z.min(), east_edge.front().z, 0.01, "south/north ends meet")
	assert_near(west_z.max(), east_edge.back().z, 0.01, "south/north ends meet")


## Streams sit above the terrain (lifted onto the finest terrain mesh); the river surface is
## not collidable: a ray down hits the terrain below it.
func test_water_is_not_ground() -> void:
	var world := _world()
	var hits := 0
	var below := 0
	for v in _vertices(_water(world, WEST, "water")):
		var q := PhysicsRayQueryParameters3D.create(v + Vector3.UP * 50.0, v + Vector3.DOWN * 50.0)
		var hit := world.get_world_3d().direct_space_state.intersect_ray(q)
		if hit.has("position"):
			hits += 1
			if hit.position.y < v.y - 0.01:
				below += 1
	assert_true(hits > 0, "terrain below the river")
	assert_true(below > 0, "the ground there is below the water surface (no collision at water level)")
	var lifted := true
	for v in _vertices(_water(world, WEST, "stream")):
		var q := PhysicsRayQueryParameters3D.create(v + Vector3.UP * 20.0, v + Vector3.DOWN * 20.0)
		var hit := world.get_world_3d().direct_space_state.intersect_ray(q)
		if hit.has("position") and hit.position.y > v.y + 0.02:
			lifted = false
	assert_true(lifted, "stream vertices not below the terrain")


func test_flow_points_downstream() -> void:
	var world := _world()
	var east := 0
	var total := 0
	for mi: MeshInstance3D in _water(world, WEST, "water") + _water(world, EAST, "water"):
		var arrays := mi.mesh.surface_get_arrays(0)
		for c: Color in arrays[Mesh.ARRAY_COLOR]:
			if c.b > 0.5:
				continue  # the pond
			total += 1
			if (c.r - 0.5) * 8.0 > 1.0 and absf(c.g - 0.5) * 8.0 < 0.1:
				east += 1
	assert_true(total > 0)
	assert_eq(east, total, "the river flows east everywhere")


func test_quality_picks_the_shader_variant() -> void:
	var low: Dictionary = Water.materials(0)
	var high: Dictionary = Water.materials(1)
	assert_eq(low.area.shader.resource_path, "res://shaders/water_opaque.gdshader")
	assert_eq(high.area.shader.resource_path, "res://shaders/water.gdshader")
	assert_eq(high.area.get_shader_parameter("ssr_steps"), 16)
	assert_eq(Water.materials(2).area.get_shader_parameter("ssr_steps"), 28)
	assert_eq(Water.materials(9).area.get_shader_parameter("ssr_steps"), 28, "clamped")
	for m: ShaderMaterial in [low.strip, high.strip]:
		assert_eq(m.shader.resource_path, "res://shaders/water_simple.gdshader", "strips: light variant")
		assert_true(m.get_shader_parameter("strip"), "strip material")
	var world := _world()
	Water.apply_quality(world, 0)
	for mi: MeshInstance3D in world.get_tree().get_nodes_in_group(Water.GROUP):
		assert_true(mi.material_override == low.area or mi.material_override == low.strip, "switched to low")
	for preset: String in game().PRESETS:
		assert_true(game().PRESETS[preset].has("water_quality"), preset + " sets water_quality")


## SSR water only near the camera: a far area chunk alone in the frustum would make the renderer
## copy the screen and depth buffer every frame. The far instance takes over with the opaque variant.
func test_reflections_only_near() -> void:
	var world := _world()
	for q in [1, 2, 0]:
		Water.apply_quality(world, q)
		var near_end: float = Water.QUALITY[q].ssr_range
		var near := 0
		var far := 0
		for mi: MeshInstance3D in world.get_tree().get_nodes_in_group(Water.GROUP):
			if mi.get_meta("water_strip"):
				continue
			if mi.get_meta("water_far"):
				far += 1
				assert_eq(mi.material_override, Water.materials(0).area, "far: opaque")
				assert_eq(mi.visible, q > 0, "far instance only next to SSR")
				assert_eq(mi.visibility_range_begin, near_end, "far starts where SSR ends")
				assert_true(String(mi.name).ends_with(Water.FAR_SUFFIX))
			else:
				near += 1
				assert_eq(mi.material_override, Water.materials(q).area)
				assert_eq(mi.visibility_range_end, near_end if q > 0 else Water.AREA_RANGE, "near range")
		assert_true(near > 0 and near == far, "one far instance per area chunk")
	assert_true(Water.QUALITY[1].ssr_range > 0.0 and Water.QUALITY[2].ssr_range > Water.QUALITY[1].ssr_range)


## Every shader variant compiles (the dummy renderer of --headless does not compile shaders: the
## GPU run of tools/run_tests.sh --local-gpu does; here the code must at least parse).
func test_shaders_load() -> void:
	for path in ["res://shaders/water.gdshader", "res://shaders/water_simple.gdshader", "res://shaders/water_opaque.gdshader"]:
		var s: Shader = load(path)
		assert_true(s != null and s.code.contains("water.gdshaderinc"), path)
		var params := s.get_shader_uniform_list()
		if not headless():
			assert_true(params.size() > 5, path + " has its uniforms")


func test_water_part_without_header_fails() -> void:
	expect_error("tile.json \"water\" needs")
	var dir := _copy(func(_m: Dictionary) -> void: pass, func(meta: Dictionary) -> void: meta.erase("water"))
	set_env("OMNIABUS_TILE", dir)
	var world := _world()
	assert_eq(world.get_tree().get_nodes_in_group(Water.GROUP).size(), 0, "nothing loaded")
	expect_error("could not load the map")


func test_water_count_mismatch_fails() -> void:
	expect_error("tile.json says")
	expect_error("could not load the map")
	var dir := _copy(func(_m: Dictionary) -> void: pass, func(meta: Dictionary) -> void: meta.water.areas = 7)
	set_env("OMNIABUS_TILE", dir)
	_world()


func test_newer_water_part_is_skipped() -> void:
	expect_error("newer than this game reads")
	var dir := _copy(func(m: Dictionary) -> void:
		m.tiles[WEST].parts["water.bin"].part_version = 2)
	set_env("OMNIABUS_TILE", dir)
	var world := _world()
	assert_eq(_water(world, WEST, "water").size(), 0, "west water skipped")
	assert_true(_water(world, EAST, "water").size() > 0, "east water still there")


func test_newer_part_version_ignores_this_games_limits() -> void:
	expect_error("newer than this game reads")
	var dir := _copy(func(m: Dictionary) -> void:
		var p: Dictionary = m.tiles[WEST].parts["water.bin"]
		p.part_version = 2
		p.raw_size = 64 * 1024 * 1024  # above the 32 MiB limit of version 1
		p.file = "water.bin.zst")
	var region := WorldRegion.open(dir)
	assert_true(region != null, "the region opens")
	assert_false(region.has_part(WEST, "water.bin"), "the newer part is skipped")
	assert_true(region.has_part(EAST, "water.bin"))


func test_invalid_part_version_fails() -> void:
	expect_error("invalid part_version")
	var dir := _copy(func(m: Dictionary) -> void: m.tiles[EAST].parts["water.bin"].part_version = 0)
	assert_true(WorldRegion.open(dir) == null)


func test_unknown_parts_are_ignored() -> void:
	var dir := _copy(func(m: Dictionary) -> void:
		m.tiles[WEST].parts["rail.bin"] = {"file": "rail.bin.zst", "sha256": "00", "raw_size": 1, "part_version": 1})
	var region := WorldRegion.open(dir)
	assert_true(region != null, "a region with an unknown part opens")


func test_mixed_tile_format_fails() -> void:
	expect_error("has format 0.7, expected 0.8")
	var dir := _copy(func(m: Dictionary) -> void: m.tiles[EAST].format_version = "0.7")
	assert_true(WorldRegion.open(dir) == null)


func test_ground_cover_water_becomes_riverbed_under_real_water() -> void:
	var GroundCover := preload("res://world/ground_cover.gd")
	var palette := ["default", "forest", "water"]
	assert_eq(GroundCover.palette_colours(palette)[2], GroundCover.COLOURS.water, "0.7: blue ground stands for water")
	assert_eq(GroundCover.palette_colours(palette, true)[2], GroundCover.RIVERBED, "with a water part: riverbed")
	assert_eq(GroundCover.palette_colours(palette, true)[1], GroundCover.COLOURS.forest, "other classes unchanged")


func test_strips_end_with_the_finest_terrain_lod() -> void:
	var world := _world()
	var before: int = game().settings.terrain_quality
	for q in [0, 3]:
		game().settings.terrain_quality = q
		game().apply_terrain_quality(world)
		for mi: MeshInstance3D in _water(world, WEST, "stream") + _water(world, EAST, "stream"):
			assert_eq(mi.visibility_range_end, float(game().TERRAIN_QUALITY[q].lod0), "strip range = LOD 0 end")
	game().settings.terrain_quality = before
