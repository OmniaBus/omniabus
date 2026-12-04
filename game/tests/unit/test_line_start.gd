extends "res://tests/framework/test_case.gd"
## LineStart: a stop picked in the line browser → a local start place (fixture tile "mini",
## relations 3001/3002, stops 1001/1002) or nothing.

const Fixture := preload("res://tests/unit/fixtures/catalogue_fixture.gd")


func before_each() -> void:
	set_env("HOME", ProjectSettings.globalize_path("user://no_home"))  # keep local tiles out
	set_env("OMNIABUS_TILE", fixture_tile_dir())


func _places() -> Array:
	return PlaceCatalog.places()


func test_places_carry_osm_ids() -> void:
	var p: Dictionary = _places()[0]
	assert_eq(p.osm_relation, 3001)
	assert_eq(p.osm_stop, 1001)


func test_resolves_stop_on_the_same_relation() -> void:
	var xt := Fixture.parsed_testland()
	var north: Dictionary = xt.lines[0].variants[0]  # 3001: Süd -> Nord
	var place := LineStart.resolve(xt, north, 0, _places())
	assert_eq(place.get("name"), "Testhausen Süd")
	assert_eq(place.get("osm_relation"), 3001, "the chosen direction, not the other one")
	assert_eq(place.get("towards"), "Testhausen Nord")
	assert_eq(LineStart.resolve(xt, north, 1, _places()).get("name"), "Testhausen Nord")
	var south: Dictionary = xt.lines[0].variants[1]  # 3002: Nord -> Süd
	var back := LineStart.resolve(xt, south, 1, _places())
	assert_eq([back.get("name"), back.get("osm_relation")], ["Testhausen Süd", 3002])


func test_not_available_locally() -> void:
	var xt := Fixture.parsed_testland()
	var seven: Dictionary = xt.lines[1].variants[0]
	assert_eq(LineStart.resolve(xt, seven, 0, _places()), {})
	assert_eq(LineStart.available(xt, seven, _places()), [false, false, false] as Array[bool])
	assert_eq(LineStart.resolve(xt, xt.lines[0].variants[0], 5, _places()), {}, "position out of range")
	assert_eq(LineStart.resolve(xt, xt.lines[0].variants[0], -1, _places()), {})


func test_available_marks_local_stops() -> void:
	var xt := Fixture.parsed_testland()
	assert_eq(LineStart.available(xt, xt.lines[0].variants[0], _places()), [true, true] as Array[bool])
	assert_eq(LineStart.available(xt, xt.lines[0].variants[0], []), [false, false] as Array[bool], "no tiles")


func test_way_ids_and_name_fallback() -> void:
	var data := Fixture.testland()
	data.stops[0][3] = -1001  # the catalogue writes way ids negative, the tile positive
	data.stops[1][3] = 0  # no id: matched by name
	var xt := Fixture.parsed_testland(data)
	var north: Dictionary = xt.lines[0].variants[0]
	assert_eq(LineStart.resolve(xt, north, 0, _places()).get("osm_stop"), 1001)
	assert_eq(LineStart.resolve(xt, north, 1, _places()).get("osm_stop"), 1002)
	data.stops[1][3] = 777  # an id the tile doesn't have (other member of the stop): name decides
	xt = Fixture.parsed_testland(data)
	assert_eq(LineStart.resolve(xt, xt.lines[0].variants[0], 1, _places()).get("osm_stop"), 1002)
	data.stops[1][0] = "Anderswo"
	xt = Fixture.parsed_testland(data)
	assert_eq(LineStart.resolve(xt, xt.lines[0].variants[0], 1, _places()), {}, "neither id nor name")


func test_loop_route_takes_the_same_occurrence() -> void:
	var xt := Fixture.parsed_testland()
	var loop: Dictionary = xt.lines[0].variants[0].duplicate(true)
	loop.stops = PackedInt32Array([0, 1, 0])
	var places := [
		{"name": "Testhausen Süd", "osm_relation": 3001, "osm_stop": 1001, "position": Vector3(0, 0, 1)},
		{"name": "Testhausen Nord", "osm_relation": 3001, "osm_stop": 1002},
		{"name": "Testhausen Süd", "osm_relation": 3001, "osm_stop": 1001, "position": Vector3(0, 0, 2)},
	]
	assert_eq(LineStart.resolve(xt, loop, 0, places).position, Vector3(0, 0, 1))
	assert_eq(LineStart.resolve(xt, loop, 2, places).position, Vector3(0, 0, 2))
	assert_eq(LineStart.available(xt, loop, places), [true, true, true] as Array[bool])
	places.pop_back()  # what PlaceCatalog does: one place per relation and stop
	assert_eq(LineStart.resolve(xt, loop, 2, places).position, Vector3(0, 0, 1), "second visit: the stop's place")
	assert_eq(LineStart.available(xt, loop, places), [true, true, true] as Array[bool], "same answer as resolve")


func test_loop_route_on_placecatalog_places() -> void:
	# The fixture tile's relation 3001 serves Süd then Nord; a catalogue loop back to Süd must
	# still start there although PlaceCatalog lists Süd once for the relation.
	var xt := Fixture.parsed_testland()
	var loop: Dictionary = xt.lines[0].variants[0].duplicate(true)
	loop.stops = PackedInt32Array([0, 1, 0])
	assert_eq(LineStart.available(xt, loop, _places()), [true, true, true] as Array[bool])
	assert_eq(LineStart.resolve(xt, loop, 2, _places()).get("name"), "Testhausen Süd")


func test_loop_route_by_name_counts_same_named_platforms() -> void:
	var data := Fixture.testland()
	data.stops.append(["Testhausen Süd", 47999740, 14000010, 1009])  # other platform, same name
	var xt := Fixture.parsed_testland(data)
	var loop: Dictionary = xt.lines[0].variants[0].duplicate(true)
	loop.stops = PackedInt32Array([0, 1, 5])
	var places := [  # a tile without stop ids
		{"name": "Testhausen Süd", "osm_relation": 3001, "position": Vector3(0, 0, 1)},
		{"name": "Testhausen Nord", "osm_relation": 3001},
		{"name": "Testhausen Süd", "osm_relation": 3001, "position": Vector3(0, 0, 2)},
	]
	assert_eq(LineStart.resolve(xt, loop, 2, places).position, Vector3(0, 0, 2), "second visit by name")
