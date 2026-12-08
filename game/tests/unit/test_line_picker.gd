extends "res://tests/framework/test_case.gd"
## Fahren (ADR 0019 §5.2/5.3): line picker (filters, status chips, "neu"), line page (info,
## directions, size, offline pin, start at the first stop) and bus page (buses, turntable,
## Losfahren), against the Testland catalogue and the in-memory data layer; LineHistory.

const Fixture := preload("res://tests/unit/fixtures/catalogue_fixture.gd")
const FakeWorld := preload("res://tests/framework/fake_world_data.gd")
const Picker := preload("res://menu/line_picker.gd")
const LinePage := preload("res://menu/line_page.gd")
const BusPage := preload("res://menu/bus_page.gd")
const DIR := "user://catalogue_picker_test"
const T1_TILES := [Vector2i(8829, 5695), Vector2i(8829, 5696)]

var _world: WorldData
var _started: Array = []
var _saved := {}


func before_each() -> void:
	_saved = game().settings.duplicate()
	set_env("HOME", ProjectSettings.globalize_path("user://no_home"))
	set_env("OMNIABUS_TILE", fixture_tile_dir())
	game().set_setting("mods_allow_network", false)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(LineHistory.PATH))
	Fixture.write(DIR, {"XT": Fixture.testland()})
	_world = FakeWorld.new()
	_world.catalogue_path = ProjectSettings.globalize_path(DIR)
	_world.add_tiles(T1_TILES, "current")
	WorldData.override = _world
	_started.clear()


func after_each() -> void:
	Fixture.remove(DIR)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(LineHistory.PATH))
	for key in ["mods_allow_network", "vehicle", "world_countries"]:
		game().set_setting(key, _saved[key])
	WorldData.override = null


func _stack() -> MenuStack:
	var root := Control.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_to_tree(root)
	var stack := MenuStack.new()
	root.add_child(stack)
	return stack


func _picker() -> MenuScreen:
	var p: MenuScreen = Picker.new()
	p.data = _world
	p.start = func(place: Dictionary) -> void: _started.append(place)
	_stack().push(p)
	await _settle(p)
	return p


func _settle(p: MenuScreen) -> void:
	for i in 1200:
		if p._loading == 0 and not p.status_label.text.ends_with("…"):
			break
		await tree.process_frame
	await tree.process_frame


func _rows(p: MenuScreen) -> Array:
	return range(p.lines_list.item_count).map(func(i): return p.lines_list.get_item_text(i))


func _refs(p: MenuScreen) -> Array:
	return p.shown.map(func(l): return l.ref)


func _select(p: MenuScreen, ref: String) -> void:
	var i: int = _refs(p).find(ref)
	assert_true(i >= 0, "line %s listed" % ref)
	p.lines_list.select(i)
	p.lines_list.item_selected.emit(i)


func test_picker_lists_drivable_lines_with_chips() -> void:
	var p := await _picker()
	assert_eq(p.title, "Fahren")
	assert_eq(p.tree.get_root().get_child(0).get_text(0), "XT-Land  (3)")
	assert_eq(_refs(p), ["T1"], "only drivable lines by default")
	assert_true(_rows(p)[0].begins_with("T1  Testhausen Süd ↔ Testhausen Nord  ·  Testhausen"), _rows(p)[0])
	assert_true(_rows(p)[0].ends_with("offline ✓"), _rows(p)[0])
	assert_true(p.lines_list.get_item_icon(0) != null, "line colour badge")
	assert_false(p.next_button.disabled, "the only line is preselected")
	p.only_drivable.button_pressed = false
	assert_eq(_refs(p), ["7", "17", "T1"], "all lines, ref order")
	assert_true(_rows(p)[0].contains("nicht verfügbar · OSM-Route unvollständig ⚠"), _rows(p)[0])
	assert_true(p.status_label.text.contains(Fixture.SNAPSHOT))


