extends "res://tests/framework/test_case.gd"
## TileWorld (world/tile_world.gd) loading the synthetic fixture region (format 0.7): two
## neighbouring tiles in their own frames, placed seamlessly in the frame of the anchor tile.

const TILE_WORLD := preload("res://world/tile_world.gd")
const REGION_TEST := preload("res://tests/unit/test_world_region.gd")  # fixture copy helpers
const WEST := "18/141475/90765"
const EAST := "18/141476/90765"
const SEAM_X := 50.914  # x of the shared edge in the west frame (fixture corners: 50.9137..50.9147)


func before_each() -> void:
	game().start_place = {}
	set_env("OMNIABUS_TILE", fixture_tile_dir("mini-region"))


func after_each() -> void:
	game().start_place = {}
	REGION_TEST.new()._remove_tree(ProjectSettings.globalize_path(REGION_TEST.COPY))


func _world(collision_reach := -1.0) -> Node3D:
	var root := Node3D.new()
	var bus := Node3D.new()
	bus.name = "Bus"
	root.add_child(bus)
	var world: Node3D = TILE_WORLD.new()
	world.name = "World"
	world.bus_path = NodePath("../Bus")
	if collision_reach >= 0.0:
		world.collision_reach = collision_reach
	root.add_child(world)
	add_to_tree(root)
	return world


func _ground_y(world: Node3D, x: float, z: float) -> float:
	var q := PhysicsRayQueryParameters3D.create(Vector3(x, 1000.0, z), Vector3(x, -1000.0, z))
	var hit := world.get_world_3d().direct_space_state.intersect_ray(q)
	return hit.position.y if hit.has("position") else NAN


## Terrain LOD 0 vertices of a tile in the scene frame (top grid and skirt).
func _terrain_vertices(world: Node3D, tile_id: String) -> PackedVector3Array:
	var node := world.get_node("Tile_" + tile_id.replace("/", "_")) as Node3D
	var out := PackedVector3Array()
	for mi: MeshInstance3D in node.find_children("terrain_*_lod0", "MeshInstance3D", true, false):
		for v: Vector3 in mi.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]:
			out.append(mi.global_transform * v)
	return out


func test_every_tile_gets_a_node_in_the_anchor_frame() -> void:
	var world := _world()
	assert_eq(world.anchor, WEST, "spawn tile is the anchor")
	assert_eq(world.tile.id, "mini-region")
	var west := world.get_node("Tile_18_141475_90765") as Node3D
	var east := world.get_node("Tile_18_141476_90765") as Node3D
	assert_eq(west.transform, Transform3D.IDENTITY, "anchor tile at the scene origin")
	assert_vec_near(east.position, Vector3(101.828395, -0.000811, -0.000912), 1e-4, "east neighbour via ECEF")
	assert_eq(world.tile.routes.size(), 2)
	assert_eq(world.tile.stops.size(), 2)
	assert_eq(world.attribution_text(), "Synthetic test data\nNo real map data")


func test_ground_collision_is_continuous_across_the_seam() -> void:
	var world := _world()
	await tree.physics_frame
	for z in [-30.0, 20.0, 45.0]:
		var west := _ground_y(world, SEAM_X - 0.3, z)
		var east := _ground_y(world, SEAM_X + 0.3, z)
		assert_false(is_nan(west) or is_nan(east), "ground on both sides at z %s" % z)
		# 0.6 m at 5 % slope = 3 cm, plus quantisation.
		assert_near(east - west, 0.03, 0.02, "no step at the seam (z %s)" % z)


