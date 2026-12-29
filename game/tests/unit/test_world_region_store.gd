extends "res://tests/framework/test_case.gd"
## WorldRegion.from_store (ADR 0019 §4.8): a region of installed store tiles, the variant's route
## stitched from the per-tile pieces by end-point matching, open while the next tile is not loaded.
## Uses the importer's mini-CDN fixture (OMNIABUS_CDN_FIXTURE, see test_cdn_fixture_sync.gd).

const WorldSyncScript := preload("res://world/cdn/world_sync.gd")
const ROOT := "user://region-store-test/1"

var dir := ""
var info := {}
var sync: Node
var country := {}
var line := {}


func before_each() -> void:
	dir = OS.get_environment("OMNIABUS_CDN_FIXTURE")
	if not dir.is_empty() and FileAccess.file_exists(dir.path_join("fixture.json")):
		info = JSON.parse_string(FileAccess.get_file_as_string(dir.path_join("fixture.json")))
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://region-store-test"))
	if info.is_empty():
		return
	sync = add_to_tree(WorldSyncScript.new())
	sync.configure({"url": "file://%s/" % dir.path_join("g2"), "dev": true, "root": ROOT, "note": ""})
	await sync.sync()
	var d: TileDownloader = sync.downloader()
	d.want(info.tiles.ring, TileDownloader.PRIO_LOAD)
	await tree.process_frame
	while d.busy():
		await tree.process_frame
	var cat := LineCatalogue.new(sync.catalogue())
	await cat.load_index()
	country = await cat.country("AT")
	for l: Dictionary in country.lines:
		if l.id == info.line.id:
			line = l


func after_each() -> void:
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://region-store-test"))


func _variant(relation: int) -> Dictionary:
	for v: Dictionary in line.variants:
		if v.relation == relation:
			return v
	return {}


func _first_stop_tile(v: Dictionary) -> String:
	var s: Dictionary = country.stops[v.stops[0]]
	var n := 1 << 14
	var x := int(floor((s.lon + 180.0) / 360.0 * n))
	var lat := deg_to_rad(s.lat)
	var y := int(floor((1.0 - log(tan(lat) + 1.0 / cos(lat)) / PI) / 2.0 * n))
	return "14/%d/%d" % [x, y]


func test_variants_stitch_across_tiles() -> void:
	if info.is_empty():
		print("  (OMNIABUS_CDN_FIXTURE not set: skipped)")
		return
	for relation: int in info.line.variants:
		var v := _variant(relation)
		assert_false(v.is_empty(), "variant %d" % relation)
		var r := WorldRegion.from_store(sync.store(), info.tiles.ring, v, country.stops)
		assert_true(r != null)
		var anchor := _first_stop_tile(v)
		var view := r.view(anchor)
		assert_eq(view.routes.size(), 1, "variant %d stitched" % relation)
		var route: Dictionary = view.routes[0]
		assert_eq(route.osm_relation, relation)
		assert_eq(route.end, "end", "the whole line is loaded (variant 501 is a closed loop)")
		assert_eq(route.stops.size(), v.stops.size(), "every stop matched")
		assert_true(route.tiles.size() >= 2, "crosses tiles")
		assert_eq(route.points.size(), route.lane_offsets.size())
		# Every piece of the relation is used once (the 0.05 m end-point match keeps it continuous).
		var pieces := 0
		for t: String in info.tiles.ring:
			for rp: Dictionary in r.meta(t).get("routes", []):
				pieces += 1 if int(rp.osm_relation) == relation else 0
		assert_eq(route.tiles.size(), pieces, "all pieces of %d chained" % relation)
		var p: Array = route.points
		# The first stop is near the route start.
		var s0: Array = view.stops[route.stops[0]].position
		var d0 := INF
		for q: Array in p:
			d0 = minf(d0, Vector2(q[0] - s0[0], q[2] - s0[2]).length())
		# The fixture's manifest-era pieces start ~50 m after the first stop.
		assert_true(d0 < 80.0, "first stop near the route (%.1f m)" % d0)


func test_stop_links_of_all_pieces() -> void:
	var route := {"stop_links": {}}
	WorldRegion._append_stop_links(route, [[-101, 7, "right"], [102, 0, "left"], [103, 0, "up"], [104, 0], "x", [NAN, 0, "left"]])
	WorldRegion._append_stop_links(route, null)
	WorldRegion._append_stop_links(route, [[105, 9.0, "right"]])
	assert_eq(route.stop_links, {-101: [7, "right"], 102: [0, "left"], 105: [9, "right"]})
	if info.is_empty():
		return
	var v := _variant(info.line.variants[0])
	var r := WorldRegion.from_store(sync.store(), info.tiles.ring, v, country.stops)
	var n := 0
	for t: String in info.tiles.ring:
		for rp: Dictionary in r.meta(t).get("routes", []):
			if int(rp.osm_relation) == int(v.relation):
				rp["stops"] = [[1000 + n, 0, "left"]]
				n += 1
	var links: Dictionary = r.view(_first_stop_tile(v)).routes[0].stop_links
	assert_true(n >= 2)
	assert_eq(links.size(), n, "one from every piece")


