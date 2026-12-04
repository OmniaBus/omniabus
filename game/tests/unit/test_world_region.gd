extends "res://tests/framework/test_case.gd"
## WorldRegion (world/world_region.gd) and Geo (world/geo.gd) on the synthetic fixture region
## tests/fixtures/tiles/mini-region (format 0.7, two zoom-18 tiles side by side near Linz).

const WEST := "18/141475/90765"
const EAST := "18/141476/90765"
const COPY := "user://test_region"


func after_each() -> void:
	_remove_tree(ProjectSettings.globalize_path(COPY))


func _remove_tree(path: String) -> void:
	var d := DirAccess.open(path)
	if d == null:
		return
	for sub in d.get_directories():
		_remove_tree(path.path_join(sub))
	for f in d.get_files():
		d.remove(f)
	DirAccess.remove_absolute(path)


func _region() -> WorldRegion:
	return WorldRegion.open(fixture_tile_dir("mini-region"))


## Copies the fixture region to COPY and applies `edit` to the parsed manifest.
func _copy(edit: Callable) -> String:
	var src := fixture_tile_dir("mini-region")
	for id in [WEST, EAST]:
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(COPY.path_join(id)))
		for f in DirAccess.get_files_at(src.path_join(id)):
			DirAccess.copy_absolute(src.path_join(id).path_join(f), ProjectSettings.globalize_path(COPY.path_join(id).path_join(f)))
	var manifest: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(src.path_join("manifest.json")))
	edit.call(manifest)
	var out := FileAccess.open(COPY.path_join("manifest.json"), FileAccess.WRITE)
	out.store_string(JSON.stringify(manifest))
	out.close()
	return COPY


## Replaces part `part_name` of `tile_id` in COPY by `raw` (stored as zstd) and fixes the manifest.
func _replace_part(tile_id: String, part_name: String, raw: PackedByteArray) -> void:
	var stored := raw.compress(FileAccess.COMPRESSION_ZSTD)
	var f := FileAccess.open(COPY.path_join(tile_id).path_join(part_name + ".zst"), FileAccess.WRITE)
	f.store_buffer(stored)
	f.close()
	var manifest: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(COPY.path_join("manifest.json")))
	var p: Dictionary = manifest.tiles[tile_id].parts[part_name]
	p.sha256 = FileAccess.get_sha256(COPY.path_join(tile_id).path_join(part_name + ".zst"))
	p.size = stored.size()
	p.raw_size = raw.size()
	var out := FileAccess.open(COPY.path_join("manifest.json"), FileAccess.WRITE)
	out.store_string(JSON.stringify(manifest))
	out.close()


# --- Geo ---

func test_mercator_tile_edges() -> void:
	assert_near(Geo.tile_lon(0, 0), -180.0, 1e-12, "west edge of the world")
	assert_near(Geo.tile_lat(0, 0), 85.0511287798, 1e-9, "north edge of Web Mercator")
	assert_near(Geo.tile_lat(1, 1), 0.0, 1e-12, "equator")
	assert_near(Geo.tile_lon(8842, 14), 14.2822265625, 1e-9, "z14 column of the Linz tile")


func test_ecef_of_known_points() -> void:
	var p := Geo.ecef(0.0, 0.0, 0.0)
	assert_near(p[0], Geo.A, 1e-6, "equator / Greenwich on the x axis")
	var pole := Geo.ecef(0.0, 90.0, 0.0)
	assert_near(pole[2], 6356752.314245, 1e-3, "polar radius")


func test_frame_transform_between_neighbours() -> void:
	var r := _region()
	var w: Dictionary = r.meta(WEST).origin
	var e: Dictionary = r.meta(EAST).origin
	var xf := Geo.frame_transform(e, w)
	# Values from tests/fixtures/make_mini_region.py (independent Python implementation).
	assert_vec_near(xf.origin, Vector3(101.828395, -0.000811, -0.000912), 1e-4, "east origin in the west frame")
	var back := Geo.frame_transform(w, e) * xf
	assert_vec_near(back.origin, Vector3.ZERO, 1e-6, "there and back")
	assert_vec_near(back.basis.x, Vector3.RIGHT, 1e-6, "there and back: no rotation")
	assert_near(absf(xf.basis.determinant() - 1.0), 0.0, 1e-6, "rigid")
	var same := Geo.frame_transform(w, w)
	assert_vec_near(same.origin, Vector3.ZERO, 1e-9, "same frame")


func test_shared_corners_meet() -> void:
	var r := _region()
	var xf := r.transform(WEST, EAST)
	var east_corners: Array = r.meta(EAST).corners
	var west_corners: Array = r.meta(WEST).corners
	# East tile's NW / SW corners = west tile's NE / SE corners (same geodetic points).
	for pair in [[0, 1], [3, 2]]:
		var e: Array = east_corners[pair[0]]
		var w: Array = west_corners[pair[1]]
		var p := xf * Vector3(e[0], 0.0, e[1])
		assert_near(p.x, w[0], 2e-3, "corner %d x" % pair[0])
		assert_near(p.z, w[1], 2e-3, "corner %d z" % pair[0])


