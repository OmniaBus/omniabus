extends "res://tests/framework/test_case.gd"
## Starting from the tile store (ADR 0019 §6, StoreStart + TileWorld): OMNIABUS_START parsing; a
## line start downloads the load set and puts the bus at the variant's first stop on its stitched
## route; a free tile start; failures reach the loading screen as text. The scene tests use the
## importer's mini-CDN fixture (OMNIABUS_CDN_FIXTURE) and skip without it.

const TILE_WORLD := preload("res://world/tile_world.gd")
const ROOT := "user://store-start-test/1"

var dir := ""
var info := {}


func before_each() -> void:
	game().start_place = {}
	dir = OS.get_environment("OMNIABUS_CDN_FIXTURE")
	if not dir.is_empty() and FileAccess.file_exists(dir.path_join("fixture.json")):
		info = JSON.parse_string(FileAccess.get_file_as_string(dir.path_join("fixture.json")))
	set_env("OMNIABUS_TILE", "")
	set_env("OMNIABUS_START", "")
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://store-start-test"))


func after_each() -> void:
	game().start_place = {}
	tree.paused = false
	_sync().configure(WorldSource.configured())
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://store-start-test"))


func _sync() -> Node:
	return tree.root.get_node("WorldSync")


func _use(tree_name: String) -> void:
	_sync().configure({"url": "file://%s/" % dir.path_join(tree_name), "dev": true, "root": ROOT, "note": ""})
	_sync().set_backoff(0.01)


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


func test_parse_omniabus_start() -> void:
	assert_eq(StoreStart.parse("line:r1148642/1148636"), {"kind": "line", "line": "r1148642", "variant": 1148636})
	assert_eq(StoreStart.parse("tile:14/8842/5674"), {"kind": "tile", "tile": "14/8842/5674", "fly": true})
	assert_eq(StoreStart.parse(""), {})
	for bad in ["line:r1", "tile:18/1/1", "nonsense"]:
		expect_error("OMNIABUS_START")
		assert_eq(StoreStart.parse(bad), {}, bad)
	assert_true(StoreStart.is_store_place({"kind": "line"}))
	assert_false(StoreStart.is_store_place({"tile_dir": "/x"}))


func test_geometry_helpers() -> void:
	assert_eq(StoreStart.lonlat_tile(14.2858, 48.3069), Vector2i(8842, 5674), "Linz Hauptplatz")
	assert_near(StoreStart.bearing(14.0, 48.0, 14.1, 48.0), PI / 2.0, 0.01, "east")
	assert_near(StoreStart.bearing(14.0, 48.0, 14.0, 48.1), 0.0, 0.01, "north")


func test_front_door_at_the_first_stop() -> void:
	var route := {"points": [[0.0, 0.0, 0.0], [0.0, 1.0, -100.0], [100.0, 1.0, -100.0]], "lane_offsets": [2.0, 2.0, 2.0]}
	var pose := StoreStart.pose_at_stop(route, Vector3(3.0, 0.0, -50.0), -5.2, 6.0)
	assert_near(pose.heading, 0.0, 1e-3, "facing -z along the route")
	assert_vec_near(pose.position, Vector3(2.0, 0.85, -44.8), 0.02, "in the lane, origin 5.2 m behind the stop point")
	assert_near(pose.zone_end, 0.0, 1e-6)
	# The stop lies before the first route point: the rear stands at the route start.
	pose = StoreStart.pose_at_stop(route, Vector3(0.0, 0.0, 40.0), -5.2, 6.0)
	assert_near(pose.position.z, -6.0, 0.02)
	assert_near(pose.zone_end, 12.2, 0.02, "door at 11.2 m + 1 m")
	assert_near(pose.stop_m, 0.0, 1e-3)
	assert_true(is_nan(StoreStart.pose_at_stop(route, Vector3(0.0, 0.0, 400.0)).stop_m), "not near the route")


