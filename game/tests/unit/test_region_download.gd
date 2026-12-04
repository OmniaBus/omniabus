extends "res://tests/framework/test_case.gd"
## RegionDownload (world/region_download.gd): curated region from the world CDN (contract
## cdn-world: head → release index → region manifest → parts, all by sha256) into user://tiles,
## against a local HTTP fixture built from the committed fixture region "mini-region".

const Http := preload("res://tests/framework/http_fixture.gd")
const ID := "mini-region"
const CELL := "8/138/88"  # z8 cell of the fixture's z18 tiles

var server: Node
var routes_by_part := {}  # "<tile>/<file>" -> route path
var manifest_route := ""


func before_each() -> void:
	set_env("HOME", ProjectSettings.globalize_path("user://no_home"))  # no ~/OmniaBus/data/tiles
	set_env("OMNIABUS_TILE", "")
	_clean()
	server = add_to_tree(Http.new())
	set_env("OMNIABUS_CDN_URL", server.start())
	_publish(1)


func after_each() -> void:
	_clean()


func _clean() -> void:
	PackageArchive.remove_tree(ProjectSettings.globalize_path(RegionDownload.ROOT))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(RegionDownload.STATE))


static func _sha(bytes: PackedByteArray) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(bytes)
	return ctx.finish().hex_encode()


## Serves the fixture region as release `release`; `manifest_edit` may change the manifest first.
func _publish(release: int, manifest_edit := Callable()) -> void:
	var src := fixture_tile_dir(ID)
	var manifest_bytes := FileAccess.get_file_as_bytes(src.path_join("manifest.json"))
	if manifest_edit.is_valid():
		var m: Dictionary = JSON.parse_string(manifest_bytes.get_string_from_utf8())
		manifest_edit.call(m)
		manifest_bytes = JSON.stringify(m).to_utf8_buffer()
	var manifest: Dictionary = JSON.parse_string(manifest_bytes.get_string_from_utf8())
	for key: String in manifest.tiles:
		for part: String in manifest.tiles[key].parts:
			var p: Dictionary = manifest.tiles[key].parts[part]
			var path := "/tiles/1/%s/%s.%s" % [key, p.sha256, p.file]
			routes_by_part[key + "/" + p.file] = path
			var file := src.path_join(key).path_join(p.file)
			if FileAccess.file_exists(file):
				server.routes[path] = { "code": 200, "body": FileAccess.get_file_as_bytes(file) }
	manifest_route = "/manifests/1/%s/%s.json" % [CELL, _sha(manifest_bytes)]
	server.routes[manifest_route] = { "code": 200, "body": manifest_bytes }
	var index := JSON.stringify({ "format": "release-v0", "major": 1, "release": release,
			"generated": "2026-12-04T20:00:00Z", "packs": {},
			"regions": { CELL: { "sha256": _sha(manifest_bytes), "size": manifest_bytes.size() } },
			"curated": [{ "id": ID, "name": "Mini", "region": CELL }] }).to_utf8_buffer()
	server.routes["/releases/1/%s.json" % _sha(index)] = { "code": 200, "body": index }
	server.routes["/latest/world-1.json"] = { "code": 200, "body": JSON.stringify({ "format": "head-v0",
			"channel": "world", "major": 1, "release": release, "generated": "2026-12-04T20:00:00Z",
			"expires": "2026-12-11T20:00:00Z", "mirrors": [],
			"release_index": { "sha256": _sha(index), "size": index.size() } }) }


func _download() -> RegionDownload:
	var d: RegionDownload = add_to_tree(RegionDownload.new())
	d.backoff = 0.01
	return d


func _installed() -> bool:
	return DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(RegionDownload.ROOT.path_join(ID)))


func _nothing_left(what: String) -> void:
	assert_false(_installed(), what + ": nothing installed")
	assert_false(DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(RegionDownload.ROOT.path_join(ID + ".new"))),
			what + ": no partial download left")