func test_download_size_chip_and_offline() -> void:
	_world.statuses[T1_TILES[1]] = "missing"
	var p := await _picker()
	assert_true(_rows(p)[0].ends_with("↓ 6 MB, davon 3 MB lokal"), _rows(p)[0])
	_world.statuses[T1_TILES[0]] = "outdated"
	p._on_data_changed()
	assert_true(_rows(p)[0].ends_with("↓ 6 MB"), "outdated parts are not local in the current version: " + _rows(p)[0])
	_world.st.online = false
	p._on_data_changed()
	assert_eq(_refs(p), [], "offline: a line that needs a download is not drivable")
	assert_true(p.status_label.text.contains("Nur fahrbare"), p.status_label.text)
	p.only_drivable.button_pressed = false
	assert_true(_rows(p)[2].contains("Download nötig — offline"), _rows(p)[2])


func test_filters_mode_offline_and_sort() -> void:
	var p := await _picker()
	p.only_drivable.button_pressed = false
	p.mode.select(2)  # O-Bus
	p.mode.item_selected.emit(2)
	assert_eq(_refs(p), ["17"])
	p.mode.select(0)
	p.mode.item_selected.emit(0)
	p.only_offline.button_pressed = true
	assert_eq(_refs(p), ["T1"])
	p.only_offline.button_pressed = false
	p.sort.select(2)  # length
	p.sort.item_selected.emit(2)
	assert_eq(_refs(p), ["7", "17", "T1"], "longest first")
	p.sort.select(1)  # name
	p.sort.item_selected.emit(1)
	assert_eq(_refs(p), ["7", "T1", "17"], "Bus 7, Bus T1, O-Bus 17")
	p.search.text = "grundberg"
	p.refresh_lines()
	assert_eq(_refs(p), ["7"])
	await p.select_region("XT", 1)
	p.sort.select(0)
	p.search.text = ""
	p.refresh_lines()
	assert_eq(_refs(p), ["17", "T1"], "Testhausen")


func test_lines_drivable_since_the_last_visit_are_new() -> void:
	_world.statuses[T1_TILES[0]] = "too_new"
	var p := await _picker()
	assert_eq(_refs(p), [], "T1 not drivable yet")
	_world.statuses[T1_TILES[0]] = "current"
	var again := await _picker()
	assert_eq(_refs(again), ["T1"])
	assert_true(_rows(again)[0].ends_with("· neu"), _rows(again)[0])
	again.only_new.button_pressed = true
	assert_eq(_refs(again), ["T1"])
	var third := await _picker()
	assert_false(_rows(third)[0].ends_with("· neu"), "new only once")


func test_without_a_catalogue_lines_are_not_available_yet() -> void:
	_world.catalogue_path = ""
	var p := await _picker()
	assert_true(p.status_label.text.begins_with("Linien noch nicht verfügbar"), p.status_label.text)
	assert_eq(p.lines_list.item_count, 0)
	assert_true(p.next_button.disabled)


func test_kept_picker_without_catalogue_is_rebuilt_once_one_exists() -> void:
	_world.catalogue_path = ""
	var menu: Control = load("res://menu/main_menu.tscn").instantiate()
	add_to_tree(menu)
	await tree.process_frame
	var first: MenuScreen = menu.open_lines()
	await tree.process_frame
	assert_true(first.status_label.text.begins_with("Linien noch nicht verfügbar"))
	menu.stack.pop()
	_world.catalogue_path = ProjectSettings.globalize_path(DIR)  # a sync brought the catalogue
	var second: MenuScreen = menu.open_lines()
	assert_true(second != first and second.catalogue != null, "a new picker with the catalogue")
	await _settle(second)
	assert_eq(_refs(second), ["T1"])


