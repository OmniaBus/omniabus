extends "res://tests/framework/test_case.gd"
## Menu navigation end to end (docs/ui/menu-guidelines.md): every screen of the main menu and the
## pause menu is reachable, uses the scaffold, and back / Esc / gamepad B always return to the
## screen that opened it with the focus on the opener.

const PAUSE := preload("res://menu/pause_menu.gd")
var _saved := {}


func before_each() -> void:
	_saved = game().settings.duplicate()
	game().set_setting("mods_allow_network", false)  # no network in tests
	set_env("HOME", ProjectSettings.globalize_path("user://no_home"))
	set_env("OMNIABUS_TILE", fixture_tile_dir())


func after_each() -> void:
	for key in ["mods_allow_network", "time_mode", "fixed_time"]:
		game().set_setting(key, _saved[key])
	tree.paused = false


func _esc() -> void:
	var e := InputEventKey.new()
	e.keycode = KEY_ESCAPE
	e.physical_keycode = KEY_ESCAPE
	e.pressed = true
	tree.root.push_input(e)
	await tree.process_frame


func _gamepad(button: JoyButton) -> void:
	var e := InputEventJoypadButton.new()
	e.button_index = button
	e.pressed = true
	tree.root.push_input(e)
	await tree.process_frame


func _menu() -> Control:
	var menu: Control = load("res://menu/main_menu.tscn").instantiate()
	add_to_tree(menu)
	await tree.process_frame
	await tree.process_frame
	return menu


func _focus() -> Control:
	return tree.root.gui_get_focus_owner()


func test_home_lists_the_entries_and_has_no_back() -> void:
	var menu := await _menu()
	var texts: Array = menu.home.entries.get_children().map(func(b): return b.text)
	var expected := ["Fahren", "Linien", "Welt ansehen", "Mods"]
	for offer: Dictionary in RegionDownload.offers():  # curated regions not on this computer
		expected.append("%s herunterladen" % offer.name)
	expected.append_array(["Einstellungen", "Beenden"])
	assert_eq(texts, expected)
	assert_false(menu.home.back_button.visible, "no back on the home screen")
	assert_true(_focus() == menu.home.entry("Fahren"), "first entry focused")
	await _esc()
	assert_eq(menu.stack.depth(), 1, "Esc on the home screen stays there")


func test_every_entry_opens_a_screen_and_back_returns() -> void:
	var menu := await _menu()
	for name in ["Fahren", "Linien", "Welt ansehen", "Mods", "Einstellungen"]:
		var entry: Button = menu.home.entry(name)
		entry.grab_focus()
		entry.pressed.emit()
		await tree.process_frame
		var screen: MenuScreen = menu.stack.top_screen()
		assert_true(screen != menu.home, "%s opens a screen" % name)
		assert_false(menu.home.visible, "%s: home hidden" % name)
		assert_true(screen.back_button.visible and not screen.back_button.disabled, "%s: back button" % name)
		assert_eq(screen.back_button.text, "‹  Zurück", "%s: back label" % name)
		assert_false(screen.title.is_empty(), "%s: title" % name)
		var focus := _focus()
		assert_true(focus != null and screen.is_ancestor_of(focus), "%s: focus inside the screen" % name)
		await tree.process_frame
		await _esc()
		await tree.process_frame
		assert_eq(menu.stack.depth(), 1, "%s: Esc returns" % name)
		assert_true(menu.home.visible)
		assert_true(_focus() == entry, "%s: focus back on its entry" % name)


func test_back_button_and_gamepad_b_return_too() -> void:
	MenuStack.ensure_gamepad_actions()
	var menu := await _menu()
	var s: MenuScreen = menu.open_settings()
	await tree.process_frame
	s.back_button.pressed.emit()
	assert_eq(menu.stack.depth(), 1, "back button")
	menu.open_mods()
	await tree.process_frame
	await _gamepad(JOY_BUTTON_B)
	assert_eq(menu.stack.depth(), 1, "gamepad B")


func test_start_place_search_and_primary() -> void:
	var menu := await _menu()
	var s: MenuScreen = menu.open_start_place()
	await tree.process_frame
	assert_true(_focus() == s.search, "search focused")
	assert_true(s.primary_button.visible and s.primary_button.text == "Losfahren")
	s.search.text = "zzzz-nothing"
	s.search.text_changed.emit(s.search.text)
	assert_true(s.primary_button.disabled, "nothing to start")
	assert_true(s.status_label.text.contains("Kein Startort"), s.status_label.text)
	s.search.text = ""
	s.search.text_changed.emit("")
	assert_true(s.shown.size() > 0, "fixture tile places listed")
	assert_true(s.bus.item_count >= 1, "bus choice")


func test_welt_ansehen_starts_a_place_in_fly_mode() -> void:
	var menu := await _menu()
	var s: MenuScreen = menu.open_fly()
	await tree.process_frame
	assert_eq(s.title, "Welt ansehen")
	assert_eq(s.primary_button.text, "Losfliegen")
	assert_true(s.chosen_place().is_empty(), "nothing selected: nothing to start")
	s.list.select(0)
	var place: Dictionary = s.chosen_place()
	assert_true(place.get("fly", false), "the place starts in fly mode")
	assert_false(s.shown[0].has("fly"), "the catalogue's place stays unmarked")
	var drive: MenuScreen = menu.open_start_place()
	await tree.process_frame
	drive.list.select(0)
	assert_false(drive.chosen_place().has("fly"), "Fahren starts in the bus")