func test_terrain_meshes_end_at_the_shared_edge() -> void:
	var world := _world()
	var west := _terrain_vertices(world, WEST)
	var east := _terrain_vertices(world, EAST)
	assert_true(west.size() > 0 and east.size() > 0, "both tiles meshed")
	var west_max := -INF
	var east_min := INF
	for v in west:
		west_max = maxf(west_max, v.x)
	for v in east:
		east_min = minf(east_min, v.x)
	# At ~300 m the edge leans out by 300 m * 51 m / R = 2.4 mm in each tile's frame (ellipsoid
	# normals); clipping vertically at the corners would leave a 5 mm gap here.
	assert_near(west_max, SEAM_X + 0.0024, 0.0015, "west terrain reaches the edge, not into the overlap")
	assert_near(east_min, SEAM_X + 0.0024, 0.0015, "east terrain starts at the edge")
	# Vertices on the edge: the same height from both tiles (skirts hide the rest).
	var heights := {}
	for v in west:
		if absf(v.x - SEAM_X - 0.0024) < 0.0015:
			heights[snappedf(v.z, 0.5)] = v.y
	var compared := 0
	for v in east:
		var key := snappedf(v.z, 0.5)
		if absf(v.x - SEAM_X - 0.0024) < 0.0015 and heights.has(key) and absf(v.y - heights[key]) < 1.0:
			assert_near(v.y, heights[key], 0.03, "edge height at z %s" % key)
			compared += 1
	assert_true(compared > 5, "%d edge vertices compared" % compared)


func test_lamp_lights_the_neighbouring_tile() -> void:
	var world := _world()
	assert_eq(world.get_node("StreetLights")._count, 1, "the region's one lamp")
	var node := world.get_node("Tile_18_141476_90765") as Node3D
	var lit := 0
	for mi: MeshInstance3D in node.find_children("terrain_*_lod0", "MeshInstance3D", true, false):
		for c: Color in mi.mesh.surface_get_arrays(0)[Mesh.ARRAY_COLOR]:
			if c.a > 0.05:
				lit += 1
	assert_true(lit > 0, "the west tile's lamp near the edge lights ground in the east tile")


func test_lamps_are_moved_into_the_scene_frame() -> void:
	var xf := Transform3D(Basis(Vector3.UP, 0.1), Vector3(100.0, -1.0, 5.0))
	var rec := PackedFloat32Array([1, 8, 2, 0.5, 0, 1, 0, 3, 1, 4, 5, 6, 0])
	var out := TILE_WORLD.transform_lamps(rec, xf)
	assert_vec_near(Vector3(out[0], out[1], out[2]), xf * Vector3(1, 8, 2), 1e-4, "head")
	assert_near(out[3], 0.6, 1e-5, "heading turned with the frame")
	assert_eq(out[4], 0.0, "kind kept")
	assert_vec_near(Vector3(out[5], out[6], out[7]), xf * Vector3(1, 0, 3), 1e-4, "anchor A")
	assert_vec_near(Vector3(out[9], out[10], out[11]), xf * Vector3(4, 5, 6), 1e-4, "anchor B")
	assert_eq(TILE_WORLD.transform_lamps(rec, Transform3D.IDENTITY), rec, "identity keeps the records")


func test_bus_at_the_region_spawn() -> void:
	var world := _world()
	var bus := world.get_node("../Bus") as Node3D
	var sp: Array = world.tile.spawn.position
	assert_vec_near(bus.global_position, Vector3(sp[0], sp[1], sp[2]), 1e-4, "spawn")
	assert_vec_near(-bus.global_transform.basis.z, Vector3(1, 0, 0), 1e-3, "facing east")


