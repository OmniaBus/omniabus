extends "res://tests/framework/test_case.gd"
## The collision queue and the safety net of streaming (tile_world.gd), on the synthetic fixture
## tile (no CDN fixture needed): pieces nearest to the bus first, ground/roads/decks near the bus
## at once whatever the budget, ground updates at any frame rate, and a bus without collision
## below it is held, released over ground, and put back where there is none to come.

const TILE_WORLD := preload("res://world/tile_world.gd")


func before_each() -> void:
	game().start_place = {}
	set_env("OMNIABUS_TILE", fixture_tile_dir())


func after_each() -> void:
	game().start_place = {}


func _world(rigid := false) -> Node3D:
	var root := Node3D.new()
	var bus: Node3D = RigidBody3D.new() if rigid else Node3D.new()
	bus.name = "Bus"
	if rigid:
		var col := CollisionShape3D.new()
		col.shape = BoxShape3D.new()
		bus.add_child(col)
	root.add_child(bus)
	var world: Node3D = TILE_WORLD.new()
	world.name = "World"
	world.bus_path = NodePath("../Bus")
	root.add_child(world)
	add_to_tree(root)
	return world


func _tile(world: Node3D) -> Node3D:
	return world.find_children("Tile_*", "Node3D", false, false)[0]


## One square triangle piece of 10 m around x/z `at` (scene frame = tile frame here).
func _job(world: Node3D, body: Node, at: Vector2, name: String, kind: int) -> Array:
	var f := PackedVector3Array([Vector3(at.x - 5, 0, at.y - 5), Vector3(at.x + 5, 0, at.y - 5), Vector3(at.x, 0, at.y + 5)])
	return [f, body, _tile(world), Transform3D.IDENTITY, Rect2(at.x - 5, at.y - 5, 10, 10), name, kind]


func test_pieces_nearest_first_and_urgent_ones_whatever_the_budget() -> void:
	var world := _world()
	var bus := world.get_node("../Bus") as Node3D
	bus.global_position = world.to_global(Vector3.ZERO)
	var body := StaticBody3D.new()
	_tile(world).add_child(body)
	world._collision_jobs.clear()
	world._ground_col_jobs.clear()
	world._collision_jobs.append(_job(world, body, Vector2(300, 0), "far_road", TILE_WORLD.COL_ROAD))
	world._collision_jobs.append(_job(world, body, Vector2(30, 0), "near_building", TILE_WORLD.COL_BUILDING))
	world._collision_jobs.append(_job(world, body, Vector2(0, 50), "near_deck", TILE_WORLD.COL_STRUCTURE))
	world._collision_jobs.append(_job(world, body, Vector2(120, 0), "mid_road", TILE_WORLD.COL_ROAD))
	world._build_collision_budget(0)
	assert_eq(body.get_children().map(func(n: Node) -> String: return n.name), ["near_deck"],
		"no budget: only the deck within reach (a building is never urgent)")
	assert_true((body.get_child(0) as CollisionShape3D).shape.backface_collision, "decks collide from both sides")
	world._build_collision_budget(1000000)
	assert_eq(body.get_children().map(func(n: Node) -> String: return n.name),
		["near_deck", "near_building", "mid_road", "far_road"], "then nearest first")


func test_ground_chunk_under_the_bus_is_urgent_by_its_extent() -> void:
	# The chunk centre is 150 m away, but a 256 m chunk reaches under the bus.
	var world := _world()
	var bus := world.get_node("../Bus") as Node3D
	bus.global_position = world.to_global(Vector3.ZERO)
	var tile := _tile(world)
	var key := Vector2i(0, 0)
	var g := {"node": tile, "centres": {key: Vector2(150, 0)}, "chunk": 256.0, "gen": {}, "col": {}}
	var far := {"node": tile, "centres": {key: Vector2(900, 0)}, "chunk": 256.0, "gen": {}, "col": {}}
	world._ground_col_jobs.clear()
	world._collision_jobs.clear()
	var faces := PackedVector3Array([Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(0, 0, 1)])
	world._ground_col_jobs.append([far, key, 0, {"name": "groundcol_far", "position": Vector3.ZERO, "faces": faces}])
	world._ground_col_jobs.append([g, key, 0, {"name": "groundcol_under", "position": Vector3.ZERO, "faces": faces}])
	world._build_collision_budget(0)
	assert_eq(world._ground_col_jobs.size(), 1, "the chunk under the bus is built at once")
	assert_true(g.col.has(key), "with its collision")
	assert_false(far.col.has(key), "the far one waits for the budget")


