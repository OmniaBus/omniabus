extends "res://tests/framework/test_case.gd"
## Tunnels seen from above (shaders/cover.gdshaderinc, seen_through_skin): where a coarse ground LOD
## dips below a buried tube's ceiling the grass must not turn dark, and the lining and lamps must not
## show; seen from inside or through the portal everything stays as it is. Pixels: real renderer only.

const CEILING := 6.0
const GRASS := "res://shaders/lit_surface.gdshader"
const INSIDE := "res://shaders/structure_inside.gdshader"

var _viewport: SubViewport
var _camera: Camera3D


## A scene with a tunnel cover 10 m wide (x -5..5) and 40 m long (z -20..20), no sun shadows. Its
## outside is left out (negative clear height) but for the last 10 m before the portal at z = 20.
## `edit` changes the cover map (1 m cells, cell (0, 0) at x = z = -32).
func _open(edit := Callable()) -> void:
	var img := Image.create(64, 64, false, Image.FORMAT_RGBAF)
	img.fill(Color(-1e4, 0.0, 0.0, 0.0))
	img.fill_rect(Rect2i(27, 12, 10, 30), Color(CEILING, 1.0, 0.0, -CEILING))
	img.fill_rect(Rect2i(27, 42, 10, 10), Color(CEILING, 1.0, 0.0, CEILING))
	if edit.is_valid():
		edit.call(img)
	RenderingServer.global_shader_parameter_set("cover_map", ImageTexture.create_from_image(img))
	RenderingServer.global_shader_parameter_set("cover_rect", Vector4(-32.0, -32.0, 1.0, 64.0))
	_viewport = SubViewport.new()
	_viewport.size = Vector2i(64, 64)
	_viewport.own_world_3d = true
	_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_to_tree(_viewport)
	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.background_mode = Environment.BG_COLOR
	env.environment.background_color = Color.BLUE
	env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.environment.ambient_light_color = Color.WHITE
	_viewport.add_child(env)
	_camera = Camera3D.new()
	_viewport.add_child(_camera)


func after_each() -> void:
	RenderingServer.global_shader_parameter_set("cover_rect", Vector4.ZERO)
	super.after_each()


func _add(shader: String, mesh: Mesh, at: Transform3D) -> void:
	var mat := ShaderMaterial.new()
	mat.shader = load(shader)
	mat.set_shader_parameter("use_texture", false)
	mat.set_shader_parameter("albedo_color", Color(0.8, 0.8, 0.8))
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.transform = at
	_viewport.add_child(mi)


## The colour in the middle of the picture from `eye` towards `target`.
func _pixel(eye: Vector3, target: Vector3) -> Color:
	_camera.look_at_from_position(eye, target, Vector3.UP if absf((target - eye).normalized().y) < 0.99 else Vector3.FORWARD)
	for i in 3:
		await RenderingServer.frame_post_draw
	return _viewport.get_texture().get_image().get_pixel(32, 32)


func test_ground_below_the_ceiling_is_bright_from_above_only() -> void:
	if headless():
		return
	_open()
	var plane := PlaneMesh.new()
	plane.size = Vector2(60, 60)
	_add(GRASS, plane, Transform3D(Basis.IDENTITY, Vector3(0, 2, 0)))
	var open := (await _pixel(Vector3(20, 30, 0), Vector3(12, 2, 0))).get_luminance()
	var above := (await _pixel(Vector3(8, 30, 0), Vector3(0, 2, 0))).get_luminance()
	assert_near(above, open, 0.02, "seen through the missing roof the ground looks like open ground")
	for eye: Vector3 in [Vector3(30, 20, 0), Vector3(30, 5, 0)]:  # above and below the roof
		var side := (await _pixel(eye, Vector3(4, 2, 0))).get_luminance()
		assert_near(side, open, 0.02, "seen through the missing wall too, from %s" % eye)
	var portal := (await _pixel(Vector3(0, 4, 30), Vector3(0, 2, 10))).get_luminance()
	assert_true(portal < open * 0.6, "through the portal it stays dark (%.2f, open %.2f)" % [portal, open])
	var steep := (await _pixel(Vector3(0, 14, 34), Vector3(0, 2, 17))).get_luminance()
	assert_true(steep < open * 0.6, "from above the portal, below its lintel: dark (%.2f)" % steep)
	var inside := (await _pixel(Vector3(0, 5, 10), Vector3(0, 2, 0))).get_luminance()
	assert_true(inside < open * 0.6, "from inside it stays dark (%.2f)" % inside)