func test_install_curated_region() -> void:
	assert_false(RegionDownload.region_available(ID), "not available before")
	var fractions := []
	var d := _download()
	d.progress.connect(func(_t: String, f: float): fractions.append(f))
	var r := await d.install(ID)
	assert_true(r.ok, "install: " + r.error)
	assert_eq(r.dir, "user://tiles/" + ID)
	assert_eq(r.release, 1)
	# The manifest is kept verbatim, the parts sit in the importer's layout and load.
	assert_eq(FileAccess.get_file_as_bytes(r.dir.path_join("manifest.json")),
			FileAccess.get_file_as_bytes(fixture_tile_dir(ID).path_join("manifest.json")), "manifest verbatim")
	var region := WorldRegion.open(r.dir)
	assert_true(region != null, "region opens")
	for tile in region.tile_ids():
		assert_false(region.part(tile, "terrain.bin").is_empty(), "terrain of " + tile)
	assert_true(RegionDownload.region_available(ID), "available after")
	assert_eq(RegionDownload.highest_release(d.base_url), 1)
	assert_eq(RegionDownload.highest_release(), 0, "the official CDN's release is not touched")
	assert_true(not fractions.is_empty() and is_equal_approx(fractions[-1], 1.0), "progress reaches 1")
	assert_true(PlaceCatalog.tile_dirs().has(r.dir), "PlaceCatalog finds it")
	# Only the agreed header identifies the game.
	for q in server.requests:
		assert_eq(q.headers.get("user-agent", ""), "OmniaBus/" + BusPackage.get_game_version())
		assert_false(q.headers.has("cookie"), "no cookies")


func test_tampered_part_is_refused() -> void:
	var path: String = routes_by_part["18/141476/90765/terrain.bin.zst"]
	var body: PackedByteArray = server.routes[path].body
	body[body.size() / 2] ^= 0xff  # same size, other bytes
	server.routes[path] = { "code": 200, "body": body }
	var r := await _download().install(ID)
	assert_false(r.ok, "tampered part refused")
	assert_true("Prüfsumme" in r.error, r.error)
	_nothing_left("tampered part")


func test_truncated_part_is_refused() -> void:
	var path: String = routes_by_part["18/141475/90765/meshes.glb.zst"]
	server.routes[path] = { "code": 200, "body": server.routes[path].body.slice(0, 10) }
	var r := await _download().install(ID)
	assert_false(r.ok, "short part refused")
	_nothing_left("short part")


func test_tampered_manifest_is_refused() -> void:
	var body: PackedByteArray = server.routes[manifest_route].body
	body[5] = 0x20
	server.routes[manifest_route] = { "code": 200, "body": body }
	var r := await _download().install(ID)
	assert_false(r.ok, "tampered manifest refused")
	assert_true("Prüfsumme" in r.error, r.error)
	_nothing_left("tampered manifest")


func test_cdn_not_live() -> void:
	server.routes.clear()
	var r := await _download().install(ID)
	assert_false(r.ok)
	assert_true("nicht online verfügbar" in r.error and "404" in r.error, r.error)
	assert_eq(server.requests.size(), 1, "a 404 is not retried")
	_nothing_left("404")


func test_server_errors_are_retried_then_reported() -> void:
	server.routes["/latest/world-1.json"] = { "code": 503, "body": "busy" }
	var r := await _download().install(ID)
	assert_false(r.ok)
	assert_true("HTTP 503" in r.error, r.error)
	assert_eq(server.requests.size(), RegionDownload.ATTEMPTS, "retried")


func test_cancel_ends_a_retry_backoff_at_once() -> void:
	server.routes["/latest/world-1.json"] = { "code": 503, "body": "busy" }
	var d := _download()
	d.backoff = 30.0
	var out := {}
	var run := func(): out.r = await d.install(ID)
	run.call()
	for i in 10:
		await tree.process_frame
	var t0 := Time.get_ticks_msec()
	d.cancel()
	while not out.has("r"):
		await tree.process_frame
	assert_eq(out.r.error, "abgebrochen")
	assert_true(Time.get_ticks_msec() - t0 < 1000, "cancelled within a second, not after the 30 s backoff")


