extends "res://tests/framework/test_case.gd"
## Every texture under res://assets/textures and of the passengers is imported VRAM-compressed with mipmaps (normal maps
## as normal maps). A headless import writes uncompressed textures without mipmaps by default:
## gravel and soil were committed that way and cost ~8 ms on the UHD 630 in a sand and gravel view.

const LEAST := {"res://assets/textures": 20, "res://assets/passengers": 6}  # root -> images there at least


func _images(dir: String) -> PackedStringArray:
	var out := PackedStringArray()
	for sub in DirAccess.get_directories_at(dir):
		out.append_array(_images(dir.path_join(sub)))
	for f in DirAccess.get_files_at(dir):
		if f.get_extension().to_lower() in ["jpg", "jpeg", "png", "webp"]:
			out.append(dir.path_join(f))
	return out


func test_textures_are_compressed_with_mipmaps() -> void:
	var images := PackedStringArray()
	for root: String in LEAST:
		var found := _images(root)
		assert_true(found.size() >= LEAST[root], "found the textures in %s (%d)" % [root, found.size()])
		images.append_array(found)
	for path in images:
		var cfg := ConfigFile.new()
		if cfg.load(path + ".import") != OK:
			assert_true(false, "%s has an .import file" % path)
			continue
		assert_eq(cfg.get_value("params", "compress/mode", -1), 2, "%s: VRAM compressed" % path)
		assert_eq(cfg.get_value("params", "mipmaps/generate", false), true, "%s: mipmaps" % path)
		var normal_map := 1 if path.get_file().get_basename() == "normal" else 0
		assert_eq(cfg.get_value("params", "compress/normal_map", -1), normal_map, "%s: normal map flag" % path)
