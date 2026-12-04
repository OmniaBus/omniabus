extends Node3D
## Rain and snow around the active camera: GPU particles emitted from a box above the camera
## (world-space particles, so they keep falling where they are while the camera moves). They
## slant with the wind. A collision heightfield baked from above around the camera hides them
## where they hit something: no rain under bridges, in tunnels or inside the bus. It follows the
## camera in SHELTER_STEP jumps, so it is baked a few times per second when driving, not every
## frame (each bake is a depth render of the 48 m box).
## Intensity 0 stops and hides a system, so clear weather costs nothing.

const RAIN_AMOUNT := 4000
const SNOW_AMOUNT := 4000
const RAIN_SPEED := 9.0  # m/s fall speed of drops
const SNOW_SPEED := 1.3
const RAIN_LIFETIME := 2.2
const SNOW_LIFETIME := 9.0
const RAIN_TOP := 11.0  # m above the camera where particles start
const SNOW_TOP := 9.0
const SHELTER_STEP := 4.0  # m: the shelter heightfield moves (and is re-baked) in steps of this

var rain := 0.0
var snow := 0.0
var _rain: GPUParticles3D
var _snow: GPUParticles3D
var _shelter: GPUParticlesCollisionHeightField3D
var _rain_mat: StandardMaterial3D
var _snow_mat: StandardMaterial3D
var _wind_applied := Vector3(INF, 0.0, 0.0)
var _light_applied := -1.0
var _last_cam_pos := Vector3.ZERO
var _cam_velocity := Vector3.ZERO


func _ready() -> void:
	top_level = true
	_rain_mat = _material(Color(0.7, 0.75, 0.8, 0.45))
	_rain = _particles("Rain", RAIN_AMOUNT, RAIN_LIFETIME, Vector3(12.0, 0.5, 12.0), _streak_mesh(), _rain_mat)
	_snow_mat = _material(Color(0.95, 0.96, 1.0, 0.85))
	_snow_mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	_snow_mat.vertex_color_use_as_albedo = false
	_snow_mat.albedo_texture = _flake_texture()
	var flake := QuadMesh.new()
	flake.size = Vector2(0.08, 0.08)
	flake.material = _snow_mat
	_snow = _particles("Snow", SNOW_AMOUNT, SNOW_LIFETIME, Vector3(12.0, 0.5, 12.0), flake, _snow_mat)
	_shelter = GPUParticlesCollisionHeightField3D.new()
	_shelter.name = "Shelter"
	_shelter.size = Vector3(48.0, 48.0, 48.0)
	_shelter.resolution = GPUParticlesCollisionHeightField3D.RESOLUTION_256
	_shelter.update_mode = GPUParticlesCollisionHeightField3D.UPDATE_MODE_WHEN_MOVED
	_shelter.visible = false
	add_child(_shelter)


## Intensities 0..1, wind in m/s (world), light 0..1 (dims the particles at night/in gloom).
func set_weather(rain_amount: float, snow_amount: float, wind: Vector3, light: float) -> void:
	rain = rain_amount
	snow = snow_amount
	_set_amount(_rain, rain)
	_set_amount(_snow, snow)
	_shelter.visible = _rain.emitting or _snow.emitting  # bakes only while something falls
	if wind.distance_to(_wind_applied) > 0.3:
		_wind_applied = wind
		_aim(_rain, Vector3(wind.x * 0.8, -RAIN_SPEED, wind.z * 0.8), 2.0, 0.08)
		_aim(_snow, Vector3(wind.x * 0.9, -SNOW_SPEED, wind.z * 0.9), 25.0, 0.35)
	if absf(light - _light_applied) > 0.02:
		_light_applied = light
		var l := clampf(light, 0.04, 1.0)
		_rain_mat.albedo_color = Color(0.7 * l, 0.75 * l, 0.8 * l, 0.45)
		_snow_mat.albedo_color = Color(0.95 * l, 0.96 * l, l, 0.85)


