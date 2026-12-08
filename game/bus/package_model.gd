class_name PackageModel
## Loads the glTF model of a vehicle package at runtime (manifest key `model`, no import step).
## The file is untrusted: it is read through BusPackage.read_file (regular file inside the
## package, size limit). External buffers and images it references are read the same way and
## inlined as data: URIs before Godot parses the file, so GLTFDocument never opens a path itself
## (it would hand image paths to the ResourceLoader, which also loads .tres scripts and follows
## .import remaps). Images must be .png/.jpg/.jpeg/.webp, buffers .bin. No KTX2: Godot inflates
## every layer of a supercompressed KTX2 file before it looks at the header (a 132 KB file took
## 4.3 GB), so its decoded size cannot be bounded from here.

const MAX_MODEL_BYTES := 128 * 1024 * 1024
const MAX_EXTERNAL_BYTES := 64 * 1024 * 1024  # per referenced file
const MAX_INLINED_BYTES := 128 * 1024 * 1024  # all referenced files together
const MAX_EXTERNAL_URIS := 256
## Decoded images are far larger than their files: bound them before Godot decodes anything.
const MAX_IMAGES := 64
const MAX_IMAGE_SIDE := 4096
const MAX_IMAGE_PIXELS := 64 * 1024 * 1024  # all image entries together (~256 MiB RGBA)
## Godot decodes an accessor into new arrays for every place that references it (also accessors
## without data, which it fills with zeros): bound the elements before decoding, per reference.
## A bus is ~10^5-10^6 elements.
const MAX_ACCESSOR_ELEMENTS := 32 * 1024 * 1024  # components, all accessors and all references
const MAX_PRIMITIVES := 4096
## The scene build is superlinear in the node count, and every animation channel decodes its
## sampler again: bound the structure too (a bus has a few hundred nodes, no animations yet).
const MAX_ENTRIES := 4096  # per top-level array (nodes, meshes, materials, animations, …)
const MAX_CHANNELS := 4096  # animation channels together
const MAX_JOINTS := 65536  # skin joints together
## Features a bus model does not need are refused outright: animations (Godot bakes them up to
## the largest key time: a 560-byte file took 118 s), morph targets (each costs a pass over the
## index buffer: 20000 empty targets took 79 s) and every extension outside this list (OMI_collider
## built a 12 MB trimesh per node: 12 GB from an 80 KB file).
const ALLOWED_EXTENSIONS: Array[String] = ["GODOT_single_root", "KHR_materials_emissive_strength",
	"KHR_materials_unlit", "KHR_texture_transform"]
