extends "res://tests/framework/test_case.gd"
## Tracks, crossings and overhead wires (part rail.bin, world/rail_layer.gd + C++ RailBuilder) on
## the synthetic fixture region tests/fixtures/tiles/rail-region (make_rail_region.py): an
## embedded tram track along the road through both tiles, a ballasted line with a level crossing
## and catenary crossing the shared edge, a siding with a switch, a grass track.

const TILE_WORLD := preload("res://world/tile_world.gd")
const WEST := "18/141475/90765"
const EAST := "18/141476/90765"
const SEAM_X := 50.914  # x of the shared edge in the west (anchor) frame
const COPY := "user://test_rail_region"


func before_each() -> void:
	game().start_place = {}
	set_env("OMNIABUS_TILE", fixture_tile_dir("rail-region"))


func after_each() -> void:
	game().start_place = {}
	_remove_tree(ProjectSettings.globalize_path(COPY))


func _remove_tree(path: String) -> void:
	var d := DirAccess.open(path)
	if d == null:
		return
	for sub in d.get_directories():
		_remove_tree(path.path_join(sub))
	for f in d.get_files():
		DirAccess.remove_absolute(path.path_join(f))
	DirAccess.remove_absolute(path)


## Copies the rail fixture region to COPY and applies `edit` to the parsed manifest.
func _copy(edit: Callable) -> String:
	var src := fixture_tile_dir("rail-region")
	for id in [WEST, EAST]:
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(COPY.path_join(id)))
		for f in DirAccess.get_files_at(src.path_join(id)):
			DirAccess.copy_absolute(src.path_join(id).path_join(f), ProjectSettings.globalize_path(COPY.path_join(id).path_join(f)))
	var manifest: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(src.path_join("manifest.json")))
	edit.call(manifest)
	var out := FileAccess.open(COPY.path_join("manifest.json"), FileAccess.WRITE)
	out.store_string(JSON.stringify(manifest))
	out.close()
	return ProjectSettings.globalize_path(COPY)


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


func _rail(world: Node3D, tile_id: String) -> Node3D:
	return world.get_node_or_null("Tile_" + tile_id.replace("/", "_") + "/Rail") as Node3D


## Vertices of the rail meshes of `layer` in a tile, in the scene frame.
func _vertices(world: Node3D, tile_id: String, layer: String) -> PackedVector3Array:
	var out := PackedVector3Array()
	for mi: MeshInstance3D in _rail(world, tile_id).find_children(layer + "_*", "MeshInstance3D", false, false):
		for v: Vector3 in mi.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]:
			out.append(mi.global_transform * v)
	return out


func _instances(world: Node3D, tile_id: String, layer: String) -> int:
	var n := 0
	for mmi: MultiMeshInstance3D in _rail(world, tile_id).find_children(layer + "_*", "MultiMeshInstance3D", false, false):
		n += mmi.multimesh.instance_count
	return n


func test_both_tiles_get_their_rail_layers() -> void:
	var world := _world()
	assert_true(_rail(world, WEST) != null and _rail(world, EAST) != null, "Rail node in both tiles")
	for layer in ["rail_ballast", "rail_rails", "rail_inset", "rail_crossing", "rail_wires", "rail_bed_grass"]:
		assert_true(_vertices(world, WEST, layer).size() > 0, "west tile has %s" % layer)
	assert_true(_vertices(world, EAST, "rail_rails").size() > 0, "east tile has the line")
	assert_true(_instances(world, WEST, "rail_sleepers_concrete") > 50, "concrete sleepers in the west")
	assert_true(_instances(world, EAST, "rail_sleepers_wood") > 50, "wooden sleepers on the siding")
	assert_eq(_instances(world, WEST, "rail_signs"), 2, "two crossing signs")
	assert_eq(_instances(world, EAST, "rail_boxes"), 2, "switch machine + wall rosette in the east")
	assert_true(_instances(world, WEST, "rail_poles") >= 6, "poles and masts")
	var st: Dictionary = world.rail.stats
	assert_eq(int(st.tracks), 5 + 3, "tracks: W tram, 3 line pieces, grass; E tram, line, siding")
	assert_eq(int(st.crossings), 1)
	assert_eq(int(st.unmatched_crossings), 0, "the crossing lies on its track")


