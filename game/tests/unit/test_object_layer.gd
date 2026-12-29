extends "res://tests/framework/test_case.gd"
## Placed objects in the world: ObjectLayer (instancing, sign stacks, mast arms, collision) and
## TrafficSignals on the fixture region (tests/fixtures/make_objects.py places the objects).

const TILE_WORLD := preload("res://world/tile_world.gd")
const REGION_TEST := preload("res://tests/unit/test_world_region.gd")
const WEST := "18/141475/90765"
const EAST := "18/141476/90765"


func before_each() -> void:
	ObjectLayer.record_instances = true
	game().start_place = {}
	set_env("OMNIABUS_TILE", fixture_tile_dir("mini-region"))


func after_each() -> void:
	ObjectLayer.record_instances = false
	game().start_place = {}
	REGION_TEST.new()._remove_tree(ProjectSettings.globalize_path(REGION_TEST.COPY))


func _world() -> Node3D:
	var root := Node3D.new()
	var world: Node3D = TILE_WORLD.new()
	world.name = "World"
	root.add_child(world)
	add_to_tree(root)
	return world


func _layer(world: Node3D, tile_id: String) -> ObjectLayer:
	return world.get_node_or_null("Tile_%s/Objects" % tile_id.replace("/", "_")) as ObjectLayer


func _objects(tile_id: String) -> PlacedObjects:
	return PlacedObjects.decode(WorldRegion.open(fixture_tile_dir("mini-region")).part(tile_id, "objects.bin"))


func _instances(layer: ObjectLayer, mesh: String) -> Array:
	return layer.instances.filter(func(i: Array) -> bool: return i[0] == mesh)


func test_objects_resolve_to_models() -> void:
	var world := _world()
	var west := _layer(world, WEST)
	assert_true(west != null, "west tile has objects")
	assert_eq(west.counts.get("signal_vehicle"), 2)
	assert_eq(west.counts.get("signal_pedestrian"), 3)
	assert_eq(west.counts.get("sign"), 3, "speed limit, give way, variable speed limit; the unknown class is dropped")
	assert_eq(west.counts.get("stop_pole_linz_ag"), 1, "Linz style for the Linz AG pole")
	for m in ["shelter", "bench", "waste_basket", "post_box", "bicycle_parking"]:
		assert_eq(west.counts.get(m), 1, m)
	assert_eq(west.counts.get("bollard"), 2)
	var east := _layer(world, EAST)
	assert_eq(east.counts.get("stop_pole"), 1, "generic pole for bus_stop.pole")
	assert_eq(east.counts.get("sign"), 2, "city limit + street name")
	assert_eq(east.find_children("*", "Label3D", false, false).size(), 2, "name labels on both plates")


func test_a_shared_pole_links_every_stop_it_lists() -> void:
	var o := PlacedObjects.decode(PlacedObjects.encode([
		{"class": "bus_stop.pole", "pos": Vector3(0.0, 300.0, 0.0),
			"params": {"name": "Gründberg", "stop": 101, "stops": "101;102;x;103"}},
		{"class": "sign.info.city_limit_end", "pos": Vector3(5.0, 300.0, 0.0), "params": {"name": "Linz"}},
	]))
	var layer := ObjectLayer.create(o, [], "t", null)
	add_to_tree(layer)
	assert_eq(layer.linked_stops.keys(), [101, 102, 103], "no fallback pole for any of its stops; junk skipped")
	assert_eq(layer.linked_stops[102], [Vector3(0.0, 300.0, 0.0)], "where it stands, once per stop")
	var labels := layer.find_children("*", "Label3D", false, false)
	assert_eq(labels.size(), 1, "the end sign shows the name")
	var plates := _instances(layer, "sign_plate")
	var cells := plates.map(func(i: Array) -> int: return int((i[2] as Color).r))
	assert_true(ObjectStyles.cell_index("city_limit_end") in cells, "the end sign's plate")
	var bars := plates.filter(func(i: Array) -> bool:
		return int((i[2] as Color).r) == ObjectStyles.cell_index("city_limit_bar"))
	assert_eq(bars.size(), 1, "the red bar drawn again over the name")
	if bars.size() == 1:
		var front: Vector3 = (bars[0][1] as Transform3D).basis.z.normalized() * -1.0
		var label: Vector3 = (labels[0] as Label3D).position
		assert_true(((bars[0][1] as Transform3D).origin - label).dot(front) > 0.0, "the bar lies in front of the name")


