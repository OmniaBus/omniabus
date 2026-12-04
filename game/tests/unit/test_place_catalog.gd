extends "res://tests/framework/test_case.gd"
## PlaceCatalog: start places from local tiles (fixture tile tests/fixtures/tiles/mini) and search.

const USER_TILES := "user://tiles"
## Tile directories the tests create under user://tiles (only these are deleted afterwards).
const TEST_DIRS := ["good", "half.new", "empty", "bad", "edge", "copy", "linz.prev", "linz", "a", "b", "x.bak", "y.old", "other"]


func before_each() -> void:
	# PlaceCatalog also scans ~/OmniaBus/data/tiles: keep the developer's local tiles out.
	set_env("HOME", ProjectSettings.globalize_path("user://no_home"))
	PlaceCatalog._warned.clear()


func after_each() -> void:
	for dir: String in TEST_DIRS:
		_remove_tree(ProjectSettings.globalize_path(USER_TILES.path_join(dir)))


func _remove_tree(path: String) -> void:
	var d := DirAccess.open(path)
	if d == null:
		return
	for sub in d.get_directories():
		_remove_tree(path.path_join(sub))
	for f in d.get_files():
		d.remove(f)
	DirAccess.remove_absolute(path)


## A format 0.4 tile.json (format fields added unless `tile` has them).
func _write_tile(dir: String, tile: Dictionary) -> void:
	tile = tile.duplicate()
	tile.merge({"format": "omniabus-tile", "format_version": "0.4"})
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir))
	var f := FileAccess.open(dir.path_join("tile.json"), FileAccess.WRITE)
	f.store_string(JSON.stringify(tile))
	f.close()


func _fixture_places() -> Array:
	set_env("OMNIABUS_TILE", fixture_tile_dir())
	return PlaceCatalog.places().filter(func(p): return p.get("tile_dir", "") == fixture_tile_dir())


func _h(x: float, z: float) -> float:
	return 0.05 * x - 0.02 * z  # fixture terrain, see tests/fixtures/make_mini_tile.py


func test_env_tile_comes_first() -> void:
	set_env("OMNIABUS_TILE", fixture_tile_dir())
	assert_eq(PlaceCatalog.tile_dirs()[0], fixture_tile_dir())


func test_one_place_per_stop_and_direction() -> void:
	var places := _fixture_places()
	assert_eq(places.size(), 4, "2 routes x 2 stops")
	var labels := places.map(func(p): return "%s | %s" % [p.name, p.detail])
	assert_eq(labels, [
		"Testhausen Süd | Haltestelle, Richtung Testhausen Nord",
		"Testhausen Nord | Haltestelle, Richtung Testhausen Nord",
		"Testhausen Nord | Haltestelle, Richtung Testhausen Süd",
		"Testhausen Süd | Haltestelle, Richtung Testhausen Süd",
	])
	for p in places:
		assert_eq(p.region, "Testhausen", "region = tile name")
		assert_eq(p.line, "T1", "line from the route ref")
	assert_eq(places.map(func(p): return p.towards), ["Testhausen Nord", "Testhausen Nord",
		"Testhausen Süd", "Testhausen Süd"], "destination for the displays")


func test_place_stands_in_the_driving_lane_facing_along_the_route() -> void:
	var places := _fixture_places()
	# Northbound (-z): lane 1.5 m to the right = east (+x); heading 0 = facing -z (ADR 0007).
	var north: Dictionary = places[0]
	assert_vec_near(north.position, Vector3(1.5, _h(0.0, 32.0) + 0.4, 32.0), 1e-4, "northbound at Süd")
	assert_near(north.heading, 0.0, 1e-6, "northbound heading")
	# Southbound (+z): right = west; heading pi.
	var south: Dictionary = places[3]
	assert_vec_near(south.position, Vector3(-1.5, _h(0.0, 32.0) + 0.4, 32.0), 1e-4, "southbound at Süd")
	assert_near(absf(south.heading), PI, 1e-6, "southbound heading")


func test_test_track_is_always_last() -> void:
	set_env("OMNIABUS_TILE", fixture_tile_dir())
	var places := PlaceCatalog.places()
	assert_eq(places[-1].name, "Teststrecke")
	assert_eq(places[-1].get("test_track"), true)


