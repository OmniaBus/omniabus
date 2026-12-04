extends "res://tests/framework/test_case.gd"
## LineQuery: folding, search ranking and filters, region tree of a catalogue country.

const Fixture := preload("res://tests/unit/fixtures/catalogue_fixture.gd")


func _refs(lines: Array) -> Array:
	return lines.map(func(l): return l.ref)


func test_fold_ignores_case_and_accents() -> void:
	assert_eq(LineQuery.fold("Gründberg"), "grundberg")
	assert_eq(LineQuery.fold("STRASSE Straße"), "strasse strasse")
	assert_eq(LineQuery.fold("Łódź Žilina Ærø"), "lodz zilina aero")


func test_empty_query_lists_everything_in_natural_ref_order() -> void:
	var xt := Fixture.parsed_testland()
	assert_eq(_refs(LineQuery.search(xt, "")), ["7", "17", "T1"], "natural order: 7 < 17 < T1")
	assert_eq(_refs(LineQuery.search(xt, "   ")), ["7", "17", "T1"])


func test_search_fields() -> void:
	var xt := Fixture.parsed_testland()
	assert_eq(_refs(LineQuery.search(xt, "t1")), ["T1"], "ref, any case")
	assert_eq(_refs(LineQuery.search(xt, "grundberg")), ["7"], "stop/destination without umlaut")
	assert_eq(_refs(LineQuery.search(xt, "überland")), ["7"], "operator")
	assert_eq(_refs(LineQuery.search(xt, "testverbund")), ["7", "T1"], "network")
	assert_eq(_refs(LineQuery.search(xt, "armelstadt")), ["7"], "region name")
	assert_eq(_refs(LineQuery.search(xt, "marktplatz")), ["17", "7"], "terminus before a stop on the way")
	assert_eq(_refs(LineQuery.search(xt, "testbus sud")), ["T1"], "all words must match")
	assert_eq(_refs(LineQuery.search(xt, "testbus bahnhof")), [], "words from different lines")
	assert_eq(_refs(LineQuery.search(xt, "nowhere")), [])


func test_ranking_exact_ref_then_prefix_then_text() -> void:
	var data := Fixture.testland()
	var extra: Dictionary = data.lines[2].duplicate(true)
	extra.id = "r6000"
	extra.ref = "70"
	extra.name = "Bus 70"
	extra.variants[0].relation = 6001
	extra.variants[0].from = "Siebenbrunn"
	extra.variants[0].to = "Endstation"  # still stops at Bahnhof
	data.lines.append(extra)
	var xt := Fixture.parsed_testland(data)
	assert_eq(_refs(LineQuery.search(xt, "7")), ["7", "70", "17"], "exact, prefix, then contains")
	assert_eq(_refs(LineQuery.search(xt, "bahnhof")), ["7", "17", "70"], "destination matches before stops")


func test_region_filter_includes_sub_regions_and_also_in() -> void:
	var xt := Fixture.parsed_testland()
	assert_eq(_refs(LineQuery.search(xt, "", 1)), ["17", "T1"], "Testhausen")
	assert_eq(_refs(LineQuery.search(xt, "", 0)), ["7", "17", "T1"], "Nordmark incl. 7 via also_in Überdorf")
	assert_eq(_refs(LineQuery.search(xt, "", 2)), ["7"], "Überdorf only via also_in")
	assert_eq(_refs(LineQuery.search(xt, "", 3)), ["7"], "Südgau")
	assert_eq(_refs(LineQuery.search(xt, "t1", 3)), [], "search stays inside the region")


func test_region_tree() -> void:
	var xt := Fixture.parsed_testland()
	assert_eq(LineQuery.children(xt, -1), [
		{"index": 0, "name": "Nordmark", "lines": 3},
		{"index": 3, "name": "Südgau", "lines": 1},
	])
	assert_eq(LineQuery.children(xt, 0), [
		{"index": 1, "name": "Testhausen", "lines": 2},
		{"index": 2, "name": "Überdorf", "lines": 1},
	], "sorted by folded name")
	assert_eq(LineQuery.children(xt, 1), [], "no deeper regions")
	assert_eq(LineQuery.region_path(xt, 4), PackedStringArray(["Südgau", "Ärmelstadt"]))
	assert_eq(LineQuery.region_path(xt, -1), PackedStringArray())


func test_regions_without_lines_are_hidden() -> void:
	var data := Fixture.testland()
	data.regions.append({"name": "Leerdorf", "level": 8, "parent": 0, "osm": 99})
	var xt := Fixture.parsed_testland(data)
	assert_false(LineQuery.children(xt, 0).any(func(r): return r.name == "Leerdorf"))


func test_line_without_region_is_listed_for_the_country_only() -> void:
	var data := Fixture.testland()
	data.lines[2].region = -1
	var xt := Fixture.parsed_testland(data)
	assert_true(_refs(LineQuery.search(xt, "")).has("17"))
	assert_false(_refs(LineQuery.search(xt, "", 0)).has("17"))
