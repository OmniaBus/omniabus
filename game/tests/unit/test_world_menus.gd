extends "res://tests/framework/test_case.gd"
## Map data menus of ADR 0019 against the in-memory data layer (tests/framework/fake_world_data.gd):
## the map ("Karte": tile statuses, panel, Herunterladen / Entfernen / Hier umsehen, search), the
## diagnostics page (rows, "Jetzt prüfen", the two-step "Cache leeren"), the home banner and
## disabled entries without data, the "Kartendaten fehlen" screen and the "Karte" settings.

const FakeWorld := preload("res://tests/framework/fake_world_data.gd")
const MapScreen := preload("res://menu/map_screen.gd")
const DiagnosticsScreen := preload("res://menu/diagnostics_screen.gd")
const HomeScreen := preload("res://menu/home_screen.gd")
const LINZ := Vector2i(8842, 5674)

var _world: WorldData
var _saved := {}


func before_each() -> void:
	_saved = game().settings.duplicate()
	game().set_setting("mods_allow_network", false)
	set_env("HOME", ProjectSettings.globalize_path("user://no_home"))
	set_env("OMNIABUS_TILE", fixture_tile_dir())
	_world = FakeWorld.new()
	# A 5×4 block: installed row on top, the rest in the index.
	for y in range(5672, 5676):
		for x in range(8840, 8845):
			_world.statuses[Vector2i(x, y)] = "current" if y == 5672 else "missing"
	_world.statuses[Vector2i(8841, 5673)] = "outdated"
	_world.statuses[Vector2i(8842, 5673)] = "retired"
	_world.statuses[Vector2i(8843, 5673)] = "too_new"
	WorldData.override = _world


func after_each() -> void:
	for key in ["mods_allow_network", "world_cache_gb", "world_countries"]:
		game().set_setting(key, _saved[key])
	WorldData.override = null


func _stack() -> MenuStack:
	var root := Control.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_to_tree(root)
	var stack := MenuStack.new()
	root.add_child(stack)
	return stack


func _push(script: GDScript) -> MenuScreen:
	var stack := _stack()
	var s: MenuScreen = script.new()
	s.data = _world
	stack.push(s)
	await tree.process_frame
	await tree.process_frame
	return s


func test_map_shows_tile_status_and_acts_on_the_3x3() -> void:
	var s: MenuScreen = await _push(MapScreen)
	assert_eq(s.title, "Karte")
	assert_true(s.look_button.disabled, "nothing selected: nothing to look at")
	s.map.tile_pressed.emit(Vector2i(8841, 5673))
	s.show_tile(Vector2i(8841, 5673))
	assert_true(s.tile_text.text.contains("neuere Version"), s.tile_text.text)
	assert_true(s.tile_text.text.contains("Länder: AT"), s.tile_text.text)
	assert_false(s.download_button.disabled, "outdated and missing tiles around: download")
	assert_false(s.look_button.disabled, "an installed tile: look around")
	s.download_selected()
	assert_eq(_world.downloads.size(), 1)
	var ids: Array = _world.downloads[0].ids
	assert_true(ids.has(Vector2i(8841, 5673)) and ids.has(Vector2i(8840, 5674)), "outdated + missing of the 3×3")
	assert_false(ids.has(Vector2i(8842, 5673)), "a retired tile is not downloaded")
	assert_false(ids.has(Vector2i(8843, 5673)), "TOO_NEW is out of reach")
	assert_eq(_world.downloads[0].priority, WorldData.PRIORITY_NOW)
	s.remove_selected()
	assert_eq(_world.removed.size(), 1)
	assert_eq(_world.tile_status(Vector2i(8840, 5672)), "missing", "installed tile of the 3×3 removed")


