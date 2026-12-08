extends "res://tests/framework/test_case.gd"
## LineCatalogue: index and country file parsing, strict validation, zstd, sha256, sources and
## the bundled Linz catalogue.

const Fixture := preload("res://tests/unit/fixtures/catalogue_fixture.gd")
const DIR := "user://catalogue_test"


func after_each() -> void:
	Fixture.remove(DIR)


func _index_bytes(countries: Array, extra := {}) -> PackedByteArray:
	var d := {"format": "omniabus-line-catalogue-index", "format_version": "0.1",
		"snapshot": Fixture.SNAPSHOT, "countries": countries}
	d.merge(extra, true)
	return JSON.stringify(d).to_utf8_buffer()


func _good_entry() -> Dictionary:
	return {"cc": "AT", "name": "Österreich", "lines": 2, "sha256": "ab".repeat(32), "size": 10, "raw_size": 20}


func _index_error(entry: Dictionary, extra := {}) -> String:
	return LineCatalogue.parse_index(_index_bytes([entry], extra)).error


## Error of parse_country for Testland after `change` modified it.
func _country_error(change: Callable) -> String:
	var data := Fixture.testland()
	change.call(data)
	return LineCatalogue.parse_country(Fixture.json_bytes(data), "XT", Fixture.SNAPSHOT).error


func test_bundled_linz_catalogue() -> void:
	var cat := LineCatalogue.new(CatalogueSource.Local.new(LineCatalogue.BUNDLED_DIR))
	assert_eq(await cat.load_index(), "")
	assert_eq(cat.countries().map(func(c): return c.cc), ["AT"])
	var at: Dictionary = await cat.country("AT")
	assert_eq(cat.last_error, "")
	assert_eq(at.lines.size(), cat.countries()[0].lines, "line count as in the index")
	var l38: Dictionary = LineQuery.search(at, "38")[0]
	assert_eq(l38.ref, "38")
	assert_eq(LineQuery.region_path(at, l38.region), PackedStringArray(["Oberösterreich", "Linz"]))
	var out: Dictionary = l38.variants.filter(func(v): return v.relation == 32260)[0]
	assert_eq(out.stops.size(), 12)
	assert_eq(at.stops[out.stops[0]].name, "Rudolfstraße")
	assert_eq(at.stops[out.stops[0]].osm_id, 889360480, "OSM ids match the Linz tile")
	assert_true(LineCatalogue.tiles_of(out).has(Vector2i(8842, 5674)), "decoded z14 tile of Rudolfstraße")
	assert_true(at.lines.any(func(l): return l.variants.any(func(v): return v.incomplete)),
		"some Linz routes are incomplete in OSM (warning has real examples)")


func test_files_written_by_godot_zstd_load() -> void:
	Fixture.write(DIR, {"XT": Fixture.testland()})
	var cat := LineCatalogue.new(CatalogueSource.Local.new(DIR))
	assert_eq(await cat.load_index(), "")
	var xt: Dictionary = await cat.country("XT")
	assert_eq(xt.lines.size(), 3)
	assert_eq(xt.name, "XT-Land", "name from the index")
	assert_eq(cat.loaded_country("XT"), xt, "kept after the first fetch")
	assert_eq(xt.regions[4].depth, 1)
	var v: Dictionary = xt.lines[0].variants[1]
	assert_eq(LineCatalogue.tiles_of(v), [Vector2i(8829, 5696), Vector2i(8829, 5695)] as Array[Vector2i], "delta decoding")
	assert_eq(xt.stops[2].osm_id, -2001, "way ids stay negative")
	assert_near(xt.stops[0].lat, 47.99973, 1e-9)


func test_missing_index_and_unknown_country() -> void:
	var cat := LineCatalogue.new(CatalogueSource.Local.new(DIR))
	assert_true((await cat.load_index()).contains("index.json not found"))
	Fixture.write(DIR, {"XT": Fixture.testland()})
	assert_eq(await cat.load_index(), "")
	assert_eq(await cat.country("DE"), {})


func test_damaged_country_file_is_rejected() -> void:
	var index := Fixture.write(DIR, {"XT": Fixture.testland()})
	var path := DIR.path_join(index.countries[0].file)
	var bytes := FileAccess.get_file_as_bytes(path)
	bytes[bytes.size() - 1] ^= 0xFF
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(bytes)
	f.close()
	var cat := LineCatalogue.new(CatalogueSource.Local.new(DIR))
	await cat.load_index()
	assert_eq(await cat.country("XT"), {})
	assert_true(cat.last_error.contains("sha256 mismatch"))


