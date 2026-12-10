extends "res://tests/framework/test_case.gd"
## TileWorld (world/tile_world.gd) loading the synthetic fixture tile (format v0.4).

const TILE_WORLD := preload("res://world/tile_world.gd")


func _h(x: float, z: float) -> float:
	return 0.05 * x - 0.02 * z  # fixture terrain, see tests/fixtures/make_mini_tile.py


func before_each() -> void:
	game().start_place = {}
	set_env("OMNIABUS_TILE", fixture_tile_dir())


func after_each() -> void:
	game().start_place = {}
	var tmp := ProjectSettings.globalize_path("user://test_tile")
	if DirAccess.dir_exists_absolute(tmp):
		for f in DirAccess.get_files_at(tmp):
			DirAccess.remove_absolute(tmp.path_join(f))
		DirAccess.remove_absolute(tmp)


## Loads the fixture via _ready (like the game does), with a "Bus" node to place.
func _world() -> Node3D:
	var root := Node3D.new()
	var bus := Node3D.new()
	bus.name = "Bus"
	# Records what the tile world shows on the destination displays.
	var recorder := GDScript.new()
	recorder.source_code = "extends Node3D\nvar destination := []\n" \
		+ "func set_destination(line: String, towards: String) -> void:\n\tdestination = [line, towards]\n"
	recorder.reload()
	bus.set_script(recorder)
	root.add_child(bus)
	var world: Node3D = TILE_WORLD.new()
	world.name = "World"
	world.bus_path = NodePath("../Bus")
	root.add_child(world)
	add_to_tree(root)
	return world


func _ray_y(world: Node3D, x: float, z: float) -> Dictionary:
	var q := PhysicsRayQueryParameters3D.create(Vector3(x, 100.0, z), Vector3(x, -100.0, z))
	return world.get_world_3d().direct_space_state.intersect_ray(q)


func _collider(hit: Dictionary) -> String:
	return String(hit.collider.name) if hit.has("collider") else "<nothing>"


func test_loads_metadata() -> void:
	var world := _world()
	assert_eq(world.tile.id, "mini-test")
	assert_eq(world.tile.stops.size(), 2)
	assert_eq(world.attribution_text(), "Synthetic test data\nNo real map data")


func test_terrain_collision_matches_the_height_grid() -> void:
	var world := _world()
	var col := world.find_child("TerrainCollision", true, false).get_child(0) as CollisionShape3D
	var shape := col.shape as HeightMapShape3D
	assert_eq(shape.map_width, 33)
	assert_eq(shape.map_depth, 33)
	assert_vec_near(col.position, Vector3.ZERO, 1e-6, "centred on the grid")
	assert_vec_near(col.scale, Vector3(4, 1, 4), 1e-6, "scaled to the spacing")
	await tree.physics_frame
	await tree.physics_frame
	# Row 0 is the northern edge (smallest z): heights rise to the east and to the north.
	for p: Vector2 in [Vector2(40, 20), Vector2(-40, -40), Vector2(42, 18), Vector2(-60, 60)]:
		var hit := _ray_y(world, p.x, p.y)
		assert_false(hit.is_empty(), "terrain hit at %s" % p)
		if not hit.is_empty():
			assert_near(hit.position.y, _h(p.x, p.y), 0.01, "terrain height at %s" % p)
			assert_eq(_collider(hit), "TerrainCollision")


func test_roads_and_buildings_collide() -> void:
	var world := _world()
	await tree.physics_frame
	await tree.physics_frame
	var road := _ray_y(world, 0.5, 0.5)
	assert_eq(_collider(road), "RoadCollision")
	assert_near(road.get("position", Vector3.INF).y, _h(0.5, 0.5) + 0.05, 0.02, "road surface")
	var roof := _ray_y(world, 25.0, 0.0)
	assert_eq(_collider(roof), "BuildingCollision")
	assert_near(roof.get("position", Vector3.INF).y, _h(20.0, 4.0) + 9.0, 0.02, "flat roof")


