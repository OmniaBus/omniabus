extends "res://tests/framework/test_case.gd"
## Background loading of a region (TileWorld._load_in_background, the start from the menu): it
## builds the same world as the synchronous load, reports monotonic progress up to 100 %, leaving
## midway is safe; terrain collision pieces; the loading screen (menu/loading_screen.gd).

const TILE_WORLD := preload("res://world/tile_world.gd")
const FIXTURES := ["mini-region", "mini-water", "structures-region", "rail-region"]


func before_each() -> void:
	game().start_place = {}
	# The main menu syncs the map data at start: an in-memory data layer keeps the real WorldSync
	# (network) out of these tests — a quick "no data" failure would push "Kartendaten fehlen".
	var world: WorldData = preload("res://tests/framework/fake_world_data.gd").new()
	world.add_tiles([Vector2i(8842, 5674)], "current")
	WorldData.override = world


func after_each() -> void:
	WorldData.override = null
	game().start_place = {}
	tree.paused = false


func _world(dir: String, background: bool) -> Node3D:
	set_env("OMNIABUS_TILE", dir)
	var root := Node3D.new()
	var bus := Node3D.new()
	bus.name = "Bus"
	root.add_child(bus)
	var world: Node3D = TILE_WORLD.new()
	world.name = "World"
	world.bus_path = NodePath("../Bus")
	world.async_load = background
	root.add_child(world)
	add_to_tree(root)
	return world


## Every node below `world`: path, class and what it shows or collides with, sorted (generated
## names like @MeshInstance3D@123 without their counter). Without the ground-mask renderer (a
## SubViewport with its own camera and meshes, real GPU only): it comes and goes as the masks of
## the tiles near the bus render, starting the frame after either load ends.
func _summary(world: Node) -> PackedStringArray:
	var out := PackedStringArray()
	var counter := RegEx.create_from_string("@\\d+$")
	for node in world.find_children("*", "", true, false):
		if node is SubViewport or node.get_viewport() != world.get_viewport():
			continue
		var path := counter.sub(str(world.get_path_to(node)), "@", true)
		var what := ""
		if node is MeshInstance3D and node.mesh:
			var m: Mesh = node.mesh
			what = "%d surfaces, aabb %s" % [m.get_surface_count(), m.get_aabb()]
			what += ", material %s" % (node.material_override.resource_path if node.material_override else "-")
		elif node is MultiMeshInstance3D and node.multimesh:
			what = "%d instances" % node.multimesh.instance_count
		elif node is CollisionShape3D and node.shape:
			what = "%s at %s" % [node.shape.get_class(), node.transform]
		elif node is Node3D:
			what = str(node.transform)
		out.append("%s [%s] %s" % [path, node.get_class(), what])
	out.sort()
	return out


func test_background_load_builds_the_same_world() -> void:
	for name: String in FIXTURES:
		var sync := _world(fixture_tile_dir(name), false)
		await tree.process_frame  # both summaries a frame after their load: same deferred work done
		var expected := _summary(sync)
		sync.get_parent().free()
		var world := _world(fixture_tile_dir(name), true)
		assert_true(world.loading, "%s: loading in the background" % name)
		assert_true(tree.paused, "%s: the tree waits while loading" % name)
		if world.loading:
			assert_eq(await world.load_finished, OK, name)
		await tree.process_frame  # not while load_finished is being emitted
		assert_false(tree.paused, "%s: running again" % name)
		var actual := _summary(world)
		assert_eq(actual.size(), expected.size(), "%s: node count" % name)
		for i in mini(actual.size(), expected.size()):
			if actual[i] != expected[i]:
				fail("%s: first difference:\n  sync       %s\n  background %s" % [name, expected[i], actual[i]])
				break
		world.get_parent().free()
		await tree.process_frame


func test_progress_rises_monotonically_to_one() -> void:
	var world := _world(fixture_tile_dir("structures-region"), true)
	var steps: Array = [[world.load_fraction, world.load_text]]  # reported in _ready
	world.load_progress.connect(func(f: float, text: String) -> void: steps.append([f, text]))
	assert_eq(await world.load_finished, OK)
	assert_true(steps.size() >= 4, "several steps reported (%d)" % steps.size())
	var last := -1.0
	for s: Array in steps:
		if s[0] < last:
			fail("progress went back from %s to %s (%s)" % [last, s[0], s[1]])
		last = s[0]
	assert_eq(steps[-1], [1.0, "Fertig"], "ends at 100 %")
	assert_eq(world.load_fraction, 1.0)
	var texts: Array = steps.map(func(s: Array) -> String: return s[1])
	assert_true(texts.any(func(t: String) -> bool: return t.begins_with("Lade Region")), "names the region")
	assert_true(texts.any(func(t: String) -> bool: return t.begins_with("Kachel 1/")), "counts the tiles")
	assert_true(texts.has("Kachel 1/2: Brücken und Tunnel") or texts.any(func(t: String) -> bool:
		return t.ends_with("Gelände")), "names the steps")