# --- manifest and parts ---

func test_opens_the_fixture_region() -> void:
	var r := _region()
	assert_true(r != null, "opens")
	assert_eq(r.id, "mini-region")
	assert_eq(r.format_version, "0.7")
	assert_false(r.legacy)
	assert_eq(r.tile_ids(), [WEST, EAST] as Array[String], "tiles sorted west to east")
	assert_eq(r.spawn_tile(), WEST)
	assert_eq(r.transform(WEST, WEST), Transform3D.IDENTITY)


func test_legacy_tile_opens_as_one_tile_region() -> void:
	var r := WorldRegion.open(fixture_tile_dir())
	assert_true(r.legacy, "0.4 tile")
	assert_eq(r.tile_ids(), ["mini-test"] as Array[String])
	assert_eq(r.transform("mini-test", "mini-test"), Transform3D.IDENTITY)
	var v := r.view("mini-test")
	assert_eq(v.stops.size(), 2)
	assert_eq(v.stops[0].tile, "mini-test")


func test_parts_are_decompressed_and_checked() -> void:
	var r := _region()
	var meta := r.part(WEST, "tile.json")
	assert_true(meta.get_string_from_utf8().contains("\"enu-v1\""), "tile.json decompressed")
	var stored := r.part(WEST, "terrain.bin", false)
	assert_eq(stored.decode_u32(0), 0xFD2FB528, "stored terrain is the zstd frame")
	assert_eq(r.part(EAST, "lamps.bin").size(), 0, "a missing optional part is empty")


func test_optional_part_versions() -> void:
	var r := _region()
	assert_true(r.has_part(WEST, "surface.bin"), "surface raster present")
	assert_false(r.has_part(EAST, "lamps.bin"), "optional part the tile lacks")
	assert_false(r.has_part(WEST, "water.bin"), "unknown part")
	_copy(func(m: Dictionary) -> void:
		m.tiles[WEST].parts["surface.bin"].part_version = 2
		m.tiles[EAST].parts["surface.bin"].erase("part_version"))
	r = WorldRegion.open(COPY)
	assert_false(r.has_part(WEST, "surface.bin"), "a newer part version is ignored")
	assert_true(r.has_part(EAST, "surface.bin"), "no part_version means 1")


func test_damaged_part_fails_its_sha256() -> void:
	_copy(func(_m: Dictionary) -> void: pass)
	var path := COPY.path_join(WEST).path_join("trees.bin.zst")
	var bytes := FileAccess.get_file_as_bytes(path)
	bytes[bytes.size() - 1] ^= 0xFF
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(bytes)
	f.close()
	expect_error("sha256 mismatch")
	assert_eq(WorldRegion.open(COPY).part(WEST, "trees.bin").size(), 0)


func test_wrong_raw_size_fails() -> void:
	_copy(func(m: Dictionary) -> void: m.tiles[WEST].parts["trees.bin"].raw_size = 12)
	expect_error("decompresses to")
	assert_eq(WorldRegion.open(COPY).part(WEST, "trees.bin").size(), 0)


func test_missing_part_file_fails() -> void:
	_copy(func(_m: Dictionary) -> void: pass)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(COPY.path_join(EAST).path_join("meshes.glb.zst")))
	expect_error("not found")
	assert_eq(WorldRegion.open(COPY).part(EAST, "meshes.glb").size(), 0)


func test_manifest_checks() -> void:
	var cases := {
		"lacks part 'terrain.bin'": func(m: Dictionary) -> void: m.tiles[WEST].parts.erase("terrain.bin"),
		"names file": func(m: Dictionary) -> void: m.tiles[WEST].parts["terrain.bin"].file = "../x.zst",
		"needs sha256 and raw_size": func(m: Dictionary) -> void: m.tiles[WEST].parts["meshes.glb"].erase("sha256"),
		"needs mesher 2": func(m: Dictionary) -> void: m.tiles[EAST].min_mesher = 2,
		"invalid tile id": func(m: Dictionary) -> void: m.tiles["18/141475/x"] = m.tiles[WEST],
		"has format 0.8": func(m: Dictionary) -> void: m.tiles[WEST].format_version = "0.8",
		"region format 0.6": func(m: Dictionary) -> void: m.format_version = "0.6",
		"frame must be enu-v1": func(m: Dictionary) -> void: m.frame = "flat-enu-v0",
		"more than 1024 tiles": func(m: Dictionary) -> void:
			for i in 1025:
				m.tiles["18/%d/1" % i] = m.tiles[WEST],
		"tile.json' raw_size above 16777216": func(m: Dictionary) -> void: m.tiles[WEST].parts["tile.json"].raw_size = 17 * 1024 * 1024,
		"terrain.bin' raw_size above 33554432": func(m: Dictionary) -> void: m.tiles[EAST].parts["terrain.bin"].raw_size = 40 * 1024 * 1024,
	}
	for fragment: String in cases:
		_copy(cases[fragment])
		expect_error(fragment)
		assert_true(WorldRegion.open(COPY) == null, fragment)
		assert_true(WorldRegion.last_error != OK, fragment + ": error code")