func test_release_rollback_and_jump_are_refused() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value(RegionDownload.configured_url(), "highest_release", 5)
	cfg.save(RegionDownload.STATE)
	var r := await _download().install(ID)  # release 1 < 5
	assert_false(r.ok, "rollback refused")
	assert_true("älter" in r.error, r.error)
	_publish(106)
	r = await _download().install(ID)
	assert_false(r.ok, "jump of 101 refused")
	_publish(105)
	r = await _download().install(ID)
	assert_true(r.ok, "jump of 100 accepted: " + r.error)
	assert_eq(RegionDownload.highest_release(RegionDownload.configured_url()), 105)
	assert_true(_installed(), "installed")


func test_tile_outside_the_cell_is_refused() -> void:
	_publish(1, func(m: Dictionary):
		m.tiles["18/1/1"] = m.tiles["18/141475/90765"])
	var r := await _download().install(ID)
	assert_false(r.ok)
	assert_true("liegt nicht in der Region" in r.error, r.error)
	_nothing_left("tile outside the cell")


func test_unsafe_part_file_name_is_refused() -> void:
	_publish(1, func(m: Dictionary):
		m.tiles["18/141475/90765"].parts["extra.bin"] = { "file": "../../escape", "sha256": "0".repeat(64),
				"size": 1, "raw_size": 1 })
	var r := await _download().install(ID)
	assert_false(r.ok)
	_nothing_left("unsafe file name")


func test_part_must_be_stored_under_its_own_name() -> void:
	# A valid file under another name would be swapped in where WorldRegion.part() never looks.
	_publish(1, func(m: Dictionary):
		m.tiles["18/141475/90765"].parts["terrain.bin"].file = "groundcover.bin.zst")
	var r := await _download().install(ID)
	assert_false(r.ok)
	assert_true("terrain.bin" in r.error, r.error)
	_nothing_left("part under another name")


func test_path_like_region_id_touches_nothing() -> void:
	var outside := ProjectSettings.globalize_path("user://vehicles/x.new")
	DirAccess.make_dir_recursive_absolute(outside)
	var r := await _download().install("../vehicles/x")
	assert_false(r.ok)
	assert_true("ungültige Regions-ID" in r.error, r.error)
	assert_true(DirAccess.dir_exists_absolute(outside), "nothing outside user://tiles removed")
	assert_eq(server.requests.size(), 0, "no request made")
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://vehicles"))


func test_oversized_part_is_not_retried() -> void:
	var path: String = routes_by_part["18/141476/90765/terrain.bin.zst"]
	var body: PackedByteArray = server.routes[path].body
	body.append_array(PackedByteArray([1, 2, 3]))
	server.routes[path] = { "code": 200, "body": body }
	var r := await _download().install(ID)
	assert_false(r.ok)
	assert_eq(server.requests.filter(func(q: Dictionary) -> bool: return q.path == path).size(), 1,
			"a too large answer is refused at once, not retried")
	_nothing_left("oversized part")


func test_wrong_json_types_are_refused_and_not_stuck() -> void:
	# A number where a string belongs must be a clean refusal, not a script error that leaves
	# the downloader busy forever.
	server.routes["/latest/world-1.json"] = { "code": 200, "body": JSON.stringify({ "format": 5,
			"channel": "world", "major": 1, "release": 1, "release_index": { "sha256": "0".repeat(64), "size": 1 } }) }
	var d := _download()
	var r := await d.install(ID)
	assert_false(r.ok)
	assert_true("ungültig" in r.error, r.error)
	assert_false(d.busy, "not stuck busy")
	_publish(1, func(m: Dictionary): m.id = 7)
	r = await d.install(ID)
	assert_false(r.ok, "numeric manifest id refused")
	assert_false(d.busy, "not stuck busy after the manifest")
	_nothing_left("wrong types")


func test_unknown_region_is_reported() -> void:
	var r := await _download().install("linz99")
	assert_false(r.ok)
	assert_true("nicht online angeboten" in r.error, r.error)


func test_update_replaces_and_failure_keeps_the_old_copy() -> void:
	var r := await _download().install(ID)
	assert_true(r.ok, r.error)
	var marker := ProjectSettings.globalize_path(r.dir.path_join("old.txt"))
	FileAccess.open(marker, FileAccess.WRITE).store_string("old")
	# A failed second download leaves the installed copy alone.
	server.routes.erase(routes_by_part["18/141476/90765/terrain.bin.zst"])
	var failed := await _download().install(ID)
	assert_false(failed.ok)
	assert_true(FileAccess.file_exists(marker), "old copy kept after a failure")
	# A good one swaps it out completely.
	_publish(2)
	r = await _download().install(ID)
	assert_true(r.ok, r.error)
	assert_false(FileAccess.file_exists(marker), "old copy replaced")
	assert_false(DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(r.dir + ".prev")), "no .prev left")


