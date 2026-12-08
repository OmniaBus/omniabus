extends "res://tests/framework/test_case.gd"
## A new player (ADR 0019 §4.2): empty profile, first sync succeeds, no tile installed yet. The
## head + index are the map data, so the real home screen must enable Fahren and Karte and Fahren
## must reach the line picker (tiles download on demand from there). Driven through the real main
## menu, its own background sync and a key press on the entry — not open_lines().

const CdnFixture := preload("res://tests/framework/cdn_fixture.gd")
const WorldSyncScript := preload("res://world/cdn/world_sync.gd")
const LinePicker := preload("res://menu/line_picker.gd")
const MapScreen := preload("res://menu/map_screen.gd")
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
	var until := Time.get_ticks_msec() + 20000
	while not synced[0] and Time.get_ticks_msec() < until:
		await tree.process_frame
	await tree.process_frame
	assert_true(synced[0], "the menu's own sync succeeded: %s" % [ws.state()])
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
