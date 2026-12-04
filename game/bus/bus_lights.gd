extends Node3D
## Bus lighting: low-beam headlights (real spot lights), tail and brake lights (emissive lamp
## meshes of the bus model: Light_Head_*, Light_Tail_*, see game/assets/vehicles/bus-linz-ag/README.md).
## Automatic: on when the sun is low (game clock), L cycles auto / on / off.

enum Mode { AUTO, ON, OFF }

const HEAD_LAMPS: Array[String] = ["Light_Head_L", "Light_Head_R"]
const TAIL_LAMPS: Array[String] = ["Light_Tail_L", "Light_Tail_R"]
## Optional white reversing lamps: lit while the gearbox is in reverse. Models without these
## nodes (the current Linz AG model) simply have none.
const REVERSE_LAMPS: Array[String] = ["Light_Reverse_L", "Light_Reverse_R"]

var mode := Mode.AUTO
var lights_on := false

var _bus: BusVehicle
var _beams: Array[SpotLight3D] = []
var _head_mat := StandardMaterial3D.new()
var _tail_mat := StandardMaterial3D.new()
var _reverse_mat := StandardMaterial3D.new()
var _window_mat: BaseMaterial3D  # the model's "Window" material, glows with the interior light


func _ready() -> void:
	_bus = get_parent() as BusVehicle
	# Clear lens over a chrome reflector; glows when switched on.
	_head_mat.albedo_color = Color(0.82, 0.84, 0.86)
	_head_mat.metallic = 0.3
	_head_mat.roughness = 0.2
	_head_mat.emission_enabled = true
	_head_mat.emission = Color(1.0, 0.97, 0.9)
	_tail_mat.albedo_color = Color(0.45, 0.05, 0.05)
	_tail_mat.emission_enabled = true
	_tail_mat.emission = Color(1.0, 0.05, 0.03)
	for lamp_name in HEAD_LAMPS:
		var lamp := _lamp(lamp_name, _head_mat)
		if lamp == null:
			continue
		var beam := SpotLight3D.new()
		# Lamp meshes sit at the model origin; their AABB centre is the lamp.
		beam.position = lamp.get_aabb().get_center() + Vector3(0.0, 0.0, -0.1)
		beam.rotation_degrees = Vector3(-4.0, 0.0, 0.0)  # dipped beam
		beam.spot_range = 70.0
		beam.spot_angle = 32.0
		beam.spot_attenuation = 0.8
		beam.light_energy = 12.0
		beam.light_color = Color(1.0, 0.96, 0.88)
		add_child(beam)
		_beams.append(beam)
	for lamp_name in TAIL_LAMPS:
		_lamp(lamp_name, _tail_mat)
	_reverse_mat.albedo_color = Color(0.6, 0.6, 0.6)
	_reverse_mat.emission_enabled = true
	_reverse_mat.emission = Color(1.0, 1.0, 0.95)
	_reverse_mat.emission_energy_multiplier = 0.0
	for lamp_name in REVERSE_LAMPS:
		if _bus.model.find_child(lamp_name) != null:
			_lamp(lamp_name, _reverse_mat)
	_bus.reversing_changed.connect(func(active: bool) -> void:
		_reverse_mat.emission_energy_multiplier = 3.0 if active else 0.0)
	_hook_windows()
	_apply(false)


func _unhandled_input(event: InputEvent) -> void:
	if _bus.external_control:
		return
	if event is InputEventKey and event.pressed and not event.echo and event.physical_keycode == KEY_L:
		mode = (mode + 1) % 3 as Mode


func _process(_delta: float) -> void:
	var want := false
	match mode:
		Mode.ON:
			want = true
		Mode.OFF:
			want = false
		Mode.AUTO:
			var clock := get_tree().get_first_node_in_group("game_clock")
			want = clock != null and clock.sun_elevation < 4.0
	if want != lights_on:
		_apply(want)
	# Brake lights: tail lamps brighten while braking, even with the lights off.
	var braking := _bus.brake > 0.05
	var tail := (2.5 if braking else 0.0) + (1.0 if lights_on else 0.0)
	if tail != _tail_mat.emission_energy_multiplier:
		_tail_mat.emission_energy_multiplier = tail


func _apply(on: bool) -> void:
	lights_on = on
	for beam in _beams:
		beam.visible = on
	_head_mat.emission_energy_multiplier = 3.0 if on else 0.0
	if _window_mat:
		_window_mat.emission_energy_multiplier = 0.12 if on else 0.0


func _lamp(lamp_name: String, mat: Material) -> MeshInstance3D:
	var lamp := _bus.model.find_child(lamp_name) as MeshInstance3D
	if lamp == null:
		push_error("bus model has no lamp %s" % lamp_name)
		return null
	lamp.material_override = mat
	lamp.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return lamp


## Interior light: a copy of the model's "Window" material on every body LOD, emissive while
## the lights are on (side and rear windows glow warm at night).
func _hook_windows() -> void:
	for body_name in ["Body_LOD0", "Body_LOD1", "Body_LOD2"]:
		var body := _bus.model.find_child(body_name) as MeshInstance3D
		if body == null or body.mesh == null:
			continue
		for i in body.mesh.get_surface_count():
			var mat := body.mesh.surface_get_material(i) as BaseMaterial3D
			if mat == null or mat.resource_name != "Window":
				continue
			if _window_mat == null:
				_window_mat = mat.duplicate() as BaseMaterial3D
				_window_mat.emission_enabled = true
				_window_mat.emission = Color(1.0, 0.9, 0.72)
			body.set_surface_override_material(i, _window_mat)