func test_meshes_get_materials_and_visibility_ranges() -> void:
	var world := _world()
	var meshes := world.find_child("Meshes", true, false)
	var terrain := meshes.find_child("terrain_0_0_lod0", true, false) as MeshInstance3D
	var roads := meshes.find_child("roads_0_0", true, false) as MeshInstance3D
	var buildings := meshes.find_child("buildings_0_0", true, false) as MeshInstance3D
	assert_true(terrain != null and roads != null and buildings != null, "all meshes imported")
	if terrain == null or roads == null or buildings == null:
		return
	assert_eq(terrain.visibility_range_end, 220.0, "terrain lod0 range")
	assert_eq(terrain.get_meta("terrain_lod"), 0, "terrain chunks are tagged for Game.apply_terrain_quality")
	assert_eq(roads.visibility_range_end, 2500.0, "road range")
	assert_eq(buildings.visibility_range_end, 1800.0, "building range")
	for mi in [terrain, roads, buildings]:
		assert_true(mi.material_override is ShaderMaterial, "%s has its material" % mi.name)
	assert_eq(roads.cast_shadow, GeometryInstance3D.SHADOW_CASTING_SETTING_OFF, "roads cast no shadow")
	assert_eq(buildings.cast_shadow, GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED, "buildings")
	# The ground is drawn after what stands on it (cheaper SSAO prepass, see GROUND_PRIORITY).
	for key: String in ["terrain", "roads", "sidewalks", "kerbs", "markings"]:
		assert_eq((world._materials[key] as ShaderMaterial).render_priority, world.GROUND_PRIORITY, key + " drawn late")
	assert_eq((buildings.material_override as ShaderMaterial).render_priority, 0, "buildings first")


## Godot measures visibility ranges from the centre of the instance's AABB, one distance for a whole
## chunk. A chunk shows exactly one LOD at every distance only if its LODs share that centre and
## the ranges abut without hysteresis margins (margins left whole chunks empty, see tile_world.gd).
## Checked at every terrain_quality: Low (iGPU default) switched LODs at 100 m and showed pits there.
func test_terrain_lods_cover_every_distance_exactly_once() -> void:
	var world := _world()
	var original: int = game().settings.terrain_quality  # Game is shared between tests
	for quality in game().TERRAIN_QUALITY.size():
		game().settings.terrain_quality = quality
		game().apply_terrain_quality(world)
		_check_terrain_lods(world, quality)
	game().settings.terrain_quality = original


func _check_terrain_lods(world: Node3D, quality: int) -> void:
	var chunks := {}
	for mi in world.find_children("terrain_*", "MeshInstance3D", true, false):
		var key := String(mi.get_parent().get_path()) + "/" + TILE_WORLD.chunk_key(String(mi.name))
		chunks[key] = chunks.get(key, [])
		chunks[key].append(mi)
	assert_true(chunks.size() > 0, "terrain chunks built")
	for key in chunks:
		var lods: Array = chunks[key]
		lods.sort_custom(func(a: MeshInstance3D, b: MeshInstance3D) -> bool: return a.get_meta("terrain_lod") < b.get_meta("terrain_lod"))
		assert_eq(lods.size(), 3, "%s has three LODs" % key)
		var begin := 0.0
		for mi: MeshInstance3D in lods:
			var what := "%s at terrain_quality %d" % [mi.name, quality]
			assert_eq(mi.visibility_range_begin_margin, 0.0, "%s: no hysteresis (gap band)" % what)
			assert_eq(mi.visibility_range_end_margin, 0.0, "%s: no hysteresis (gap band)" % what)
			assert_eq(mi.visibility_range_begin, begin, "%s starts where the finer LOD ends" % what)
			assert_eq(mi.custom_aabb, lods[0].custom_aabb, "%s shares the chunk AABB" % what)
			assert_eq(mi.custom_aabb.merge(mi.mesh.get_aabb()), mi.custom_aabb, "%s: AABB encloses the mesh" % what)
			begin = mi.visibility_range_end
		assert_eq(begin, 0.0, "%s: the coarsest LOD has no upper limit" % key)


