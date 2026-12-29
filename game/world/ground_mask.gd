extends SubViewport
## Top-down coverage mask of the tile's carriageways (red) and sidewalks/paths (green) for
## `lit_surface.gdshader`: gravel verges beside roads, worn path edges, dusty road edges and
## gutters along kerbs. Rendered once in its own world after loading, in strips of
## `STRIP_ROWS` rows (bounds the transient multisampled render target), read back, mipmapped
## (the mip levels give the soft falloff away from the edges), then freed. The read-back is
## asynchronous where the renderer has a RenderingDevice (a synchronous one stalled the frame
## ~40 ms per strip while driving); converting and mipmapping run on a worker thread.
## Needs a renderer: on the headless display server the ground simply has no verges.
## A pure top-down projection: covered areas (bridge decks, tunnels; StructureLayer cover quads)
## are blanked out, so the ground below a bridge or above a tunnel gets no road marks.

const METRES_PER_PIXEL := 1.0
const MAX_PIXELS := 16 * 1024 * 1024  # larger tiles get a coarser mask (RG8: 32 MB + mips)
const MAX_SIDE := 8192  # px; the strip viewport is as wide as the mask (GPU texture limits)
const STRIP_ROWS := 512

## Emitted once the mask is on the materials (or failed: `texture` is null).
signal finished(texture: ImageTexture)

var _materials: Array
var _rect: Rect2  # world x/z covered by the mask
var _texel: float  # m per pixel
var _full_size: Vector2i
var _strips: Array[PackedByteArray] = []  # read-back strips (RGBA, _strip_format), assembled on the worker
var _strip_format := -1  # Image.Format of the read-back bytes
var _strip := 0
var _render_next := false  # the next strip waits for `_process`
var _cam: Camera3D
var _task := -1  # worker assembling the mask
var _result: ImageTexture
var _strip_size: Vector2i


## `rect`: world x/z area to cover, with the carriageways and sidewalks below `meshes` (a node or
## an array of nodes; only meshes touching `rect` are copied); `materials` get the mask as shader
## parameters; `covers`: covered areas (StructureLayer.COVER_FLOATS each, x/z of four corners
## first, world frame) drawn as "no road".
func _init(meshes: Variant, rect: Rect2, materials: Array, covers := PackedFloat32Array()) -> void:
	name = "GroundMask"
	_materials = materials
	_texel = maxf(METRES_PER_PIXEL, sqrt(rect.size.x * rect.size.y / MAX_PIXELS))
	_texel = maxf(_texel, maxf(rect.size.x, rect.size.y) / MAX_SIDE)  # long, narrow tiles
	var full_size := Vector2i(maxi(ceili(rect.size.x / _texel), 1), maxi(ceili(rect.size.y / _texel), 1))
	_rect = Rect2(rect.position, Vector2(full_size) * _texel)
	_full_size = full_size
	size = Vector2i(full_size.x, mini(STRIP_ROWS, full_size.y))
	own_world_3d = true
	world_3d = World3D.new()
	transparent_bg = true  # clears to black: no road
	use_hdr_2d = true  # linear coverage values, not sRGB-encoded
	msaa_3d = Viewport.MSAA_4X  # partial coverage along the edges
	mesh_lod_threshold = 0.0
	render_target_update_mode = SubViewport.UPDATE_DISABLED
	_cam = Camera3D.new()
	_cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	_cam.keep_aspect = Camera3D.KEEP_HEIGHT
	_cam.size = size.y * _texel
	_cam.near = 1.0
	_cam.far = 20000.0
	add_child(_cam)
	var road := _flat(Color(1.0, 0.0, 0.0))
	var walk := _flat(Color(0.0, 1.0, 0.0))
	var found: Array[Node] = []
	for root: Node in (meshes if meshes is Array else [meshes]):
		for pattern in ["roads*", "sidewalks*"]:  # filtered by the engine, not here (thousands of meshes)
			found.append_array(root.find_children(pattern, "MeshInstance3D", true, false))
	for node in found:
		var src := node as MeshInstance3D
		var n := String(src.name)
		var mat: Material = road if n.begins_with("roads") else (walk if n.begins_with("sidewalks") else null)
		if mat == null:
			continue
		if src.has_meta("ground_lod") and int(src.get_meta("ground_lod")) != 1:
			continue  # the ground mesh: LOD 1 exists for every chunk (LOD 0 streams, LOD 2 has no roads)
		var box := src.global_transform * src.mesh.get_aabb()
		if not Rect2(box.position.x, box.position.z, box.size.x, box.size.z).intersects(_rect, true):
			continue  # outside this mask (a region holds many tiles)
		var mi := MeshInstance3D.new()
		mi.mesh = src.mesh
		mi.material_override = mat
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.transform = src.global_transform
		add_child(mi)
	_add_covers(covers)


## The covered areas as black quads at the height of their underside: roads below a deck or in
## a tunnel are hidden, the road on a deck stays above them.
func _add_covers(covers: PackedFloat32Array) -> void:
	var verts := PackedVector3Array()
	var n := StructureLayer.COVER_FLOATS
	for i in range(0, covers.size() - n + 1, n):
		var q := Rect2(covers[i], covers[i + 1], 0.0, 0.0)
		for k in range(1, 4):
			q = q.expand(Vector2(covers[i + k * 2], covers[i + k * 2 + 1]))
		if not q.intersects(_rect, true):
			continue
		var p: Array[Vector3] = []
		for k in 4:
			p.append(Vector3(covers[i + k * 2], covers[i + 8], covers[i + k * 2 + 1]))
		verts.append_array([p[0], p[1], p[2], p[0], p[2], p[3]])
	if verts.is_empty():
		return
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	# Opaque: the additive road meshes below fail the depth test.
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(0.0, 0.0, 0.0)
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED  # quads of either winding
	mat.disable_fog = true
	var mi := MeshInstance3D.new()
	mi.name = "Covers"
	mi.mesh = mesh
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)


