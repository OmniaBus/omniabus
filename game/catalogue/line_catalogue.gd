class_name LineCatalogue
extends RefCounted
## The worldwide bus line catalogue (ADR 0017 §1, format docs/formats/line-catalogue-v0.md):
## an index of countries and one zstd-compressed JSON file per country with its regions
## (country → state → municipality), a shared stop table and the lines with their variants.
## Everything is checked strictly before use (sha256, sizes, types, index ranges); a broken
## country file is rejected as a whole. Country files are fetched on first use (decoded on a
## worker thread) and kept.
##
##   var cat := LineCatalogue.new(WorldData.current().catalogue_source())  # the menus (ADR 0019)
##   var err := await cat.load_index()
##   var at := await cat.country("AT")   # {} with cat.last_error on failure

const INDEX_FORMAT := "omniabus-line-catalogue-index"
const FORMAT := "omniabus-line-catalogue"
const FORMAT_VERSION := "0.1"
const INDEX_FILE := "index.json"
const MAX_RAW_SIZE := 256 * 1024 * 1024  # bytes of one decompressed country file
const MAX_E6 := {"lat": 90000000, "lon": 180000000}
const MAX_REGION_DEPTH := 8  # state → municipality needs 1; the browser builds the tree recursively
const MAX_WEIGHT := 1e6  # of a stop_weight
const GRID := 1 << 14  # tiles per axis at z14
## Issue that marks a route as incomplete in OpenStreetMap (gaps or missing members).
const INCOMPLETE_ISSUE := "gap"
const OSM_RELATION_URL := "https://www.openstreetmap.org/relation/%d"

static var _regexes := {}  # pattern -> compiled RegEx

var source: CatalogueSource
## The parsed index ({snapshot, countries: [{cc, name, lines, file, sha256, size, raw_size}]}),
## empty until load_index() succeeded.
var index := {}
var last_error := ""
var _countries := {}  # cc -> parsed country
var _tasks: Array[int] = []  # decode tasks still running


func _notification(what: int) -> void:
	# Every pool task must be waited for, also when the game quits during a load.
	if what == NOTIFICATION_PREDELETE:
		for task in _tasks:
			WorkerThreadPool.wait_for_task_completion(task)


func _init(from: CatalogueSource) -> void:
	source = from


## Loads and checks the index. Returns "" or the error (also in last_error).
func load_index() -> String:
	var bytes: PackedByteArray = await source.fetch(INDEX_FILE)
	if bytes.is_empty():
		return _fail("catalogue index: %s" % source.last_error)
	var parsed := parse_index(bytes)
	if not parsed.error.is_empty():
		return _fail("catalogue index %s: %s" % [source.describe(), parsed.error])
	index = parsed.index
	_countries.clear()
	last_error = ""
	return ""


## The country entries of the index, sorted by code.
func countries() -> Array:
	return index.get("countries", [])


## The parsed country `cc` (fetched, verified and decoded on first use), or {} with last_error.
func country(cc: String) -> Dictionary:
	if _countries.has(cc):
		return _countries[cc]
	var entry := {}
	for e: Dictionary in countries():
		if e.cc == cc:
			entry = e
	if entry.is_empty():
		_fail("country %s is not in the catalogue" % cc)
		return {}
	var stored: PackedByteArray = await source.fetch(entry.file)
	if stored.is_empty():
		_fail("catalogue %s: %s" % [cc, source.last_error])
		return {}
	# Austria is ~10 MB of JSON (~1 s to check and index): decode on a worker thread so the
	# menu keeps drawing. decode_country is static and touches no shared state.
	var box := {}
	var snapshot: String = index.snapshot
	var task := WorkerThreadPool.add_task(func(): box.result = decode_country(stored, entry, snapshot))
	_tasks.append(task)
	while not WorkerThreadPool.is_task_completed(task):
		await (Engine.get_main_loop() as SceneTree).process_frame
	_tasks.erase(task)
	WorkerThreadPool.wait_for_task_completion(task)
	var parsed: Dictionary = box.result
	if not parsed.error.is_empty():
		_fail("catalogue %s (%s): %s" % [cc, entry.file, parsed.error])
		return {}
	_countries[cc] = parsed.country
	last_error = ""
	return parsed.country