func test_settings_categories_and_date_time_screen() -> void:
	var menu := await _menu()
	var s: MenuScreen = menu.open_settings()
	await tree.process_frame
	assert_eq(s._tabs.keys(), ["display", "graphics", "time", "audio", "mods"])
	assert_true(_focus() == s._tabs.display, "first category focused")
	s._tabs.graphics.grab_focus()  # moving onto a category shows it
	assert_true(s._pages.graphics.visible and not s._pages.display.visible)
	s.show_category("time")
	var dt: MenuScreen = s.open_date_time()
	await tree.process_frame
	assert_eq(menu.stack.depth(), 3)
	assert_eq(dt.title, "Datum und Uhrzeit")
	await _esc()
	assert_eq(menu.stack.depth(), 2, "back cancels the date and time screen")
	assert_true(_focus() == null or s.is_ancestor_of(_focus()))
	dt = s.open_date_time()
	await tree.process_frame
	dt.picker.set_iso("2026-12-24T18:00:00")
	dt.primary_button.pressed.emit()
	assert_eq(menu.stack.depth(), 2, "Übernehmen goes back")
	assert_eq(game().settings.fixed_time, "2026-12-24T18:00:00")
	assert_eq(game().settings.time_mode, "fixed")
	assert_true(s._rows.fixed_time_button.text.contains("24.12.2026"), s._rows.fixed_time_button.text)


func test_mods_settings_moved_into_settings() -> void:
	var menu := await _menu()
	var s: MenuScreen = menu.open_settings()
	s.show_category("mods")
	var cb: CheckButton = s._rows.mods_allow_network
	cb.button_pressed = true
	assert_true(game().settings.mods_allow_network)
	cb.button_pressed = false
	assert_false(game().settings.mods_allow_network)


func test_pause_menu_esc_settings_back_resume() -> void:
	MenuStack.ensure_gamepad_actions()
	var p: CanvasLayer = PAUSE.new()
	add_to_tree(p)
	await tree.process_frame
	assert_false(p.visible)
	await _esc()
	assert_true(p.visible and tree.paused, "Esc pauses")
	await tree.process_frame
	assert_true(_focus() == p.pause_screen.entries.get_child(0), "Weiterfahren focused")
	assert_eq(p.pause_screen.back_button.text, "‹  Weiterfahren")
	var s: MenuScreen = p.open_settings()
	await tree.process_frame
	assert_false(s._tabs.has("mods"), "no mod settings while driving")
	await _esc()
	assert_eq(p.stack.depth(), 1, "Esc leaves the settings")
	assert_true(p.visible and tree.paused, "still paused")
	await _esc()
	assert_false(p.visible or tree.paused, "Esc on the pause screen resumes")
	await _gamepad(JOY_BUTTON_START)
	assert_true(p.visible and tree.paused, "Start pauses")
	await _gamepad(JOY_BUTTON_B)
	assert_false(p.visible or tree.paused, "B resumes")
	await _gamepad(JOY_BUTTON_START)
	p.open_settings()
	await _gamepad(JOY_BUTTON_START)
	assert_false(p.visible or tree.paused, "Start resumes from any pause screen")
	assert_eq(p.stack.depth(), 1, "and the next pause starts at the root")


func test_no_pause_while_the_loading_screen_is_up() -> void:
	MenuStack.ensure_gamepad_actions()
	var p: CanvasLayer = PAUSE.new()
	add_to_tree(p)
	await tree.process_frame
	game().loading = true  # what Game.start_at sets while the world loads behind the loading screen
	await _esc()
	await _gamepad(JOY_BUTTON_START)
	game().loading = false
	assert_false(p.visible, "neither Esc nor Start opens the pause menu while loading")
	assert_false(tree.paused, "and nothing paused or resumed the tree")
	await _esc()
	assert_true(p.visible and tree.paused, "Esc pauses again after the load")


func test_home_shows_a_game_notice_over_the_hints() -> void:
	var menu := await _menu()
	var home: MenuScreen = menu.home
	home._notice = {"text": "Die Karte konnte nicht geladen werden.", "tone": "error"}
	home.set_status(home._notice.text, "error")
	home.entry("Linien").grab_focus()
	assert_eq(home.status_label.text, "Die Karte konnte nicht geladen werden.", "focus hint does not hide the notice")
	menu.open_settings()
	await tree.process_frame
	await _esc()
	home.entry("Mods").grab_focus()
	assert_eq(home.status_label.text, "Busse und Erweiterungen installieren", "notice gone after leaving the home screen")
	if game().has_method("take_menu_notice"):
		game().menu_notice = {"text": "Fehler beim Laden", "tone": "error"}
		menu.open_settings()
		await tree.process_frame
		await _esc()
		assert_eq(home.status_label.text, "Fehler beim Laden", "Game.take_menu_notice() shown on return")