func test_user_tiles_are_scanned_and_unfinished_or_broken_ones_skipped() -> void:
	set_env("OMNIABUS_TILE", "")
	var tile := {"name": "Edge", "stops": [], "routes": []}
	_write_tile(USER_TILES.path_join("good"), tile)
	_write_tile(USER_TILES.path_join("half.new"), tile)  # being downloaded / built
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(USER_TILES.path_join("empty")))
	var dirs := PlaceCatalog.tile_dirs()
	assert_true(dirs.has(USER_TILES.path_join("good")), "finished tile found")
	assert_false(dirs.has(USER_TILES.path_join("half.new")), ".new skipped")
	assert_false(dirs.has(USER_TILES.path_join("empty")), "dir without tile.json skipped")


func test_env_tile_inside_scanned_root_is_not_listed_twice() -> void:
	_write_tile(USER_TILES.path_join("good"), {"name": "Edge", "stops": [], "routes": []})
	set_env("OMNIABUS_TILE", USER_TILES.path_join("good"))
	assert_eq(Array(PlaceCatalog.tile_dirs()).count(USER_TILES.path_join("good")), 1)


func test_copies_of_one_tile_id_are_listed_once() -> void:
	set_env("OMNIABUS_TILE", "")
	var tile := {"id": "linz38", "name": "Linz", "stops": [], "routes": []}
	_write_tile(USER_TILES.path_join("a"), tile)
	_write_tile(USER_TILES.path_join("b"), tile)  # same id: a copy
	_write_tile(USER_TILES.path_join("copy"), {"id": "other", "name": "Other", "stops": [], "routes": []})
	expect_error("is a copy of")
	var dirs := PlaceCatalog.tile_dirs()
	assert_true(dirs.has(USER_TILES.path_join("a")), "first copy (sorted) kept")
	assert_false(dirs.has(USER_TILES.path_join("b")), "second copy dropped")
	assert_true(dirs.has(USER_TILES.path_join("copy")), "a different id stays")
	PlaceCatalog.tile_dirs()  # a second scan does not warn again (an unexpected error would fail the test)


func test_env_tile_wins_over_a_scanned_copy_of_the_same_id() -> void:
	var tile := {"id": "linz38", "name": "Linz", "stops": [], "routes": []}
	_write_tile(USER_TILES.path_join("a"), tile)
	_write_tile(USER_TILES.path_join("b"), tile)
	set_env("OMNIABUS_TILE", USER_TILES.path_join("b"))
	expect_error("is a copy of")
	var dirs := PlaceCatalog.tile_dirs()
	assert_eq(dirs[0], USER_TILES.path_join("b"))
	assert_false(dirs.has(USER_TILES.path_join("a")))


func test_tiles_without_id_are_not_deduplicated() -> void:
	set_env("OMNIABUS_TILE", "")
	var tile := {"name": "Edge", "stops": [], "routes": []}
	_write_tile(USER_TILES.path_join("a"), tile)
	_write_tile(USER_TILES.path_join("b"), tile)
	var dirs := PlaceCatalog.tile_dirs()
	assert_true(dirs.has(USER_TILES.path_join("a")) and dirs.has(USER_TILES.path_join("b")))


func test_non_string_tile_ids_are_ignored() -> void:
	set_env("OMNIABUS_TILE", "")
	_write_tile(USER_TILES.path_join("a"), {"id": null, "name": "A", "stops": [], "routes": []})
	_write_tile(USER_TILES.path_join("b"), {"id": [1], "name": "B", "stops": [], "routes": []})
	var dirs := PlaceCatalog.tile_dirs()
	assert_true(dirs.has(USER_TILES.path_join("a")) and dirs.has(USER_TILES.path_join("b")), "not treated as ids")


func test_backup_directories_are_skipped() -> void:
	set_env("OMNIABUS_TILE", "")
	var tile := {"id": "linz38", "name": "Linz", "stops": [], "routes": []}
	_write_tile(USER_TILES.path_join("linz"), tile)
	for backup in ["linz.prev", "x.bak", "y.old"]:
		_write_tile(USER_TILES.path_join(backup), {"id": "bak-" + backup, "name": "B", "stops": [], "routes": []})
	var dirs := PlaceCatalog.tile_dirs()
	assert_true(dirs.has(USER_TILES.path_join("linz")))
	for backup in ["linz.prev", "x.bak", "y.old"]:
		assert_false(dirs.has(USER_TILES.path_join(backup)), backup + " skipped")


func test_invalid_tile_json_is_skipped() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(USER_TILES.path_join("bad")))
	var f := FileAccess.open(USER_TILES.path_join("bad/tile.json"), FileAccess.WRITE)
	f.store_string("{ not json")
	f.close()
	set_env("OMNIABUS_TILE", USER_TILES.path_join("bad"))
	expect_error("Parse JSON failed")
	var places := PlaceCatalog.places()
	assert_eq(places.filter(func(p): return p.get("tile_dir", "") == USER_TILES.path_join("bad")).size(), 0)