func test_ground_updates_at_any_frame_rate() -> void:
	# 120 Hz physics at 24 fps = 5 steps per frame: the first step of every frame has the same
	# tick % 5; the update must still come every few frames.
	var world := _world()
	world.set_physics_process(false)
	var before: int = world.ground_updates
	for frame in 10:
		for step in 5:
			world._physics_process(1.0 / 120.0)
		await tree.process_frame
	assert_true(world.ground_updates - before >= 9, "an update per 5 steps (%d)" % (world.ground_updates - before))


func test_bus_without_ground_is_held_released_and_put_back() -> void:
	var world := _world(true)
	world.ground_guard = true
	var bus := world.get_node("../Bus") as RigidBody3D
	var on_ground := world.to_global(Vector3(10, 40, 10))
	bus.global_position = on_ground
	for i in 3:
		await tree.physics_frame
	assert_false(bus.freeze, "ground below: drives")
	# Off the map, moving: held at once with its velocity kept.
	bus.global_position = world.to_global(Vector3(50000, 40, 0))
	bus.linear_velocity = Vector3(8, 0, 0)
	await tree.physics_frame
	await tree.physics_frame
	assert_true(world.ground_hold_s > 0.0 and bus.freeze, "held")
	assert_true(world.stream_status().holding, "reported")
	# Nothing will come there (a tile that cannot be had, TileWorld.missing): after HOLD_BACK_S
	# back to the last place with ground.
	var here: Vector2i = world.scene_tile(world.to_local(bus.global_position))
	if here != Vector2i(-1, -1):
		world.missing = [NeededSet.id(here)]
	world.ground_hold_s = TILE_WORLD.HOLD_BACK_S + 0.1
	await tree.physics_frame
	await tree.physics_frame
	assert_false(bus.freeze, "released")
	assert_eq(world.ground_hold_s, 0.0)
	assert_true(world.no_data_back and world.stream_status().no_data, "the HUD says there is no map data here")
	# What the put-back stored keeps the text: the bus stands where it was put, the tile is still missing.
	assert_eq(world._no_data_from, NeededSet.id(here) if here != Vector2i(-1, -1) else "", "the tile it was held over")
	world._check_no_data(world.to_local(bus.global_position))
	assert_true(world.no_data_back, "kept right after the put-back")
	assert_true(bus.global_position.distance_to(on_ground) < 2.0, "back on the ground it came from: %s" % bus.global_position)
	assert_true(bus.linear_velocity.length() < 1.0, "standing")


func test_put_back_goes_back_along_the_trail_upright() -> void:
	# Poses every 2 m heading east (-z forward turned to +x), the last one at the edge: the bus goes
	# back 15 m, so its front axle (3.3 m ahead) is on ground too, and stands upright.
	var trail: Array[Transform3D] = []
	var east := Basis(Vector3.UP, -PI / 2.0)
	for i in 20:
		trail.append(Transform3D(east.rotated(Vector3.FORWARD, 0.3 if i == 19 else 0.0), Vector3(i * 2.0, 5, 0)))
	var xf := TILE_WORLD.put_back_pose(trail, 15.0)
	assert_near(xf.origin.x, 22.0, 0.01, "the first pose at least 15 m behind the edge at 38 m")
	assert_near(xf.origin.y, 5.3, 0.01, "lifted 0.3 m")
	assert_vec_near(xf.basis.y, Vector3.UP, 1e-5, "upright")
	assert_vec_near(-xf.basis.z, Vector3.RIGHT, 1e-5, "same heading")
	var short: Array[Transform3D] = [Transform3D(east, Vector3(0, 0, 0)), Transform3D(east, Vector3(4, 0, 0))]
	assert_near(TILE_WORLD.put_back_pose(short, 15.0).origin.x, 0.0, 0.01, "a short trail: its oldest pose")