func test_bus_page_keeps_the_model_when_nothing_changed() -> void:
	set_env("OMNIABUS_BUS", "")
	var page: MenuScreen = BusPage.new()
	_stack().push(page)
	await tree.process_frame
	var model: Node = page._model
	page.on_shown()  # back from the mod browser
	assert_true(page._model == model, "same bus and version: no reload")


func test_bus_page_turntable_shows_the_vertex_colours() -> void:
	set_env("OMNIABUS_BUS", "")
	# The imported model's materials are cached and shared: switch the flag off first, so only
	# the bus page can have switched it on again.
	var probe := (load(BusPage.BUILTIN_MODEL) as PackedScene).instantiate()
	var coloured: Array[BaseMaterial3D] = []
	for mi in probe.find_children("*", "MeshInstance3D", true, false):
		var mesh := (mi as MeshInstance3D).mesh
		for i in mesh.get_surface_count():
			var mat := mesh.surface_get_material(i) as BaseMaterial3D
			if mat and mesh.surface_get_format(i) & Mesh.ARRAY_FORMAT_COLOR:
				mat.vertex_color_use_as_albedo = false
				coloured.append(mat)
	probe.free()
	assert_true(coloured.size() > 0, "the bus model carries COLOR_0")
	var page: MenuScreen = BusPage.new()
	_stack().push(page)
	await tree.process_frame
	for mat in coloured:
		assert_true(mat.vertex_color_use_as_albedo, "paint colours from COLOR_0 on the turntable")


func test_world_countries_narrow_the_catalogue() -> void:
	var yy := Fixture.testland()
	yy.cc = "YY"
	Fixture.write(DIR, {"XT": Fixture.testland(), "YY": yy})
	game().set_setting("world_countries", ["YY"])
	var p := await _picker()
	assert_eq(p.tree.get_root().get_child_count(), 1)
	assert_eq(p._cc, "YY")


func test_line_page_info_directions_pin_and_start() -> void:
	LineHistory.record_drive("r3000", 1796700000)
	LineHistory.record_drive("r3000", 1796800000)
	var p := await _picker()
	var page: MenuScreen = p.open_selected()
	await tree.process_frame
	assert_eq(page.title, "Linie T1 — Bus T1")
	assert_eq(page.direction.item_count, 2)
	assert_eq(page.direction.get_item_text(0), "→ Testhausen Nord")
	var info: String = page.info.text
	for want in ["Start: Testhausen Süd", "Länge: 0,1 km", "Haltestellen: 2", "Fahrzeit: etwa 5 min", "Höhenmeter: —",
			"schon gefahren (2×, zuletzt", "Testbus GmbH · Testverbund"]:
		assert_true(info.contains(want), "%s in %s" % [want, info])
	assert_true(page.size_label.text.begins_with("Offline verfügbar ✓"), page.size_label.text)
	assert_eq(page.map.highlight, [T1_TILES[0], T1_TILES[1]] as Array[Vector2i])
	assert_eq(page.map.stops.size(), 2)
	assert_false(page.warning.visible)
	page.direction.select(1)
	page.direction.item_selected.emit(1)
	assert_true(page.info.text.contains("Start: Testhausen Nord"))
	var place: Dictionary = page.start_place()
	assert_eq([place.kind, place.line, place.cc, place.variant, place.ref, place.towards, place.name, place.region],
			["line", "r3000", "XT", 3002, "T1", "Testhausen Süd", "Testhausen Nord", "Testhausen"])
	# Offline pin: the union of both directions' tiles.
	assert_eq(page.pin_button.text, "Offline verfügbar machen")
	page.toggle_pin()
	assert_true(_world.is_pinned("r3000"))
	assert_eq(_world.pins.r3000.size(), 2)
	assert_eq(page.pin_button.text, "Offline entfernen")
	page.toggle_pin()
	assert_false(_world.is_pinned("r3000"))
	var bus: MenuScreen = page.go_on()
	await tree.process_frame
	assert_true(bus != null and bus.place.variant == 3002, "Weiter → bus page with the start place")