func test_layers_stay_paused_while_loading() -> void:
	var world := _world(fixture_tile_dir("structures-region"), true)
	await world.load_progress
	await world.load_progress
	assert_true(world.loading)
	assert_false(world.can_process(), "the world waits")
	if world.structures:
		assert_false(world.structures.can_process(), "the cover map is not redrawn mid-load")
	assert_true(world.find_child("LoadTicker", false, false).can_process(), "only the ticker runs")
	await world.load_finished
	await tree.process_frame
	assert_true(world.can_process(), "running after the load")


func test_a_tile_whose_worker_died_fails_the_load() -> void:
	expect_error("in base 'Nil'")  # the task dies on a script error: there is no region
	var world: Node3D = TILE_WORLD.new()
	world._start_prepare("18/1/1")
	WorkerThreadPool.wait_for_task_completion(world._task)
	world._task = -1
	var jobs: Array = world._finish_jobs(world._prepared)
	assert_eq(jobs.size(), 1)
	assert_eq((jobs[0][0] as Callable).call(), ERR_BUG, "reported as an error, not a hang")
	world.free()


func test_leaving_midway_is_safe() -> void:
	var world := _world(fixture_tile_dir("structures-region"), true)
	assert_true(world.loading)
	# Leave while a tile is being prepared: its nodes exist outside the tree (on the real renderer
	# also prepared tiles waiting for their turn, _pending_nodes). The prepared nodes are tracked
	# directly: the global orphan count also moves with other tests' deferred frees (that made
	# this test flaky in full runs).
	var outside: Array[WeakRef] = []
	for i in 500:
		if (world._task >= 0 and not world._tree_models.is_empty()) or not world.loading:
			break
		await tree.process_frame  # leaving happens between frames (change_scene, queue_free)
	assert_true(world._task >= 0, "a tile is being prepared")
	# Let the worker finish that tile without giving the loader a frame: its node then exists,
	# prepared but outside the tree (deterministic, no timing luck).
	var until := Time.get_ticks_msec() + 20000
	while world._task >= 0 and not WorkerThreadPool.is_task_completed(world._task) and Time.get_ticks_msec() < until:
		OS.delay_msec(1)
	for node: Node in world._pending_nodes + ([world._prepared.node] if world._prepared.get("node") else []):
		if is_instance_valid(node) and not node.is_inside_tree():
			outside.append(weakref(node))
	assert_true(outside.size() > 0, "a prepared tile waits outside the tree")
	assert_true(world.loading, "left during the load")
	world.get_parent().free()  # the scene is left (e.g. back to the menu)
	assert_false(tree.paused, "the pause of the load is undone")
	for i in 5:
		await tree.process_frame
	for ref in outside:
		var node: Node = ref.get_ref()
		assert_true(node == null or node.is_inside_tree(), "a prepared tile that never entered the tree is freed")


func test_leaving_while_textures_load_collects_them() -> void:
	var world := _world(fixture_tile_dir("structures-region"), true)
	for i in 10:  # the texture requests go out on the first loading frame
		if not world._texture_requests.is_empty():
			break
		await tree.process_frame
	world.get_parent().free()  # usually while they load; else they were collected already
	for path in TILE_WORLD.texture_paths(TILE_WORLD.TEXTURE_DIR):
		assert_eq(ResourceLoader.load_threaded_get_status(path), ResourceLoader.THREAD_LOAD_INVALID_RESOURCE,
			"collected: %s" % path)


func test_a_missing_region_ends_the_load_with_its_error() -> void:
	expect_error("could not load the map")
	expect_error("manifest")
	var world := _world("/nonexistent/omniabus-region", true)
	var err: Error = await world.load_finished
	await tree.process_frame
	assert_true(err != OK, "error reported")
	assert_eq(world.load_error, err)
	assert_false(world.loading)
	assert_true(tree.paused, "stays paused: there is no map to drive on")


func test_terrain_collision_pieces_cover_the_grid() -> void:
	var t := {"width": 600, "depth": 300, "spacing": 2.0, "min_x": -10.0, "min_z": 5.0}
	var map := PackedFloat32Array()
	for i in 600 * 300:
		map.append(float(i))
	var pieces: Array = TILE_WORLD.terrain_collision_pieces(t, map)
	assert_eq(pieces.size(), 3 * 2, "ceil(599 / 256) x ceil(299 / 256)")
	var covered := {}
	for p: Dictionary in pieces:
		assert_true(p.width <= 257 and p.depth <= 257 and p.width >= 2 and p.depth >= 2, "piece size")
		assert_eq(p.map.size(), p.width * p.depth)
		assert_eq(p.scale, Vector3(2, 1, 2))
		# Sample (0, 0) of the piece: its world position gives its place in the grid.
		var x0 := roundi((p.position.x - (p.width - 1) * 0.5 * 2.0 + 10.0) / 2.0)
		var z0 := roundi((p.position.z - (p.depth - 1) * 0.5 * 2.0 - 5.0) / 2.0)
		for r in p.depth:
			for c in p.width:
				if p.map[r * p.width + c] != map[(z0 + r) * 600 + x0 + c]:
					fail("piece at %d,%d: sample %d,%d" % [x0, z0, c, r])
					return
				covered[(z0 + r) * 600 + x0 + c] = true
	assert_eq(covered.size(), 600 * 300, "every sample in a piece")
	var small: Array = TILE_WORLD.terrain_collision_pieces({"width": 33, "depth": 33, "spacing": 4.0,
		"min_x": -64.0, "min_z": -64.0}, PackedFloat32Array(range(33 * 33)))
	assert_eq(small.size(), 1, "a small grid stays one shape")
	assert_eq(small[0].position, Vector3.ZERO)


