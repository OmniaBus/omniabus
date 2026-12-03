class_name PackageModel
## Loads the glTF model of a vehicle package at runtime (manifest key `model`, no import step).
## The file is untrusted: it is read through BusPackage.read_file (regular file inside the
## package, size limit). External buffers and images it references are read the same way and
## inlined as data: URIs before Godot parses the file, so GLTFDocument never opens a path itself
## (it would hand image paths to the ResourceLoader, which also loads .tres scripts and follows
## .import remaps). Images must be .png/.jpg/.jpeg/.webp/.ktx2, buffers .bin.

const MAX_MODEL_BYTES := 128 * 1024 * 1024
const MAX_EXTERNAL_BYTES := 64 * 1024 * 1024  # per referenced file
const MAX_INLINED_BYTES := 128 * 1024 * 1024  # all referenced files together
const MAX_EXTERNAL_URIS := 256
const GLB_MAGIC := 0x46546C67  # "glTF"
const CHUNK_JSON := 0x4E4F534A
const IMAGE_TYPES := { "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "webp": "image/webp",
	"ktx2": "image/ktx2" }
const BUFFER_TYPES := { "bin": "application/octet-stream" }


## {"scene": Node3D} or {"error": String}. `pkg` must be loaded and have a model.
static func load_model(pkg: BusPackage) -> Dictionary:
	var rel: String = pkg.get_manifest().model
	if rel.is_empty():
		return { "error": "the package has no model" }
	var file: Dictionary = BusPackage.read_file(pkg.get_directory(), rel, MAX_MODEL_BYTES)
	if file.has("error"):
		return { "error": file.error }
	var inlined := inline_glb(file.data, pkg.get_directory(), rel.get_base_dir())
	if inlined.has("error"):
		return { "error": "%s: %s" % [rel, inlined.error] }
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	# Every URI is a data: URI now; the base path is never used to open files.
	var err := doc.append_from_buffer(inlined.data, "", state)
	if err != OK:
		return { "error": "%s: not a valid glTF file (%s)" % [rel, error_string(err)] }
	var root := doc.generate_scene(state) as Node3D
	if root == null:
		return { "error": "%s: the glTF scene is empty" % rel }
	_add_mipmaps(root, {})
	return { "scene": root }


## Runtime glTF textures come without mipmaps (the editor import would add them): generate
## them, otherwise distant textures shimmer (like the imported model's, docs: Textures).
static func _add_mipmaps(node: Node, done: Dictionary) -> void:
	if node is MeshInstance3D and node.mesh:
		for i in node.mesh.get_surface_count():
			var mat := node.mesh.surface_get_material(i) as BaseMaterial3D
			if mat == null or done.has(mat):
				continue
			done[mat] = true
			for t in BaseMaterial3D.TEXTURE_MAX:
				var tex := mat.get_texture(t) as ImageTexture
				if tex == null or done.has(tex):
					continue
				done[tex] = true
				var img := tex.get_image()
				if img and not img.has_mipmaps() and not img.is_compressed():
					img.generate_mipmaps()
					tex.set_image(img)
	for child in node.get_children():
		_add_mipmaps(child, done)


## Checks a binary glTF 2.0 file and replaces every external buffer/image URI by a data: URI
## with the bytes of that package file (`root` = package directory, `sub` = the model's
## directory inside it). {"data": PackedByteArray} or {"error": String}.
static func inline_glb(bytes: PackedByteArray, root: String, sub: String) -> Dictionary:
	if bytes.size() < 20 or bytes.decode_u32(0) != GLB_MAGIC:
		return { "error": "not a binary glTF (.glb) file" }
	if bytes.decode_u32(4) != 2:
		return { "error": "glTF version %d is not supported (2 is)" % bytes.decode_u32(4) }
	var json_len := bytes.decode_u32(12)
	if bytes.decode_u32(16) != CHUNK_JSON or json_len % 4 != 0 or 20 + json_len > bytes.size():
		return { "error": "the first chunk is not a valid JSON chunk" }
	var json: Variant = JSON.parse_string(bytes.slice(20, 20 + json_len).get_string_from_utf8())
	if not json is Dictionary:
		return { "error": "the JSON chunk does not parse" }
	var changed := false
	var cache := {}  # package path -> data: URI (a file referenced twice is read once)
	var total := 0
	var count := 0
	for key in ["buffers", "images"]:
		var list: Variant = json.get(key, [])
		if not list is Array:
			return { "error": "%s is not an array" % key }
		for item in list:
			if not item is Dictionary or not item.has("uri"):
				continue
			if not item.uri is String:
				return { "error": "%s: uri is not a string" % key }
			var uri: String = item.uri
			if uri.begins_with("data:"):
				continue
			# Decoded like Godot's own loader would (uri_file_decode keeps '+').
			var decoded := uri.uri_file_decode()
			var path := sub.path_join(decoded) if not sub.is_empty() else decoded
			if not safe_relative_path(path):
				return { "error": "%s: uri \"%s\" must be a file inside the package" % [key, uri] }
			var types: Dictionary = IMAGE_TYPES if key == "images" else BUFFER_TYPES
			var ext := path.get_extension().to_lower()
			if not types.has(ext):
				return { "error": "%s: uri \"%s\": only %s files" % [key, uri, ", ".join(types.keys())] }
			count += 1
			if count > MAX_EXTERNAL_URIS:
				return { "error": "more than %d external URIs" % MAX_EXTERNAL_URIS }
			if not cache.has(path):
				var f: Dictionary = BusPackage.read_file(root, path, MAX_EXTERNAL_BYTES)
				if f.has("error"):
					return { "error": "%s: uri \"%s\": %s" % [key, uri, f.error] }
				total += f.data.size()
				if total > MAX_INLINED_BYTES:
					return { "error": "referenced files larger than %d bytes together" % MAX_INLINED_BYTES }
				cache[path] = "data:%s;base64,%s" % [types[ext], Marshalls.raw_to_base64(f.data)]
			item.uri = cache[path]
			if key == "images":
				item.erase("mimeType")
			changed = true
	if not changed:
		return { "data": bytes }
	var new_json := JSON.stringify(json, "", false, true).to_utf8_buffer()  # full float precision
	while new_json.size() % 4 != 0:
		new_json.append(0x20)
	var rest := bytes.slice(20 + json_len)  # the BIN chunk (if any) unchanged
	var out := PackedByteArray()
	out.resize(20)
	out.encode_u32(0, GLB_MAGIC)
	out.encode_u32(4, 2)
	out.encode_u32(8, 20 + new_json.size() + rest.size())
	out.encode_u32(12, new_json.size())
	out.encode_u32(16, CHUNK_JSON)
	out.append_array(new_json)
	out.append_array(rest)
	return { "data": out }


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
