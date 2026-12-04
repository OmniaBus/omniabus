extends "res://tests/framework/test_case.gd"
## Line browser UI smoke test: Testland catalogue + the fixture tile "mini" as local map.

const Fixture := preload("res://tests/unit/fixtures/catalogue_fixture.gd")
const Browser := preload("res://menu/line_browser.gd")
const DIR := "user://catalogue_browser_test"

var _started: Array = []


func before_each() -> void:
	set_env("HOME", ProjectSettings.globalize_path("user://no_home"))
	set_env("OMNIABUS_TILE", fixture_tile_dir())
	Fixture.write(DIR, {"XT": Fixture.testland()})


func after_each() -> void:
	Fixture.remove(DIR)


func _browser(dir := DIR) -> Control:
	var b: Control = Browser.new()
	b.places = PlaceCatalog.places()
	b.catalogue = LineCatalogue.new(CatalogueSource.Local.new(dir))
	b.start_requested.connect(func(place: Dictionary): _started.append(place))
	add_to_tree(b)
	await _settle(b)
	return b


func _items(list: ItemList) -> Array:
	return range(list.item_count).map(func(i): return list.get_item_text(i))


func _pick_line(b: Control, ref: String) -> void:
	var i: int = b._shown_lines.map(func(l): return l.ref).find(ref)
	assert_true(i >= 0, "line %s listed" % ref)
	b.lines_list.select(i)
	b.lines_list.item_selected.emit(i)


func test_single_country_opens_with_its_regions_and_lines() -> void:
	var b := await _browser()
	assert_eq(_items(b.lines_list).size(), 3)
	assert_true(_items(b.lines_list)[2].begins_with("T1  Testhausen Süd ↔ Testhausen Nord"), "T1 row")
	assert_true(_items(b.lines_list)[2].ends_with("✓"), "T1 is drivable locally")
	assert_true(_items(b.lines_list)[0].ends_with("⚠"), "7 has an incomplete route")
	var country: TreeItem = b.tree.get_root().get_child(0)
	assert_eq(country.get_text(0), "XT-Land  (3)")
	assert_eq(country.get_children().map(func(c): return c.get_text(0)), ["Nordmark  (3)", "Südgau  (1)"])
	assert_true(b.status_label.text.contains(Fixture.SNAPSHOT), "data snapshot shown")


func test_search_and_region_filter() -> void:
	var b := await _browser()
	b.search.text = "grundberg"
	b._refresh_lines()  # what the search timer does
	assert_eq(b._shown_lines.map(func(l): return l.ref), ["7"])
	b.search.text = ""
	b._refresh_lines()  # what the search timer does
	await b.select_region("XT", 1)
	assert_eq(b._shown_lines.map(func(l): return l.ref), ["17", "T1"], "Testhausen")


func test_start_at_a_local_stop() -> void:
	var b := await _browser()
	_pick_line(b, "T1")
	assert_eq(b.line_title.text, "Linie T1 — Bus T1")
	assert_true(b.info.text.contains("Testbus GmbH · Testverbund"))
	assert_true(b.info.text.contains("0,1 km · 2 Haltestellen · Nordmark › Testhausen"))
	assert_eq(_items(b.stops_list), ["1. Testhausen Süd   ✓ verfügbar", "2. Testhausen Nord   ✓ verfügbar"])
	assert_false(b.warning.visible)
	assert_false(b.start_button.disabled, "first available stop is preselected")
	b.direction.select(1)
	b.direction.item_selected.emit(1)
	b.stops_list.select(1)
	b.start_button.pressed.emit()
	assert_eq(_started.size(), 1)
	assert_eq([_started[0].name, _started[0].osm_relation], ["Testhausen Süd", 3002])