func test_map_look_here_starts_fly_mode_at_the_tile() -> void:
	var s: MenuScreen = await _push(MapScreen)
	var started := []
	s.start = func(place: Dictionary) -> void: started.append(place)
	s.show_tile(Vector2i(8843, 5674))  # missing, online: downloads first (loading screen)
	assert_false(s.look_button.disabled)
	s.look_here()
	assert_eq(started.size(), 1)
	assert_eq(started[0].kind, "tile")
	assert_eq(started[0].tile, "14/8843/5674")
	assert_true(started[0].fly, "fly mode")
	_world.st.online = false
	s.show_tile(Vector2i(8843, 5674))
	assert_true(s.look_button.disabled, "offline: a tile that is not installed can't be visited")
	assert_true(s.download_button.disabled, "offline: nothing to download")
	s.show_tile(Vector2i(9000, 9000))
	assert_true(s.tile_text.text.contains("Noch nicht gebaut"), s.tile_text.text)
	assert_true(s.look_button.disabled)


func test_map_zooms_out_only_until_the_countries_fill_it() -> void:
	var map: TileMapView = add_to_tree(TileMapView.new())
	map.countries = {}
	map.size = Vector2(1540, 860)
	map.zoom = 0.01
	assert_eq(map.zoom, TileMapView.MIN_ZOOM, "no countries: the global limit")
	map.countries = {"AT": Rect2i(8580, 5600, 350, 170)}  # Austria at z14, roughly
	map.zoom = 0.01
	var at_width: float = 350.0 * map.zoom
	assert_true(at_width > map.size.x * 0.5 and at_width <= map.size.x, "Austria fills the view: %.0f px" % at_width)
	assert_true(170.0 * map.zoom <= map.size.y)
	map.countries = {"AT": Rect2i(8836, 5668, 12, 10)}  # data only around Linz
	map.zoom = 0.01
	assert_eq(map.zoom, TileMapView.FIT_ZOOM_MAX, "a city alone still zooms out to the region")
	map.countries = {"AT": Rect2i(8580, 5600, 350, 170), "XX": Rect2i(0, 0, 16000, 16000)}
	map.zoom = 0.01
	assert_eq(map.zoom, TileMapView.MIN_ZOOM, "the whole world: the global limit")
	map.countries = {"AT": Rect2i(8580, 5600, 350, 170)}
	map.size = Vector2(770, 430)
	map.zoom = 0.01
	assert_true(map.zoom < 2.5, "a small view zooms out further: %.2f" % map.zoom)
	map.size = Vector2(1540, 860)
	assert_eq(map.zoom, TileMapView.FIT_ZOOM_MAX, "re-clamped when the view grows")


func test_map_draws_and_pans_and_zooms() -> void:
	var s: MenuScreen = await _push(MapScreen)
	var map: TileMapView = s.map
	await tree.process_frame
	assert_true(map.size.x > 100, "the map fills the content")
	map.center = Vector2(LINZ) + Vector2(0.5, 0.5)
	map.zoom = 20.0
	assert_eq(map.tile_at(map.size * 0.5), LINZ, "centre tile")
	var before := map.to_map(Vector2(10, 10))
	map.zoom_at(2.0, Vector2(10, 10))
	assert_true(map.to_map(Vector2(10, 10)).distance_to(before) < 1e-3, "zoom keeps the point under the cursor")
	map.zoom = 1000.0
	assert_eq(map.zoom, TileMapView.MAX_ZOOM, "zoom clamped")
	map.fit([Vector2i(8840, 5672), Vector2i(8844, 5675)])
	assert_true(map.zoom < 200.0 and map.center.distance_to(Vector2(8842.5, 5674.0)) < 0.01, "fit centres the tiles")
	# Click without moving = tile press; a drag pans instead.
	var pressed := []
	map.tile_pressed.connect(func(id): pressed.append(id))
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.position = map.size * 0.5
	click.pressed = true
	map._gui_input(click)
	click = click.duplicate()
	click.pressed = false
	map._gui_input(click)
	assert_eq(pressed.size(), 1, "click presses a tile")
	var c0 := map.center
	click = click.duplicate()
	click.pressed = true
	map._gui_input(click)
	var drag := InputEventMouseMotion.new()
	drag.position = map.size * 0.5 + Vector2(40, 0)
	drag.relative = Vector2(40, 0)
	map._gui_input(drag)
	click = click.duplicate()
	click.pressed = false
	map._gui_input(click)
	assert_eq(pressed.size(), 1, "a drag is no press")
	assert_true(map.center.x < c0.x, "dragging right moves the map east → centre west")