func test_line_page_refuses_unavailable_and_offline_downloads() -> void:
	var p := await _picker()
	p.only_drivable.button_pressed = false
	_select(p, "7")
	var page: MenuScreen = p.open_selected()
	await tree.process_frame
	assert_true(page.warning.visible, "OSM route incomplete")
	assert_eq(page.warning_link.uri, "https://www.openstreetmap.org/relation/4001")
	assert_true(page.next_button.disabled, "not built: no start")
	assert_true(page.pin_button.disabled)
	assert_true(page.status_label.text.contains("noch nicht gebaut"), page.status_label.text)
	assert_eq(page.go_on(), null)
	page.stack.pop()
	_world.statuses[T1_TILES[1]] = "missing"
	_world.st.online = false
	p._on_data_changed()
	_select(p, "T1")
	page = p.open_selected()
	await tree.process_frame
	assert_true(page.next_button.disabled, "offline and needs a download")
	assert_true(page.size_label.text.contains("keine Verbindung"))
	_world.st.online = true
	page.on_shown()
	assert_false(page.next_button.disabled)
	assert_true(page.size_label.text.begins_with("Download: 6 MB, davon 3 MB lokal"), page.size_label.text)


func test_est_minutes_rounds_to_five() -> void:
	assert_eq(LinePage.est_minutes(60), 5)
	assert_eq(LinePage.est_minutes(4400), 15, "line 38: 4.4 km ≈ 13 min → 15")
	assert_eq(LinePage.est_minutes(8200), 25)


func test_bus_page_lists_buses_turns_and_starts() -> void:
	set_env("OMNIABUS_BUS", "")  # run_tests.sh forces a bus
	var stack := _stack()
	var page: MenuScreen = BusPage.new()
	page.place = {"kind": "line", "line": "r3000", "variant": 3001, "ref": "T1", "towards": "Testhausen Nord",
		"name": "Testhausen Süd"}
	page.start = func(place: Dictionary) -> void: _started.append(place)
	stack.push(page)
	await tree.process_frame
	assert_true(page.list.item_count >= 1, "the default bus at least")
	assert_true(page.name_label.text.length() > 0)
	assert_true(page.meta_label.text.contains("Lizenz"), page.meta_label.text)
	assert_true(page.status_label.text.contains("Testhausen Süd, Linie T1, Richtung Testhausen Nord"), page.status_label.text)
	assert_eq(page.pivot.get_child_count(), 1, "a model on the turntable")
	var before: float = page.pivot.rotation.y
	var press := InputEventMouseButton.new()
	press.button_index = MOUSE_BUTTON_LEFT
	press.pressed = true
	page._on_turntable_input(press)
	var drag := InputEventMouseMotion.new()
	drag.relative = Vector2(50, 0)
	page._on_turntable_input(drag)
	assert_near(page.pivot.rotation.y - before, 0.5, 1e-4, "dragging turns the bus")
	page.go()
	assert_eq(_started.size(), 1)
	assert_eq(_started[0].variant, 3001)
	assert_eq(game().settings.vehicle, page.vehicles[page.list.get_selected_items()[0]].id, "the bus is remembered")


func test_bus_page_falls_back_when_the_saved_bus_is_gone() -> void:
	set_env("OMNIABUS_BUS", "")
	game().set_setting("vehicle", "omniabus.bus-linz-ag")  # a mod that is not installed
	var page: MenuScreen = BusPage.new()
	_stack().push(page)
	await tree.process_frame
	assert_true(page.status_label.text.begins_with("Bus nicht installiert — unter Mods herunterladen"), page.status_label.text)
	assert_eq(page.vehicles[page.list.get_selected_items()[0]].id, VehicleCatalog.DEFAULT_ID, "the default bus is selected")