func test_unavailable_line_explains_and_warns() -> void:
	var b := await _browser()
	_pick_line(b, "7")
	assert_true(b.warning.visible, "route incomplete in OSM")
	assert_eq(b.warning_link.uri, "https://www.openstreetmap.org/relation/4001")
	assert_true(b.start_button.disabled, "nothing preselected")
	assert_true(b.status_label.text.contains("noch nicht verfügbar"))
	b.stops_list.select(0)
	b.stops_list.item_selected.emit(0)
	b.start()
	assert_eq(_started, [], "no start outside local tiles")
	assert_true(b.status_label.text.contains("noch nicht verfügbar"))
	b.direction.select(1)
	b.direction.item_selected.emit(1)
	assert_false(b.warning.visible, "the other direction is complete")


func test_opens_the_only_country_besides_zz() -> void:
	var zz := Fixture.testland()
	zz.cc = "ZZ"
	Fixture.write(DIR, {"XT": Fixture.testland(), "ZZ": zz})
	var b := await _browser()
	assert_eq(b.tree.get_root().get_child_count(), 2)
	assert_eq(b.tree.get_root().get_child(1).get_text(0), "Ohne Land  (3)")
	assert_eq(b._cc, "XT", "Testland opened, ZZ stays closed")
	assert_eq(b.lines_list.item_count, 3)


func _two_countries() -> Control:
	var yy := Fixture.testland()
	yy.cc = "YY"
	yy.lines.remove_at(0)
	Fixture.write(DIR, {"XT": Fixture.testland(), "YY": yy})
	var b := await _browser()
	assert_eq(b._cc, "", "two countries: none opened")
	return b


## Waits until the browser's catalogue fetches (country files decode on a worker) are done.
func _settle(b: Control) -> void:
	for i in 1200:
		if b._loading == 0 and not b.status_label.text.ends_with("…"):
			break
		await tree.process_frame
	await tree.process_frame


func test_last_selection_wins_while_countries_load() -> void:
	var b := await _two_countries()
	b.select_region("XT")  # not awaited: still loading when YY is picked
	await b.select_region("YY")
	await _settle(b)
	assert_eq(b._cc, "YY")
	assert_eq(b.tree.get_selected().get_metadata(0).cc, "YY")
	assert_eq(b.lines_list.item_count, 2, "YY's lines, not XT's")


func test_country_clicked_while_loading_from_expanding() -> void:
	var b := await _two_countries()
	var xt: TreeItem = b.tree.get_root().get_child(0)
	assert_false(xt.get_child(0).is_selectable(0), "placeholder can't be selected")
	assert_eq(xt.get_child(0).get_text(0), "wird geladen …")
	xt.collapsed = false  # starts the load
	xt.select(0)
	await _settle(b)
	assert_eq(b._cc, "XT")
	assert_eq(b.lines_list.item_count, 3, "list filled once the load finished")


func test_large_region_tree_is_fast() -> void:
	var data := Fixture.testland()
	var lines := []
	for s in 40:
		data.regions.append({"name": "Land %d" % s, "level": 4, "parent": -1, "osm": 0})
		var state: int = data.regions.size() - 1
		for m in 50:
			data.regions.append({"name": "Gemeinde %d-%d" % [s, m], "level": 8, "parent": state, "osm": 0})
			var line: Dictionary = data.lines[2].duplicate(true)
			line.id = "r%d" % (10000 + lines.size())
			line.region = data.regions.size() - 1
			lines.append(line)
	data.lines.append_array(lines)
	var xt := Fixture.parsed_testland(data)
	var t := Time.get_ticks_msec()
	var n := 0
	var stack := [-1]
	while not stack.is_empty():
		for r: Dictionary in LineQuery.children(xt, stack.pop_back()):
			n += 1
			stack.append(r.index)
	assert_eq(n, 5 + 40 * 51, "Testland's 5 + 40 states with 50 municipalities")
	assert_true(Time.get_ticks_msec() - t < 500, "2000 regions grouped in %d ms" % (Time.get_ticks_msec() - t))


