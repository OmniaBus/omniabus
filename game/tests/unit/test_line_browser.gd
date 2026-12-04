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
	for i in 30:  # a local catalogue loads at once; allow a few frames anyway
		if b.lines_list.item_count > 0 or not b.status.text.ends_with("…"):
			break
		await tree.process_frame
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
	assert_true(b.status.text.contains(Fixture.SNAPSHOT), "data snapshot shown")


func test_search_and_region_filter() -> void:
	var b := await _browser()
	b.search.text = "grundberg"
	b.search.text_changed.emit(b.search.text)
	assert_eq(b._shown_lines.map(func(l): return l.ref), ["7"])
	b.search.text = ""
	b.search.text_changed.emit("")
	await b.select_region("XT", 1)
	assert_eq(b._shown_lines.map(func(l): return l.ref), ["17", "T1"], "Testhausen")


func test_start_at_a_local_stop() -> void:
	var b := await _browser()
	_pick_line(b, "T1")
	assert_eq(b.title.text, "Linie T1 — Bus T1")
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
	assert_true(b.status.text.contains("noch nicht verfügbar"))
	b.stops_list.select(0)
	b.stops_list.item_selected.emit(0)
	b.start()
	assert_eq(_started, [], "no start outside local tiles")
	assert_true(b.status.text.contains("noch nicht verfügbar"))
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


func test_broken_catalogue_shows_the_error() -> void:
	var b := await _browser("user://no_catalogue_here")
	assert_true(b.status.text.begins_with("Linienkatalog nicht verfügbar"))
	assert_eq(b.lines_list.item_count, 0)


func test_bundled_catalogue_lists_linz() -> void:
	var b := await _browser(LineCatalogue.BUNDLED_DIR)
	assert_true(b._shown_lines.size() > 50, "all Linz lines")
	b.search.text = "jäger im tal"
	b.search.text_changed.emit(b.search.text)
	assert_eq(b._shown_lines[0].ref, "38", "terminus search")


func test_main_menu_opens_the_browser() -> void:
	var menu: Control = load("res://menu/main_menu.tscn").instantiate()
	add_to_tree(menu)
	menu.open_lines()
	assert_true(menu._lines.visible)
	assert_false(menu._main.visible)
	menu._lines.closed.emit()
	assert_true(menu._main.visible)
	assert_false(menu._lines.visible)