func test_bus_page_names_a_withdrawn_bus() -> void:
	set_env("OMNIABUS_BUS", "")
	var id := "test.withdrawn-bus"
	var dir := VehicleCatalog.USER_ROOT.path_join(id)
	DirAccess.make_dir_recursive_absolute(dir.path_join("scripts"))
	for f in ["vehicle.toml", "LICENSE", "scripts/doors.lua"]:
		var src := FileAccess.get_file_as_bytes("res://vehicles/default".path_join(f))
		FileAccess.open(dir.path_join(f), FileAccess.WRITE).store_buffer(src)
	var manifest := FileAccess.get_file_as_string("res://vehicles/default/package.toml")
	FileAccess.open(dir.path_join("package.toml"), FileAccess.WRITE).store_string(
			manifest.replace('id = "omniabus.default-bus"', 'id = "%s"' % id))
	var cfg := ConfigFile.new()
	cfg.set_value("%s@0.1.0" % id, "reason", "broken")
	DirAccess.make_dir_recursive_absolute(ModInstaller.WITHDRAWN.get_base_dir())
	cfg.save(ModInstaller.WITHDRAWN)
	game().set_setting("vehicle", id)
	var page: MenuScreen = BusPage.new()
	_stack().push(page)
	await tree.process_frame
	assert_eq(page.status_label.text, BusPage.WITHDRAWN_BUS, "withdrawn, not \"nicht installiert\"")
	assert_eq(page.vehicles[page.list.get_selected_items()[0]].id, VehicleCatalog.DEFAULT_ID, "the default bus is selected")
	PackageArchive.remove_tree(ProjectSettings.globalize_path(dir))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(ModInstaller.WITHDRAWN))


func test_main_menu_fahren_opens_the_kept_picker_that_fits() -> void:
	var menu: Control = load("res://menu/main_menu.tscn").instantiate()
	add_to_tree(menu)
	await tree.process_frame
	assert_eq(menu.home.entries.get_children().map(func(b): return b.text),
			["Fahren", "Karte", "Mods", "Einstellungen", "Beenden"])
	menu.home.entry("Fahren").pressed.emit()
	await _settle(menu._lines)
	assert_true(menu._lines.visible)
	var w := int(ProjectSettings.get_setting("display/window/size/viewport_width"))
	var h := int(ProjectSettings.get_setting("display/window/size/viewport_height"))
	var need: Vector2 = menu._lines.get_combined_minimum_size()
	assert_true(need.x <= w and need.y <= h, "picker %s fits the %dx%d window" % [need, w, h])
	var page: MenuScreen = menu._lines.open_selected()
	await tree.process_frame
	await tree.process_frame
	need = page.get_combined_minimum_size()
	assert_true(need.x <= w and need.y <= h, "line page %s fits" % need)
	menu.stack.pop()
	menu._lines.back_button.pressed.emit()
	assert_true(menu._lines.get_parent() == null, "picker kept, not freed")
	menu.open_lines()
	assert_true(menu._lines.visible, "opens again with its loaded catalogue")


func test_line_history() -> void:
	assert_eq(LineHistory.driven("r1"), {"count": 0, "last": 0})
	assert_eq(LineHistory.driven_text("r1"), "")
	LineHistory.record_drive("r1", 1796700000)
	assert_eq(LineHistory.driven("r1"), {"count": 1, "last": 1796700000})
	assert_true(LineHistory.driven_text("r1").begins_with("schon gefahren (1×, zuletzt 2026-"))
	assert_eq(LineHistory.take_new("AT", ["a", "b"]), {}, "first visit: nothing new")
	assert_eq(LineHistory.take_new("AT", ["a", "c"]), {"c": true})
	assert_eq(LineHistory.take_new("DE", ["x"]), {}, "first visit of another country: nothing new either")
	assert_eq(LineHistory.take_new("DE", ["x", "y"]), {"y": true})
	assert_eq(LineHistory.take_new("AT", ["a", "c"]), {}, "the other country's calls kept AT's lines")