func test_lining_is_not_drawn_from_above() -> void:
	if headless():
		return
	_open()
	var wall := QuadMesh.new()  # faces +x: the lining of the left wall
	wall.size = Vector2(40, 6)
	_add(INSIDE, wall, Transform3D(Basis(Vector3.UP, PI / 2), Vector3(-4.5, 3, 0)))
	var above := await _pixel(Vector3(10, 20, 0), Vector3(-4.5, 4, 0))
	assert_true(above.b > 0.9 and above.r < 0.1, "from above: only the background (%s)" % above)
	var side := await _pixel(Vector3(30, 5, 0), Vector3(-4.5, 4, 0))
	assert_true(side.b > 0.9 and side.r < 0.1, "through the missing wall: only the background (%s)" % side)
	var inside := await _pixel(Vector3(4, 3, 3), Vector3(-4.5, 4, 0))
	assert_true(inside.r > 0.01 and absf(inside.r - inside.b) < 0.2, "from inside: the wall (%s)" % inside)
	var portal := await _pixel(Vector3(2, 3, 30), Vector3(-4.5, 4, 10))
	assert_true(portal.r > 0.01 and absf(portal.r - portal.b) < 0.2, "through the portal: the wall (%s)" % portal)


func _is_wall(c: Color) -> bool:
	return c.r > 0.01 and absf(c.r - c.b) < 0.2


func _left_wall() -> void:
	var wall := QuadMesh.new()
	wall.size = Vector2(40, 6)
	_add(INSIDE, wall, Transform3D(Basis(Vector3.UP, PI / 2), Vector3(-4.5, 3, 0)))


## Where records of a merged tube meet at a kink, single cells inside it are uncovered.
func test_a_gap_in_the_map_at_the_camera_keeps_the_tunnel() -> void:
	if headless():
		return
	_open(func(img: Image) -> void: img.set_pixel(32, 32, Color(-1e4, 0, 0, 0)))
	_left_wall()
	var wall := await _pixel(Vector3(0.5, 3, 0.5), Vector3(-4.5, 3, -6))
	assert_true(_is_wall(wall), "from inside, camera in an uncovered cell: the wall (%s)" % wall)


## The approach road passes over another buried tube: it is not the one the view ray leaves.
func test_a_tube_below_the_approach_does_not_open_the_portal() -> void:
	if headless():
		return
	_open(func(img: Image) -> void: img.fill_rect(Rect2i(20, 56, 24, 7), Color(-1.5, 1, 0, -5)))
	_left_wall()
	for z: float in [27.0, 29.0, 31.0, 40.0]:
		var wall := await _pixel(Vector3(2, 2.5, z), Vector3(-4.5, 3, 12))
		assert_true(_is_wall(wall), "through the portal over the other tube, from z = %s (%s)" % [z, wall])


## A wall at an angle to the map leaves the cells under parts of it uncovered.
func test_a_slanted_wall_has_no_slivers() -> void:
	if headless():
		return
	_open(func(img: Image) -> void: img.fill_rect(Rect2i(27, 12, 1, 40), Color(-1e4, 0, 0, 0)))
	_left_wall()
	var above := await _pixel(Vector3(10, 20, 0), Vector3(-4.5, 4, 0))
	assert_true(above.b > 0.9 and above.r < 0.1, "from above: only the background (%s)" % above)
	var grazing := await _pixel(Vector3(-3, 3, 30), Vector3(-4.5, 4, 0))
	assert_true(_is_wall(grazing), "along the wall through the portal: the wall (%s)" % grazing)


## A bridge deck above the tunnel (underside at 14 m): the map keeps the deck's height and reaches down
## to the tunnel's floor.
func test_a_deck_above_the_tunnel_keeps_the_lining() -> void:
	if headless():
		return
	_open(func(img: Image) -> void: img.fill_rect(Rect2i(24, 28, 16, 8), Color(14.0, 1, 0, -14.0)))
	_left_wall()
	for z: float in [1.0, 12.0]:
		var inside := await _pixel(Vector3(3, 3, z), Vector3(-4.5, 3, 0))
		assert_true(_is_wall(inside), "from inside, z = %s: the wall below the deck (%s)" % [z, inside])
	var portal := await _pixel(Vector3(2, 3, 30), Vector3(-4.5, 4, 0))
	assert_true(_is_wall(portal), "through the portal: the wall below the deck (%s)" % portal)