func test_instanced_per_mesh_and_chunk() -> void:
	var world := _world()
	var west := _layer(world, WEST)
	var mmis := west.find_children("*", "MultiMeshInstance3D", false, false)
	var meshes := {}
	for mmi: MultiMeshInstance3D in mmis:
		assert_true(mmi.visibility_range_end > 0.0, "%s fades out with distance" % mmi.name)
		meshes[mmi.multimesh.mesh] = meshes.get(mmi.multimesh.mesh, 0) + mmi.multimesh.instance_count
	assert_eq(meshes.get(ObjectModels.mesh("head_vehicle")), 2, "both vehicle heads in one MultiMesh")
	assert_eq(meshes.get(ObjectModels.mesh("head_pedestrian")), 3)
	assert_eq(meshes.get(ObjectModels.mesh("arm")), 1, "one mast arm")
	# Poles: 2 vehicle + 3 pedestrian lights, 2 sign positions (the two signs and the panel at one
	# spot share a pole), 1 stop pole: all in the shared pole mesh.
	assert_eq(meshes.get(ObjectModels.mesh("pole")), 8)
	# Sign plates: 3 signs + 1 panel + the H disc twice.
	assert_eq(meshes.get(ObjectModels.mesh("sign_plate")), 6)


func test_sign_stack_on_one_pole() -> void:
	var world := _world()
	var west := _layer(world, WEST)
	var o := _objects(WEST)
	var foot := o.positions[5]  # speed limit (stack 0) and give way (stack 1) share this spot
	var plates := _instances(west, "sign_plate").filter(func(i: Array) -> bool:
		return Vector2(i[1].origin.x - foot.x, i[1].origin.z - foot.z).length() < 0.2)
	assert_eq(plates.size(), 3, "speed limit, give way and its panel")
	plates.sort_custom(func(a: Array, b: Array) -> bool: return a[1].origin.y < b[1].origin.y)
	var cells := plates.map(func(i: Array) -> int: return int(i[2].r))
	assert_eq(cells, [ObjectStyles.cell_index("panel"), ObjectStyles.cell_index("give_way"),
		ObjectStyles.cell_index("speed_50")], "panel below give way below the speed limit (stack 0 on top)")
	var panel_bottom: float = plates[0][1].origin.y - 0.67 * 0.42 * 0.5
	assert_near(panel_bottom - foot.y, 2.2, 0.01, "lowest plate starts at 2.2 m")
	var pole: Array = _instances(west, "pole").filter(func(i: Array) -> bool:
		return i[1].origin.distance_to(foot) < 0.1)[0]
	var top_plate: float = plates[2][1].origin.y + 0.67 * 0.5
	assert_near(pole[1].basis.get_scale().y, top_plate - foot.y + 0.05, 0.02, "pole reaches the top plate")
	assert_near(pole[1].basis.get_scale().x, ObjectModels.POLE_RADIUS.sign, 1e-5, "sign pole radius")
	# The plate faces where the sign faces: its normal (-z of the plate) points along the heading.
	var front: Vector3 = -(plates[2][1].basis.z.normalized())
	assert_vec_near(front, Basis(Vector3.UP, o.headings[5]) * Vector3.FORWARD, 1e-4, "front faces the traffic")


func test_mast_arm_head_hangs_over_the_road() -> void:
	var world := _world()
	var west := _layer(world, WEST)
	var o := _objects(WEST)
	var foot := o.positions[1]
	var h := o.headings[1]
	var expected := foot + Basis(Vector3.UP, h) * Vector3(3.0, 0.0, 0.0)
	var heads := _instances(west, "head_vehicle").filter(func(i: Array) -> bool:
		return Vector2(i[1].origin.x - expected.x, i[1].origin.z - expected.z).length() < 0.01)
	assert_eq(heads.size(), 1, "head at pos + arm_length * (cos h, 0, -sin h)")
	assert_true(heads[0][1].origin.y - foot.y > 4.5, "head hangs high under the arm")
	# The arm side: for a head facing east (westbound traffic) the arm reaches south, over the road.
	assert_true(expected.z > foot.z, "over the carriageway (south of the north kerb)")