func test_chunk_aabbs_merge_the_lods_of_a_chunk() -> void:
	var lod0 := QuadMesh.new()  # 1 x 1 in XY
	var lod1 := BoxMesh.new()
	lod1.size = Vector3(1.0, 1.0, 20.0)  # a deeper skirt: other centre
	var other := BoxMesh.new()
	var union: Dictionary = TILE_WORLD.chunk_aabbs([
		{"name": "terrain_1_2_lod0", "mesh": lod0}, {"name": "terrain_1_2_lod1", "mesh": lod1},
		{"name": "terrain_1_3_lod0", "mesh": other}])
	assert_eq(union.size(), 2, "one box per chunk")
	assert_eq(union["terrain_1_2"], lod0.get_aabb().merge(lod1.get_aabb()))
	assert_eq(union["terrain_1_3"], other.get_aabb())


func test_street_lights_and_trees() -> void:
	var world := _world()
	var lights := world.get_node_or_null("StreetLights")
	assert_true(lights != null, "street lights built")
	if lights:
		assert_eq(lights._count, 2, "two lamps")
	# Trees: one MultiMesh per 256 m chunk, kind and LOD; the fixture has three (chunk, kind)
	# buckets: broadleaf (0, 0), conifer (-1, -1), broadleaf (0, -1).
	var per_lod := {}
	var centres := {}
	for node in world.find_children("*", "MultiMeshInstance3D", true, false):
		if not node.has_meta("tree_lod"):
			continue  # street lights
		var mmi := node as MultiMeshInstance3D
		per_lod[mmi.visibility_range_begin] = per_lod.get(mmi.visibility_range_begin, 0) + mmi.multimesh.instance_count
		centres[mmi.position] = true
	for lod in per_lod:
		assert_eq(per_lod[lod], 3, "all trees in the LOD starting at %s m" % lod)
	assert_eq(centres.keys().size(), 3, "three chunk buckets")
	assert_true(centres.has(Vector3(128, 0, 128)), "chunk (0, 0) centre")
	if not headless():  # the dummy renderer keeps no instance data
		var near: MultiMeshInstance3D = world.find_children("*", "MultiMeshInstance3D", true, false) \
			.filter(func(n: Node) -> bool: return n.has_meta("tree_lod"))[0]
		assert_true(near.multimesh.get_instance_transform(0).origin != Vector3.ZERO, "instance positions")


func test_tree_models() -> void:
	var world := _world()
	# Surfaces: wood, cards, core. Near conifers have no core (it showed as a dark cone),
	# the most distant LOD has no cards (only the volume).
	var expected := {[false, 0]: 3, [false, 1]: 3, [false, 2]: 2, [true, 0]: 2, [true, 1]: 3, [true, 2]: 2}
	for key in expected:
		var mesh: ArrayMesh = world._tree_model(key[0], key[1])
		assert_eq(mesh.get_surface_count(), expected[key], "surfaces of %s" % [key])
	var near_conifer: ArrayMesh = world._tree_model(true, 0)
	var arrays := near_conifer.surface_get_arrays(1)
	if arrays.is_empty() or arrays[Mesh.ARRAY_NORMAL] == null:
		return  # the dummy renderer keeps no vertex data
	var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var uv2: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV2]
	var down := 0
	for n in normals:
		down += int(n.y < -0.01)
	assert_eq(down, 0, "conifer card normals follow the cone (never point down)")
	var dark := 1.0
	var light := 0.0
	for uv in uv2:
		dark = minf(dark, uv.y)
		light = maxf(light, uv.y)
	assert_true(dark >= 0.3 and light <= 1.0 and light - dark > 0.3, "occlusion from trunk to tips: %s..%s" % [dark, light])
	var far_conifer: ArrayMesh = world._tree_model(true, 2)
	var core_normals: PackedVector3Array = far_conifer.surface_get_arrays(1)[Mesh.ARRAY_NORMAL]
	var core_down := 0
	for n in core_normals:
		core_down += int(n.y < 0.0)
	assert_eq(core_down, 0, "conifer core normals tilt up (they made its lower part black)")


func test_stop_names_shown() -> void:
	var world := _world()
	var names := world.find_children("*", "Label3D", false, false).map(func(l): return l.text)
	assert_eq(names.count("Testhausen Süd"), 1)
	assert_eq(names.count("Testhausen Nord"), 1)
	assert_eq(names.count("H"), 2, "one stop sign each")