func test_route_stays_open_at_an_unloaded_tile() -> void:
	if info.is_empty():
		return
	var v := _variant(info.line.variants[0])
	var anchor := _first_stop_tile(v)
	var r := WorldRegion.from_store(sync.store(), [anchor], v, country.stops)
	var view := r.view(anchor)
	assert_eq(view.routes.size(), 1)
	var route: Dictionary = view.routes[0]
	assert_eq(route.end, "open", "next tile not loaded")
	var full: Dictionary = WorldRegion.from_store(sync.store(), info.tiles.ring, v, country.stops).view(anchor).routes[0]
	assert_true(route.points.size() < full.points.size())
	# Adding the tiles extends it to the full route with the same beginning.
	r.add_tiles(sync.store(), info.tiles.ring)
	var again: Dictionary = r.view(anchor).routes[0]
	assert_eq(again.points.size(), full.points.size())
	assert_eq(again.points[0], route.points[0])
	assert_eq(again.end, "end")
	r.remove_tiles([anchor])
	assert_false(anchor in r.tile_ids())


func test_inconsistent_and_broken_pieces_end_the_route() -> void:
	if info.is_empty():
		return
	var v := _variant(info.line.variants[0])
	var anchor := _first_stop_tile(v)
	var r := WorldRegion.from_store(sync.store(), info.tiles.ring, v, country.stops)
	var full: Dictionary = r.view(anchor).routes[0]
	var middle: String = full.tiles[1]
	# The loaded middle tile without its pieces (a neighbour from another snapshot): inconsistent.
	var meta := r.meta(middle)
	var saved: Array = meta.routes
	meta.routes = []
	var route: Dictionary = r.view(anchor).routes[0]
	assert_eq(route.end, "inconsistent")
	assert_eq(route.end_tile, full.tiles[0])
	assert_eq(route.next_tile, middle)
	# A malformed piece in the middle: guidance stops before it.
	var broken: Array = saved.duplicate(true)
	for piece: Dictionary in broken:
		piece.points = [[0.0, 0.0]]
	meta.routes = broken
	route = r.view(anchor).routes[0]
	assert_eq(route.end, "inconsistent")
	assert_eq(route.tiles.size(), 1)
	meta.routes = saved
	# extend_variant continues an open route without changing its start.
	var part := WorldRegion.from_store(sync.store(), [anchor], v, country.stops)
	var open_route: Dictionary = part.view(anchor).routes[0]
	assert_eq(open_route.end, "open")
	var start: Array = open_route.points[0]
	var n: int = open_route.points.size()
	part.add_tiles(sync.store(), info.tiles.ring)
	assert_true(part.extend_variant(open_route, anchor))
	assert_eq(open_route.points[0], start)
	assert_true(open_route.points.size() > n)
	assert_eq(open_route.points.size(), full.points.size())
	assert_eq(open_route.end, "end")


func test_piece_ends_may_differ_in_height_by_centimetres() -> void:
	if info.is_empty():
		return
	var v := _variant(info.line.variants[0])
	var anchor := _first_stop_tile(v)
	var r := WorldRegion.from_store(sync.store(), info.tiles.ring, v, country.stops)
	var full: Dictionary = r.view(anchor).routes[0]
	assert_true(full.tiles.size() > 1, "the route crosses a tile edge")
	var second: String = full.tiles[1]
	var rel := int(v.relation)
	var first_point: Array = []  # [piece, its original first point]
	for piece: Dictionary in r.meta(second).routes:
		if int(piece.osm_relation) == rel:
			first_point.append([piece, (piece.points[0] as Array).duplicate()])
	# Move the first point of the next tile's pieces by (dx, dy) from where it was.
	var shift := func(dx: float, dy: float) -> void:
		for entry: Array in first_point:
			var p0: Array = entry[1]
			entry[0].points[0] = [p0[0] + dx, p0[1] + dy, p0[2]]
	# A z11 seam with skirts: heights differ by centimetres, plan positions are identical.
	shift.call(0.0, 0.04)
	assert_eq(r.view(anchor).routes[0].tiles.size(), full.tiles.size(), "4 cm higher: still stitched")
	shift.call(0.0, 0.2)
	assert_eq(r.view(anchor).routes[0].tiles.size(), full.tiles.size(), "20 cm higher: still stitched")
	shift.call(0.0, 1.0)
	assert_eq(r.view(anchor).routes[0].end, "inconsistent", "1 m apart in height: not the same point")
	shift.call(0.1, 0.0)
	assert_eq(r.view(anchor).routes[0].end, "inconsistent", "10 cm apart in plan: not the same point")
	shift.call(0.0, 0.0)
	assert_eq(r.view(anchor).routes[0].tiles.size(), full.tiles.size(), "restored")