## Country `cc` if country() already fetched it, else {} (no fetch, no await).
func loaded_country(cc: String) -> Dictionary:
	return _countries.get(cc, {})


func _fail(message: String) -> String:
	last_error = message
	push_warning("LineCatalogue: " + message)
	return message


## The OpenStreetMap page of a route relation (where players can fix an incomplete route).
static func relation_url(relation: int) -> String:
	return OSM_RELATION_URL % relation


# --- Index ---------------------------------------------------------------------------------

## {index, error}: the index file checked and normalised (sizes as int).
static func parse_index(bytes: PackedByteArray) -> Dictionary:
	var json := JSON.new()
	if json.parse(bytes.get_string_from_utf8()) != OK:
		return _err("not valid JSON (line %d: %s)" % [json.get_error_line(), json.get_error_message()])
	var d: Variant = json.data
	if not d is Dictionary or d.get("format") != INDEX_FORMAT:
		return _err("not a line catalogue index (format must be \"%s\")" % INDEX_FORMAT)
	if d.get("format_version") != FORMAT_VERSION:
		return _err("format_version %s, this game reads %s" % [d.get("format_version"), FORMAT_VERSION])
	if not _snapshot_ok(d.get("snapshot")):
		return _err("snapshot missing or malformed")
	if not d.get("countries") is Array:
		return _err("countries must be an array")
	var out := []
	var seen := {}
	for c: Variant in d.countries:
		if not c is Dictionary:
			return _err("country entry is not an object")
		var cc: Variant = c.get("cc")
		if not (cc is String and _is_cc(cc)):
			return _err("country code %s is not two upper-case letters" % [cc])
		if seen.has(cc):
			return _err("country %s listed twice" % cc)
		seen[cc] = true
		var sha: Variant = c.get("sha256")
		if not (sha is String and _is_hex64(sha)):
			return _err("%s: sha256 must be 64 lower-case hex digits" % cc)
		var file: Variant = c.get("file", "%s.%s.json.zst" % [sha, cc])
		# Only the content-addressed name: nothing like "../x" may reach the source.
		if file != "%s.%s.json.zst" % [sha, cc]:
			return _err("%s: file must be \"<sha256>.%s.json.zst\"" % [cc, cc])
		var size: Variant = c.get("size")
		if not _is_int(size) or size <= 0 or size > CatalogueSource.MAX_FILE_SIZE:
			return _err("%s: size must be 1..%d" % [cc, CatalogueSource.MAX_FILE_SIZE])
		var raw_size: Variant = c.get("raw_size", 0)
		if not _is_int(raw_size) or raw_size < 0 or raw_size > MAX_RAW_SIZE:
			return _err("%s: raw_size must be 0..%d" % [cc, MAX_RAW_SIZE])
		var lines: Variant = c.get("lines", 0)
		if not _is_int(lines) or lines < 0:
			return _err("%s: lines must be a count" % cc)
		var cname: Variant = c.get("name", cc)
		if not cname is String:
			return _err("%s: name must be a string" % cc)
		out.append({"cc": cc, "name": cname if not cname.is_empty() else cc, "lines": int(lines),
			"file": file, "sha256": sha, "size": int(size), "raw_size": int(raw_size)})
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.cc < b.cc)
	return {"index": {"snapshot": d.snapshot, "countries": out}, "error": ""}


# --- Country file --------------------------------------------------------------------------

## {country, error}: the stored country file (zstd) checked against its index entry, decoded,
## validated and normalised:
##   {cc, name, snapshot,
##    regions: [{name, level, parent, osm, depth}],
##    stops: [{name, lat, lon, osm_id}]  (lat/lon in degrees),
##    lines: [{id, mode, ref, name, network, operator, colour, region, also_in, length_m,
##             stop_count, regions (Dictionary: every region it is listed under, with ancestors),
##             search (folded text), variants: [{relation, name, from, to, length_m,
##             stops (PackedInt32Array), stop_m, run_s (PackedInt32Array, empty = unknown),
##             stop_weight (PackedFloat32Array, empty = unknown), tiles (PackedInt32Array x, y, … absolute; tiles_of()),
##             issues, incomplete}]}]}
static func decode_country(stored: PackedByteArray, entry: Dictionary, snapshot: String) -> Dictionary:
	if stored.size() != entry.size:
		return _err("file has %d bytes, index says %d" % [stored.size(), entry.size])
	var sha := _sha256(stored)
	if sha != entry.sha256:
		return _err("sha256 mismatch (index %s, file %s)" % [entry.sha256, sha])
	var raw_size: int = entry.raw_size if entry.raw_size > 0 else zstd_content_size(stored)
	if raw_size <= 0 or raw_size > MAX_RAW_SIZE:
		return _err("decompressed size unknown or above %d bytes" % MAX_RAW_SIZE)
	var raw := stored.decompress(raw_size, FileAccess.COMPRESSION_ZSTD)
	if raw.size() != raw_size:
		return _err("zstd data decodes to %d bytes, expected %d" % [raw.size(), raw_size])
	return parse_country(raw, entry.cc, snapshot, entry.name)