func test_loading_screen_titles() -> void:
	assert_eq(LoadingScreen.titles({"name": "Rudolfstraße", "region": "Linz", "line": "38", "towards": "Jäger im Tal"}),
		["38", "Richtung Jäger im Tal", "Start: Rudolfstraße · Linz"])
	assert_eq(LoadingScreen.titles({"name": "Hauptplatz", "region": "Linz"}), ["", "Hauptplatz", "Linz"])
	# A line start from the menus: the badge shows the line number, not the catalogue id.
	assert_eq(LoadingScreen.titles({"kind": "line", "line": "r1148642", "ref": "38", "variant": 32260,
		"name": "Rudolfstraße", "region": "Linz", "towards": "Jäger im Tal"})[0], "38")
	assert_eq(LoadingScreen.titles({"name": "Teststrecke", "detail": "Physik- und Funktionstests", "test_track": true}),
		["", "Teststrecke", "Physik- und Funktionstests"])
	assert_eq(LoadingScreen.image_for({"tile_dir": "/nowhere/linz38"}), null, "no picture yet: placeholder")


func test_loading_screen_progress_and_error() -> void:
	var screen := LoadingScreen.new()
	screen.setup({"name": "Rudolfstraße", "region": "Linz", "line": "38", "towards": "Jäger im Tal"})
	add_to_tree(screen)
	assert_true(screen.find_child("Placeholder", true, false) != null, "placeholder image")
	var line := screen.find_child("Line", true, false) as Label
	assert_eq(line.text, "38")
	# The shared menu theme, no colours or font sizes of its own (docs/ui/menu-guidelines.md).
	assert_eq(line.theme_type_variation, &"LineBadgeLabel")
	assert_eq((screen.find_child("Title", true, false) as Label).theme_type_variation, &"LoadingTitle")
	assert_eq((screen.find_child("Subtitle", true, false) as Label).theme_type_variation, &"MutedLabel")
	for c: Control in screen.find_children("*", "Control", true, false):
		for kind in ["font_color", "font_size"]:
			assert_false(c.has_theme_color_override(kind) or c.has_theme_font_size_override(kind),
				"%s overrides %s" % [c.name, kind])
	var theme: Theme = UiStyle.theme()
	for v in ["LineBadge", "LineBadgeLabel", "LoadingTitle"]:
		assert_true(theme.get_type_variation_base(v) != &"", "theme has %s" % v)
	screen.set_progress(0.3, "Lade Szene …")
	screen.set_progress(0.2, "Bus wird vorbereitet …")
	assert_eq(screen.fraction, 0.3, "never goes back")
	assert_eq(screen.text, "Bus wird vorbereitet …")
	screen.set_world_progress(0.5, "Kachel 3/24: Gebäude und Straßen")
	assert_near(screen.fraction, LoadingScreen.SCENE_SHARE + (LoadingScreen.WORLD_TO - LoadingScreen.SCENE_SHARE) * 0.5, 1e-6)
	var back := screen.find_children("*", "Button", true, false)[0] as Button
	assert_false(back.visible)
	var asked := []
	screen.back_requested.connect(func() -> void: asked.append(true))
	screen.show_error("Die Karte konnte nicht geladen werden.")
	assert_true(back.visible, "a way back after an error")
	assert_eq(back.theme_type_variation, &"PrimaryButton", "the screen's one action")
	assert_eq((screen.find_child("Step", true, false) as Label).theme_type_variation, &"WarnLabel")
	back.pressed.emit()
	assert_eq(asked.size(), 1)


func test_a_failed_load_is_shown_again_in_the_menu() -> void:
	var screen := LoadingScreen.new()
	screen.setup({"name": "Rudolfstraße", "region": "Linz"})
	add_to_tree(screen)
	screen.show_error("Die Karte konnte nicht geladen werden (File not found).")
	game().remember_load_failure(screen)  # what "Zurück zum Hauptmenü" does before to_menu()
	var menu: Control = load("res://menu/main_menu.tscn").instantiate()
	add_to_tree(menu)
	await tree.process_frame
	var status: Label = menu.home.status_label
	assert_eq(status.text, "Die Karte konnte nicht geladen werden (File not found).", "in the home screen's status line")
	assert_eq(status.get_theme_color("font_color"), UiStyle.TONES.error, "in the error tone")
	assert_eq(game().take_menu_notice(), {}, "shown once")