func test_tile_ids_are_validated() -> void:
	for bad in ["14/8842", "14/a/1", "14/16384/0", "-1/0/0", "14/08842/5672", "25/0/0"]:
		assert_eq(WorldRegion.parse_tile_id(bad), [] as Array[int], bad)
	assert_eq(WorldRegion.parse_tile_id("14/8842/5672"), [14, 8842, 5672] as Array[int])


func test_meta_must_match_its_tile() -> void:
	_copy(func(_m: Dictionary) -> void: pass)
	var meta: Dictionary = JSON.parse_string(_region().part(EAST, "tile.json").get_string_from_utf8())
	meta.id = WEST
	_replace_part(EAST, "tile.json", JSON.stringify(meta).to_utf8_buffer())
	expect_error("tile.json needs id")
	assert_true(WorldRegion.open(COPY).meta(EAST).is_empty())



func test_meta_bounds_must_be_a_tile_sized_box() -> void:
	var cases := {
		"huge": {"min_x": -9e6, "max_x": 9e6, "min_z": -50.0, "max_z": 50.0},
		"inverted": {"min_x": 50.0, "max_x": -50.0, "min_z": -50.0, "max_z": 50.0},
		"missing": {"min_x": -50.0, "max_x": 50.0, "min_z": -50.0},
	}
	for name: String in cases:
		_copy(func(_m: Dictionary) -> void: pass)
		var meta: Dictionary = JSON.parse_string(_region().part(EAST, "tile.json").get_string_from_utf8())
		meta.bounds = cases[name]
		_replace_part(EAST, "tile.json", JSON.stringify(meta).to_utf8_buffer())
		expect_error("bounds")
		assert_true(WorldRegion.open(COPY).meta(EAST).is_empty(), name)


# --- view: stops, stitched routes, spawn ---

func test_view_stitches_routes_across_tiles() -> void:
	var r := _region()
	var v := r.view(WEST)
	assert_eq(v.stops.size(), 2, "one stop per tile")
	assert_eq(v.routes.size(), 2, "both directions")
	var east: Dictionary = v.routes[0]
	assert_eq(east.osm_relation, 3001)
	assert_eq(east.points.size(), 25, "13 + 13 points, the shared split point once")
	assert_eq(east.lane_offsets.size(), 25)
	assert_eq(east.stops, [0, 1], "west stop, then east stop")
	# Evenly spaced along the road: no jump or doubled point at the tile edge.
	var lengths := []
	for i in east.points.size() - 1:
		var a: Array = east.points[i]
		var b: Array = east.points[i + 1]
		lengths.append(Vector3(b[0] - a[0], b[1] - a[1], b[2] - a[2]).length())
	assert_true(lengths.min() > 5.0 and lengths.max() < 9.0, "segment lengths %s..%s m" % [lengths.min(), lengths.max()])
	var first: Array = east.points[0]
	var last: Array = east.points[-1]
	assert_true(last[0] - first[0] > 150.0, "runs east through both tiles")
	assert_eq(v.routes[1].stops, [1, 0], "the other direction")


func test_view_in_the_east_frame() -> void:
	var r := _region()
	var w := r.view(WEST)
	var e := r.view(EAST)
	var xf := r.transform(EAST, WEST)  # west frame -> east frame
	for i in 2:
		var pw: Array = w.stops[i].position
		var pe: Array = e.stops[i].position
		assert_vec_near(xf * Vector3(pw[0], pw[1], pw[2]), Vector3(pe[0], pe[1], pe[2]), 1e-3, "stop %d" % i)
	assert_eq(e.origin, r.meta(EAST).origin, "the sun follows the anchor tile")
	assert_near(w.spawn.heading_deg, -90.0, 1e-4, "spawn heading in its own tile")
	assert_near(e.spawn.heading_deg, -90.0, 0.01, "spawn heading turned by the tiny frame rotation")
	assert_true(e.spawn.position[0] < -100.0, "spawn in the west tile, seen from the east frame")


func test_missing_route_piece_fails() -> void:
	_copy(func(m: Dictionary) -> void: m.lines[0].tiles.append(EAST))
	expect_error("line 3001 piece 2 missing")
	assert_true(WorldRegion.open(COPY).view(WEST).is_empty())


func test_unknown_stop_fails() -> void:
	_copy(func(m: Dictionary) -> void: m.lines[1].stops.append(4711))
	expect_error("serves stop 4711")
	assert_true(WorldRegion.open(COPY).view(WEST).is_empty())


func test_line_in_a_tile_the_region_lacks_fails() -> void:
	_copy(func(m: Dictionary) -> void: m.lines[0].tiles[1] = "18/1/1")
	expect_error("which the region lacks")
	assert_true(WorldRegion.open(COPY).view(WEST).is_empty())