func test_start_place_tile_becomes_the_anchor() -> void:
	# A debug start place (OMNIABUS_TILE fixtures): the east stop, posed on its route in the east frame.
	var region := WorldRegion.open(fixture_tile_dir("mini-region"))
	var view := region.view(EAST)
	var places := []
	for route: Dictionary in view.routes:
		for s: Variant in route.stops:
			var stop: Dictionary = view.stops[int(s)]
			if stop.get("tile", EAST) == EAST:
				var pose := StoreStart.pose_at_stop(route, Vector3(stop.position[0], stop.position[1], stop.position[2]))
				places.append({"tile_dir": region.dir, "tile": EAST, "position": pose.position, "heading": pose.heading,
					"name": stop.name, "line": "", "towards": ""})
	assert_eq(places.size(), 2, "the east stop in both directions")
	game().start_place = places[0]
	var world := _world()
	assert_eq(world.anchor, EAST)
	var east := world.get_node("Tile_18_141476_90765") as Node3D
	assert_eq(east.transform, Transform3D.IDENTITY, "the start tile is at the scene origin")
	var west := world.get_node("Tile_18_141475_90765") as Node3D
	assert_true(west.position.x < -100.0, "the west tile lies west")
	var bus := world.get_node("../Bus") as Node3D
	assert_vec_near(bus.global_position, places[0].position, 1e-4, "bus at the start place")
	# The place stands on the stitched route in the scene frame.
	var nearest := INF
	for route: Dictionary in world.tile.routes:
		var track := RouteTrack.new()
		track.set_route(route)
		nearest = minf(nearest, track.project(bus.global_position).distance)
	assert_true(nearest < 0.1, "start place in the lane of its route (%.2f m)" % nearest)


func test_broken_region_does_not_load() -> void:
	var world: Node3D = TILE_WORLD.new()
	expect_error("not an OmniaBus tile manifest")
	var dir := "user://test_broken_region"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir))
	var f := FileAccess.open(dir.path_join("manifest.json"), FileAccess.WRITE)
	f.store_string("{\"format\": \"other\"}")
	f.close()
	assert_eq(world.load_region(dir), ERR_FILE_UNRECOGNIZED)
	world.free()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(dir.path_join("manifest.json")))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(dir))


## A GLB with only a JSON chunk and no nodes, as the importer writes for a tile without roads or
## buildings (fields, woods).
static func _empty_glb() -> PackedByteArray:
	var text := JSON.stringify({"asset": {"version": "2.0"}}).to_utf8_buffer()
	while text.size() % 4:
		text.append(0x20)
	var out := PackedByteArray()
	out.resize(20)
	out.encode_u32(0, 0x46546C67)  # "glTF"
	out.encode_u32(4, 2)
	out.encode_u32(8, 20 + text.size())
	out.encode_u32(12, text.size())
	out.encode_u32(16, 0x4E4F534A)  # "JSON"
	out.append_array(text)
	return out


func test_tile_without_meshes_still_gets_terrain() -> void:
	assert_false(WorldRegion.gltf_has_nodes(_empty_glb()), "empty GLB has no nodes")
	var helper = REGION_TEST.new()
	helper._copy(func(_m: Dictionary) -> void: pass)
	helper._replace_part(EAST, "meshes.glb", _empty_glb())
	set_env("OMNIABUS_TILE", ProjectSettings.globalize_path(REGION_TEST.COPY))
	var world := _world()
	assert_false(world.tile.is_empty(), "region loads")
	var east := world.get_node("Tile_18_141476_90765/Meshes") as Node3D
	assert_true(east.find_children("terrain_*_lod0", "MeshInstance3D", true, false).size() > 0, "terrain meshed")
	assert_eq(east.find_children("roads*", "MeshInstance3D", true, false).size(), 0, "no road meshes")
	await tree.physics_frame
	assert_false(is_nan(_ground_y(world, SEAM_X + 20.0, 0.0)), "ground collision on the empty tile")


func test_ground_masks_finish() -> void:
	var world := _world()
	if DisplayServer.get_name() == "headless":
		assert_false(world.ground_masks_pending(), "headless: no masks, nothing to wait for")
		return
	assert_true(world.ground_masks_pending(), "one mask per tile queued")
	await world.ground_masks_done
	assert_false(world.ground_masks_pending())
	for id in [WEST, EAST]:
		var terrain := world.get_node("Tile_" + id.replace("/", "_")).find_child("terrain_*_lod0", true, false)
		assert_true(terrain.material_override.get_shader_parameter("road_mask") != null, "mask on %s" % id)