func _terminal_tile() -> String:
	# The stop is at the last route point (a terminus).
	var dir := USER_TILES.path_join("edge")
	_write_tile(dir, {"name": "Edge", "stops": [{"name": "Ende", "position": [10.0, 0.0, 0.0]}],
		"routes": [{"name": "X: A => B", "points": [[0, 0, 0], [5, 0, 0], [10, 0, 0]],
			"stops": [0], "lane_offsets": [2.0, 2.0, 2.0]}]})
	return dir


func test_terminal_stop_looks_backwards_for_the_direction() -> void:
	var dir := _terminal_tile()
	set_env("OMNIABUS_TILE", dir)
	var places := PlaceCatalog.places().filter(func(p): return p.get("tile_dir", "") == dir)
	assert_eq(places.size(), 1)
	# Driving east (+x): right = +z (south); heading = atan2(-1, 0) = -pi/2.
	assert_near(places[0].heading, -PI / 2.0, 1e-6, "heading east")
	assert_eq(places[0].detail, "Haltestelle, Richtung B")
	assert_eq(places[0].line, "", "route without ref: no line")
	assert_eq(places[0].towards, "B", "destination for the displays")


func test_route_without_arrow_or_with_numeric_ref() -> void:
	var dir := USER_TILES.path_join("edge")
	_write_tile(dir, {"name": "Edge", "stops": [{"name": "Ende", "position": [10.0, 0.0, 0.0]}],
		"routes": [{"name": "Bus 38", "ref": 38, "points": [[0, 0, 0], [5, 0, 0], [10, 0, 0]],
			"stops": [0], "lane_offsets": [2.0, 2.0, 2.0]}]})
	set_env("OMNIABUS_TILE", dir)
	var places := PlaceCatalog.places().filter(func(p): return p.get("tile_dir", "") == dir)
	assert_eq(places.size(), 1)
	assert_eq(places[0].line, "38", "numeric ref becomes text")
	assert_eq(places[0].towards, "", "no \"=>\": no destination")


func test_terminal_stop_place_is_at_the_stop() -> void:
	var dir := _terminal_tile()
	set_env("OMNIABUS_TILE", dir)
	var places := PlaceCatalog.places().filter(func(p): return p.get("tile_dir", "") == dir)
	assert_eq(places.size(), 1, "one place")
	if places.is_empty():
		return
	assert_vec_near(places[0].position, Vector3(10.0, 0.4, 2.0), 1e-4, "position at the stop, in the lane")


func test_search() -> void:
	var places := _fixture_places()
	assert_eq(PlaceCatalog.search(places, "").size(), 4, "empty query: everything")
	assert_eq(PlaceCatalog.search(places, "   ").size(), 4, "blank query: everything")
	# Places: Süd -> Nord, Nord -> Nord, Nord -> Süd, Süd -> Süd.
	assert_eq(PlaceCatalog.search(places, "nord").size(), 3, "matches name and direction")
	assert_eq(PlaceCatalog.search(places, "  Testhausen NORD ").size(), 3, "trimmed, case-insensitive")
	assert_eq(PlaceCatalog.search(places, "richtung testhausen süd").size(), 2, "detail text")
	assert_eq(PlaceCatalog.search(places, "SÜD").size(), 3, "non-ASCII upper case")
	assert_eq(PlaceCatalog.search(places, "Linz-Mitte").size(), 0, "no match")


func test_region_places_stand_in_the_frame_of_their_stop_tile() -> void:
	var dir := fixture_tile_dir("mini-region")
	set_env("OMNIABUS_TILE", dir)
	var places := PlaceCatalog.places().filter(func(p): return p.get("tile_dir", "") == dir)
	assert_eq(places.map(func(p): return "%s | %s" % [p.name, p.tile]), [
		"Testhausen West | 18/141475/90765", "Testhausen Ost | 18/141476/90765",
		"Testhausen Ost | 18/141476/90765", "Testhausen West | 18/141475/90765",
	], "2 lines x 2 stops, each in its own tile")
	assert_eq(places.map(func(p): return [p.osm_relation, p.osm_stop]),
		[[3001, 1001], [3001, 1002], [3002, 1002], [3002, 1001]], "OSM ids of route and stop (line browser)")
	for p in places:
		assert_eq(p.region, "Testhausen")
		assert_true(absf(p.position.x) < 52.0 and absf(p.position.z) < 52.0, "%s inside its tile" % p.name)
	# Eastbound faces east (-pi/2), westbound west (+pi/2), up to the tiny frame rotation.
	assert_near(places[0].heading, -PI / 2.0, 1e-3, "eastbound")
	assert_near(places[2].heading, PI / 2.0, 1e-3, "westbound")
	# Same place, seen from the other tile's frame, lies on that frame's copy of the route.
	var r := WorldRegion.open(dir)
	var stop: Array = r.view(places[1].tile).stops[1].position
	# The stop stands on the westbound side: 1.5 m lane offset each way.
	assert_near(Vector2(places[1].position.x - stop[0], places[1].position.z - stop[2]).length(), 3.0, 0.05,
		"place next to its stop in the stop's tile frame")


