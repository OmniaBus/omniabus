extends "res://tests/framework/test_case.gd"
## PlacedObjects (world/objects/placed_objects.gd): decoding objects.bin, refusing broken parts;
## ObjectStyles: class fallback and regional styles.

const OBJ := preload("res://world/objects/placed_objects.gd")


func _sample() -> Array:
	return [
		{"class": "traffic_light.vehicle.3aspect", "pos": Vector3(12.34, 301.5, -56.78), "heading": 1.5708,
			"params": {"height": 3.2, "signal_group": "c1.g1"}},
		{"class": "bus_stop.pole", "pos": Vector3(-1.0, 300.0, 2.0), "heading": -PI + 0.0001, "scale": 1.25,
			"params": {"name": "Gründberg", "stop": 6000000001, "lines": "33;38", "count": -7}},
		{"class": "bench", "pos": Vector3(0.0, 299.99, 0.0), "params": {"next_to": {"link": 1}}},
	]


func test_round_trip() -> void:
	var o := PlacedObjects.decode(PlacedObjects.encode(_sample(), [{"id": "c1", "position": [1, 2, 3],
		"groups": {"g1": {"kind": "vehicle", "heading": 0.5}}}]))
	assert_true(o != null, "decodes")
	assert_eq(o.count, 3)
	assert_eq(o.class_of(0), "traffic_light.vehicle.3aspect")
	assert_vec_near(o.positions[0], Vector3(12.34, 301.5, -56.78), 0.006, "position to the cm")
	assert_near(o.headings[0], 1.5708, 1e-4, "heading")
	assert_near(o.headings[1], -PI + 0.0001, 1e-4, "heading near -pi")
	assert_near(o.scales[1], 1.25, 1e-3, "scale")
	assert_near(o.scales[0], 1.0, 1e-6, "default scale")
	assert_near(o.params(0).height, 3.2, 1e-5, "f32 param")
	assert_eq(o.params(0).signal_group, "c1.g1", "string link")
	assert_eq(o.params(1).name, "Gründberg", "UTF-8 string")
	assert_eq(o.params(1).stop, 6000000001, "i64 OSM id")
	assert_eq(o.params(1).count, -7, "i32")
	assert_eq(o.params(2).next_to, 1, "instance link")
	assert_eq(o.controllers.size(), 1)
	assert_true(o.transform(1).basis.get_scale().is_equal_approx(Vector3.ONE * 1.25), "transform scale")


func test_empty_part() -> void:
	var o := PlacedObjects.decode(PlacedObjects.encode([]))
	assert_true(o != null and o.count == 0 and o.controllers.is_empty(), "no objects is valid")


func test_python_writer_matches() -> void:
	# The fixture region is written by tests/fixtures/make_objects.py (the reference writer).
	var region := WorldRegion.open(fixture_tile_dir("mini-region"))
	var bytes := region.part("18/141475/90765", "objects.bin")
	var o := PlacedObjects.decode(bytes)
	assert_true(o != null, "fixture decodes")
	assert_eq(o.controllers.size(), 1)
	assert_eq(o.controllers[0].id, "c1")
	assert_eq(o.class_of(0), "traffic_light.vehicle.3aspect")
	assert_eq(o.params(1).mounting, "mast_arm")


func _expect_refused(bytes: PackedByteArray, fragment: String) -> void:
	expect_error("objects.bin")
	assert_true(PlacedObjects.decode(bytes) == null, "refused: " + fragment)
	assert_true(PlacedObjects.last_error.contains(fragment), "'%s' in '%s'" % [fragment, PlacedObjects.last_error])


func test_refuses_bad_magic_version_and_size() -> void:
	var good := PlacedObjects.encode(_sample())
	var b := good.duplicate()
	b[0] = 0x58
	_expect_refused(b, "magic")
	b = good.duplicate()
	b.encode_u32(4, 2)
	_expect_refused(b, "version")
	b = good.duplicate()
	b.append(0)
	_expect_refused(b, "size")
	_expect_refused(good.slice(0, 20), "magic")


func test_refuses_hostile_counts() -> void:
	var b := PlacedObjects.encode(_sample())
	b.encode_u32(8, 2000000)
	_expect_refused(b, "limits")
	b = PlacedObjects.encode(_sample())
	b.encode_u32(20, 0x7FFFFFFF)
	_expect_refused(b, "limits")