func test_stop_poles_bollards_and_shelters_collide() -> void:
	var world := _world()
	await get_tree_physics_frame()
	var o := _objects(WEST)
	var space := world.get_world_3d().direct_space_state
	var xf: Transform3D = world.get_node("Tile_" + WEST.replace("/", "_")).global_transform
	var hit_at := func(i: int, dz := 0.0) -> float:
		var p := xf * (o.positions[i] + Vector3(0, 0, dz))
		var q := PhysicsRayQueryParameters3D.create(p + Vector3(0, 50, 0), p - Vector3(0, 5, 0))
		var hit := space.intersect_ray(q)
		return hit.position.y - p.y if hit.has("position") else NAN
	assert_near(hit_at.call(14), 0.9, 0.06, "bollard: hit at its top")
	assert_true(absf(hit_at.call(0)) < 0.3, "traffic-light pole: no collision for now (ObjectLayer.SOLID_POLES)")
	assert_true(hit_at.call(9) > 2.0, "stop pole collides")
	assert_near(hit_at.call(10), 2.45, 0.06, "shelter: roof box")
	assert_true(absf(hit_at.call(5)) < 0.3, "sign pole: no collision (signs are often mapped on the road)")
	assert_true(absf(hit_at.call(11)) < 0.3, "bench: no collision, the ray reaches the ground")
	assert_true(absf(hit_at.call(12)) < 0.3, "waste basket: no collision")


func get_tree_physics_frame() -> Signal:
	return (Engine.get_main_loop() as SceneTree).physics_frame


func test_traffic_signals_run_and_light_heads() -> void:
	var world := _world()
	var signals: TrafficSignals = world.signals
	assert_true(signals.controllers.has(WEST + ":c1"), "controller id prefixed with the tile")
	assert_true(signals.has_group(WEST + ":c1.g1"))
	assert_false(signals.has_group(WEST + ":c9.p1"), "missing controller")
	var changes: Array = []
	signals.group_changed.connect(func(k: String, s: SignalController.State) -> void: changes.append([k, s]))
	signals.fixed_day_s = 1.0
	signals.update(1.0)
	assert_eq(signals.state_of(WEST + ":c1.g1"), SignalController.State.GREEN)
	assert_eq(signals.state_of(WEST + ":c1.p1"), SignalController.State.RED)
	assert_eq(changes.size(), 3, "first update reports every group")
	changes.clear()
	signals.update(25.0)
	assert_eq(signals.state_of(WEST + ":c1.g1"), SignalController.State.AMBER)
	assert_eq(changes.size(), 2, "both vehicle groups changed, pedestrians stayed red")
	var heads: Dictionary = signals._heads
	assert_eq(heads.get(WEST + ":c1.g1", []).size(), 1, "the eastbound head shows g1")
	assert_eq(heads.get(WEST + ":c1.p1", []).size(), 2, "both pedestrian heads show p1")
	assert_false(heads.has(WEST + ":c9.p1"), "a head linked to a missing controller stays dark")
	var near := signals.controllers_near(Vector3.ZERO, 100.0)
	assert_eq(near.size(), 1, "controller near the west origin")
	var west := _layer(world, WEST)  # the CPU copy of the heads (MultiMeshBuffer): also headless
	var lit := 0
	for mmi: MultiMeshInstance3D in west.find_children("head_vehicle_*", "MultiMeshInstance3D", false, false):
		for n in mmi.multimesh.instance_count:
			var c := MultiMeshBuffer.custom_of(mmi.multimesh, n)  # what was uploaded (never read back)
			assert_eq(Vector3(c.r, c.g, c.b), Vector3(0, 1, 0), "amber lit on every vehicle head")
			lit += 1
	assert_eq(lit, 2)