func test_decode_checks_size_and_decompressed_size() -> void:
	var raw := Fixture.json_bytes(Fixture.testland())
	var stored := raw.compress(FileAccess.COMPRESSION_ZSTD)
	var entry := Fixture.entry("XT", stored, raw.size())
	assert_eq(LineCatalogue.decode_country(stored, entry, Fixture.SNAPSHOT).error, "")
	var short := entry.duplicate()
	short.size = stored.size() + 1
	assert_true(LineCatalogue.decode_country(stored, short, Fixture.SNAPSHOT).error.contains("bytes, index says"))
	var wrong_raw := entry.duplicate()
	wrong_raw.raw_size = raw.size() - 1
	assert_true(LineCatalogue.decode_country(stored, wrong_raw, Fixture.SNAPSHOT).error.contains("decodes to"))
	var no_raw := entry.duplicate()
	no_raw.raw_size = 0
	assert_eq(LineCatalogue.decode_country(stored, no_raw, Fixture.SNAPSHOT).error, "", "size from the zstd frame")
	assert_true(LineCatalogue.decode_country(stored, entry, "2027-01-01").error.contains("differs from the index"))


func test_zstd_content_size() -> void:
	var raw := "hello catalogue".repeat(100).to_utf8_buffer()
	assert_eq(LineCatalogue.zstd_content_size(raw.compress(FileAccess.COMPRESSION_ZSTD)), raw.size())
	# Frames as other encoders write them (RFC 8878 §3.1.1.1): 1-, 2- and 4-byte content sizes.
	var magic := PackedByteArray([0x28, 0xB5, 0x2F, 0xFD])
	assert_eq(LineCatalogue.zstd_content_size(magic + PackedByteArray([0x20, 200, 0])), 200, "single segment, 1 byte")
	assert_eq(LineCatalogue.zstd_content_size(magic + PackedByteArray([0x60, 0x10, 0x00, 0])), 256 + 16, "2 bytes")
	assert_eq(LineCatalogue.zstd_content_size(magic + PackedByteArray([0xA0, 1, 2, 0, 0])), 513, "4 bytes")
	assert_eq(LineCatalogue.zstd_content_size(magic + PackedByteArray([0x00, 0x50, 0, 0])), -1, "size not stored")
	assert_eq(LineCatalogue.zstd_content_size(PackedByteArray([1, 2, 3, 4, 5, 6, 7])), -1, "not zstd")
	assert_eq(LineCatalogue.zstd_content_size(magic + PackedByteArray([0xA0, 1])), -1, "truncated")


func test_index_validation() -> void:
	assert_eq(_index_error(_good_entry()), "")
	var parsed := LineCatalogue.parse_index(_index_bytes([_good_entry()]))
	assert_eq(parsed.index.countries[0].file, "ab".repeat(32) + ".AT.json.zst", "default file name")
	assert_true(LineCatalogue.parse_index("{".to_utf8_buffer()).error.contains("not valid JSON"))
	assert_true(_index_error(_good_entry(), {"format": "x"}).contains("not a line catalogue index"))
	assert_true(_index_error(_good_entry(), {"format_version": "0.2"}).contains("format_version"))
	assert_true(_index_error(_good_entry(), {"snapshot": "a/b"}).contains("snapshot"))
	var cases := {
		"cc": ["at", "AUT", 7, "A1"],
		"sha256": ["AB".repeat(32), "ab", "zz".repeat(32)],
		"file": ["../../secret", "ab".repeat(32) + ".DE.json.zst", "x.AT.json.zst"],
		"size": [0, -5, 1.5, "10", CatalogueSource.MAX_FILE_SIZE + 1],
		"raw_size": [-1, 2.5, LineCatalogue.MAX_RAW_SIZE + 1],
		"lines": [-1, "2"],
		"name": [3],
	}
	for key: String in cases:
		for bad: Variant in cases[key]:
			var e := _good_entry()
			e[key] = bad
			assert_false(_index_error(e).is_empty(), "%s = %s rejected" % [key, bad])
	var twice := LineCatalogue.parse_index(_index_bytes([_good_entry(), _good_entry()]))
	assert_true(twice.error.contains("listed twice"))