func test_map_without_overview_draws_country_rectangles() -> void:
	var s: MenuScreen = await _push(MapScreen)
	assert_false(_world.has_overview())
	assert_true(s.map.countries.has("AT"), "fallback rectangle per country")
	assert_eq(s.map.countries.AT, Rect2i(8840, 5672, 5, 4))


func test_map_search_finds_lines_and_stops() -> void:
	var s: MenuScreen = await _push(MapScreen)
	for i in 300:
		if s.catalogue != null and not s.catalogue.loaded_country("AT").is_empty() and not s._lines_by_tile.is_empty():
			break
		await tree.process_frame
	s.search.text = "38"
	s.search.text_changed.emit("38")
	assert_true(s._hits.any(func(h): return h.text.begins_with("Linie 38")), "line 38 found")
	s.search.text = "Gründberg"
	s.search.text_changed.emit(s.search.text)
	var stop: int = s._hits.find_custom(func(h): return h.text.begins_with("Haltestelle"))
	assert_true(stop >= 0, "a stop found")
	s._pick_result(stop)
	assert_true(s.map.selected.x > 0, "the stop's tile is selected")
	s.show_tile(LINZ)
	assert_true(s.tile_text.text.contains("Linien:"), "lines through the tile listed: " + s.tile_text.text)


func test_diagnostics_rows_check_and_clear_twice() -> void:
	var s: MenuScreen = await _push(DiagnosticsScreen)
	assert_true(s.rows.source.text.begins_with("CDN"), s.rows.source.text)
	assert_true(s.rows.generation.text.begins_with("7"), s.rows.generation.text)
	assert_eq(s.rows.reachable.text, "noch nicht geprüft")
	assert_eq(s.rows.tiles.text, "412 MB")
	assert_eq(s.rows.total.text, "415 MB von 5 GB")
	await s.check_now()
	assert_eq(s.rows.reachable.text, "ja, 42 ms")
	_world.reachable = {"ok": false, "ms": 0, "error": "timeout"}
	await s.check_now()
	assert_true(s.rows.reachable.text.contains("timeout"))
	# "Cache leeren" keeps pins; the second confirmation deletes them too.
	_world.pins["r1"] = [Vector2i(8840, 5672)]
	var c: MenuScreen = s.ask_clear()
	await tree.process_frame
	assert_true(s.stack.top_screen() == c, "confirmation pushed")
	assert_eq(c.primary_button.text, "Cache leeren")
	c.primary_button.pressed.emit()
	await tree.process_frame
	assert_eq(_world.cleared, [true])
	assert_true(s.stack.top_screen() == s, "back on the diagnostics page")
	assert_eq(_world.tile_status(Vector2i(8840, 5672)), "current", "the pinned tile stays")
	assert_eq(_world.tile_status(Vector2i(8841, 5672)), "missing", "others are gone")
	c = s.ask_clear()
	await tree.process_frame
	c.footer_actions.get_child(0).pressed.emit()  # "Inklusive Offline-Linien …"
	await tree.process_frame
	await tree.process_frame
	var second: MenuScreen = s.stack.top_screen()
	assert_true(second != s and second != c, "a second confirmation")
	assert_eq(_world.cleared, [true], "nothing deleted before the second confirmation")
	second.primary_button.pressed.emit()
	await tree.process_frame
	assert_eq(_world.cleared, [true, false])
	assert_true(_world.pins.is_empty(), "offline lines unpinned")
	assert_eq(_world.tile_status(Vector2i(8840, 5672)), "missing")


func test_size_text_is_german() -> void:
	assert_eq(WorldData.size_text(0), "0 B")
	assert_eq(WorldData.size_text(46 * 1024), "46 KB")
	assert_eq(WorldData.size_text(3 * 1024 * 1024 + 200 * 1024), "3,2 MB")
	assert_eq(WorldData.size_text(int(1.5 * 1024 * 1024 * 1024)), "1,5 GB")
	assert_eq(WorldData.size_text(512 * 1024 * 1024), "512 MB")