func _mesh_shapes(world: Node3D, tile_id: String) -> int:
	var node := world.get_node("Tile_" + tile_id.replace("/", "_"))
	return node.get_node("RoadCollision").get_child_count() + node.get_node("BuildingCollision").get_child_count()


func test_far_tiles_get_road_collision_when_the_bus_comes_near() -> void:
	var world := _world(20.0)  # spawn at x -33: the east tile (x > 51) is out of reach
	assert_true(_mesh_shapes(world, WEST) > 0, "the bus's tile has road collision at once")
	assert_eq(_mesh_shapes(world, EAST), 0, "the far tile waits")
	assert_false(is_nan(_ground_y(world, SEAM_X + 20.0, 0.0)), "its terrain collision is there anyway")
	var bus := world.get_node("../Bus") as Node3D
	bus.global_position = Vector3(SEAM_X + 30.0, 300.0, 0.0)
	for i in 40:
		await tree.physics_frame
	assert_true(_mesh_shapes(world, EAST) > 0, "built once the bus is near")


func test_tiles_get_only_the_lamp_heads_near_them() -> void:
	var lamps := PackedFloat32Array()
	for x in [-500.0, -20.0, 40.0, 130.0, 900.0]:  # five lamps along x, records of 13 floats
		var rec := PackedFloat32Array([x, 8, 0, 0, 0, x, 0, 0, 1, 0, 0, 0, 0])
		lamps.append_array(rec)
	var cells := TILE_WORLD.lamp_cells(lamps)
	var xf := Transform3D(Basis.IDENTITY, Vector3(100.0, 0.0, 0.0))  # tile frame = scene - 100 m in x
	var heads := TILE_WORLD.lamp_heads_near(lamps, cells, Rect2(0.0, -50.0, 100.0, 100.0), xf.affine_inverse())
	var xs := []
	for i in range(0, heads.size(), 3):
		xs.append(heads[i])
	xs.sort()
	assert_eq(xs, [-120.0, -60.0, 30.0], "lamps within reach of the rect, in the tile frame")


func test_ground_masks_follow_the_bus() -> void:
	var rects := [Rect2(0, 0, 100, 100), Rect2(100, 0, 100, 100), Rect2(1000, 0, 100, 100)]
	var plan: Dictionary = TILE_WORLD.mask_plan(rects, [false, false, false], Vector2(50, 50), 300.0)
	assert_eq(plan.start, 0, "the bus's own tile first")
	assert_eq(plan.release, [], "nothing to free yet")
	plan = TILE_WORLD.mask_plan(rects, [true, false, false], Vector2(50, 50), 300.0)
	assert_eq(plan.start, 1, "then the neighbour in reach")
	plan = TILE_WORLD.mask_plan(rects, [true, true, false], Vector2(50, 50), 300.0)
	assert_eq(plan.start, -1, "the far tile gets no mask")
	plan = TILE_WORLD.mask_plan(rects, [true, true, false], Vector2(1050, 50), 300.0)
	assert_eq(plan.start, 2, "until the bus gets there")
	assert_eq(plan.release, [0, 1], "masks the bus left far behind are freed")
	plan = TILE_WORLD.mask_plan(rects, [true, true, false], Vector2(450, 50), 300.0)
	assert_eq(plan.release, [], "hysteresis: just out of reach keeps its mask")


func test_ground_masks_done_fires_once_until_a_new_mask_starts() -> void:
	var world := _world()
	var count := [0]
	world.ground_masks_done.connect(func() -> void: count[0] += 1)
	# A tile far from the bus: nothing to render, so the masks are done.
	world._mask_tiles = [[world.get_node("Tile_18_141476_90765"), Rect2(5000, 5000, 100, 100), null]]
	world._update_ground_masks()
	world._update_ground_masks()
	world._update_ground_masks()
	assert_eq(count[0], 1, "one signal, not one per check")
	world._mask_tiles = []