func test_materials_and_ranges() -> void:
	var world := _world()
	var inset := _rail(world, WEST).find_children("rail_inset_*", "MeshInstance3D", false, false)[0] as MeshInstance3D
	assert_eq((inset.material_override as ShaderMaterial).shader.resource_path, "res://shaders/rail_inset.gdshader")
	assert_eq(inset.cast_shadow, GeometryInstance3D.SHADOW_CASTING_SETTING_OFF)
	assert_eq(inset.visibility_range_end, RailLayer.RANGES.rail_inset)
	var ballast := _rail(world, WEST).find_children("rail_ballast_*", "MeshInstance3D", false, false)
	assert_true(not ballast.is_empty(), "the fixture has ballast")
	for mi: MeshInstance3D in ballast:
		assert_eq((mi.material_override as ShaderMaterial).render_priority, world.GROUND_PRIORITY,
			"ballast drawn late like the ground")
	var wires := _rail(world, WEST).find_children("rail_wires_*", "MeshInstance3D", false, false)[0] as MeshInstance3D
	assert_eq((wires.material_override as ShaderMaterial).shader.resource_path, "res://shaders/rail_wire.gdshader")
	var poles := _rail(world, WEST).find_children("rail_poles_*", "MultiMeshInstance3D", false, false)[0] as MultiMeshInstance3D
	assert_eq(poles.cast_shadow, GeometryInstance3D.SHADOW_CASTING_SETTING_ON, "poles cast shadows")
	var sleepers := _rail(world, WEST).find_children("rail_sleepers_concrete_*", "MultiMeshInstance3D", false, false)[0] as MultiMeshInstance3D
	assert_eq(sleepers.visibility_range_end, RailLayer.RANGES.rail_sleepers_concrete)
	assert_true(sleepers.multimesh.mesh is ArrayMesh and sleepers.multimesh.mesh.get_faces().size() == 30,
		"sleepers: open-bottom box")


## The tram rails along the road (z = -1.5 m north of the centre line) meet at the shared edge.
func test_tram_rails_meet_at_the_seam() -> void:
	var world := _world()
	var west := _vertices(world, WEST, "rail_inset")
	var east := _vertices(world, EAST, "rail_inset")
	var west_edge := []
	var east_edge := []
	for v in west:
		if absf(v.x - SEAM_X) < 0.05 and absf(v.z + 1.5) < 1.0:
			west_edge.append(v)
	for v in east:
		if absf(v.x - SEAM_X) < 0.05 and absf(v.z + 1.5) < 1.0:
			east_edge.append(v)
	assert_eq(west_edge.size(), 4, "west: two rails end at the edge (2 vertices each)")
	assert_eq(east_edge.size(), 4, "east: two rails start at the edge")
	for w: Vector3 in west_edge:
		var best := INF
		for e: Vector3 in east_edge:
			best = minf(best, w.distance_to(e))
		assert_near(best, 0.0, 0.01, "rail edge vertex %s has its partner across the seam" % w)


## The line crosses the edge diagonally: ballast and rails continue without a gap.
func test_line_continues_across_the_seam() -> void:
	var world := _world()
	for layer in ["rail_rails", "rail_ballast"]:
		var west_max := -INF
		var east_min := INF
		for v in _vertices(world, WEST, layer):
			west_max = maxf(west_max, v.x)
		for v in _vertices(world, EAST, layer):
			if v.z > -20.0 and v.z < 0.0:  # the line, not the siding
				east_min = minf(east_min, v.x)
		assert_true(west_max > SEAM_X - 2.0 and east_min < SEAM_X + 2.0, "%s reaches the edge from both sides (%s, %s)"
			% [layer, west_max, east_min])


func test_rails_have_no_collision() -> void:
	var world := _world()
	await tree.physics_frame
	for id in [WEST, EAST]:
		assert_eq(_rail(world, id).find_children("*", "CollisionObject3D", true, false).size(), 0, "no bodies in %s" % id)
	# On the ballasted line the ground below is the terrain, ~0.65 m below the rail top.
	var top := INF
	var at := Vector3.ZERO
	for v in _vertices(world, WEST, "rail_rails"):
		if v.z > 8.0 and v.z < 40.0:  # straight runs keep few cross-sections: any one there
			at = v
			top = v.y
			break
	assert_true(top < INF, "a rail vertex south of the road")
	var q := PhysicsRayQueryParameters3D.create(at + Vector3.UP * 50.0, at + Vector3.DOWN * 50.0)
	var hit := world.get_world_3d().direct_space_state.intersect_ray(q)
	assert_true(hit.has("position"), "ground below the line")
	if hit.has("position"):
		assert_true(hit.position.y < top - 0.3, "the ray passes the rails and hits the ground")


func test_region_without_rail_loads_without() -> void:
	set_env("OMNIABUS_TILE", fixture_tile_dir("mini-region"))
	var world := _world()
	assert_eq(world.region.id, "mini-region")
	assert_true(_rail(world, WEST) == null and _rail(world, EAST) == null, "no Rail nodes")