func test_recover_after_an_interrupted_swap() -> void:
	var root := ProjectSettings.globalize_path(RegionDownload.ROOT)
	DirAccess.make_dir_recursive_absolute(root.path_join("a.prev"))
	DirAccess.make_dir_recursive_absolute(root.path_join("b.prev"))
	DirAccess.make_dir_recursive_absolute(root.path_join("b"))
	DirAccess.make_dir_recursive_absolute(root.path_join("c.new"))
	RegionDownload.recover()
	assert_true(DirAccess.dir_exists_absolute(root.path_join("a")), "a.prev put back")
	assert_false(DirAccess.dir_exists_absolute(root.path_join("b.prev")), "stale b.prev dropped")
	assert_true(DirAccess.dir_exists_absolute(root.path_join("b")), "b kept")
	assert_false(DirAccess.dir_exists_absolute(root.path_join("c.new")), "unfinished download dropped")


func test_cancel_leaves_nothing() -> void:
	server.routes[routes_by_part["18/141476/90765/terrain.bin.zst"]] = { "hang": true }
	var d := _download()
	var out := {}
	var run := func(): out.r = await d.install(ID)
	run.call()
	for i in 30:
		await tree.process_frame
	d.cancel()
	while not out.has("r"):
		await tree.process_frame
	var r: Dictionary = out.r
	assert_false(r.ok)
	assert_eq(r.error, "abgebrochen")
	_nothing_left("cancel")


func test_offers_list_missing_curated_regions() -> void:
	var offers := RegionDownload.offers()
	assert_eq(offers.size(), RegionDownload.CURATED.size(), "linz38 is not on this (scratch) computer")
	assert_eq(offers[0].download_region, "linz38")
	assert_eq(offers[0].line, "38")
	assert_true(PlaceCatalog.search(offers, "linz").size() == 1, "found by the menu search")


func test_start_place_prefers_the_line() -> void:
	var r := await _download().install(ID)
	assert_true(r.ok, r.error)
	var any := RegionDownload.start_place_in(r.dir)
	assert_eq(any.get("tile_dir", ""), r.dir, "a place of the downloaded region")
	var line: String = any.line
	assert_eq(RegionDownload.start_place_in(r.dir, line).line, line)
	assert_eq(RegionDownload.start_place_in(r.dir, "no such line").tile_dir, r.dir, "falls back to the first stop")
	assert_true(RegionDownload.start_place_in("user://tiles/none").is_empty())


## The loading flow (Game.start_at) downloads an offered region behind the loading screen.
func test_loading_screen_download_hook() -> void:
	var screen: LoadingScreen = add_to_tree(LoadingScreen.new())
	var offer := { "name": "Mini", "region": "Herunterladen", "line": "", "download_region": ID }
	screen.setup(offer)
	game().loading = true
	var place: Dictionary = await game()._download_region(screen, offer)
	assert_eq(place.get("tile_dir", ""), "user://tiles/" + ID, "starts in the downloaded region")
	assert_eq(screen.fraction, 0.0, "the bar starts again for the world")
	assert_false(screen._back.visible, "no way back once the world loads")
	# Failure: the loading screen shows why, with the way back to the menu.
	_clean()
	server.routes.clear()
	place = await game()._download_region(screen, offer)
	assert_true(place.is_empty())
	assert_false(game().loading, "loading ended")
	assert_true("nicht online verfügbar" in screen.text, screen.text)
	expect_error("Die Region konnte nicht heruntergeladen werden")
	game().loading = false
	game().apply_frame_pacing()