## {country, error}: a decompressed country file (see decode_country).
static func parse_country(raw: PackedByteArray, cc: String, snapshot: String, country_name := "") -> Dictionary:
	var json := JSON.new()
	if json.parse(raw.get_string_from_utf8()) != OK:
		return _err("not valid JSON (line %d: %s)" % [json.get_error_line(), json.get_error_message()])
	var d: Variant = json.data
	if not d is Dictionary or d.get("format") != FORMAT:
		return _err("not a line catalogue country file (format must be \"%s\")" % FORMAT)
	if d.get("format_version") != FORMAT_VERSION:
		return _err("format_version %s, this game reads %s" % [d.get("format_version"), FORMAT_VERSION])
	if d.get("cc") != cc:
		return _err("file is for country %s, index says %s" % [d.get("cc"), cc])
	if d.get("snapshot") != snapshot:
		return _err("snapshot %s differs from the index (%s)" % [d.get("snapshot"), snapshot])

	var regions := []
	if not d.get("regions") is Array:
		return _err("regions must be an array")
	for i in d.regions.size():
		var r: Variant = d.regions[i]
		if not r is Dictionary or not r.get("name") is String:
			return _err("region %d: needs a name" % i)
		var parent: Variant = r.get("parent")
		# Parents come before their children, so the tree has no cycles.
		if not _is_int(parent) or parent < -1 or parent >= i:
			return _err("region %d: parent must be -1 or an earlier region" % i)
		var level: Variant = r.get("level", 0)
		var osm: Variant = r.get("osm", 0)
		if not _is_int(level) or not _is_int(osm):
			return _err("region %d: level and osm must be integers" % i)
		var depth: int = 0 if parent == -1 else regions[int(parent)].depth + 1
		if depth > MAX_REGION_DEPTH:
			return _err("region %d: nested deeper than %d levels" % [i, MAX_REGION_DEPTH])
		regions.append({"name": r.name, "level": int(level), "parent": int(parent), "osm": int(osm), "depth": depth})

	var stops := []
	if not d.get("stops") is Array:
		return _err("stops must be an array")
	for i in d.stops.size():
		var s: Variant = d.stops[i]
		if not s is Array or s.size() != 4 or not s[0] is String or not _is_int(s[1]) or not _is_int(s[2]) \
				or not _is_int(s[3]) or absf(s[1]) > MAX_E6.lat or absf(s[2]) > MAX_E6.lon:
			return _err("stop %d: must be [name, lat_e6, lon_e6, osm_id] inside the WGS84 range" % i)
		stops.append({"name": s[0], "lat": s[1] / 1e6, "lon": s[2] / 1e6, "osm_id": int(s[3])})

	var lines := []
	if not d.get("lines") is Array:
		return _err("lines must be an array")
	for i in d.lines.size():
		var parsed := _parse_line(d.lines[i], regions, stops)
		if not parsed.error.is_empty():
			return _err("line %d: %s" % [i, parsed.error])
		lines.append(parsed.line)
	LineQuery.index_lines(lines, regions, stops)
	var country := {"cc": cc, "name": country_name if not country_name.is_empty() else cc,
		"snapshot": snapshot, "regions": regions, "stops": stops, "lines": lines}
	# Build the browser's caches here too (on the worker thread for country()).
	LineQuery.by_ref(country)
	LineQuery.children(country, -1)
	return {"country": country, "error": ""}


