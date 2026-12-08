extends "res://tests/framework/test_case.gd"
## The data layer against the importer's mini-CDN fixture (`omniabus-import cdn-fixture <dir>`,
## work package 1): g1 bootstrap without catalogue → g2 + catalogue/overview → g3 with an outdated,
## a too-new, a retired and a new tile (fixture.json names them). Runs when OMNIABUS_CDN_FIXTURE
## names a generated fixture dir (tools/run_tests.sh generates one when the importer is
## available); otherwise every test passes without checks.

const WorldSyncScript := preload("res://world/cdn/world_sync.gd")
const ROOT := "user://cdn-fixture-test/1"

var dir := ""
var info := {}


func before_each() -> void:
	dir = OS.get_environment("OMNIABUS_CDN_FIXTURE")
	if not dir.is_empty() and FileAccess.file_exists(dir.path_join("fixture.json")):
		info = JSON.parse_string(FileAccess.get_file_as_string(dir.path_join("fixture.json")))
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://cdn-fixture-test"))


func after_each() -> void:
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://cdn-fixture-test"))


func _node(tree_name: String) -> Node:
	var s: Node = add_to_tree(WorldSyncScript.new())
	_point(s, tree_name)
	return s


## Re-points `s` to fixture tree `tree_name` with the same cache root (one source, new publishes).
func _point(s: Node, tree_name: String) -> void:
	s.configure({"url": "file://%s/" % dir.path_join(tree_name), "dev": true, "root": ROOT, "note": ""})
	s.set_backoff(0.01)


func _download_all(s: Node, ids: Array) -> Array:
	var d: TileDownloader = s.downloader()
	var ready: Array = []
	var on_ready := func(id: String): ready.append(id)
	d.tile_ready.connect(on_ready)
	d.want(ids, TileDownloader.PRIO_LOAD)
	await tree.process_frame
	var until := Time.get_ticks_msec() + 30000
	while d.busy() and Time.get_ticks_msec() < until:
		await tree.process_frame
	d.tile_ready.disconnect(on_ready)
	return ready


func test_g1_g2_g3() -> void:
	if info.is_empty():
		print("  (OMNIABUS_CDN_FIXTURE not set: skipped)")
		return
	var ring: Array = info.tiles.ring
	var s := _node("g1")
	var st: Dictionary = await s.sync()
	assert_eq(st.generation, 1, "g1: %s" % st.error)
	assert_eq(s.catalogue(), null, "g1 has no catalogue")
	assert_false(s.has_overview(), "g1 has no overview: the map draws the country fallback")
	assert_eq(s.index().ids().size(), int(info.trees.g1.tiles))
	assert_eq((await _download_all(s, ring)).size(), ring.size())
	for id: String in ring:
		assert_eq(s.store().status(id), TileStore.Status.CURRENT)
	# g2: catalogue + overview; the fixture line is local.
	_point(s, "g2")
	st = await s.sync()
	assert_eq(st.generation, 2)
	var cat := LineCatalogue.new(s.catalogue())
	assert_eq(await cat.load_index(), "")
	var line := {}
	for l: Dictionary in (await cat.country("AT")).lines:
		if l.id == info.line.id:
			line = l
	assert_false(line.is_empty(), "line %s in the catalogue" % info.line.id)
	for v: Dictionary in line.get("variants", []):
		var a := LineAvailability.variant_status(v, s.store())
		assert_eq(a.state, LineAvailability.State.LOCAL, "variant %d local" % v.relation)
		assert_eq(a.bytes_local, a.bytes_total)
	await s._fetch_overview()
	assert_true(s.has_overview(), "g2 names an overview")
	assert_true(s.overview_image(6, 34, 22) != null, "overview raster cached")
	# g3: changed / too new / retired / new.
	_point(s, "g3")
	st = await s.sync()
	assert_eq(st.generation, int(info.trees.g3.generation))
	var store: TileStore = s.store()
	assert_eq(store.status(info.tiles.changed), TileStore.Status.OUTDATED)
	assert_eq(store.status(info.tiles.too_new), TileStore.Status.CURRENT, "installed + newer for a newer game")
	assert_eq(store.status(info.tiles.retired), TileStore.Status.RETIRED)
	assert_eq(store.status(info.tiles.new), TileStore.Status.MISSING)
	var ready := await _download_all(s, [info.tiles.changed, info.tiles.new, info.tiles.too_new])
	assert_true(info.tiles.changed in ready and info.tiles.new in ready)
	assert_eq(store.installed_version(info.tiles.changed), 2)
	assert_eq(store.installed_version(info.tiles.too_new), 1, "never updated past the game")
	# A fresh store at g3.
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://cdn-fixture-test"))
	var fresh := _node("g3")
	await fresh.sync()
	assert_eq(fresh.store().status(info.tiles.too_new), TileStore.Status.TOO_NEW)
	assert_eq(fresh.store().status(info.tiles.retired), TileStore.Status.UNAVAILABLE)