func test_stop_pole_stands_at_the_road_edge() -> void:
	var world := _world()
	# Pole 3.8 m right of the northbound route (= east) next to "Testhausen Süd".
	var labels := world.find_children("*", "Label3D", false, false).filter(func(l): return l.text == "Testhausen Süd")
	assert_eq(labels.size(), 1, "one name label")
	if labels.is_empty():
		return
	assert_vec_near(labels[0].position, Vector3(3.8, _h(0.0, 30.0) + 3.4, 30.0), 1e-4, "label above pole")


func test_bus_placed_at_spawn() -> void:
	var world := _world()
	var bus := world.get_node("../Bus") as Node3D
	assert_vec_near(bus.global_position, Vector3(1.5, _h(1.5, 40.0), 40.0), 1e-4, "spawn position")
	assert_vec_near(-bus.global_transform.basis.z, Vector3(0, 0, -1), 1e-4, "heading 0 = north")
	assert_eq(bus.destination, ["T1", "Testhausen Nord"], "first route's line and destination shown")


func test_bus_placed_at_start_place() -> void:
	game().start_place = {"tile_dir": fixture_tile_dir(), "position": Vector3(5, 1, -7), "heading": PI / 2.0}
	var world := _world()
	var bus := world.get_node("../Bus") as Node3D
	assert_vec_near(bus.global_position, Vector3(5, 1, -7), 1e-4, "start place position")
	assert_vec_near(-bus.global_transform.basis.z, Vector3(-1, 0, 0), 1e-4, "heading pi/2 = west")
	assert_eq(bus.destination, ["", ""], "start place without a line: displays dark")


func test_start_place_line_shown_on_the_displays() -> void:
	game().start_place = {"tile_dir": fixture_tile_dir(), "position": Vector3(5, 1, -7), "heading": 0.0,
		"line": "38", "towards": "Jäger im Tal"}
	var world := _world()
	var bus := world.get_node("../Bus") as Node3D
	assert_eq(bus.destination, ["38", "Jäger im Tal"], "start place line and direction")


func test_tile_without_routes_leaves_the_displays_dark() -> void:
	set_env("OMNIABUS_TILE", ProjectSettings.globalize_path(_broken_copy(func(t): t.routes = [])))
	var bus := _world().get_node("../Bus") as Node3D
	assert_eq(bus.destination, [], "no route: set_destination not called")


func test_route_name_without_arrow_shows_the_line_only() -> void:
	set_env("OMNIABUS_TILE", ProjectSettings.globalize_path(_broken_copy(func(t): t.routes[0].name = "Bus T1")))
	var bus := _world().get_node("../Bus") as Node3D
	assert_eq(bus.destination, ["T1", ""], "line without destination")


## Copies the fixture to user://test_tile, applying `edit` to tile.json and cutting `terrain.bin`
## to `terrain_bytes` (then its sha256 in tile.json is updated unless `keep_sha`).
func _broken_copy(edit: Callable, terrain_bytes := -1, keep_sha := false) -> String:
	var dst := "user://test_tile"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dst))
	for f in DirAccess.get_files_at(fixture_tile_dir()):
		DirAccess.copy_absolute(fixture_tile_dir().path_join(f), ProjectSettings.globalize_path(dst.path_join(f)))
	var tile: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(dst.path_join("tile.json")))
	if terrain_bytes >= 0:
		var bytes := FileAccess.get_file_as_bytes(dst.path_join("terrain.bin")).slice(0, terrain_bytes)
		var t := FileAccess.open(dst.path_join("terrain.bin"), FileAccess.WRITE)
		t.store_buffer(bytes)
		t.close()
		if not keep_sha:
			tile.terrain.sha256 = FileAccess.get_sha256(dst.path_join("terrain.bin"))
	edit.call(tile)
	var out := FileAccess.open(dst.path_join("tile.json"), FileAccess.WRITE)
	out.store_string(JSON.stringify(tile))
	out.close()
	return dst


func _load_detached(dir: String) -> Error:
	var world: Node3D = TILE_WORLD.new()
	var err: Error = world.load_region(dir)
	world.free()
	return err


func test_missing_tile_is_not_found() -> void:
	assert_eq(_load_detached("user://no_such_tile"), ERR_FILE_NOT_FOUND)