func test_country_validation() -> void:
	assert_eq(_country_error(func(_d): pass), "")
	var bad := {
		"format": func(d): d.format = "omniabus-tile",
		"version": func(d): d.format_version = "1.0",
		"cc": func(d): d.cc = "AT",
		"snapshot": func(d): d.snapshot = "other",
		"region parent after child": func(d): d.regions[1].parent = 3,
		"region parent self": func(d): d.regions[0].parent = 0,
		"region name": func(d): d.regions[0].erase("name"),
		"stop shape": func(d): d.stops[0] = ["x", 1, 2],
		"stop lat": func(d): d.stops[0][1] = 90000001,
		"stop lon float": func(d): d.stops[0][2] = 14.5,
		"stop name": func(d): d.stops[0][0] = 5,
		"line id": func(d): d.lines[0].id = "",
		"line ref": func(d): d.lines[0].ref = 38,
		"colour": func(d): d.lines[0].colour = "red",
		"region range": func(d): d.lines[0].region = 5,
		"also_in range": func(d): d.lines[1].also_in = [9],
		"no variants": func(d): d.lines[0].variants = [],
		"relation": func(d): d.lines[0].variants[0].relation = 0,
		"stop index": func(d): d.lines[0].variants[0].stops = [0, 5],
		"negative stop index": func(d): d.lines[0].variants[0].stops = [-1],
		"tiles odd": func(d): d.lines[0].variants[0].tiles = [1, 2, 3],
		"tile outside grid": func(d): d.lines[0].variants[0].tiles = [16383, 5, 1, 0],
		"tile negative": func(d): d.lines[0].variants[0].tiles = [0, 0, -1, 0],
		"issues": func(d): d.lines[0].variants[0].issues = [1],
		"length": func(d): d.lines[0].variants[0].length_m = -3,
		"lines type": func(d): d.lines = {},
		"region depth": func(d):
			for k in 10:
				d.regions.append({"name": "Tief %d" % k, "level": 10, "parent": d.regions.size() - 1, "osm": 0}),
	}
	for what: String in bad:
		assert_false(_country_error(bad[what]).is_empty(), what + " rejected")


func test_tolerated_extensions_and_defaults() -> void:
	var data := Fixture.testland()
	data["future_field"] = {"x": 1}
	data.lines[0]["future"] = true
	var parsed := Fixture.parsed_testland(data)
	assert_false(parsed.is_empty(), "unknown keys are ignored")
	var seven: Dictionary = parsed.lines[1]
	assert_true(seven.variants[0].incomplete, "gap = incomplete")
	assert_eq(seven.variants[0].issues, PackedStringArray(["gap", "missing_members", "brand_new_check"]),
		"unknown issues kept")
	assert_eq(seven.length_m, 5200, "length_m defaults to the longest variant")
	assert_eq(seven.stop_count, 3, "stop_count defaults to the distinct stops")
	assert_eq(seven.regions.keys().size(), 4, "Ärmelstadt + Südgau + also_in Überdorf + Nordmark")


func test_optional_climb() -> void:
	var data := Fixture.testland()
	data.lines[0].variants[0]["climb_m"] = 42
	data.lines[0].variants[1]["climb_m"] = "steep"
	var parsed := Fixture.parsed_testland(data)
	var t1: Dictionary = parsed.lines.filter(func(l): return l.ref == "T1")[0]
	assert_eq(t1.variants[0].climb_m, 42, "ADR 0019 §2 climb_m")
	assert_eq(t1.variants[1].climb_m, -1, "a malformed climb only loses the climb")
	assert_eq(parsed.lines[1].variants[0].climb_m, -1, "absent = unknown")


func test_default_source_honours_env() -> void:
	set_env("OMNIABUS_CATALOGUE", "")
	assert_eq(LineCatalogue.default_source().describe(), LineCatalogue.BUNDLED_DIR)
	set_env("OMNIABUS_CATALOGUE", "/tmp/somewhere")
	assert_eq(LineCatalogue.default_source().describe(), "/tmp/somewhere")


func test_relation_url() -> void:
	assert_eq(LineCatalogue.relation_url(32271), "https://www.openstreetmap.org/relation/32271")
