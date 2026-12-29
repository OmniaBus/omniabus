extends RefCounted
## Builds small line catalogues for tests (format docs/formats/line-catalogue-v0.md).
## Country "XT" (Testland) matches the fixture tile tests/fixtures/tiles/mini: line T1 runs on
## its relations 3001/3002 between stops 1001/1002; line 7 lies elsewhere (no local tile) and
## its first variant is incomplete in OSM. Variants 3001 and 4002 carry the timetable
## fields of ADR 0020 (stop_m, run_s; 4002 also stop_weight), the others have none.

const SNAPSHOT := "2026-12-01T00:00:00Z"


## A Testland country file as a Dictionary (tests modify it before writing).
static func testland() -> Dictionary:
	return {
		"format": "omniabus-line-catalogue", "format_version": "0.1", "cc": "XT", "snapshot": SNAPSHOT,
		"regions": [
			{"name": "Nordmark", "level": 4, "parent": -1, "osm": 11},
			{"name": "Testhausen", "level": 8, "parent": 0, "osm": 12},
			{"name": "Überdorf", "level": 8, "parent": 0, "osm": 13},
			{"name": "Südgau", "level": 4, "parent": -1, "osm": 14},
			{"name": "Ärmelstadt", "level": 8, "parent": 3, "osm": 15},
		],
		"stops": [
			["Testhausen Süd", 47999730, 14000000, 1001],
			["Testhausen Nord", 48000270, 14000000, 1002],
			["Gründberg", 48100000, 14100000, -2001],
			["Marktplatz", 48110000, 14110000, 2002],
			["Bahnhof", 48120000, 14120000, 0],
		],
		"lines": [
			{"id": "r3000", "mode": "bus", "ref": "T1", "name": "Bus T1", "network": "Testverbund",
				"operator": "Testbus GmbH", "colour": "#112233", "region": 1, "also_in": [],
				"countries": ["XT"], "length_m": 60, "stop_count": 2,
				"variants": [
					{"relation": 3001, "name": "Bus T1: Testhausen Süd => Testhausen Nord", "from": "Testhausen Süd",
						"to": "Testhausen Nord", "length_m": 60, "stops": [0, 1], "tiles": [8829, 5695, 0, 1], "issues": [],
						"stop_m": [0, 60], "run_s": [0, 40]},
					{"relation": 3002, "name": "Bus T1: Testhausen Nord => Testhausen Süd", "from": "Testhausen Nord",
						"to": "Testhausen Süd", "length_m": 60, "stops": [1, 0], "tiles": [8829, 5696, 0, -1], "issues": []},
				]},
			{"id": "r4000", "mode": "bus", "ref": "7", "name": "Bus 7", "network": "Testverbund",
				"operator": "Überlandbus AG", "colour": "", "region": 4, "also_in": [2],
				"variants": [
					{"relation": 4001, "name": "Bus 7: Gründberg => Bahnhof", "from": "Gründberg", "to": "Bahnhof",
						"length_m": 5200, "stops": [2, 3, 4], "tiles": [], "issues": ["gap", "missing_members", "brand_new_check"]},
					{"relation": 4002, "name": "Bus 7: Bahnhof => Gründberg", "from": "Bahnhof", "to": "Gründberg",
						"length_m": 5100, "stops": [4, 3, 2], "tiles": [], "issues": [],
						"stop_m": [0, 1400, 5100], "run_s": [0, 170, 560], "stop_weight": [2.5, 1.0, 0.5]},
				]},
			{"id": "r5000", "mode": "trolleybus", "ref": "17", "name": "O-Bus 17", "network": "", "operator": "",
				"colour": "", "region": 1, "also_in": [],
				"variants": [{"relation": 5001, "name": "", "from": "Marktplatz", "to": "Bahnhof", "length_m": 900,
					"stops": [3, 4], "tiles": [], "issues": []}]},
		],
	}


## Bytes of `data` as the importer writes them: compact JSON, UTF-8.
static func json_bytes(data: Dictionary) -> PackedByteArray:
	return JSON.stringify(data, "", false).to_utf8_buffer()


## The index entry for a stored (zstd) country file.
static func entry(cc: String, stored: PackedByteArray, raw_size: int, lines := 0) -> Dictionary:
	var sha := sha256(stored)
	return {"cc": cc, "name": cc + "-Land", "lines": lines, "file": "%s.%s.json.zst" % [sha, cc],
		"sha256": sha, "size": stored.size(), "raw_size": raw_size}


static func sha256(bytes: PackedByteArray) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(bytes)
	return ctx.finish().hex_encode()


## Writes a catalogue directory `dir` with the given country files (cc -> Dictionary) and
## returns the index Dictionary it wrote.
static func write(dir: String, countries: Dictionary, snapshot := SNAPSHOT) -> Dictionary:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir))
	var entries := []
	for cc: String in countries:
		var raw := json_bytes(countries[cc])
		var stored := raw.compress(FileAccess.COMPRESSION_ZSTD)
		var e := entry(cc, stored, raw.size(), countries[cc].get("lines", []).size())
		var f := FileAccess.open(dir.path_join(e.file), FileAccess.WRITE)
		f.store_buffer(stored)
		f.close()
		entries.append(e)
	var index := {"format": "omniabus-line-catalogue-index", "format_version": "0.1", "snapshot": snapshot,
		"countries": entries}
	var f := FileAccess.open(dir.path_join("index.json"), FileAccess.WRITE)
	f.store_string(JSON.stringify(index))
	f.close()
	return index


## Deletes a catalogue directory written by write() (files only one level deep).
static func remove(dir: String) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	for f in d.get_files():
		d.remove(f)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(dir))


## A parsed Testland (LineCatalogue.parse_country), for tests that need no files.
static func parsed_testland(data := {}) -> Dictionary:
	var src := data if not data.is_empty() else testland()
	return LineCatalogue.parse_country(json_bytes(src), "XT", SNAPSHOT, "Testland").get("country", {})