func test_wrong_format_is_unrecognized() -> void:
	assert_eq(_load_detached(_broken_copy(func(t): t.format = "something-else")), ERR_FILE_UNRECOGNIZED)


func test_other_format_version_is_rejected() -> void:
	expect_error("tile format 0.3, expected 0.4")
	assert_eq(_load_detached(_broken_copy(func(t): t.format_version = "0.3")), ERR_FILE_UNRECOGNIZED)


func test_non_object_tile_json_is_unrecognized() -> void:
	var dir := _broken_copy(func(_t): pass)
	var out := FileAccess.open(dir.path_join("tile.json"), FileAccess.WRITE)
	out.store_string("[1, 2, 3]")
	out.close()
	assert_eq(_load_detached(dir), ERR_FILE_UNRECOGNIZED)


func test_damaged_part_fails_the_sha256_check() -> void:
	expect_error("tile part 'terrain': sha256 mismatch")
	assert_eq(_load_detached(_broken_copy(func(_t): pass, 100, true)), ERR_FILE_CORRUPT)


func test_every_part_is_checked() -> void:
	for key in ["terrain", "groundcover", "meshes", "lamps", "trees"]:
		expect_error("tile part '%s': sha256 mismatch" % key)
		var edit := func(t: Dictionary) -> void: t[key].sha256 = "0".repeat(64)
		assert_eq(_load_detached(_broken_copy(edit)), ERR_FILE_CORRUPT, "%s with a wrong sha256" % key)


func test_missing_sha256_fails() -> void:
	expect_error("tile part 'meshes': sha256 mismatch for")
	expect_error("(tile.json <none>")
	assert_eq(_load_detached(_broken_copy(func(t): t.meshes.erase("sha256"))), ERR_FILE_CORRUPT)


## Loads a copy in the tree (a detached successful load would read global transforms).
func _loads_in_tree(dir: String) -> bool:
	set_env("OMNIABUS_TILE", ProjectSettings.globalize_path(dir))
	return _world().find_child("Meshes", true, false) != null


func test_sha256_is_case_insensitive() -> void:
	assert_true(_loads_in_tree(_broken_copy(func(t): t.terrain.sha256 = t.terrain.sha256.to_upper())))


func test_part_outside_the_tile_directory_is_refused() -> void:
	for bad in ["../tile.json", "sub/terrain.bin", ".hidden", "", "/etc/passwd"]:
		expect_error("tile part 'terrain': invalid file name")
		var edit := func(t: Dictionary) -> void: t.terrain.file = bad
		assert_eq(_load_detached(_broken_copy(edit)), ERR_FILE_CORRUPT, "file name '%s'" % bad)


func test_missing_required_part_fails() -> void:
	expect_error("tile part 'groundcover' missing in tile.json")
	assert_eq(_load_detached(_broken_copy(func(t): t.erase("groundcover"))), ERR_FILE_CORRUPT)


func test_missing_part_file_is_not_found() -> void:
	expect_error("tile part 'groundcover':")
	expect_error("not found")
	assert_eq(_load_detached(_broken_copy(func(t): t.groundcover.file = "nothing.bin")), ERR_FILE_NOT_FOUND)


func test_optional_parts_may_be_missing() -> void:
	assert_true(_loads_in_tree(_broken_copy(func(t): t.erase("lamps"); t.erase("trees"))), "no lamps, no trees")


func test_truncated_terrain_is_corrupt() -> void:
	expect_error("terrain.bin: zstd data decodes to")
	assert_eq(_load_detached(_broken_copy(func(_t): pass, 100)), ERR_FILE_CORRUPT)


func test_unknown_terrain_encoding_is_unrecognized() -> void:
	expect_error("terrain encoding float32-le, expected int16-le-pred2d-zstd")
	assert_eq(_load_detached(_broken_copy(func(t): t.terrain.encoding = "float32-le")), ERR_FILE_UNRECOGNIZED)


func test_ground_cover_without_palette_is_unrecognized() -> void:
	expect_error("ground cover without palette")
	assert_eq(_load_detached(_broken_copy(func(t): t.groundcover.erase("palette"))), ERR_FILE_UNRECOGNIZED)