func test_object_poles_replace_the_debug_stop_poles() -> void:
	var world := _world()
	var cylinders := world.get_children().filter(func(n: Node) -> bool:
		return n is MeshInstance3D and (n as MeshInstance3D).mesh is CylinderMesh)
	assert_eq(cylinders.size(), 0, "both fixture stops have a real pole from objects.bin")
	for stop: Dictionary in world.tile.stops:  # one of them in a tile that is not the anchor
		var feet: Array = world.stop_poles(int(stop.osm_id))
		assert_eq(feet.size(), 1)
		var p: Array = stop.position
		assert_true(Vector2(feet[0].x - p[0], feet[0].z - p[2]).length() < 30.0, "in the scene frame, near the stop")
	world._tile_object_stops = {"a": {5: [Vector3.ONE]}, "b": {5: [Vector3.ZERO]}}
	assert_eq(world.stop_poles(5), [Vector3.ONE, Vector3.ZERO], "poles from two tiles")
	assert_eq(world.stop_poles(6), [])


func test_damaged_objects_part_skips_only_the_objects() -> void:
	var copy: String = REGION_TEST.new()._copy(func(_m: Dictionary) -> void: pass)
	var t := REGION_TEST.new()
	t._replace_part(WEST, "objects.bin", "garbage!".to_utf8_buffer())
	set_env("OMNIABUS_TILE", copy)
	expect_error("objects.bin")
	var world := _world()
	assert_true(world.get_node_or_null("Tile_" + WEST.replace("/", "_")) != null, "tile loads")
	assert_true(_layer(world, WEST) == null, "without objects")
	assert_true(_layer(world, EAST) != null, "the other tile keeps its objects")


func test_newer_part_version_skips_only_that_part() -> void:
	var copy: String = REGION_TEST.new()._copy(func(m: Dictionary) -> void:
		m.tiles[WEST].parts["objects.bin"].part_version = 2)
	var region := WorldRegion.open(copy)
	assert_true(region != null, "the region still loads")
	assert_false(region.has_part(WEST, "objects.bin"), "the newer part is skipped")
	assert_true(region.has_part(EAST, "objects.bin"), "the other tile keeps its version-1 part")
	set_env("OMNIABUS_TILE", copy)
	var world := _world()
	assert_true(_layer(world, WEST) == null, "no objects from the skipped part")
	assert_true(_layer(world, EAST) != null, "objects of the other tile")


func test_unknown_parts_are_ignored() -> void:
	var copy: String = REGION_TEST.new()._copy(func(m: Dictionary) -> void:
		m.tiles[WEST].parts["future.bin"] = {"sha256": "00", "raw_size": 1})
	assert_true(WorldRegion.open(copy) != null, "unknown part does not stop the region")


func test_scale_sizes_furniture_only() -> void:
	var recs := [
		{"class": "bench", "pos": Vector3(0, 0, 0), "scale": 2.0},
		{"class": "bollard", "pos": Vector3(5, 0, 0), "scale": 1.5},
		{"class": "sign.priority.stop", "pos": Vector3(10, 0, 0), "scale": 3.0},
	]
	var layer := ObjectLayer.create(PlacedObjects.decode(PlacedObjects.encode(recs)), [], "t", null)
	add_to_tree(layer)
	assert_near(_instances(layer, "bench")[0][1].basis.get_scale().y, 2.0, 1e-4, "bench scaled")
	assert_near(_instances(layer, "bollard")[0][1].basis.get_scale().y, 1.5, 1e-4, "bollard scaled")
	assert_near(_instances(layer, "sign_plate")[0][1].basis.get_scale().x, 0.67, 1e-3, "sign keeps its standard size")


func test_signal_pole_on_a_stop_pole_keeps_collision() -> void:
	var recs := [
		{"class": "bus_stop.pole", "pos": Vector3(0, 0, 0)},
		{"class": "traffic_light.pedestrian", "pos": Vector3(0.01, 0, 0)},
	]
	var layer := ObjectLayer.create(PlacedObjects.decode(PlacedObjects.encode(recs)), [], "t", null)
	assert_eq(_instances(layer, "pole").size(), 1, "one shared pole")
	assert_eq(layer.shape_count(), 1, "it still collides (the stop pole is solid)")
	layer.free()