func test_newer_part_version_is_skipped() -> void:
	set_env("OMNIABUS_TILE", _copy(func(m: Dictionary) -> void: m.tiles[EAST].parts["rail.bin"].part_version = 2))
	var world := _world()
	assert_true(_rail(world, WEST) != null, "west rail still loads")
	assert_true(_rail(world, EAST) == null, "east rail (part_version 2) skipped")
	assert_true(world.get_node_or_null("Tile_18_141476_90765") != null, "the east tile itself loads")


func test_newer_part_version_on_every_tile_is_skipped_everywhere() -> void:
	set_env("OMNIABUS_TILE", _copy(func(m: Dictionary) -> void:
		for id: String in [WEST, EAST]:
			m.tiles[id].parts["rail.bin"].part_version = 2))
	var world := _world()
	assert_true(_rail(world, WEST) == null and _rail(world, EAST) == null, "both skipped (warned once)")
	assert_eq(world.region._unknown_parts, ["rail.bin"], "one report for the region")


func test_invalid_part_version_fails_the_region() -> void:
	expect_error("invalid part_version")
	var path := _copy(func(m: Dictionary) -> void: m.tiles[EAST].parts["rail.bin"].part_version = "x")
	assert_true(WorldRegion.open(path) == null)


func test_newer_core_part_version_fails_the_region() -> void:
	expect_error("this game reads 1")
	var path := _copy(func(m: Dictionary) -> void: m.tiles[EAST].parts["terrain.bin"].part_version = 2)
	assert_true(WorldRegion.open(path) == null, "a newer terrain.bin cannot be skipped")


func test_damaged_part_is_skipped() -> void:
	var path := _copy(func(_m: Dictionary) -> void: pass)
	# A well-formed zstd frame with garbage content: sha256 and size fixed, parser refuses it.
	var raw := "OBRL-not-a-rail-part".to_utf8_buffer()
	var stored := raw.compress(FileAccess.COMPRESSION_ZSTD)
	var f := FileAccess.open(COPY.path_join(EAST).path_join("rail.bin.zst"), FileAccess.WRITE)
	f.store_buffer(stored)
	f.close()
	var manifest: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(COPY.path_join("manifest.json")))
	var p: Dictionary = manifest.tiles[EAST].parts["rail.bin"]
	p.sha256 = FileAccess.get_sha256(COPY.path_join(EAST).path_join("rail.bin.zst"))
	p.size = stored.size()
	p.raw_size = raw.size()
	var out := FileAccess.open(COPY.path_join("manifest.json"), FileAccess.WRITE)
	out.store_string(JSON.stringify(manifest))
	out.close()
	set_env("OMNIABUS_TILE", path)
	expect_error("rail.bin")
	var world := _world()
	assert_true(_rail(world, EAST) == null, "damaged part skipped")
	assert_true(_rail(world, WEST) != null, "the other tile keeps its tracks")


func test_crossing_sign_mesh_faces_front() -> void:
	var mesh := RailLayer.crossing_sign_mesh()
	var arrays := mesh.surface_get_arrays(0)
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var bad := 0
	for i in range(0, verts.size(), 3):
		var c := (verts[i + 1] - verts[i]).cross(verts[i + 2] - verts[i])
		if c.length() > 1e-6 and c.dot(normals[i]) > 0.0:  # clockwise from the front: cross points away
			bad += 1
	assert_eq(bad, 0, "every sign triangle faces outwards")


func test_sleeper_mesh_has_no_bottom() -> void:
	var mesh := RailLayer.sleeper_mesh()
	var arrays := mesh.surface_get_arrays(0)
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	assert_eq(verts.size(), 30, "10 triangles")
	assert_eq(mesh.get_aabb(), AABB(Vector3(-0.5, -0.5, -0.5), Vector3.ONE), "unit cube")
	var down := 0
	var bad := 0
	var smooth := 0
	for i in range(0, verts.size(), 3):
		down += 1 if normals[i].y < -0.5 else 0
		var c := (verts[i + 1] - verts[i]).cross(verts[i + 2] - verts[i])
		bad += 1 if c.dot(normals[i]) > 0.0 else 0
		for k in 3:  # flat: every vertex normal is the face normal
			smooth += 1 if absf(normals[i + k].dot(-c.normalized())) < 0.99 else 0
	assert_eq(down, 0, "no face looks down")
	assert_eq(bad, 0, "every face looks outwards")
	assert_eq(smooth, 0, "flat shaded (no averaged corner normals)")