func _terrain_material(world: Node3D, tile_id: String) -> ShaderMaterial:
	var node := world.get_node("Tile_" + tile_id.replace("/", "_")) as Node3D
	var mi := node.find_children("terrain_*_lod0", "MeshInstance3D", true, false)[0] as MeshInstance3D
	return mi.material_override as ShaderMaterial


func test_surface_raster_goes_onto_the_tiles_terrain_material() -> void:
	var world := _world()
	for id: String in [WEST, EAST]:
		var m := _terrain_material(world, id)
		var tex := m.get_shader_parameter("surface_cover") as Texture2D
		assert_true(tex != null, "%s has a surface coverage texture" % id)
		var img := tex.get_image()
		assert_eq(img.get_format(), Image.FORMAT_RGBA8)
		assert_true(img.has_mipmaps(), "mipmapped: far away it is the averaged coverage")
		# Fixture: 8-cell squares (index = cell / 8); palette grass paved paving gravel sand lava (unknown = grass).
		# Channel k is the coverage of type k + 1.
		assert_eq(img.get_pixel(0, 0), Color(0, 0, 0, 0), "grass in the corner")
		assert_eq(img.get_pixel(8, 0), Color(1, 0, 0, 0), "paved next to it")
		assert_eq(img.get_pixel(16, 0), Color(0, 1, 0, 0), "paving")
		assert_eq(img.get_pixel(24, 0), Color(0, 0, 1, 0), "gravel")
		assert_eq(img.get_pixel(32, 0), Color(0, 0, 0, 1), "sand")
		assert_eq(img.get_pixel(40, 0), Color(0, 0, 0, 0), "unknown name = grass")
		var rect: Vector4 = m.get_shader_parameter("surface_rect")
		assert_true(rect.z > 0.0 and rect.w > 0.0, "rect scale set")
		assert_eq((m.get_shader_parameter("hard_colour") as PackedVector4Array).size(), 5, "looks set")
	assert_true(_terrain_material(world, WEST) != _terrain_material(world, EAST), "one material copy per tile")
	assert_true(_terrain_material(world, WEST) != world._materials.terrain, "the shared grass material is untouched")
	assert_true((world._materials.terrain as ShaderMaterial).get_shader_parameter("surface_cover") == null)


func test_tile_without_a_readable_surface_part_stays_grass() -> void:
	var helper = REGION_TEST.new()
	helper._copy(func(m: Dictionary) -> void: m.tiles[EAST].parts["surface.bin"].part_version = 2)
	set_env("OMNIABUS_TILE", ProjectSettings.globalize_path(REGION_TEST.COPY))
	var world := _world()
	assert_true(_terrain_material(world, WEST).get_shader_parameter("surface_cover") != null, "west still has it")
	assert_true(_terrain_material(world, EAST) == world._materials.terrain, "east: shared grass material")


func test_truncated_surface_raster_stays_grass() -> void:
	var helper = REGION_TEST.new()
	helper._copy(func(_m: Dictionary) -> void: pass)
	helper._replace_part(EAST, "surface.bin", PackedByteArray([0, 1, 2]))
	set_env("OMNIABUS_TILE", ProjectSettings.globalize_path(REGION_TEST.COPY))
	var world := _world()
	assert_true(_terrain_material(world, EAST) == world._materials.terrain, "east: shared grass material")
	assert_true(_terrain_material(world, WEST) != world._materials.terrain, "west keeps its raster")


func test_ground_mask_copies_keep_the_tiles_surface_cover() -> void:
	var world := _world()
	var node := world.get_node("Tile_18_141475_90765") as Node3D
	var own := world._terrain_material_of(node) as ShaderMaterial
	assert_true(own.get_shader_parameter("surface_cover") != null, "tile material has the raster")
	var copy := own.duplicate() as ShaderMaterial  # what _update_ground_masks does per masked tile
	assert_true(copy.get_shader_parameter("surface_cover") == own.get_shader_parameter("surface_cover"), "copy shares it")
	assert_true(world._terrain_material_of(world.get_node("Tile_18_141476_90765") as Node3D) != own, "per tile")