static func _parse_line(l: Variant, regions: Array, stops: Array) -> Dictionary:
	if not l is Dictionary:
		return _err("not an object")
	if not (l.get("id") is String and not l.id.is_empty()):
		return _err("needs an id")
	for key in ["mode", "ref", "name", "network", "operator", "colour"]:
		if not l.get(key, "") is String:
			return _err("%s must be a string" % key)
	var colour: String = l.get("colour", "")
	if not colour.is_empty() and not _is_colour(colour):
		return _err("colour must be \"#RRGGBB\" or empty")
	var region: Variant = l.get("region", -1)
	if not _is_int(region) or region < -1 or region >= regions.size():
		return _err("region out of range")
	var also_in: Variant = l.get("also_in", [])
	if not also_in is Array or not _ints_in(also_in, 0, regions.size() - 1):
		return _err("also_in must list regions")
	if not l.get("variants") is Array or l.variants.is_empty():
		return _err("needs at least one variant")
	var variants := []
	for k in l.variants.size():
		var parsed := _parse_variant(l.variants[k], stops)
		if not parsed.error.is_empty():
			return _err("variant %d: %s" % [k, parsed.error])
		variants.append(parsed.variant)
	var length: Variant = l.get("length_m", -1)
	var stop_count: Variant = l.get("stop_count", -1)
	if not _is_int(length) or not _is_int(stop_count):
		return _err("length_m and stop_count must be integers")
	if length < 0:
		length = variants.map(func(v): return v.length_m).max()
	if stop_count < 0:
		var distinct := {}
		for v: Dictionary in variants:
			for s in v.stops:
				distinct[s] = true
		stop_count = distinct.size()
	# Every region the line is listed under, with all ancestors (for the browser's tree).
	var in_regions := {}
	var also := Array(PackedInt32Array(also_in))
	for listed: int in [int(region)] + also:
		var r := listed
		while r >= 0 and not in_regions.has(r):
			in_regions[r] = true
			r = regions[r].parent
	var line := {
		"id": l.id, "mode": l.get("mode", "bus"), "ref": l.get("ref", ""), "name": l.get("name", ""),
		"network": l.get("network", ""), "operator": l.get("operator", ""), "colour": colour,
		"region": int(region), "also_in": also,
		"length_m": int(length), "stop_count": int(stop_count), "regions": in_regions, "variants": variants,
	}
	return {"line": line, "error": ""}


static func _parse_variant(v: Variant, stops: Array) -> Dictionary:
	if not v is Dictionary:
		return _err("not an object")
	if not _is_int(v.get("relation")) or v.relation <= 0:
		return _err("relation must be a positive OSM id")
	for key in ["name", "from", "to"]:
		if not v.get(key, "") is String:
			return _err("%s must be a string" % key)
	var length: Variant = v.get("length_m", 0)
	if not _is_int(length) or length < 0:
		return _err("length_m must be a non-negative integer")
	var stop_list: Variant = v.get("stops", [])
	if not stop_list is Array or not _ints_in(stop_list, 0, stops.size() - 1):
		return _err("stops must index the stop table")
	var coded: Variant = v.get("tiles", [])
	if not coded is Array or coded.size() % 2 != 0 or not _ints_in(coded, -GRID, GRID):
		return _err("tiles must be delta-coded x, y pairs")
	var tiles := PackedInt32Array(coded)
	for k in range(2, tiles.size()):
		tiles[k] += tiles[k - 2]
	for k in tiles.size():
		if tiles[k] < 0 or tiles[k] >= GRID:
			return _err("tile %d is outside the z14 grid" % (k / 2))
	# Optional, additive in 0.1 (ADR 0019 §2): metres climbed along the route; -1 = unknown. A
	# malformed value only loses the climb, not the country (older games ignore the field too).
	var climb: Variant = v.get("climb_m", -1)
	if not _is_int(climb) or climb < 0:
		climb = -1
	# Optional, additive in 0.1 (ADR 0020 §3), one value per stop; malformed = missing, like climb_m.
	var stop_m := _rising_ints(v.get("stop_m"), stop_list.size())
	var run_s := _rising_ints(v.get("run_s"), stop_list.size())
	var weights := _weights(v.get("stop_weight"), stop_list.size())
	var issues: Variant = v.get("issues", [])
	if not issues is Array:
		return _err("issues must be strings")
	for issue: Variant in issues:
		if not issue is String:
			return _err("issues must be strings")
	return {"variant": {
		"relation": int(v.relation), "name": v.get("name", ""), "from": v.get("from", ""), "to": v.get("to", ""),
		"length_m": int(length), "climb_m": int(climb), "stops": PackedInt32Array(stop_list), "tiles": tiles,
		"stop_m": stop_m, "run_s": run_s, "stop_weight": weights,
		"issues": PackedStringArray(issues), "incomplete": INCOMPLETE_ISSUE in issues,
	}, "error": ""}