func test_failed_country_clears_the_details() -> void:
	var b := await _two_countries()
	await b.select_region("XT")
	_pick_line(b, "T1")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(DIR.path_join(b.catalogue.countries()[1].file)))
	await b.select_region("YY")
	await _settle(b)
	assert_eq(b._cc, "YY")
	assert_eq(b.line_title.text, "Wähle links ein Gebiet und eine Linie.", "T1 of XT no longer shown")
	assert_true(b.start_button.disabled)
	b.start()
	assert_eq(_started, [])
	var yy: TreeItem = b.tree.get_root().get_child(1)
	assert_eq(yy.get_child(0).get_text(0), "nicht verfügbar – erneut öffnen")


func test_search_waits_for_typing_to_pause() -> void:
	var b := await _browser()
	b.search.text = "grundberg"
	b.search.text_changed.emit(b.search.text)
	assert_eq(b._shown_lines.size(), 3, "not yet filtered")
	await tree.create_timer(0.3).timeout
	assert_eq(b._shown_lines.map(func(l): return l.ref), ["7"])


func test_broken_catalogue_shows_the_error() -> void:
	var b := await _browser("user://no_catalogue_here")
	assert_true(b.status_label.text.begins_with("Linienkatalog nicht verfügbar"))
	assert_eq(b.lines_list.item_count, 0)


func test_bundled_catalogue_lists_linz() -> void:
	var b := await _browser(LineCatalogue.BUNDLED_DIR)
	assert_true(b._shown_lines.size() > 50, "all Linz lines")
	b.search.text = "jäger im tal"
	b._refresh_lines()  # what the search timer does
	assert_eq(b._shown_lines[0].ref, "38", "terminus search")


func test_main_menu_opens_the_browser() -> void:
	var menu: Control = load("res://menu/main_menu.tscn").instantiate()
	add_to_tree(menu)
	menu.open_lines()
	await _settle(menu._lines)
	assert_true(menu._lines.visible)
	var w := int(ProjectSettings.get_setting("display/window/size/viewport_width"))
	var h := int(ProjectSettings.get_setting("display/window/size/viewport_height"))
	var need: Vector2 = menu._lines.get_combined_minimum_size()
	assert_true(need.x <= w and need.y <= h, "browser %s fits the %dx%d window" % [need, w, h])
	# Also with each bundled line shown (long direction labels, warning links).
	var b: Control = menu._lines
	var widest := ""
	for line: Dictionary in b._shown_lines:
		b._show_line(line)
		for i in line.variants.size():
			b._show_variant(i)
			await tree.process_frame  # autowrapped labels measure their height after layout
			await tree.process_frame
			need = b.get_combined_minimum_size()
			if need.x > w or need.y > h:
				var parts := []
				for c in [b.line_title, b.info, b.direction, b.warning, b.stops_list, b.status_label]:
					parts.append("%s %s" % [c.name, c.get_combined_minimum_size()])
				widest = "line %s variant %d: %s %s" % [line.ref, i, need, parts]
	assert_eq(widest, "", "every bundled line fits the %dx%d window" % [w, h])
	assert_false(menu.home.visible)
	menu._lines.back_button.pressed.emit()
	assert_true(menu.home.visible, "back returns to the home screen")
	assert_true(menu._lines.get_parent() == null, "browser kept, not freed")
	menu.open_lines()
	assert_true(menu._lines.visible, "opens again with its loaded catalogue")


func test_leaving_while_the_catalogue_loads() -> void:
	set_env("OMNIABUS_CATALOGUE", ProjectSettings.globalize_path(DIR))
	var menu: Control = load("res://menu/main_menu.tscn").instantiate()
	add_to_tree(menu)
	await tree.process_frame
	var b: Control = menu.open_lines()
	assert_true(b._loading > 0, "still loading when left")
	b.back_button.pressed.emit()
	assert_true(b.get_parent() == null, "off the tree while loading")
	for i in 600:
		if b._loading == 0:
			break
		await tree.process_frame
	assert_eq(b._loading, 0, "the load finished off the tree")
	menu.open_lines()
	await _settle(b)
	assert_eq(b.tree.get_root().get_child(0).get_text(0), "XT-Land  (3)", "countries listed after re-opening")
	assert_true(b.lines_list.item_count > 0, "lines listed")