func test_refuses_out_of_range_indices_and_values() -> void:
	var recs := _sample()
	recs[2].params = {"next_to": {"link": 3}}
	_expect_refused(PlacedObjects.encode(recs), "link")
	recs = _sample()
	recs[0].pos = Vector3(60000.0, 0.0, 0.0)
	_expect_refused(PlacedObjects.encode(recs), "out of range")
	recs = _sample()
	recs[0].params = {"height": INF}
	_expect_refused(PlacedObjects.encode(recs), "finite")
	# A class index past the string table.
	var b := PlacedObjects.encode(_sample())
	var strings_bytes := b.decode_u32(16)
	b.encode_u16(32 + strings_bytes, 999)
	_expect_refused(b, "class index")


func test_refuses_truncated_tables_and_overlapping_params() -> void:
	var b := PlacedObjects.encode(_sample())
	b.encode_u32(12, b.decode_u32(12) + 5)  # more strings than the table holds
	_expect_refused(b, "string")
	# Params offset past the blob.
	b = PlacedObjects.encode([{"class": "bench", "pos": Vector3.ZERO, "params": {"length": 2.0}}])
	var strings_bytes := b.decode_u32(16)
	b.encode_u32(32 + strings_bytes + 18, 999)
	_expect_refused(b, "past the blob")
	# Many records pointing into one long params entry at every byte: the decode budget stops it.
	var params := {}
	for k in 60:
		params["k%d" % k] = 1.0
	var recs: Array = [{"class": "bench", "pos": Vector3.ZERO, "params": params}]
	for k in 300:
		recs.append({"class": "bench", "pos": Vector3.ZERO})
	b = PlacedObjects.encode(recs)
	strings_bytes = b.decode_u32(16)
	var n := recs.size()
	for k in range(1, n):  # record k starts its params at byte 0 (the shared count byte)
		b.encode_u32(32 + strings_bytes + 18 * n + 4 * k, 0)
	assert_true(PlacedObjects.decode(b) != null, "shared offsets decode once")
	# Offsets inside the entry list, each starting a different (hostile) parse.
	b = PlacedObjects.encode(recs)
	for k in range(1, n):
		b.encode_u32(32 + strings_bytes + 18 * n + 4 * k, 0)
	b[32 + strings_bytes + 22 * n] = 255  # the shared entry claims 255 params
	_expect_refused(b, "params")


func test_refuses_unknown_param_type() -> void:
	var b := PlacedObjects.encode([{"class": "bench", "pos": Vector3.ZERO, "params": {"length": 2.0}}])
	var strings_bytes := b.decode_u32(16)
	var blob := 32 + strings_bytes + 22  # after the columns of one record
	assert_eq(b[blob], 1, "one param")
	b[blob + 3] = 9  # its type
	_expect_refused(b, "unknown type")


func test_refuses_broken_controllers() -> void:
	var bad := [
		[{"position": [0, 0, 0], "groups": {"g": {"kind": "vehicle", "heading": 0}}}],  # no id
		[{"id": "a", "position": [0, 0], "groups": {"g": {"kind": "vehicle", "heading": 0}}}],
		[{"id": "a", "position": [0, 0, 0], "groups": {}}],
		[{"id": "a", "position": [0, 0, 0], "groups": {"g": {"kind": "tram", "heading": 0}}}],
		[{"id": "a", "position": [0, 0, 0], "groups": {"g": {"kind": "vehicle"}}}],
		[{"id": "a", "position": [0, 0, 0], "groups": {"g": {"kind": "vehicle", "heading": 0}}},
			{"id": "a", "position": [0, 0, 0], "groups": {"g": {"kind": "vehicle", "heading": 0}}}],
	]
	for c: Array in bad:
		_expect_refused(PlacedObjects.encode(_sample(), c), "controller")
	var group := {"g": {"kind": "vehicle", "heading": 0}}
	var bad_programs := [
		{"programs": 5},
		{"programs": [{"id": "day", "phases": 1000000}]},
		{"programs": [{"id": "day", "phases": [{"green": "g1", "duration_s": 10}]}]},
		{"programs": [{"id": "day", "phases": [{"green": [], "duration_s": -1}]}]},
		{"programs": [{"id": "day", "phases": [{"green": [], "duration_s": 1e9}]}]},
		{"programs": [{"id": "night", "flashing_amber": 3}]},
		{"schedule": [{"from": 5, "program": "day"}]},
		{"schedule": 7},
	]
	for extra: Dictionary in bad_programs:
		var c := {"id": "a", "position": [0, 0, 0], "groups": group}
		c.merge(extra)
		_expect_refused(PlacedObjects.encode(_sample(), [c]), "controller")
	_expect_refused(PlacedObjects.encode(_sample(), [{"id": "a.b", "position": [0, 0, 0], "groups": group}]), "controller")
	_expect_refused(PlacedObjects.encode(_sample(), [{"id": "a", "position": [0, 0, 0],
		"groups": {"g:1": {"kind": "vehicle", "heading": 0}}}]), "controller")
	var b := PlacedObjects.encode([], [{"id": "a"}])
	b.resize(b.size() - 1)  # cut the JSON
	b.encode_u32(24, b.decode_u32(24) - 1)
	_expect_refused(b, "JSON")