## The z14 tiles (x, y) of a parsed variant, in route order.
static func tiles_of(variant: Dictionary) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var t: PackedInt32Array = variant.tiles
	for k in range(0, t.size(), 2):
		out.append(Vector2i(t[k], t[k + 1]))
	return out


# --- Helpers -------------------------------------------------------------------------------

## The decompressed size a zstd frame header declares, or -1 (not zstd, or size not stored).
static func zstd_content_size(stored: PackedByteArray) -> int:
	if stored.size() < 6 or stored.decode_u32(0) != 0xFD2FB528:
		return -1
	var fhd := stored[4]
	var fcs_flag := fhd >> 6
	var single_segment := (fhd >> 5) & 1
	var pos: int = 5 + (0 if single_segment else 1) + [0, 1, 2, 4][fhd & 3]
	var fcs_size: int = [single_segment, 2, 4, 8][fcs_flag]
	if fcs_size == 0 or stored.size() < pos + fcs_size:
		return -1
	match fcs_size:
		1:
			return stored[pos]
		2:
			return stored.decode_u16(pos) + 256
		4:
			return stored.decode_u32(pos)
	var size := stored.decode_s64(pos)
	return size if size >= 0 else -1


static func _sha256(bytes: PackedByteArray) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(bytes)
	return ctx.finish().hex_encode()


static func _err(message: String) -> Dictionary:
	return {"error": message}


## JSON numbers arrive as float; an integer is a whole number in the exactly representable range.
static func _is_int(v: Variant) -> bool:
	if v is int:
		return true
	return v is float and is_finite(v) and v == floorf(v) and absf(v) <= 9007199254740992.0


## "#RRGGBB" (hot path, may run on a worker thread: no shared RegEx).
static func _is_colour(s: String) -> bool:
	if s.length() != 7 or s[0] != "#":
		return false
	for k in range(1, 7):
		if not s[k] in "0123456789abcdefABCDEF":
			return false
	return true


## True if every element of `list` is a whole number in [low, high] (hot path: no lambdas).
static func _ints_in(list: Array, low: int, high: int) -> bool:
	for x: Variant in list:
		if not (x is float or x is int) or x < low or x > high or x != floorf(x):
			return false
	return true


## `list` as `count` whole numbers >= 0 that never decrease, else empty.
static func _rising_ints(list: Variant, count: int) -> PackedInt32Array:
	if not list is Array or list.size() != count or not _ints_in(list, 0, 0x7FFFFFFF):
		return PackedInt32Array()
	var out := PackedInt32Array(list)
	for k in range(1, out.size()):
		if out[k] < out[k - 1]:
			return PackedInt32Array()
	return out


## `list` as `count` numbers from 0 to MAX_WEIGHT, else empty.
static func _weights(list: Variant, count: int) -> PackedFloat32Array:
	if not list is Array or list.size() != count:
		return PackedFloat32Array()
	for x: Variant in list:
		if not (x is float or x is int) or not (x >= 0.0 and x <= MAX_WEIGHT):
			return PackedFloat32Array()
	return PackedFloat32Array(list)


static func _is_cc(s: String) -> bool:
	return _matches("^[A-Z]{2}$", s)


static func _is_hex64(s: String) -> bool:
	return _matches("^[0-9a-f]{64}$", s)


static func _snapshot_ok(s: Variant) -> bool:
	return s is String and s.length() <= 64 and _matches("^[0-9A-Za-z._:-]+$", s)


static func _matches(pattern: String, s: String) -> bool:
	if not _regexes.has(pattern):
		_regexes[pattern] = RegEx.create_from_string(pattern)
	return _regexes[pattern].search(s) != null