func test_loading_screen_download_can_be_cancelled() -> void:
	server.routes[routes_by_part["18/141476/90765/terrain.bin.zst"]] = { "hang": true }
	# The menu stays in the tree below the loading screen: Esc must not reach it.
	var menu: MenuStack = add_to_tree(MenuStack.new())
	menu.push(MenuScreen.new())
	menu.push(MenuScreen.new())
	for i in 3:
		await tree.process_frame  # the stack's deferred focus is done, as in the real menu
	var screen: LoadingScreen = add_to_tree(LoadingScreen.new())
	var offer := { "name": "Mini", "region": "Herunterladen", "line": "", "download_region": ID }
	screen.setup(offer)
	screen.back_requested.connect(func(): game().loading = false)  # what to_menu does
	game().loading = true
	var out := {}
	var run := func(): out.place = await game()._download_region(screen, offer)
	run.call()
	for i in 30:
		await tree.process_frame
	assert_true(screen._back.visible, "Abbrechen offered while downloading")
	assert_eq(screen._back.text, "Abbrechen")
	assert_true(screen._back.has_focus(), "Abbrechen focused (keyboard / gamepad)")
	var t0 := Time.get_ticks_msec()
	var esc := InputEventAction.new()
	esc.action = "ui_cancel"
	esc.pressed = true
	tree.root.push_input(esc)  # Esc / gamepad B, not only the mouse
	while not out.has("place"):
		await tree.process_frame
	assert_true(out.place.is_empty(), "no start after cancelling")
	assert_true(Time.get_ticks_msec() - t0 < 1000, "the stalled transfer stops at once")
	assert_eq(menu.depth(), 2, "Esc did not pop the hidden menu")
	# What start_at's back handler does next: a cancelled download is no failure for the menu.
	game().menu_notice = {}
	game().remember_load_failure(screen)
	assert_true(game().menu_notice.is_empty(), "no error notice after Abbrechen")
	screen.show_error("kaputt")
	game().remember_load_failure(screen)
	assert_eq(game().take_menu_notice().get("text", ""), "kaputt", "a real failure is still remembered")
	_nothing_left("cancelled behind the loading screen")
	game().apply_frame_pacing()


func test_download_screen() -> void:
	var stack: MenuStack = add_to_tree(MenuStack.new())
	var screen: MenuScreen = preload("res://menu/region_download_screen.gd").new()
	screen.region_id = ID
	screen.region_name = "Mini"
	var installed := []
	screen.installed.connect(func(dir: String): installed.append(dir))
	stack.push(screen)
	await tree.process_frame
	assert_eq(screen.primary_button.text, "Herunterladen")
	# A failure: message in the status line, the action is offered again.
	var good: Dictionary = server.routes.duplicate()
	server.routes.clear()
	screen.primary_button.pressed.emit()
	assert_false(screen.can_go_back(), "no leaving while the download runs")
	assert_eq(screen.primary_button.text, "Abbrechen")
	await _settled(screen)
	assert_true("nicht online verfügbar" in screen.status_label.text, screen.status_label.text)
	assert_eq(screen.primary_button.text, "Herunterladen")
	assert_true(screen.can_go_back())
	# Success.
	server.routes = good
	screen.primary_button.pressed.emit()
	await _settled(screen)
	assert_eq(installed, ["user://tiles/" + ID])
	assert_false(screen.primary_button.visible, "nothing left to do")
	assert_true(_installed())


func _settled(screen: MenuScreen) -> void:
	for i in 300:
		await tree.process_frame
		if not screen.download.busy:
			return
	fail("the download never ended")


func test_main_menu_offers_the_missing_region() -> void:
	var menu: Control = load("res://menu/main_menu.tscn").instantiate()
	add_to_tree(menu)
	await tree.process_frame
	var entry: Button = menu.home.entry("Linz herunterladen")
	assert_true(entry != null, "home entry for the missing curated region")
	entry.pressed.emit()
	await tree.process_frame
	assert_eq(menu.stack.top_screen().get_script(), preload("res://menu/region_download_screen.gd"))
	menu.stack.pop()
	await tree.process_frame
	menu.home.entry("Fahren").pressed.emit()
	await tree.process_frame
	var places: Array = menu.stack.top_screen().places
	assert_true(places.any(func(p: Dictionary) -> bool: return p.get("download_region", "") == "linz38"),
			"the start place list offers Linz to download")
