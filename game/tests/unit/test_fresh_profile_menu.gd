extends "res://tests/framework/test_case.gd"
## A new player (ADR 0019 §4.2): empty profile, first sync succeeds, no tile installed yet. The
## head + index are the map data, so the real home screen must enable Fahren and Karte and Fahren
## must reach the line picker (tiles download on demand from there). Driven through the real main
## menu, its own background sync and a key press on the entry — not open_lines().

const CdnFixture := preload("res://tests/framework/cdn_fixture.gd")
const WorldSyncScript := preload("res://world/cdn/world_sync.gd")
const LinePicker := preload("res://menu/line_picker.gd")
const MapScreen := preload("res://menu/map_screen.gd")
const WorldErrorScreen := preload("res://menu/world_error_screen.gd")
const ROOT := "user://fresh-profile/1"

var _saved := {}


func before_each() -> void:
	_clean()
	_saved = game().settings.duplicate()
	game().set_setting("mods_allow_network", false)


func after_each() -> void:
	game().set_setting("mods_allow_network", _saved["mods_allow_network"])
	WorldData.override = null
	_clean()


func _clean() -> void:
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://fresh-profile"))
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://fresh-cdn"))
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://fresh-cdn2"))


func _key(code: Key) -> void:
	for pressed in [true, false]:
		var e := InputEventKey.new()
		e.keycode = code
		e.physical_keycode = code
		e.pressed = pressed
		tree.root.push_input(e)
		await tree.process_frame


func test_first_sync_enables_fahren_and_reaches_the_line_picker() -> void:
	var cdn := CdnFixture.new(ProjectSettings.globalize_path("user://fresh-cdn"))
	cdn.add_region(fixture_tile_dir("mini-region"))
	var ws: Node = add_to_tree(WorldSyncScript.new())
	ws.configure({"url": cdn.publish(), "dev": true, "root": ROOT, "note": ""})
	ws.set_backoff(0.01)
	await ws.wait_local()
	assert_eq(ws.index(), null, "fresh profile: no local index")
	WorldData.override = WorldData.Live.new(ws)
	var synced := [false]
	ws.synced.connect(func(): synced[0] = true)
	var menu: Control = load("res://menu/main_menu.tscn").instantiate()
	add_to_tree(menu)  # its _ready starts the background sync (main_menu.check_data)
	# Banner text when the sync starts: a fast sync is over before the next frame, so not by polling.
	var banners := {}
	if ws.state().syncing:
		banners[menu.home.banner.text] = true
	WorldData.override.sync_started.connect(func(): banners[menu.home.banner.text] = true)
	var until := Time.get_ticks_msec() + 20000
	while not synced[0] and Time.get_ticks_msec() < until:
		await tree.process_frame
	await tree.process_frame
	assert_true(synced[0], "the menu's own sync succeeded: %s" % [ws.state()])
	assert_eq(banners.keys(), ["Kartendaten werden heruntergeladen …"], "banner during the first sync")
	assert_true(ws.store().installed_ids().is_empty(), "no tile installed")
	assert_true(ws.has_data(), "head + index are the data")
	var fahren: Button = menu.home.entry("Fahren")
	assert_false(fahren.disabled, "Fahren enabled after the first sync")
	assert_false(menu.home.entry("Karte").disabled, "Karte enabled after the first sync")
	assert_false(menu.home.banner.visible, "no 'Kartendaten fehlen' banner: %s" % menu.home.banner.text)
	fahren.grab_focus()
	await _key(KEY_ENTER)  # a disabled button ignores this; pressed.emit() would not
	await tree.process_frame
	assert_true(menu.stack.top_screen() is LinePicker, "Fahren opened the line picker")
	# Karte with zero installed tiles opens and reports the cache, not an error.
	await _key(KEY_ESCAPE)
	var karte: Button = menu.home.entry("Karte")
	karte.grab_focus()
	await _key(KEY_ENTER)
	await tree.process_frame
	var map: MenuScreen = menu.stack.top_screen()
	assert_true(map is MapScreen, "Karte opened the map")
	assert_true(map.status_label.text.begins_with("Speicher:"), "map footer: %s" % map.status_label.text)


## A restart right after that first sync, now offline, still without a tile: the recent last_sync
## must not skip the menu's sync (main_menu.check_data), and the failed sync shows the error.
func test_offline_restart_without_tiles_shows_the_error() -> void:
	var cdn := CdnFixture.new(ProjectSettings.globalize_path("user://fresh-cdn"))
	cdn.add_region(fixture_tile_dir("mini-region"))
	var first: Node = add_to_tree(WorldSyncScript.new())
	first.configure({"url": cdn.publish(), "dev": true, "root": ROOT, "note": ""})
	await first.sync()
	assert_true(first.has_data())
	first.queue_free()
	var ws: Node = add_to_tree(WorldSyncScript.new())
	# Offline = the source dir does not exist yet (it appears below, "back online").
	ws.configure({"url": "file://" + ProjectSettings.globalize_path("user://fresh-cdn2") + "/", "dev": true,
		"root": ROOT, "note": ""})
	ws.set_backoff(0.01)
	await ws.wait_local()
	assert_true(ws.state().last_sync > 0, "synced moments ago")
	WorldData.override = WorldData.Live.new(ws)
	var failed := [false]
	ws.failed.connect(func(_r): failed[0] = true)
	var menu: Control = load("res://menu/main_menu.tscn").instantiate()
	add_to_tree(menu)
	var until := Time.get_ticks_msec() + 20000
	while not failed[0] and Time.get_ticks_msec() < until:
		await tree.process_frame
	await tree.process_frame
	assert_true(failed[0], "the menu synced although the last sync is recent")
	assert_true(menu.home.entry("Fahren").disabled, "Fahren disabled offline without a tile")
	var err: MenuScreen = menu.stack.top_screen()
	assert_true(err is WorldErrorScreen, "error screen")
	# Back online: "Erneut versuchen" syncs at once (the failed attempt just now must not throttle
	# it to RESYNC_AFTER) and the screen closes.
	var back := CdnFixture.new(ProjectSettings.globalize_path("user://fresh-cdn2"))
	back.add_region(fixture_tile_dir("mini-region"))
	back.publish()
	var synced := [false]
	ws.synced.connect(func(): synced[0] = true)
	err.retry_button.grab_focus()
	await _key(KEY_ENTER)
	until = Time.get_ticks_msec() + 20000
	while not synced[0] and Time.get_ticks_msec() < until:
		await tree.process_frame
	await tree.process_frame
	assert_true(synced[0], "retry synced: %s" % [ws.state()])
	assert_true(menu.stack.top_screen() == menu.home, "error screen closed")
	assert_false(menu.home.entry("Fahren").disabled, "Fahren enabled again")