func test_start_on_a_street_the_line_uses_both_ways() -> void:
	for deg in range(0, 360, 9):
		var d := Vector3.FORWARD.rotated(Vector3.UP, deg_to_rad(deg))
		var pts := [d * 0.0, d * 1000.0].map(func(p: Vector3) -> Array: return [p.x, p.y, p.z])
		var route := {"points": pts + [[pts[1][0] + 1.0, 0.0, pts[1][2] + 1.0], pts[0]], "lane_offsets": [1.6, 1.6, 1.6, 1.6]}
		for beside: float in [-3.0, 0.0, 3.0]:
			var stop := d * 20.0 + d.cross(Vector3.UP) * beside
			var pose := StoreStart.pose_at_stop(route, stop, -5.2, 6.0)
			assert_true((Vector3.FORWARD.rotated(Vector3.UP, pose.heading)).dot(d) > 0.9, "%d deg, %.0f m beside: outbound" % [deg, beside])


func test_line_start_downloads_and_places_the_bus() -> void:
	if info.is_empty():
		print("  (OMNIABUS_CDN_FIXTURE not set: skipped)")
		return
	_use("g2")
	game().start_place = {"kind": "line", "line": info.line.id, "variant": int(info.line.variants[0])}
	var world := _world()
	assert_true(world.loading, "a store start always loads in the background")
	var err: Error = await world.load_finished
	await tree.process_frame
	assert_eq(err, OK, world.load_error_text)
	assert_true(world.region.from_store_)
	assert_eq(world.anchor, world.store_start.start_tile)
	for id: String in world.store_start.load:
		if _sync().index().has(id):
			assert_true(_sync().store().is_local(id), "load set installed: %s" % id)
	assert_eq(world.tile.routes.size(), 1)
	var route: Dictionary = world.tile.routes[0]
	assert_eq(route.osm_relation, int(info.line.variants[0]))
	var bus := world.get_node("../Bus") as Node3D
	var first: Array = world.tile.stops[route.stops[0]].position
	assert_true(Vector2(bus.global_position.x - first[0], bus.global_position.z - first[2]).length() < 80.0,
		"bus at the first stop")
	var service: PassengerService = world.get_node("Service")
	assert_eq(service.stop_count(), world.store_start.variant.stops.size())
	assert_near(service.stops.stop_m[0], service.track.project(bus.global_transform * Vector3(0, 0, -5.2)).m,
		service.stops.start_zone_end + 1.0, "the bus stands in the first stop's zone")
	assert_false(service.waiting_area(0).is_empty(), "the first stop has a waiting area")
	assert_true(world.attribution_text().contains("OpenStreetMap"), "attribution from the head: %s" % world.attribution_text())
	assert_false(_sync().store()._scene_set.is_empty(), "the loaded tiles are the scene set")
	# A variant whose relation has no pieces in the tiles is a start failure, not a free start.
	var v: Dictionary = world.store_start.variant.duplicate()
	v.relation = 999999
	world.store_start.variant = v
	world._route = {}
	assert_eq(world._open_region("", ""), ERR_INVALID_DATA)
	assert_true(world.load_error_text.contains("nicht zu finden"), world.load_error_text)
	# Leaving releases the scene and session sets (nothing of the old world stays protected).
	world.get_parent().free()
	assert_true(_sync().store()._scene_set.is_empty(), "scene set released on exit")
	assert_true(_sync().store()._session.is_empty(), "session tiles released on exit")


func test_tile_start_and_failures() -> void:
	if info.is_empty():
		return
	_use("g2")
	game().start_place = {"kind": "tile", "tile": info.tiles.changed, "fly": true}
	var world := _world()
	assert_eq(await world.load_finished, OK, world.load_error_text)
	await tree.process_frame
	assert_eq(world.anchor, info.tiles.changed)
	assert_eq(world.tile.routes, [], "a free start has no route")
	world.get_parent().free()
	await tree.process_frame
	# A line the catalogue does not have.
	expect_error("could not load the map")
	game().start_place = {"kind": "line", "line": "r1", "variant": 1}
	world = _world()
	assert_true(await world.load_finished != OK)
	assert_true(world.load_error_text.contains("nicht im Katalog"), world.load_error_text)
	await tree.process_frame  # not while load_finished is being emitted
	world.get_parent().free()
	tree.paused = false
	await tree.process_frame
	# Offline without any local data.
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://store-start-test"))
	_sync().configure({"url": "file:///nonexistent/", "dev": true, "root": ROOT, "note": ""})
	_sync().set_backoff(0.01)
	game().start_place = {"kind": "tile", "tile": info.tiles.changed}
	world = _world()
	assert_true(await world.load_finished != OK)
	assert_true(world.load_error_text.begins_with("Kartendaten konnten nicht geladen werden"), world.load_error_text)
	await tree.process_frame
