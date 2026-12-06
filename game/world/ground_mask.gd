extends SubViewport
## Top-down coverage mask of the tile's carriageways (red) and sidewalks/paths (green) for
## `lit_surface.gdshader`: gravel verges beside roads, worn path edges, dusty road edges and
## gutters along kerbs. Rendered once in its own world after loading, in strips of
## `STRIP_ROWS` rows (bounds the transient multisampled render target), read back, mipmapped
## (the mip levels give the soft falloff away from the edges), then freed.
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
var _full: Image
var _strip := 0
var _cam: Camera3D


## `rect`: world x/z area to cover, with the carriageways and sidewalks below `meshes` (only
## those touching `rect` are copied); `materials` get the mask as shader parameters; `covers`:
## covered areas (StructureLayer.COVER_FLOATS each, x/z of four corners first, world frame)
## drawn as "no road".
func _init(meshes: Node, rect: Rect2, materials: Array, covers := PackedFloat32Array()) -> void:
	name = "GroundMask"
	_materials = materials
	_texel = maxf(METRES_PER_PIXEL, sqrt(rect.size.x * rect.size.y / MAX_PIXELS))
	_texel = maxf(_texel, maxf(rect.size.x, rect.size.y) / MAX_SIDE)  # long, narrow tiles
	var full_size := Vector2i(maxi(ceili(rect.size.x / _texel), 1), maxi(ceili(rect.size.y / _texel), 1))
	_rect = Rect2(rect.position, Vector2(full_size) * _texel)
	_full = Image.create_empty(full_size.x, full_size.y, false, Image.FORMAT_RG8)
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
	for node in meshes.find_children("*", "MeshInstance3D", true, false):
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
	var img := get_texture().get_image()
	if img == null or img.is_empty():
		push_warning("ground mask: render read-back failed, no verges")
		finished.emit(null)
		queue_free()
		return
	img.convert(Image.FORMAT_RG8)
	var row := _strip * size.y
	var rows := mini(size.y, _full.get_height() - row)
	_full.blit_rect(img, Rect2i(0, 0, size.x, rows), Vector2i(0, row))
	_strip += 1
	if _strip * size.y < _full.get_height():
		_render_strip()
		return
	_full.generate_mipmaps()
	var tex := ImageTexture.create_from_image(_full)
	var rect := Vector4(_rect.position.x, _rect.position.y, 1.0 / _rect.size.x, 1.0 / _rect.size.y)
	for m: ShaderMaterial in _materials:
		m.set_shader_parameter("road_mask", tex)
		m.set_shader_parameter("road_mask_rect", rect)
		m.set_shader_parameter("road_mask_texel", _texel)
	finished.emit(tex)
	queue_free()


## Unshaded, both sides, added: overlapping roads and paths keep both channels.
func _flat(colour: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = colour
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.disable_fog = true
	return m