func _process(delta: float) -> void:
	if not (_rain.emitting or _snow.emitting):
		return
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var pos := cam.global_position
	if delta > 0.0:
		_cam_velocity = _cam_velocity.lerp((pos - _last_cam_pos) / delta, 0.1)
		if _cam_velocity.length() > 60.0:  # teleport
			_cam_velocity = Vector3.ZERO
	_last_cam_pos = pos
	var snapped := (pos / SHELTER_STEP).round() * SHELTER_STEP
	if not _shelter.global_position.is_equal_approx(snapped):
		_shelter.global_position = snapped  # UPDATE_MODE_WHEN_MOVED: one bake per step
	# Emit upwind and ahead of the camera, so the drops reach it and the space ahead is
	# already filled when the camera moves.
	var drift := Vector3(_wind_applied.x, 0.0, _wind_applied.z) if _wind_applied.x != INF else Vector3.ZERO
	_rain.global_position = pos + Vector3(0.0, RAIN_TOP, 0.0) - drift * 0.8 * RAIN_TOP / RAIN_SPEED \
			+ _cam_velocity * 0.8
	_snow.global_position = pos + Vector3(0.0, SNOW_TOP, 0.0) - drift * 0.9 * 0.5 * SNOW_LIFETIME \
			+ _cam_velocity * 2.0


func _set_amount(p: GPUParticles3D, amount: float) -> void:
	var on := amount > 0.01
	if p.emitting != on:
		p.emitting = on
		p.visible = on
	if on and absf(p.amount_ratio - amount) > 0.01:
		p.amount_ratio = amount


func _aim(p: GPUParticles3D, velocity: Vector3, spread: float, variation: float) -> void:
	var m := p.process_material as ParticleProcessMaterial
	m.direction = velocity.normalized()
	m.spread = spread
	m.initial_velocity_min = velocity.length() * (1.0 - variation)
	m.initial_velocity_max = velocity.length() * (1.0 + variation)


func _particles(node_name: String, amount: int, lifetime: float, extents: Vector3, mesh: Mesh,
		mat: Material) -> GPUParticles3D:
	var p := GPUParticles3D.new()
	p.name = node_name
	p.amount = amount
	p.lifetime = lifetime
	p.preprocess = lifetime  # already falling when it starts raining
	p.emitting = false
	p.visible = false
	p.local_coords = false
	p.draw_pass_1 = mesh
	p.material_override = mat
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	p.visibility_aabb = AABB(Vector3(-40.0, -40.0, -40.0), Vector3(80.0, 60.0, 80.0))
	var m := ParticleProcessMaterial.new()
	m.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	m.emission_box_extents = extents
	m.gravity = Vector3.ZERO
	m.particle_flag_align_y = true  # streaks point along their velocity (slanted rain)
	m.collision_mode = ParticleProcessMaterial.COLLISION_HIDE_ON_CONTACT
	p.process_material = m
	add_child(p)
	return p


func _material(colour: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.vertex_color_use_as_albedo = true
	m.albedo_color = colour
	m.disable_receive_shadows = true
	m.disable_fog = false
	return m


## Two crossed thin quads, 0.7 m long: visible from every side, faded towards the tail.
func _streak_mesh() -> ArrayMesh:
	var verts := PackedVector3Array()
	var colours := PackedColorArray()
	var w := 0.005
	for axis: Vector3 in [Vector3(w, 0.0, 0.0), Vector3(0.0, 0.0, w)]:
		var a := -axis + Vector3(0.0, -0.35, 0.0)
		var b := axis + Vector3(0.0, -0.35, 0.0)
		var c := axis + Vector3(0.0, 0.35, 0.0)
		var d := -axis + Vector3(0.0, 0.35, 0.0)
		verts.append_array([a, b, c, a, c, d])
		# align_y turns +Y along the velocity: the head (+Y) is opaque, the tail transparent.
		var head := Color(1, 1, 1, 1)
		var tail := Color(1, 1, 1, 0)
		colours.append_array([tail, tail, head, tail, head, head])
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_COLOR] = colours
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


func _flake_texture() -> GradientTexture2D:
	var g := Gradient.new()
	g.set_color(0, Color(1, 1, 1, 1))
	g.set_color(1, Color(1, 1, 1, 0))
	var t := GradientTexture2D.new()
	t.gradient = g
	t.fill = GradientTexture2D.FILL_RADIAL
	t.fill_from = Vector2(0.5, 0.5)
	t.fill_to = Vector2(1.0, 0.5)
	t.width = 16
	t.height = 16
	return t