func test_old_tile_of_a_route_in_a_new_region_is_not_listed_twice() -> void:
	# A 0.4 tile next to the 0.7 region that replaces it (the transition after an update): the
	# stops of a route both offer are listed once, from the region; anything else stays.
	_write_tile(USER_TILES.path_join("linz"), {"id": "old", "name": "Alt", "stops": [
			{"osm_id": 1001, "name": "Testhausen West", "position": [0.0, 0.0, 0.0]},
			{"osm_id": 1003, "name": "Nur alt", "position": [10.0, 0.0, 0.0]}],
		"routes": [{"osm_relation": 3001, "name": "Bus T1: A => B", "points": [[0, 0, 0], [5, 0, 0], [10, 0, 0]],
			"stops": [0, 1]},
			{"osm_relation": 4001, "ref": "9", "name": "Bus 9: A => B", "points": [[0, 0, 0], [10, 0, 0]], "stops": [0]}]})
	set_env("OMNIABUS_TILE", fixture_tile_dir("mini-region"))
	var all := PlaceCatalog.places()
	var old := all.filter(func(p): return p.get("tile_dir", "") == USER_TILES.path_join("linz"))
	assert_eq(old.map(func(p): return "%s | %s" % [p.name, p.detail]), [
		"Nur alt | Haltestelle, Richtung B", "Testhausen West | Haltestelle, Richtung B",
	], "only the stop the region lacks, and the other route")
	assert_eq(old[1].line, "9")
	var region := all.filter(func(p): return p.get("tile_dir", "") == fixture_tile_dir("mini-region"))
	assert_eq(region.size(), 4, "the region keeps all its places")
	assert_true(all.find(region[0]) < all.find(old[0]), "scan order kept (OMNIABUS_TILE first)")


func test_format_versions_compare_by_number_not_as_decimals() -> void:
	assert_true(PlaceCatalog.newer_format("0.10", "0.4"), "0.10 is newer than 0.4")
	assert_true(PlaceCatalog.newer_format("0.7", "0.4"))
	assert_false(PlaceCatalog.newer_format("0.4", "0.7"))
	assert_false(PlaceCatalog.newer_format("0.7", "0.7"), "equal is not newer")
	assert_true(PlaceCatalog.newer_format("1.0", "0.10"))


## Copies a fixture region into user://tiles/<name> with another manifest id.
func _copy_region(src: String, name: String, id: String) -> String:
	var dst := USER_TILES.path_join(name)
	var stack := [""]
	while not stack.is_empty():
		var rel: String = stack.pop_back()
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dst.path_join(rel)))
		for d in DirAccess.get_directories_at(src.path_join(rel)):
			stack.append(rel.path_join(d))
		for f in DirAccess.get_files_at(src.path_join(rel)):
			DirAccess.copy_absolute(src.path_join(rel).path_join(f), ProjectSettings.globalize_path(dst.path_join(rel).path_join(f)))
	var manifest: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(dst.path_join("manifest.json")))
	manifest.id = id
	var out := FileAccess.open(dst.path_join("manifest.json"), FileAccess.WRITE)
	out.store_string(JSON.stringify(manifest))
	out.close()
	return dst


func test_two_regions_of_one_format_sharing_a_line_list_it_once() -> void:
	# E.g. linz38 and a smaller linz38-mini: the menu offers each stop of a line once, from the
	# first region in scan order (OMNIABUS_TILE first); the other region's own lines stay.
	var dir := fixture_tile_dir("mini-region")
	var other := _copy_region(dir, "other", "other-region")
	set_env("OMNIABUS_TILE", dir)
	var all := PlaceCatalog.places()
	assert_eq(all.filter(func(p): return p.get("tile_dir", "") == dir).size(), 4, "first region: all places")
	assert_eq(all.filter(func(p): return p.get("tile_dir", "") == other).size(), 0, "same lines: not again")