func test_unknown_ground_cover_encoding_is_unrecognized() -> void:
	expect_error("ground cover encoding uint4, expected uint8")
	assert_eq(_load_detached(_broken_copy(func(t): t.groundcover.encoding = "uint4")), ERR_FILE_UNRECOGNIZED)


func test_ground_cover_grid_must_match_the_terrain() -> void:
	expect_error("does not match the terrain")
	assert_eq(_load_detached(_broken_copy(func(t): t.groundcover.width = 34)), ERR_FILE_CORRUPT, "width")
	assert_eq(_load_detached(_broken_copy(func(t): t.groundcover.min_z = -60.0)), ERR_FILE_CORRUPT, "origin")
	assert_eq(_load_detached(_broken_copy(func(t): t.groundcover.spacing = 8.0)), ERR_FILE_CORRUPT, "spacing")


func test_terrain_without_offset_fails() -> void:
	expect_error("terrain: offset and step are required")
	assert_eq(_load_detached(_broken_copy(func(t): t.terrain.erase("offset"))), ERR_FILE_CORRUPT)


func test_gltf_with_external_buffer_is_refused() -> void:
	var dir := _broken_copy(func(_t): pass)
	var path := dir.path_join("meshes.gltf")
	var doc: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
	doc.buffers[0].uri = "../elsewhere.bin"
	var out := FileAccess.open(path, FileAccess.WRITE)
	out.store_string(JSON.stringify(doc))
	out.close()
	var tile: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(dir.path_join("tile.json")))
	tile.meshes.sha256 = FileAccess.get_sha256(path)
	out = FileAccess.open(dir.path_join("tile.json"), FileAccess.WRITE)
	out.store_string(JSON.stringify(tile))
	out.close()
	expect_error("refers to external files")
	assert_eq(_load_detached(dir), ERR_FILE_CORRUPT)
	assert_true(_self_contained(fixture_tile_dir().path_join("meshes.gltf")), "fixture embeds its buffer")


func _self_contained(path: String) -> bool:
	return WorldRegion.gltf_self_contained(FileAccess.get_file_as_bytes(path))


## Writes a GLB with `json` as its JSON chunk (and a 4-byte BIN chunk) to user://.
func _glb(json: Dictionary) -> String:
	var text := JSON.stringify(json).to_utf8_buffer()
	while text.size() % 4:
		text.append(0x20)
	var body := PackedByteArray()
	for v in [0x46546C67, 2, 12 + 8 + text.size() + 8 + 4, text.size(), 0x4E4F534A]:
		var w := PackedByteArray()
		w.resize(4)
		w.encode_u32(0, v)
		body.append_array(w)
	body.append_array(text)
	for v in [4, 0x004E4942, 0]:
		var w := PackedByteArray()
		w.resize(4)
		w.encode_u32(0, v)
		body.append_array(w)
	var path := "user://test_mesh.glb"
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(body)
	f.close()
	return path


func test_external_uris_are_found_in_glb_and_renamed_gltf() -> void:
	var asset := {"version": "2.0"}
	assert_true(_self_contained(_glb({"asset": asset, "buffers": [{"byteLength": 4}]})),
		"GLB with only its BIN chunk")
	assert_false(_self_contained(_glb({"asset": asset, "buffers": [{"byteLength": 4}],
		"images": [{"uri": "../x.png"}]})), "GLB with an external image")
	assert_false(_self_contained(_glb({"asset": asset, "buffers": [{"byteLength": 4},
		{"uri": "other.bin", "byteLength": 4}]})), "GLB with a second, external buffer")
	# A text glTF named .glb is parsed as text.
	var doc: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(fixture_tile_dir().path_join("meshes.gltf")))
	doc.buffers[0].uri = "../elsewhere.bin"
	var f := FileAccess.open("user://renamed.glb", FileAccess.WRITE)
	f.store_string(JSON.stringify(doc))
	f.close()
	assert_false(_self_contained("user://renamed.glb"), "text glTF renamed to .glb")
	assert_false(_self_contained("user://no_such_file.glb"), "missing file")
	for p in ["user://test_mesh.glb", "user://renamed.glb"]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(p))


