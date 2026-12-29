extends "res://tests/framework/test_case.gd"
## Tile streaming of a store start (ADR 0019 §4.5, §4.6): moving the bus builds the new load set
## in the background without pausing, frees tiles outside both 5×5 rings, re-stitches the route
## (open at a tile not loaded yet), and warns early about corridor tiles that cannot be had. Uses
## the importer's mini-CDN fixture (OMNIABUS_CDN_FIXTURE) and skips without it.

const TILE_WORLD := preload("res://world/tile_world.gd")
const HUD := preload("res://ui/hud.gd")
const ROOT := "user://streaming-test/1"

var dir := ""
var info := {}


func before_each() -> void:
	game().start_place = {}
	dir = OS.get_environment("OMNIABUS_CDN_FIXTURE")
	if not dir.is_empty() and FileAccess.file_exists(dir.path_join("fixture.json")):
		info = JSON.parse_string(FileAccess.get_file_as_string(dir.path_join("fixture.json")))
	set_env("OMNIABUS_TILE", "")
	set_env("OMNIABUS_START", "")
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://streaming-test"))


func after_each() -> void:
	game().start_place = {}
	tree.paused = false
	_sync().configure(WorldSource.configured())
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://streaming-test"))


func _sync() -> Node:
	return tree.root.get_node("WorldSync")


func _start(tree_name: String, bus: Node3D = null) -> Node3D:
	_sync().configure({"url": "file://%s/" % dir.path_join(tree_name), "dev": true, "root": ROOT, "note": ""})
	_sync().set_backoff(0.01)
	game().start_place = {"kind": "line", "line": info.line.id, "variant": int(info.line.variants[0])}
	var root := Node3D.new()
	if bus == null:
		bus = Node3D.new()
	bus.name = "Bus"
	root.add_child(bus)
	var world: Node3D = TILE_WORLD.new()
	world.name = "World"
	world.bus_path = NodePath("../Bus")
	root.add_child(world)
	add_to_tree(root)
	return world


func test_moving_the_bus_streams_tiles_and_extends_the_route() -> void:
	if info.is_empty():
		print("  (OMNIABUS_CDN_FIXTURE not set: skipped)")
		return
	var world := _start("g2")
	assert_eq(await world.load_finished, OK, world.load_error_text)
	await tree.process_frame
	assert_true(world.streaming)
	var start := NeededSet.tile(world.anchor)
	assert_eq(world.tile.routes[0].end, "open", "the route leaves the 3x3")
	var far_west := NeededSet.id(start + Vector2i(-1, 0))
	assert_true(far_west in world.scene_set())
	var changes := [0]
	world.route_changed.connect(func(): changes[0] += 1)
	var first_point: Array = world.tile.routes[0].points[0]
	var stop_count: int = world.tile.routes[0].stops.size()
	var start_stop: String = world.tile.stops[world.tile.routes[0].stops[0]].name
	# Teleport three tiles east: the 3x3 there joins, the start column leaves the 5x5 ring.
	var bus := world.get_node("../Bus") as Node3D
	var east := NeededSet.tile_size_m(start.y) * 3.0
	bus.global_position = Vector3(east, bus.global_position.y, bus.global_position.z)
	var target := NeededSet.id(start + Vector2i(3, 0))
	var early := 0
	var frames := 0
	while frames < 1500 and (not target in world.scene_set() or world.anchor in world.scene_set()
			or far_west in world.scene_set()):
		assert_false(tree.paused, "streaming never pauses")
		# joined_tiles() promises (Service): the stops of these tiles are in the view already.
		var listed := {}
		for s: Dictionary in world.tile.stops:
			listed[int(s.osm_id)] = true
		for id: String in world.joined_tiles():
			for s: Dictionary in world.region.meta(id).get("stops", []):
				early += 0 if listed.has(int(s.osm_id)) else 1
		await tree.process_frame
		frames += 1
	assert_true(target in world.scene_set(), "the tile ahead joined (%d frames)" % frames)
	assert_eq(early, 0, "no tile counts as joined before its stops are there")
	assert_false(far_west in world.scene_set(), "the tile behind left")
	assert_false(world.anchor in world.scene_set(), "the start tile left too")
	assert_false(world.region.tile_ids().has(far_west))
	assert_true(changes[0] > 0, "route_changed emitted")
	var route: Dictionary = world.tile.routes[0]
	assert_eq(route.end, "end", "the route reaches its end now")
	assert_eq(route.points[0], first_point, "the route keeps its start after the start tile left")
	assert_true(route.stops.size() >= stop_count, "stops of tiles that left stay on the route")
	assert_eq(world.tile.stops[route.stops[0]].name, start_stop)
	assert_true(world.get_node_or_null("Tile_" + far_west.replace("/", "_")) == null, "its nodes are freed")
	# Nothing of the unloaded tiles stays registered.
	for gone: String in [far_west, world.anchor]:
		assert_false(world._tile_lamps.has(gone), "lamps of %s dropped" % gone)
		assert_true(world._street_lights.get_node_or_null("Lamps_" + gone.replace("/", "_")) == null,
			"street lights of %s freed" % gone)
		for key: String in world.signals.controllers:
			assert_false(key.begins_with(gone + ":"), "signal controllers of %s dropped" % gone)
		assert_false(world._tile_object_stops.has(gone))
	for job: Array in world._collision_tiles + world._collision_jobs:
		assert_true(is_instance_valid(job[2]), "no collision job of a freed tile")
	for job: Array in world._mask_tiles:
		assert_true(is_instance_valid(job[0]), "no ground mask of a freed tile")
	# g2 has no tiles at start + 4: they are in the load set now and warned about, nothing else.
	for id: String in world.missing:
		assert_eq(NeededSet.tile(id).x, start.x + 4, "only the unbuilt column is missing: %s" % id)
	var st: Dictionary = world.stream_status()
	assert_eq(st.missing, world.missing.size())
	assert_eq(_sync().store().status(target), TileStore.Status.CURRENT)