const MAX_EMPTY_ACCESSOR_ELEMENTS := 1024 * 1024  # per accessor without bufferView
const ACCESSOR_COMPONENTS := { "SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT2": 4, "MAT3": 9, "MAT4": 16 }
const CHUNK_BIN := 0x004E4942
const GLB_MAGIC := 0x46546C67  # "glTF"
const CHUNK_JSON := 0x4E4F534A
const IMAGE_TYPES := { "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "webp": "image/webp" }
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


## glTF vertex colours (COLOR_0) carry the paint colours, but Godot's importer does not turn
## them on: enable them for every surface that has them (materials are shared, so once). Used by
## the bus and the bus page's turntable.
static func use_vertex_colours(mesh: Mesh) -> void:
	for i in mesh.get_surface_count():
		var mat := mesh.surface_get_material(i) as BaseMaterial3D
		if mat and mesh.surface_get_format(i) & Mesh.ARRAY_FORMAT_COLOR:
			mat.vertex_color_use_as_albedo = true


## Runtime glTF textures come without mipmaps (the editor import would add them): generate
## them, otherwise distant textures shimmer (like the imported model's, docs: Textures).
static func _add_mipmaps(node: Node, done: Dictionary) -> void:
	if node is MeshInstance3D and node.mesh:
		for i in node.mesh.get_surface_count():
			var mat := (node.material_override if node.material_override else node.mesh.surface_get_material(i)) as BaseMaterial3D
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
					img.generate_mipmaps(t == BaseMaterial3D.TEXTURE_NORMAL)  # normal maps stay unit length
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
	var problem := _check_structure(json)
	if problem.is_empty():
		problem = _check_accessors(json)
	if problem.is_empty():
		problem = _check_images(json, bytes.slice(20 + json_len))
	if problem.is_empty():
		problem = _check_features(json)
	if not problem.is_empty():
		return { "error": problem }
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


## Bounds the decoded size of all accessors: count x components, summed over every accessor
## (several may share one bufferView); accessors without a bufferView must stay small.
static func _check_accessors(json: Dictionary) -> String:
	var accessors: Variant = json.get("accessors", [])
	if not accessors is Array:
		return "accessors is not an array"
	var elements := 0
	for i in accessors.size():
		var a: Variant = accessors[i]
		if not a is Dictionary:
			return "accessors[%d] is not an object" % i
		var count := _int(a.get("count"), -1)
		var components: int = ACCESSOR_COMPONENTS.get(a.get("type"), 0) if a.get("type") is String else 0
		if count < 0 or components == 0:
			return "accessors[%d]: invalid count or type" % i
		var n := count * components
		if not a.has("bufferView") and n > MAX_EMPTY_ACCESSOR_ELEMENTS:
			return "accessors[%d]: %d elements without a bufferView" % [i, n]
		var sparse: Variant = a.get("sparse")
		if sparse is Dictionary and _int(sparse.get("count"), -1) > count:
			return "accessors[%d]: sparse count larger than count" % i
		elements += n
		if elements > MAX_ACCESSOR_ELEMENTS:
			return "accessors: more than %d elements together" % MAX_ACCESSOR_ELEMENTS
	# Every reference decodes again: sum count x components over all references.
	var refs := _accessor_references(json)
	if refs.has("error"):
		return refs.error
	var referenced := 0
	for index in refs.list:
		if index < 0 or index >= accessors.size():
			return "accessor reference %d out of range" % index
		var a: Dictionary = accessors[index]
		referenced += _int(a.get("count"), 0) * int(ACCESSOR_COMPONENTS[a.type])
		if referenced > MAX_ACCESSOR_ELEMENTS:
			return "accessors: more than %d elements decoded over all references" % MAX_ACCESSOR_ELEMENTS
	return ""


## Accessor indices in every place Godot reads them: mesh primitives (attributes, indices,
## morph targets), skins (inverseBindMatrices), animation samplers (input, output).
## {"list": Array[int]} or {"error": String}.
static func _accessor_references(json: Dictionary) -> Dictionary:
	var out: Array[int] = []
	var primitives := 0
	for mesh in _array(json, "meshes"):
		for prim in _array(mesh, "primitives"):
			primitives += 1
			if primitives > MAX_PRIMITIVES:
				return { "error": "more than %d mesh primitives" % MAX_PRIMITIVES }
			for v in _dict(prim, "attributes").values():
				out.append(_int(v, -1))
			if prim is Dictionary and prim.has("indices"):
				out.append(_int(prim.indices, -1))
			for target in _array(prim, "targets"):
				for v in (target.values() if target is Dictionary else []):
					out.append(_int(v, -1))
	for skin in _array(json, "skins"):
		if skin is Dictionary and skin.has("inverseBindMatrices"):
			out.append(_int(skin.inverseBindMatrices, -1))
	var channels := 0
	for anim in _array(json, "animations"):
		var samplers := _array(anim, "samplers")
		# Godot decodes a sampler's input and output again for every channel that uses it.
		for channel in _array(anim, "channels"):
			channels += 1
			if channels > MAX_CHANNELS:
				return { "error": "more than %d animation channels" % MAX_CHANNELS }
			var index := _int(channel.get("sampler") if channel is Dictionary else null, -1)
			if index < 0 or index >= samplers.size() or not samplers[index] is Dictionary:
				return { "error": "animation channel sampler %d out of range" % index }
			for key in ["input", "output"]:
				out.append(_int(samplers[index].get(key), -1))
	return { "list": out }


## Refuses animations, morph targets and extensions outside ALLOWED_EXTENSIONS (anywhere in the
## document: Godot's extensions also act on node-level "extensions" objects).
static func _check_features(json: Dictionary) -> String:
	if not _array(json, "animations").is_empty():
		return "animations are not supported in vehicle models"
	for mesh in _array(json, "meshes"):
		for prim in _array(mesh, "primitives"):
			if not _array(prim, "targets").is_empty():
				return "morph targets are not supported in vehicle models"
	for key in ["extensionsUsed", "extensionsRequired"]:
		for ext in _array(json, key):
			if not ext in ALLOWED_EXTENSIONS:
				return "glTF extension %s is not supported" % ext
	return _check_extension_objects(json, 0)


static func _check_extension_objects(value: Variant, depth: int) -> String:
	if depth > 64:
		return "the glTF JSON is nested too deeply"
	if value is Dictionary:
		var ext: Variant = value.get("extensions")
		if ext is Dictionary:
			for name in ext:
				if not name in ALLOWED_EXTENSIONS:
					return "glTF extension %s is not supported" % name
		for v in value.values():
			var problem := _check_extension_objects(v, depth + 1)
			if not problem.is_empty():
				return problem
	elif value is Array:
		for v in value:
			var problem := _check_extension_objects(v, depth + 1)
			if not problem.is_empty():
				return problem
	return ""


## Entry counts (every top-level array, skin joints together) and a tree-shaped node hierarchy.
static func _check_structure(json: Dictionary) -> String:
	for key in json:
		if json[key] is Array and json[key].size() > MAX_ENTRIES:
			return "%s: more than %d entries" % [key, MAX_ENTRIES]
	# The node hierarchy must be a forest: Godot instances a child once per parent reference, so
	# shared children grow exponentially (a 520-byte file reached 6.6 GB).
	var nodes := _array(json, "nodes")
	var parent := PackedInt32Array()
	parent.resize(nodes.size())
	parent.fill(-1)
	for i in nodes.size():
		for v in _array(nodes[i], "children"):
			var c := _int(v, -1)
			if c < 0 or c >= nodes.size() or c == i:
				return "nodes[%d]: invalid child %s" % [i, v]
			if parent[c] != -1:
				return "nodes[%d] has more than one parent" % c
			parent[c] = i
	for i in nodes.size():
		var steps := 0
		var p := parent[i]
		while p != -1:
			steps += 1
			if steps > nodes.size():
				return "nodes: the hierarchy has a cycle"
			p = parent[p]
	for scene in _array(json, "scenes"):
		var seen := {}
		for v in _array(scene, "nodes"):
			var n := _int(v, -1)
			if n < 0 or n >= nodes.size() or parent[n] != -1 or seen.has(n):
				return "scenes: invalid or repeated root node %s" % v
			seen[n] = true
	var joints := 0
	for skin in _array(json, "skins"):
		joints += _array(skin, "joints").size()
		if joints > MAX_JOINTS:
			return "skins: more than %d joints together" % MAX_JOINTS
	return ""


static func _array(d: Variant, key: String) -> Array:
	return d[key] if d is Dictionary and d.get(key) is Array else []


static func _dict(d: Variant, key: String) -> Dictionary:
	return d[key] if d is Dictionary and d.get(key) is Dictionary else {}


## Bounds every images[] entry (count, side, total pixels) from the image file headers, before
## any decoding (external files are inlined already). `rest` = the chunks after the JSON chunk.
static func _check_images(json: Dictionary, rest: PackedByteArray) -> String:
	var images: Array = json.get("images", [])
	if images.size() > MAX_IMAGES:
		return "more than %d images" % MAX_IMAGES
	var bin := PackedByteArray()
	if rest.size() >= 8 and rest.decode_u32(4) == CHUNK_BIN:
		bin = rest.slice(8, 8 + rest.decode_u32(0))
	var pixels := 0
	for i in images.size():
		var image: Variant = images[i]
		if not image is Dictionary:
			return "images[%d] is not an object" % i
		var data := PackedByteArray()
		if image.get("uri") is String:
			data = _data_uri_bytes(image.uri)
		elif image.get("bufferView") is float:
			data = _buffer_view_bytes(json, int(image.bufferView), bin)
		var size := image_size(data)
		if size.x <= 0 or size.y <= 0:
			return "images[%d]: not a readable PNG, JPEG or WebP image" % i
		if size.x > MAX_IMAGE_SIDE or size.y > MAX_IMAGE_SIDE:
			return "images[%d]: %dx%d is larger than %d px per side" % [i, size.x, size.y, MAX_IMAGE_SIDE]
		pixels += size.x * size.y
		if pixels > MAX_IMAGE_PIXELS:
			return "images: more than %d pixels together" % MAX_IMAGE_PIXELS
	return ""


static func _data_uri_bytes(uri: String) -> PackedByteArray:
	var comma := uri.find(",")
	if not uri.begins_with("data:") or comma < 0 or not uri.substr(0, comma).ends_with(";base64"):
		return PackedByteArray()
	return Marshalls.base64_to_raw(uri.substr(comma + 1))


## Bytes of a bufferView (in the BIN chunk or an inlined buffer); empty if invalid.
static func _buffer_view_bytes(json: Dictionary, index: int, bin: PackedByteArray) -> PackedByteArray:
	var views: Variant = json.get("bufferViews", [])
	var buffers: Variant = json.get("buffers", [])
	if not views is Array or index < 0 or index >= views.size() or not views[index] is Dictionary or not buffers is Array:
		return PackedByteArray()
	var view: Dictionary = views[index]
	var b := _int(view.get("buffer"), -1)
	if b < 0 or b >= buffers.size() or not buffers[b] is Dictionary:
		return PackedByteArray()
	var data: PackedByteArray = _data_uri_bytes(buffers[b].uri) if buffers[b].get("uri") is String else bin
	var start := _int(view.get("byteOffset", 0), -1)
	var length := _int(view.get("byteLength"), 0)
	if start < 0 or length <= 0 or start + length > data.size():
		return PackedByteArray()
	return data.slice(start, start + length)


## Width and height from a PNG, JPEG or WebP header; (0, 0) for anything else (KTX2 included).
static func image_size(b: PackedByteArray) -> Vector2i:
	var n := b.size()
	if n >= 24 and b.slice(0, 8) == PackedByteArray([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]):
		return Vector2i(_be32(b, 16), _be32(b, 20))
	if n >= 30 and b.slice(0, 4).get_string_from_ascii() == "RIFF" and b.slice(8, 12).get_string_from_ascii() == "WEBP":
		match b.slice(12, 16).get_string_from_ascii():
			"VP8 ":
				return Vector2i(b.decode_u16(26) & 0x3FFF, b.decode_u16(28) & 0x3FFF)
			"VP8L":
				return Vector2i(1 + (((b[22] & 0x3F) << 8) | b[21]), 1 + (((b[24] & 0xF) << 10) | (b[23] << 2) | ((b[22] & 0xC0) >> 6)))
			"VP8X":
				return Vector2i(1 + (b[24] | (b[25] << 8) | (b[26] << 16)), 1 + (b[27] | (b[28] << 8) | (b[29] << 16)))
		return Vector2i.ZERO
	if n >= 4 and b[0] == 0xFF and b[1] == 0xD8:  # JPEG: walk the segments to a SOF marker
		var i := 2
		while i + 9 < n:
			if b[i] != 0xFF:
				return Vector2i.ZERO
			var marker := b[i + 1]
			if marker == 0xFF:
				i += 1  # fill byte
				continue
			if marker == 0x01 or (marker >= 0xD0 and marker <= 0xD7):
				i += 2  # no length
				continue
			if marker >= 0xC0 and marker <= 0xCF and marker not in [0xC4, 0xC8, 0xCC]:
				return Vector2i((b[i + 7] << 8) | b[i + 8], (b[i + 5] << 8) | b[i + 6])
			i += 2 + ((b[i + 2] << 8) | b[i + 3])
	return Vector2i.ZERO


## A JSON integer (parsed as float), or `fallback` for anything else (untrusted input).
static func _int(v: Variant, fallback: int) -> int:
	return int(v) if (v is float or v is int) and is_finite(float(v)) and absf(float(v)) < 9.0e15 else fallback


static func _be32(b: PackedByteArray, at: int) -> int:
	return (b[at] << 24) | (b[at + 1] << 16) | (b[at + 2] << 8) | b[at + 3]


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