func test_no_data_text_ends_with_its_reason() -> void:
	var world := _world()
	var reset := func() -> void:
		world.no_data_back = true
		world._no_data_from = "14/1/1"
		world._no_data_at = Vector3.ZERO
		world.missing = ["14/1/1"]
	reset.call()
	world._check_no_data(Vector3(40, 0, 0))
	assert_true(world.no_data_back, "still missing, still near: stays")
	world.missing = []
	world._check_no_data(Vector3(40, 0, 0))
	assert_false(world.no_data_back, "the tile can be had after all")
	reset.call()
	world._check_no_data(Vector3(0, 0, TILE_WORLD.NO_DATA_CLEAR_M + 1.0))
	assert_false(world.no_data_back, "the driver turned away")


func test_a_tile_that_failed_to_join_counts_as_missing() -> void:
	# Installed but unusable (a damaged part): not "local" for the early warning, so the guard's
	# put-back applies there too.
	var installed := GDScript.new()
	installed.source_code = "extends RefCounted\nfunc is_local(_id: String) -> bool:\n\treturn true\n"
	installed.reload()
	var store: RefCounted = installed.new()
	assert_true(TILE_WORLD.usable_local("14/1/1", store, {}), "installed and joined")
	assert_false(TILE_WORLD.usable_local("14/1/1", store, {"14/1/1": true}), "installed but failed to join")
	var world := _world()
	world.store_start = {"kind": "tile"}  # what a streaming tile start has (_update_missing reads it)
	# A load-set tile that failed to join is in `missing` whatever its store status.
	world._needed = {"load": ["14/1/1"], "prefetch": [], "corridor_rest": []}
	world._failed_joins["14/1/1"] = true
	world._update_missing()
	assert_true("14/1/1" in world.missing, "listed as missing")
	world._on_tile_ready("14/1/1")
	assert_false(world._failed_joins.has("14/1/1"), "a new version may join again")
	world._failed_joins["14/1/1"] = true
	world._tile_joined("14/1/1")
	assert_false(world._failed_joins.has("14/1/1"), "joined after all")


func test_a_new_version_promoted_by_an_unload_is_tried_at_once() -> void:
	# A load-set tile failed to join; its new version waits in pending/. Unloading another tile
	# promotes it: the failure must be forgotten and the tile queued to join (the ids of
	# promote_pending were dropped there, so it stayed "missing" until the next tile change).
	set_env("OMNIABUS_TILE", fixture_tile_dir("mini-region"))
	var world := _world()
	world.store_start = {"kind": "tile"}
	var id := "14/1/1"
	world._needed = {"load": [id], "prefetch": [], "corridor_rest": []}
	world._failed_joins[id] = true
	var store: TileStore = tree.root.get_node("WorldSync").store()
	var pending := ProjectSettings.globalize_path(store.tile_dir("pending", id))
	var live := ProjectSettings.globalize_path(store.tile_dir("tiles", id))
	DirAccess.make_dir_recursive_absolute(pending)
	store._pending[id] = {"v": 2, "bytes": 0, "entry": {"v": 2, "fmt": "0.9", "min_game": "0.1.0", "parts": {}}}
	assert_true(world._scene_tiles.size() > 0, "a loaded tile to unload")
	world._bus_tile = Vector2i(100, 100)  # far from every loaded tile
	world._focus_tile = world._bus_tile
	world._unload_far()
	assert_false(world._failed_joins.has(id), "the failure of the old version is forgotten")
	assert_true(id in world._build_queue, "queued to join")
	store._installed.erase(id)
	store._pending.erase(id)
	store.set_scene_set([])
	PackageArchive.remove_tree(pending)
	PackageArchive.remove_tree(live)