func test_geo_lonlat_of_inverts_the_frame_transform() -> void:
	var a := {"lon": 14.2858, "lat": 48.3069}
	var b := {"lon": 14.55, "lat": 48.12}  # ~25 km away
	var p := Geo.frame_transform(b, a) * Vector3.ZERO
	var ll := Geo.lonlat_of(a, p)
	# Transform3D is single precision: ~0.1 m at 25 km; the old spherical shortcut was ~150 m off.
	assert_near(ll.x, b.lon, 2e-6)
	assert_near(ll.y, b.lat, 2e-6)


func test_early_warning_for_a_corridor_tile_this_game_cannot_load() -> void:
	if info.is_empty():
		return
	var world := _start("g3")  # 14/8842/5674 needs game 99.0.0 there
	assert_eq(await world.load_finished, OK, world.load_error_text)
	await tree.process_frame
	assert_true(info.tiles.too_new in world.missing, "warned at once: %s" % [world.missing])
	var texts := HUD.map_texts(world.stream_status())
	assert_true(texts[1].begins_with("Kartendaten voraus fehlen"), texts[1])
	assert_eq(world.tile.routes[0].end, "open", "guidance stops at the gap")


func test_map_texts() -> void:
	assert_eq(HUD.map_texts({}), ["", ""] as Array[String])
	var t := HUD.map_texts({"downloading": true, "tiles": 3, "bytes": 2e6, "total_bytes": 14e6, "missing": 1,
		"missing_m": 2400.0})
	assert_eq(t[0], "Karte ↓ 3 Kacheln · 11,4 MB")
	assert_eq(HUD.map_texts({"downloading": true, "tiles": 1, "bytes": 1000, "total_bytes": 400000})[0],
		"Karte ↓ 1 Kachel · 390 KB", "less than a megabyte is not \"0 MB\"")
	assert_eq(t[1], "Kartendaten voraus fehlen (~2 km)")
	assert_eq(HUD.map_texts({"missing": 2, "missing_m": 440.0})[1], "Kartendaten voraus fehlen (~400 m)")
	assert_eq(HUD.map_texts({"missing": 1, "missing_m": 970.0})[1], "Kartendaten voraus fehlen (~1 km)")
	assert_eq(HUD.map_texts({"missing": 1, "missing_m": 30.0})[1], "Kartendaten voraus fehlen", "adjacent: no distance")
	assert_eq(HUD.map_texts({"inconsistent": true})[1], "Routendaten voraus inkonsistent")
	assert_eq(HUD.map_texts({"holding": true, "missing": 1, "missing_m": 0.0})[1], "Gelände wird geladen – der Bus wartet",
		"a held bus says why it waits")
	assert_eq(HUD.map_texts({"no_data": true, "missing": 1, "missing_m": 0.0})[1], "Hier gibt es keine Kartendaten – bitte umkehren",
		"put back at the edge of the map data")


