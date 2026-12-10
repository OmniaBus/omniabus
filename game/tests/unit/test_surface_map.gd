extends "res://tests/framework/test_case.gd"
## Hard ground surfaces (world/surface_map.gd, contract/ground): palette names, checks of the
## `surface` meta and the R8 type image.

const SurfaceMap := preload("res://world/surface_map.gd")
const T := SurfaceMap.Type

const TERRAIN := {"min_x": -10, "min_z": -6}


func _meta(palette: Array, w := 4, d := 3) -> Dictionary:
	return {"encoding": "uint8", "spacing": 2.0, "min_x": -10, "min_z": -6, "width": w, "depth": d, "palette": palette}


func test_names_map_to_types() -> void:
	assert_eq(SurfaceMap.type_of("grass"), T.GRASS)
	assert_eq(SurfaceMap.type_of("paved"), T.PAVED)
	assert_eq(SurfaceMap.type_of("Asphalt"), T.PAVED, "case does not matter")
	assert_eq(SurfaceMap.type_of("sett"), T.PAVING)
	assert_eq(SurfaceMap.type_of("fine_gravel"), T.GRAVEL)
	assert_eq(SurfaceMap.type_of("dirt"), T.SAND)


func test_unknown_names_are_grass() -> void:
	assert_eq(SurfaceMap.type_of("lava"), T.GRASS)
	assert_eq(SurfaceMap.type_of(7), T.GRASS, "not even a string")
	assert_eq(SurfaceMap.type_of(null), T.GRASS)


func test_lut_maps_every_index() -> void:
	var lut := SurfaceMap.type_lut(["grass", "paved", "lava", "sand"])
	assert_eq(lut.size(), SurfaceMap.MAX_PALETTE)
	assert_eq(lut.slice(0, 5), PackedFloat32Array([T.GRASS, T.PAVED, T.GRASS, T.SAND, T.GRASS]))
	assert_eq(SurfaceMap.type_lut(range(40).map(func(_i: int) -> String: return "paved")).size(), SurfaceMap.MAX_PALETTE)


func test_image_applies_the_palette() -> void:
	var meta := _meta(["grass", "paved", "lava", "gravel"])
	var raster := PackedByteArray([0, 1, 2, 3, 3, 3, 1, 0, 9, 1, 1, 1])  # 9: beyond the palette
	var img := SurfaceMap.make_image(meta, raster, TERRAIN)
	assert_true(img != null, "image made")
	assert_eq(img.get_format(), Image.FORMAT_R8)
	assert_eq(img.get_data(), raster, "palette indices are kept as they are")
	assert_eq(img.get_width(), 4)
	assert_eq(img.get_height(), 3)
	assert_eq(SurfaceMap.type_at(img, meta, -9.0, -5.0), T.GRASS, "cell (0,0)")
	assert_eq(SurfaceMap.type_at(img, meta, -7.0, -5.0), T.PAVED, "cell (1,0)")
	assert_eq(SurfaceMap.type_at(img, meta, -5.0, -5.0), T.GRASS, "unknown name")
	assert_eq(SurfaceMap.type_at(img, meta, -3.0, -5.0), T.GRAVEL, "cell (3,0)")
	assert_eq(SurfaceMap.type_at(img, meta, -9.0, -3.0), T.GRAVEL, "row 1 starts at min_z + spacing")
	assert_eq(SurfaceMap.type_at(img, meta, -9.0, -1.0), T.GRASS, "index beyond the palette")
	assert_eq(SurfaceMap.type_at(img, meta, 99.0, 0.0), T.GRASS, "outside the raster")


func test_cover_image_has_one_channel_per_hard_type() -> void:
	var meta := _meta(["grass", "paved", "lava", "gravel", "sand", "paving"], 4, 2)
	var raster := PackedByteArray([0, 1, 2, 3, 4, 5, 9, 1])  # 9: beyond the palette
	var img := SurfaceMap.cover_image(meta, raster, TERRAIN)
	assert_true(img != null, "image made")
	assert_eq(img.get_format(), Image.FORMAT_RGBA8)
	assert_eq(img.get_width(), 4)
	assert_eq(img.get_height(), 2)
	assert_true(img.has_mipmaps(), "mipmapped")
	assert_eq(img.get_pixel(0, 0), Color(0, 0, 0, 0), "grass")
	assert_eq(img.get_pixel(1, 0), Color(1, 0, 0, 0), "paved -> r")
	assert_eq(img.get_pixel(2, 0), Color(0, 0, 0, 0), "unknown name -> grass")
	assert_eq(img.get_pixel(3, 0), Color(0, 0, 1, 0), "gravel -> b")
	assert_eq(img.get_pixel(0, 1), Color(0, 0, 0, 1), "sand -> a")
	assert_eq(img.get_pixel(1, 1), Color(0, 1, 0, 0), "paving -> g")
	assert_eq(img.get_pixel(2, 1), Color(0, 0, 0, 0), "index beyond the palette -> grass")
	# The first mip level averages 2 x 2 cells: the coverage of each type.
	var mip := img.get_mipmap_offset(1)
	var data := img.get_data()
	assert_near(data[mip] / 255.0, 0.25, 0.01, "one of four cells paved")
	assert_near(data[mip + 3] / 255.0, 0.25, 0.01, "one sand")
	assert_near(data[mip + 2] / 255.0, 0.0, 0.01, "no gravel (that is in the next 2 x 2 block)")
	assert_true(SurfaceMap.cover_image(meta, raster.slice(0, 7), TERRAIN) == null, "broken raster: none")


func test_problems() -> void:
	var ok := _meta(["grass", "paved"], 2, 2)
	var four := PackedByteArray([0, 1, 1, 0])
	assert_eq(SurfaceMap.problem(ok, four, TERRAIN), "")
	assert_true(SurfaceMap.problem(ok, PackedByteArray([0, 1, 1]), TERRAIN) != "", "short raster")
	assert_true(SurfaceMap.problem(null, four, TERRAIN) != "", "no meta")
	for patch: Dictionary in [{"encoding": "uint16"}, {"spacing": 0.2}, {"spacing": 40.0}, {"width": 0},
			{"width": 2.5}, {"min_x": -9}, {"palette": "paved"}, {"depth": 100000}]:
		var m := ok.duplicate()
		m.merge(patch, true)
		assert_true(SurfaceMap.problem(m, four, TERRAIN) != "", "rejects %s" % [patch])
	var big := ok.duplicate()
	big.palette = range(SurfaceMap.MAX_PALETTE + 1).map(func(_i: int) -> String: return "paved")
	assert_true(SurfaceMap.problem(big, four, TERRAIN) != "", "palette too long")
	assert_true(SurfaceMap.make_image(big, four, TERRAIN) == null, "no image from a bad meta")
