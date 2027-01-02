extends SceneTree
## Screenshots of the map data menus (ADR 0019 §5) against the in-memory data layer, for reviews:
##   godot --path game --script res://tests/menu_shots.gd -- <out dir>
## Needs a real renderer (display :0). One PNG per screen.

const FakeWorld := preload("res://tests/framework/fake_world_data.gd")

var out := "/tmp/menu-shots"


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() > 0:
		out = args[0]
	DirAccess.make_dir_recursive_absolute(out)
	_run.call_deferred()


func _fake() -> WorldData:
	var w: WorldData = FakeWorld.new()
	# The Linz build area (90 tiles) with every status once.
	for y in range(5670, 5679):
		for x in range(8838, 8848):
			w.statuses[Vector2i(x, y)] = "missing"
	for t in [Vector2i(8841, 5673), Vector2i(8842, 5673), Vector2i(8843, 5673), Vector2i(8841, 5674),
			Vector2i(8842, 5674), Vector2i(8843, 5674), Vector2i(8841, 5675), Vector2i(8842, 5675), Vector2i(8843, 5675)]:
		w.statuses[t] = "current"
	w.statuses[Vector2i(8844, 5674)] = "outdated"
	w.statuses[Vector2i(8844, 5675)] = "pending"
	w.statuses[Vector2i(8840, 5676)] = "retired"
	w.statuses[Vector2i(8847, 5678)] = "too_new"
	w.pins["r1148642"] = [Vector2i(8842, 5674), Vector2i(8843, 5674)]
	return w


func _shot(name: String) -> void:
	for i in 6:
		await process_frame
	var img := root.get_texture().get_image()
	img.save_png(out.path_join(name + ".png"))
	print("saved ", out.path_join(name + ".png"))


## The hint about a newer version (ADR 0021): home, notes, settings.
func _update_shots(menu: Control) -> void:
	var updates: UpdateCheck = root.get_node("Game").updates
	var real_settings := updates.settings
	updates.settings = real_settings.merged({"update_channel": "test"}, true)  # fits the version below
	updates.status = UpdateCheck.AVAILABLE
	updates.latest = {"version": "0.4.0-test.113", "build": 113, "channel": "test", "page": UpdateCheck.DOWNLOAD_PAGE,
		"notes": "- Tunnels: leave out the outer skin where the ground buries it (#78)\n- Passengers: people stand still while the game is paused (#82)"}
	updates.changed.emit()
	await _shot("20-home-update")
	menu.open_update()
	await _shot("21-update")
	menu.stack.pop()
	var settings: MenuScreen = menu.open_settings()
	settings.show_category("updates")
	await _shot("22-einstellungen-updates")
	menu.stack.pop()
	updates.status = UpdateCheck.UNVERIFIABLE
	updates.changed.emit()
	await _shot("23-home-nicht-pruefbar")
	updates.status = UpdateCheck.OFF
	updates.changed.emit()
	updates.settings = real_settings


func _run() -> void:
	root.size = Vector2i(1280, 720)
	var w := _fake()
	WorldData.override = w
	var menu: Control = load("res://menu/main_menu.tscn").instantiate()
	root.add_child(menu)
	await _shot("01-home")
	await _update_shots(menu)

	var map: MenuScreen = menu.open_map()
	await process_frame
	map.show_tile(Vector2i(8844, 5674))
	await _shot("02-karte")
	map.map.zoom = 3.0
	await _shot("03-karte-weit")
	menu.stack.pop()

	var settings: MenuScreen = menu.open_settings()
	settings.show_category("world")
	await _shot("04-einstellungen-karte")
	var diag: MenuScreen = settings.open_diagnostics()
	await diag.check_now()
	await _shot("05-diagnose")
	diag.ask_clear()
	await _shot("06-cache-leeren")
	menu.stack.pop_to_root()

	var picker: MenuScreen = menu.open_lines()
	for i in 600:
		if picker._loading == 0 and not picker.shown.is_empty():
			break
		await process_frame
	await _shot("09-fahren")
	picker.only_drivable.button_pressed = false
	picker.search.text = "38"
	picker.refresh_lines()
	picker.lines_list.select(0)
	await _shot("10-fahren-suche")
	var page: MenuScreen = picker.open_selected()
	await _shot("11-linie")
	var bus: MenuScreen = page.go_on()
	for i in 40:
		await process_frame
	await _shot("12-bus")
	menu.stack.pop_to_root()

	var mods: MenuScreen = menu.open_mods()  # the real mod index if the network is allowed
	for i in 600:
		if not mods._loading and mods._list.item_count > 0:
			break
		await process_frame
	for i in mods._list.item_count:
		if not mods._list.get_item_text(i).contains("[im Spiel]"):
			mods._list.select(i)
			mods._show_details()
			break
	await _shot("13-mods")
	menu.stack.pop_to_root()

	# Offline with data: warning banner. No data: error screen.
	w.st.online = false
	w.st.error = "Zeitüberschreitung"
	menu.home.update_data_state()
	await _shot("07-home-offline")
	w.st.has_data = false
	menu.home.update_data_state()
	menu.open_data_error("Zeitüberschreitung beim Laden von latest/index-1.json")
	await _shot("08-kartendaten-fehlen")
	quit()