func test_bus_is_held_where_its_ground_is_missing() -> void:
	# A tile (or the collision below the bus) can be late: the bus must never fall through the
	# world. Over the unbuilt column of g2 it is held in place, over ground it drives on.
	if info.is_empty():
		print("  (OMNIABUS_CDN_FIXTURE not set: skipped)")
		return
	var bus := RigidBody3D.new()
	var col := CollisionShape3D.new()
	col.shape = BoxShape3D.new()
	bus.add_child(col)
	var world := _start("g2", bus)
	assert_eq(await world.load_finished, OK, world.load_error_text)
	await tree.process_frame
	var start := NeededSet.tile(world.anchor)
	var size := NeededSet.tile_size_m(start.y)
	# Four tiles east (nothing built there), moving east: held at once, velocity kept.
	bus.global_position = Vector3(size * 4.0, 50.0, 0.0)
	bus.linear_velocity = Vector3(10.0, 0.0, 0.0)
	for i in 20:  # well within STREAM_INTERVAL: the start tile is not unloaded meanwhile
		await tree.physics_frame
	assert_true(world.ground_hold_s > 0.0, "held")
	assert_true(bus.freeze, "frozen in place")
	assert_near(bus.global_position.y, 50.0, 0.01, "did not fall")
	assert_true(world.stream_status().holding)
	# Back above the start tile's ground: released with its velocity.
	bus.global_position = Vector3(0.0, 400.0, 0.0)
	for i in 10:
		await tree.physics_frame
	assert_false(bus.freeze, "released over ground")
	assert_eq(world.ground_hold_s, 0.0)
	assert_true(bus.linear_velocity.x > 5.0, "keeps the speed it had")
	assert_false(world.stream_status().holding)


func test_failed_join_and_unload_retry() -> void:
	if info.is_empty():
		return
	var world := _start("g2")
	assert_eq(await world.load_finished, OK, world.load_error_text)
	await tree.process_frame
	var start := NeededSet.tile(world.anchor)
	var store: TileStore = _sync().store()
	var target := NeededSet.id(start + Vector2i(2, 0))
	# Wait for the prefetch to install the tile two to the east, then damage one of its parts.
	for i in 600:
		if store.is_local(target):
			break
		await tree.process_frame
	assert_true(store.is_local(target), "prefetched")
	var part: String = store.paths(target).parts["terrain.bin"]
	var f := FileAccess.open(part, FileAccess.READ_WRITE)
	f.seek(8)
	f.store_8(0x5A)
	f.close()
	expect_error("sha256 mismatch")
	expect_error("streaming: tile")
	expect_error("terrain")
	expect_error("Compressed buffer size")  # the damaged part reads as empty
	# Unload retry: a busy build defers it, the timer comes back once idle.
	world._building = "busy"
	var bus := world.get_node("../Bus") as Node3D
	bus.global_position = Vector3(NeededSet.tile_size_m(start.y) * 2.0, bus.global_position.y, bus.global_position.z)
	world._stream_check(0.5)
	var far_west := NeededSet.id(start + Vector2i(-1, 0))
	assert_true(far_west in world.scene_set(), "not unloaded while a tile is being built")
	assert_true(world._unload_pending, "retry pending")
	world._building = ""
	for i in 900:
		if not far_west in world.scene_set() and not world._unload_pending and world._building.is_empty() \
				and world._build_queue.is_empty():
			break
		await tree.process_frame
	assert_false(far_west in world.scene_set(), "unloaded once idle")
	assert_false(world._unload_pending)
	# The damaged tile failed to join and left nothing behind.
	assert_false(target in world.scene_set(), "a tile whose part is damaged does not join")
	assert_false(world.region.tile_ids().has(target))
	assert_true(target in world.missing, "the damaged tile is warned about (and the guard's put-back applies)")
	assert_true(world.get_node_or_null("Tile_" + target.replace("/", "_")) == null)


func test_the_tile_being_built_has_not_joined() -> void:
	var world: Node3D = preload("res://world/tile_world.gd").new()
	world._scene_tiles = {"14/1/1": null, "14/1/2": null}
	world._building = "14/1/2"
	assert_eq(world.joined_tiles(), ["14/1/1"])
	world._building = ""
	world._view_waiting["14/1/2"] = true
	assert_eq(world.joined_tiles(), ["14/1/1"], "nor has one whose stops and route the view worker still computes")
	world._view_waiting.clear()
	assert_eq(world.joined_tiles(), ["14/1/1", "14/1/2"])
	world.free()
