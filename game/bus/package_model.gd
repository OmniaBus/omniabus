class_name PackageModel
## Loads the glTF model of a vehicle package at runtime (manifest key `model`, no import step).
## The file is untrusted: it is read through BusPackage.read_file (regular file inside the
## package, size limit) and every external URI it references must be a file inside the package
## too (glTF may point at "../" or absolute paths otherwise).

const MAX_MODEL_BYTES := 128 * 1024 * 1024
const MAX_TEXTURE_BYTES := 64 * 1024 * 1024
const GLB_MAGIC := 0x46546C67  # "glTF"
const CHUNK_JSON := 0x4E4F534A


## {"scene": Node3D} or {"error": String}. `pkg` must be loaded and have a model.
static func load_model(pkg: BusPackage) -> Dictionary:
	var rel: String = pkg.get_manifest().model
	if rel.is_empty():
		return { "error": "the package has no model" }
	var file: Dictionary = BusPackage.read_file(pkg.get_directory(), rel, MAX_MODEL_BYTES)
	if file.has("error"):
		return { "error": file.error }
	var bytes: PackedByteArray = file.data
	var problem := check_glb(bytes, pkg.get_directory(), rel.get_base_dir())
	if not problem.is_empty():
		return { "error": "%s: %s" % [rel, problem] }
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	var base := pkg.get_directory().path_join(rel.get_base_dir())
	var err := doc.append_from_buffer(bytes, base, state)
	if err != OK:
		return { "error": "%s: not a valid glTF file (%s)" % [rel, error_string(err)] }
	var root := doc.generate_scene(state) as Node3D
	if root == null:
		return { "error": "%s: the glTF scene is empty" % rel }
	return { "scene": root }


## "" if `bytes` is a binary glTF 2.0 file whose external URIs all stay inside the package
## (`root` = package directory, `sub` = the model's directory inside it), else the problem.
static func check_glb(bytes: PackedByteArray, root: String, sub: String) -> String:
	if bytes.size() < 20 or bytes.decode_u32(0) != GLB_MAGIC:
		return "not a binary glTF (.glb) file"
	if bytes.decode_u32(4) != 2:
		return "glTF version %d is not supported (2 is)" % bytes.decode_u32(4)
	var json_len := bytes.decode_u32(12)
	if bytes.decode_u32(16) != CHUNK_JSON or 20 + json_len > bytes.size():
		return "the first chunk is not the JSON chunk"
	var json: Variant = JSON.parse_string(bytes.slice(20, 20 + json_len).get_string_from_utf8())
	if not json is Dictionary:
		return "the JSON chunk does not parse"
	for key in ["buffers", "images"]:
		var list: Variant = json.get(key, [])
		if not list is Array:
			return "%s is not an array" % key
		for item in list:
			if not item is Dictionary or not item.has("uri"):
				continue
			if not item.uri is String:
				return "%s: uri is not a string" % key
			var uri: String = item.uri
			if uri.begins_with("data:"):
				continue
			# Godot decodes %-escapes before opening the file: check the decoded path.
			var path := sub.path_join(uri.uri_decode()) if not sub.is_empty() else uri.uri_decode()
			if not safe_relative_path(path):
				return "%s: uri \"%s\" must be a file inside the package" % [key, uri]
			var f: Dictionary = BusPackage.read_file(root, path, MAX_TEXTURE_BYTES)
			if f.has("error"):
				return "%s: uri \"%s\": %s" % [key, uri, f.error]
	return ""


## Package-relative path: no "..", ".", empty parts, backslashes, colons or leading "/"
## (the same rule as the C++ loader's is_safe_relative_path).
static func safe_relative_path(path: String) -> bool:
	if path.is_empty() or path.length() > 256 or path.begins_with("/") or path.ends_with("/"):
		return false
	if path.contains("\\") or path.contains(":") or path.contains("//"):
		return false
	for c in path:
		if c.unicode_at(0) < 0x20 or c.unicode_at(0) == 0x7f:
			return false
	for part in path.split("/"):
		if part == ".." or part == ".":
			return false
	return true