func test_home_banner_and_entries_follow_the_data_state() -> void:
	assert_eq(HomeScreen.data_banner(_world.state()).text, "", "online, data: no banner")
	var st := _world.state()
	st.online = false
	st.error = "timeout"
	assert_true(HomeScreen.data_banner(st).text.begins_with("Offline — Kartendaten können veraltet sein"))
	st.has_data = false
	assert_eq(HomeScreen.data_banner(st).tone, "error")
	st.syncing = true
	assert_eq(HomeScreen.data_banner(st).text, "Kartendaten werden heruntergeladen …")
	st.update_game = true
	assert_true(HomeScreen.data_banner(st).text.contains("Spiel aktualisieren"))

	_world.st.has_data = false
	_world.st.online = false
	_world.st.error = "Keine Verbindung"
	var menu: Control = load("res://menu/main_menu.tscn").instantiate()
	add_to_tree(menu)
	await tree.process_frame
	await tree.process_frame
	await tree.process_frame
	assert_eq(_world.syncs, 1, "the menu syncs at start")
	assert_true(menu.home.entry("Karte").disabled, "no data: Karte disabled")
	var err: MenuScreen = menu.stack.top_screen()
	assert_eq(err.title, "Kartendaten fehlen", "failed first sync: error screen")
	assert_true(err.status_label.text.contains("Keine Verbindung"))
	_world.st.online = true
	_world.st.has_data = true
	_world.st.error = ""
	err.retry()
	await tree.process_frame
	await tree.process_frame
	assert_true(menu.stack.top_screen() == menu.home, "a successful retry closes the error screen")
	assert_false(menu.home.entry("Karte").disabled, "data: Karte enabled")
	assert_false(menu.home.banner.visible)


func test_menu_skips_a_recent_sync() -> void:
	_world.st.last_sync = int(Time.get_unix_time_from_system()) - 60
	var menu: Control = load("res://menu/main_menu.tscn").instantiate()
	add_to_tree(menu)
	await tree.process_frame
	assert_eq(_world.syncs, 0, "checked a minute ago: no new sync")


func test_settings_world_category() -> void:
	var stack := _stack()
	var s: MenuScreen = preload("res://menu/settings_screen.gd").new()
	s.data = _world
	stack.push(s)
	await tree.process_frame
	s.show_category("world")
	var cache: OptionButton = s._rows.world_cache_gb
	assert_eq(cache.get_item_metadata(cache.selected), 5.0, "default 5 GB")
	cache.select(cache.item_count - 1)
	cache.item_selected.emit(cache.item_count - 1)
	assert_eq(game().settings.world_cache_gb, 0.0, "unlimited")
	assert_true(s._rows.world_usage.text.contains("unbegrenzt"), s._rows.world_usage.text)
	var boxes: Dictionary = s._rows.world_country_boxes
	assert_eq(boxes.keys(), ["AT"])
	assert_true(boxes.AT.button_pressed, "[] = every country")
	# Offline lines larger than the limit are reported.
	game().set_setting("world_cache_gb", 0.5)
	for t: Vector2i in _world.statuses:
		_world.sizes[t] = 200 * 1024 * 1024
	_world.pins["r1"] = _world.statuses.keys()
	s._refresh()
	assert_true(s._rows.world_usage.text.contains("mehr als das Limit"), s._rows.world_usage.text)


func test_settings_reach_the_data_layer_and_one_country_stays() -> void:
	var menu: Control = load("res://menu/main_menu.tscn").instantiate()
	add_to_tree(menu)
	await tree.process_frame
	assert_eq(_world.applied.size(), 1, "settings handed over at the menu start")
	game().set_setting("world_cache_gb", 10.0)
	assert_eq(_world.applied.back().world_cache_gb, 10.0, "and on every change")
	var s: MenuScreen = menu.open_settings()
	await tree.process_frame
	s.show_category("world")
	var at: CheckButton = s._rows.world_country_boxes.AT
	at.button_pressed = false  # the only country
	assert_true(at.button_pressed, "the last country can't be switched off")
	assert_eq(game().settings.world_countries, [])
	assert_true(s.status_label.text.contains("Mindestens ein Land"), s.status_label.text)