# --- styles ---

func test_class_fallback_by_dropping_segments() -> void:
	assert_eq(ObjectStyles.resolve("traffic_light.vehicle.3aspect", []), "signal_vehicle")
	assert_eq(ObjectStyles.resolve("traffic_light.bicycle", []), "signal_vehicle", "unknown kind -> traffic_light")
	assert_eq(ObjectStyles.resolve("sign.prohibition.speed_limit.variable", []), "sign")
	assert_eq(ObjectStyles.resolve("spaceship.mothership", []), "", "unknown class: nothing")
	assert_eq(ObjectStyles.resolve("bus_stop.pole.linz_ag", ["at"]), "stop_pole", "outside Linz: generic pole")


func test_regional_style_most_specific_first() -> void:
	var linz := ["at", "at.ooe", "at.ooe.linz"]
	assert_eq(ObjectStyles.resolve("bus_stop.pole.linz_ag", linz), "stop_pole_linz_ag")
	assert_eq(ObjectStyles.resolve("bus_stop.pole", linz), "stop_pole", "builtin when Linz has no entry")


func test_sign_cells() -> void:
	assert_eq(ObjectStyles.sign_cell_name("sign.prohibition.speed_limit", 50), "speed_50")
	assert_eq(ObjectStyles.sign_cell_name("sign.prohibition.speed_limit", 47), "speed_50", "nearest value")
	assert_eq(ObjectStyles.sign_cell_name("sign.prohibition.speed_limit", 0), "speed_50", "no value")
	assert_eq(ObjectStyles.sign_cell_name("sign.prohibition.speed_limit.variable", 30), "speed_30")
	assert_eq(ObjectStyles.sign_cell_name("sign.prohibition.speed_limit_end", 60), "speed_end_60")
	assert_eq(ObjectStyles.sign_cell_name("sign.info.zone_30", 0), "zone_30")
	assert_eq(ObjectStyles.sign_cell_name("sign.priority.stop", 0), "stop")
	assert_eq(ObjectStyles.sign_cell_name("sign.warning.deer", 0), "warning", "unknown warning sign")
	assert_eq(ObjectStyles.sign_cell_name("sign.weird", 0), "generic")
	assert_eq(ObjectStyles.sign_cell_name("sign.info.city_limit_end", 0), "city_limit_end")
	for name in ["stop", "city_limit", "city_limit_end", "city_limit_bar", "speed_130", "speed_end_100", "zone_40", "ped_walk", "lamp", "panel", "bus_stop"]:
		assert_true(ObjectStyles.cell_index(name) >= 0, "atlas has " + name)
	assert_true(ObjectStyles.cell_index("speed_50") != ObjectStyles.cell_index("speed_30"), "cells differ")
	assert_true(ObjectStyles.cell_index("city_limit_end") != ObjectStyles.cell_index("city_limit"), "end sign differs")


func test_every_builtin_model_has_a_mesh_and_spec() -> void:
	for style: Dictionary in ObjectStyles.STYLES.values():
		for model: String in style.values():
			assert_true(ObjectStyles.MODELS.has(model), "model spec " + model)
