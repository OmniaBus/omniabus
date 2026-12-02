extends SubViewport
## Top-down coverage mask of the tile's carriageways (red) and sidewalks/paths (green) for
## `lit_surface.gdshader`: gravel verges beside roads, worn path edges, dusty road edges and
## gutters along kerbs. Rendered once in its own world after loading, read back and
## mipmapped (the mip levels give the soft falloff away from the edges), then freed.
## Needs a renderer: on the headless display server the ground simply has no verges.

const METRES_PER_PIXEL := 1.0
const MAX_SIZE := 8192  # px per side; larger tiles get a coarser mask

var _materials: Array
var _rect: Rect2  # world x/z covered by the mask
var _texel: float


## `rect`: world x/z area to cover; `materials` get the mask as shader parameters.
func _init(meshes: Node, rect: Rect2, materials: Array) -> void:
	name = "GroundMask"
	_materials = materials
	_texel = maxf(METRES_PER_PIXEL, maxf(rect.size.x, rect.size.y) / MAX_SIZE)
	size = Vector2i(ceili(rect.size.x / _texel), ceili(rect.size.y / _texel))
	_rect = Rect2(rect.position, Vector2(size) * _texel)
	own_world_3d = true
	world_3d = World3D.new()
	transparent_bg = true  # clears to black: no road
	msaa_3d = Viewport.MSAA_4X  # partial coverage along the edges
	mesh_lod_threshold = 0.0
	render_target_update_mode = SubViewport.UPDATE_ONCE
	var cam := Camera3D.new()
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.keep_aspect = Camera3D.KEEP_HEIGHT
	cam.size = _rect.size.y
	cam.near = 1.0
	cam.far = 20000.0
	# Looking straight down, north (-z) up: image row 0 is the smallest z, column 0 the smallest x.
	var centre := _rect.get_center()
	cam.transform = Transform3D(Basis(Vector3.RIGHT, -PI * 0.5), Vector3(centre.x, 10000.0, centre.y))
	add_child(cam)
	var road := _flat(Color(1.0, 0.0, 0.0))
	var walk := _flat(Color(0.0, 1.0, 0.0))
	for node in meshes.find_children("*", "MeshInstance3D", true, false):
		var src := node as MeshInstance3D
		var n := String(src.name)
		var mat: Material = road if n.begins_with("roads") else (walk if n.begins_with("sidewalks") else null)
		if mat == null:
			continue
		var mi := MeshInstance3D.new()
		mi.mesh = src.mesh
		mi.material_override = mat
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.transform = src.global_transform
		add_child(mi)


func _ready() -> void:
	# A connection (unlike an await) is dropped if the scene is freed before the frame is drawn.
	RenderingServer.frame_post_draw.connect(_read_back, CONNECT_ONE_SHOT)


func _read_back() -> void:
	var img := get_texture().get_image()
	if img == null or img.is_empty():
		push_warning("ground mask: render read-back failed, no verges")
		queue_free()
		return
	img.convert(Image.FORMAT_RG8)
	img.generate_mipmaps()
	var tex := ImageTexture.create_from_image(img)
	var rect := Vector4(_rect.position.x, _rect.position.y, 1.0 / _rect.size.x, 1.0 / _rect.size.y)
	for m: ShaderMaterial in _materials:
		m.set_shader_parameter("road_mask", tex)
		m.set_shader_parameter("road_mask_rect", rect)
		m.set_shader_parameter("road_mask_texel", _texel)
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