func test_map_snapshot_follows_downloads_and_removals() -> void:
	var s: MenuScreen = await _push(MapScreen)
	var map: TileMapView = s.map
	var cell := Vector2i(8840 / TileMapView.CELL, 5674 / TileMapView.CELL)
	var entry := func(t: Vector2i) -> Dictionary:
		return map._cells[Vector2i(t.x / TileMapView.CELL, t.y / TileMapView.CELL)].filter(func(e): return e.id == t)[0]
	assert_eq(entry.call(Vector2i(8840, 5674)).status, "missing")
	s.show_tile(Vector2i(8841, 5675))
	s.download_selected()
	assert_eq(entry.call(Vector2i(8840, 5674)).status, "current", "snapshot updated after the download")
	assert_eq(map._cell_status[cell], "outdated", "the cell shows its most urgent status")
	_world.pins["r1"] = [Vector2i(8840, 5674)]
	s.remove_selected()
	assert_eq(_world.removed.back().has(Vector2i(8840, 5674)), false, "pinned tiles are not passed on")
	assert_eq(entry.call(Vector2i(8841, 5675)).status, "missing", "snapshot updated after the removal")
	assert_true(s.status_label.text.begins_with("Entfernt: "), s.status_label.text)


func test_overview_textures_are_bounded_and_loaded_a_few_per_frame() -> void:
	_world.overview_present = true
	var img := Image.create(4, 4, false, Image.FORMAT_RGB8)
	for x in 40:
		for y in 40:
			_world.overview["10/%d/%d" % [500 + x, 300 + y]] = img
	var s: MenuScreen = await _push(MapScreen)
	var map: TileMapView = s.map
	map.center = Vector2(8480, 5120)
	map.zoom = 3.0
	map._loads_left = 1000
	for x in 40:
		for y in 40:
			map._overview_texture(10, 500 + x, 300 + y)
	assert_eq(map._textures.size(), TileMapView.TEXTURE_CACHE, "least recently used rasters dropped")
	assert_true(map._overview_texture(10, -1, 3) == null and map._overview_texture(6, 64, 0) == null, "outside the grid")
	map._loads_left = 0
	assert_true(map._overview_texture(10, 501, 301) == null, "no loads left this frame: later")
	# Whatever the window and zoom: the rasters of one view fit the cache (no evict/reload loop).
	assert_true(TileMapView.MAX_RASTERS < TileMapView.TEXTURE_CACHE)
	for px in [Vector2(1920, 1080), Vector2(2560, 1440), Vector2(800, 500)]:
		for z in [0.25, 0.6, 2.0, 5.9, 6.0, 9.0, 16.0, 96.0]:
			var r := TileMapView.overview_rasters(Rect2(Vector2(8000, 5000), px / z), z)
			if not r.is_empty():
				var n: int = (r.to.x - r.from.x + 1) * (r.to.y - r.from.y + 1)
				assert_true(n <= TileMapView.MAX_RASTERS, "%s at %s px/tile: %d rasters" % [px, z, n])
	var hd := TileMapView.overview_rasters(Rect2(Vector2(8000, 5000), Vector2(2560, 1440) / 6.0), 6.0)
	assert_eq(hd.level, 6, "too many z10 rasters for 1440p at 6 px/tile: the z6 level instead")
	assert_eq(TileMapView.overview_rasters(Rect2(Vector2(8000, 5000), Vector2(1920, 1080) / 16.0), 16.0).level, 10)


func test_settings_from_the_pause_menu_have_no_diagnostics() -> void:
	var stack := _stack()
	var s: MenuScreen = preload("res://menu/settings_screen.gd").new()
	s.data = _world
	s.show_mods = false
	stack.push(s)
	await tree.process_frame
	var labels := []
	_collect_button_texts(s._pages.world, labels)
	assert_false(labels.has("Diagnose öffnen"), "diagnostics only in the main menu")


func _collect_button_texts(node: Node, out: Array) -> void:
	for c in node.get_children():
		if c is Button:
			out.append(c.text)
		_collect_button_texts(c, out)