func test_oversized_terrain_is_refused_before_decoding() -> void:
	expect_error("vertices (limit")
	var dir := _broken_copy(func(t): t.terrain.width = 4097; t.terrain.depth = 4097)
	var world: Node3D = TILE_WORLD.new()
	assert_eq(world.load_region(dir), ERR_FILE_CORRUPT)
	assert_true(world.find_child("TerrainCollision", true, false) == null, "no collision built for a refused grid")
	world.free()


func test_terrain_chunks_are_built_from_the_heightfield() -> void:
	var world := _world()
	var meshes := world.find_child("Meshes", true, false)
	# 128 m at 4 m spacing: one 256 m chunk, three LODs (4 / 16 / 64 m between vertices).
	var names := meshes.find_children("terrain*", "MeshInstance3D", true, false).map(func(n): return String(n.name))
	names.sort()
	assert_eq(names, ["terrain_0_0_lod0", "terrain_0_0_lod1", "terrain_0_0_lod2"], "chunk nodes")
	var lod1 := meshes.find_child("terrain_0_0_lod1", true, false) as MeshInstance3D
	assert_vec_near(lod1.position, Vector3(0, 0, 0), 1e-6, "chunk centre")
	assert_eq(lod1.visibility_range_begin, 220.0, "lod1 range begins where lod0 ends")
	assert_eq(lod1.get_meta("terrain_lod"), 1)
	assert_eq(lod1.cast_shadow, GeometryInstance3D.SHADOW_CASTING_SETTING_ON, "terrain casts shadows")


## A folded quad (two faces at 90 degrees, 4 indexed vertices, one per face corner) with smooth
## normals, under `node_name`, written to glTF and parsed again.
func _gltf_state(node_names: Array) -> GLTFState:
	var root := Node3D.new()
	for node_name: String in node_names:
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(0, 1, 0),
			Vector3(0, 0, 0), Vector3(0, 0, 1), Vector3(1, 0, 0)])
		var smooth := Vector3(0, 1, 1).normalized()
		arrays[Mesh.ARRAY_NORMAL] = PackedVector3Array([smooth, smooth, smooth, smooth, smooth, smooth])
		arrays[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(0, 1),
			Vector2(0, 0), Vector2(0, 1), Vector2(1, 0)])
		arrays[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2, 3, 4, 5])
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		var mi := MeshInstance3D.new()
		mi.name = node_name
		mi.mesh = mesh
		root.add_child(mi)
	var out := GLTFState.new()
	assert_eq(GLTFDocument.new().append_from_scene(root, out), OK, "export")
	var bytes := GLTFDocument.new().generate_buffer(out)
	root.free()
	var state := GLTFState.new()
	assert_eq(GLTFDocument.new().append_from_buffer(bytes, "", state), OK, "parse")
	return state


## Normals of the ImporterMesh behind glTF node `node_name`.
func _gltf_normals(state: GLTFState, node_name: String) -> PackedVector3Array:
	for gn: GLTFNode in state.get_nodes():
		if gn.resource_name == node_name and gn.mesh >= 0:
			var im: ImporterMesh = state.get_meshes()[gn.mesh].mesh
			return im.get_surface_arrays(0)[Mesh.ARRAY_NORMAL]
	return PackedVector3Array()


func test_building_normals_are_flattened_before_the_meshes_exist() -> void:
	var state := _gltf_state(["buildings_0_0", "roads_0_0"])
	TILE_WORLD._flatten_building_normals(state)
	var flat := _gltf_normals(state, "buildings_0_0")
	assert_eq(flat.size(), 6, "vertices kept")
	for i in 6:
		# Face normals: the first face lies in z = 0, the second in y = 0.
		var axis := Vector3(0, 0, 1) if i < 3 else Vector3(0, 1, 0)
		assert_near(absf(flat[i].dot(axis)), 1.0, 1e-3, "vertex %d has its face's normal, got %s" % [i, flat[i]])
	var smooth := Vector3(0, 1, 1).normalized()
	for n: Vector3 in _gltf_normals(state, "roads_0_0"):
		assert_true(n.distance_to(smooth) < 1e-2, "roads keep their normals, got %s" % n)
	var scene := GLTFDocument.new().generate_scene(state)
	assert_true(scene.find_child("buildings_0_0", true, false) != null, "the scene is generated from it")
	scene.free()