func _ready() -> void:
	_render_strip()


## Strip `_strip` covers image rows from `_strip * size.y`. Looking straight down, north (-z)
## up: image row 0 is the smallest z, column 0 the smallest x.
func _render_strip() -> void:
	var top := _rect.position.y + _strip * size.y * _texel
	var centre := Vector2(_rect.get_center().x, top + size.y * _texel * 0.5)
	_cam.transform = Transform3D(Basis(Vector3.RIGHT, -PI * 0.5), Vector3(centre.x, 10000.0, centre.y))
	render_target_update_mode = SubViewport.UPDATE_ONCE
	# A connection (unlike an await) is dropped if the scene is freed before the frame is drawn.
	RenderingServer.frame_post_draw.connect(_read_strip, CONNECT_ONE_SHOT)


func _read_strip() -> void:
	if not _read_async():
		_read_sync()


## Requests the read-back of the strip just drawn; false if this renderer cannot do it.
func _read_async() -> bool:
	var rd := RenderingServer.get_rendering_device()
	var tex := RenderingServer.texture_get_rd_texture(get_texture().get_rid()) if rd else RID()
	var format := _image_format(rd, tex)
	if format < 0:
		return false
	_strip_format = format
	# Refused: the callback would never come (no more masks this session).
	return rd.texture_get_data_async(tex, 0, _relay(weakref(self))) == OK


## Fallback: no RenderingDevice (Compatibility), an unexpected format or a refused request.
func _read_sync() -> void:
	var img := get_texture().get_image()
	if img == null or img.is_empty():
		_fail()
		return
	if _strips.is_empty():
		_strip_format = img.get_format()
	elif img.get_format() != _strip_format:
		img.convert(_strip_format)  # every strip in the same format (_assemble)
	_strip_read(img.get_data())


## The read-back callback: ignored once the mask is gone (the scene was left meanwhile).
static func _relay(mask: WeakRef) -> Callable:
	return func(data: PackedByteArray) -> void:
		var m: Variant = mask.get_ref()
		if m != null:
			m._strip_read(data)


## The Image format of read-back bytes of `tex`, -1 if it is none of the expected ones.
static func _image_format(rd: RenderingDevice, tex: RID) -> int:
	if rd == null or not tex.is_valid():
		return -1
	match rd.texture_get_format(tex).format:
		RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT:
			return Image.FORMAT_RGBAH
		RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM, RenderingDevice.DATA_FORMAT_R8G8B8A8_SRGB:
			return Image.FORMAT_RGBA8
		RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT:
			return Image.FORMAT_RGBAF
	return -1


func _strip_read(data: PackedByteArray) -> void:
	if not is_inside_tree():
		return
	var bpp := {Image.FORMAT_RGBAH: 8, Image.FORMAT_RGBA8: 4, Image.FORMAT_RGBAF: 16}.get(_strip_format, 0) as int
	if data.size() != size.x * size.y * bpp:
		_fail()
		return
	_strips.append(data)
	_strip += 1
	if _strip * size.y < _full_size.y:
		# Not from here: the read-back callback runs inside the frame being finished, just before its
		# `frame_post_draw`, which would read the viewport before the new strip is drawn.
		_render_next = true
		return
	_strip_size = size  # the worker must not read the viewport
	_task = WorkerThreadPool.add_task(_assemble, false, "ground mask")


func _fail() -> void:
	push_warning("ground mask: render read-back failed, no verges")
	finished.emit(null)
	queue_free()


## Worker: the strips into one RG8 image, mipmapped, as a texture.
func _assemble() -> void:
	var full := Image.create_empty(_full_size.x, _full_size.y, false, Image.FORMAT_RG8)
	for i in _strips.size():
		var img := Image.create_from_data(_strip_size.x, _strip_size.y, false, _strip_format, _strips[i])
		img.convert(Image.FORMAT_RG8)
		var row := i * _strip_size.y
		full.blit_rect(img, Rect2i(0, 0, _strip_size.x, mini(_strip_size.y, _full_size.y - row)), Vector2i(0, row))
	_strips = []
	full.generate_mipmaps()
	_result = ImageTexture.create_from_image(full)


func _process(_delta: float) -> void:
	if _render_next:
		_render_next = false
		_render_strip()
	if _task < 0 or not WorkerThreadPool.is_task_completed(_task):
		return
	WorkerThreadPool.wait_for_task_completion(_task)
	_task = -1
	var rect := Vector4(_rect.position.x, _rect.position.y, 1.0 / _rect.size.x, 1.0 / _rect.size.y)
	for m: ShaderMaterial in _materials:
		m.set_shader_parameter("road_mask", _result)
		m.set_shader_parameter("road_mask_rect", rect)
		m.set_shader_parameter("road_mask_texel", _texel)
	finished.emit(_result)
	queue_free()


func _exit_tree() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1


## Unshaded, both sides, added: overlapping roads and paths keep both channels.
func _flat(colour: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = colour
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.disable_fog = true
	return m
