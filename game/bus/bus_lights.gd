extends Node3D
## Bus lighting: low-beam headlights (real spot lights), tail and brake lights (emissive).
## Automatic: on when the sun is low (game clock), L cycles auto / on / off.

enum Mode { AUTO, ON, OFF }

const HALF_LENGTH := 6.07  # m, body half length (BODY_SIZE.z / 2)
const HEADLIGHT_X := 0.95
const HEADLIGHT_Y := 0.75
const LAMP_Y := 0.95

var mode := Mode.AUTO
var lights_on := false

var _bus: BusVehicle
var _beams: Array[SpotLight3D] = []
var _head_mat := StandardMaterial3D.new()
var _tail_mat := StandardMaterial3D.new()


func _ready() -> void:
	_bus = get_parent() as BusVehicle
	_head_mat.albedo_color = Color(0.9, 0.9, 0.85)
	_head_mat.emission_enabled = true
	_head_mat.emission = Color(1.0, 0.97, 0.9)
	_tail_mat.albedo_color = Color(0.45, 0.05, 0.05)
	_tail_mat.emission_enabled = true
	_tail_mat.emission = Color(1.0, 0.05, 0.03)
	for side in [-1.0, 1.0]:
		var beam := SpotLight3D.new()
		beam.position = Vector3(side * HEADLIGHT_X, HEADLIGHT_Y, -HALF_LENGTH - 0.1)
		beam.rotation_degrees = Vector3(-4.0, 0.0, 0.0)  # dipped beam
		beam.spot_range = 70.0
		beam.spot_angle = 32.0
		beam.spot_attenuation = 0.8
		beam.light_energy = 12.0
		beam.light_color = Color(1.0, 0.96, 0.88)
		add_child(beam)
		_beams.append(beam)
		_lamp(Vector3(side * HEADLIGHT_X, HEADLIGHT_Y, -HALF_LENGTH - 0.05), Vector3(0.45, 0.18, 0.04), _head_mat)
		_lamp(Vector3(side * 1.05, LAMP_Y, HALF_LENGTH + 0.05), Vector3(0.18, 0.35, 0.04), _tail_mat)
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
	_apply(want)
	# Brake lights: tail lamps brighten while braking, even with the lights off.
	var braking := _bus.brake > 0.05
	_tail_mat.emission_energy_multiplier = (4.0 if braking else 0.0) + (1.2 if lights_on else 0.0)


func _apply(on: bool) -> void:
	lights_on = on
	for beam in _beams:
		beam.visible = on
	_head_mat.emission_energy_multiplier = 3.0 if on else 0.0


func _lamp(pos: Vector3, size: Vector3, mat: Material) -> void:
	var mesh := BoxMesh.new()
	mesh.size = size
	var inst := MeshInstance3D.new()
	inst.mesh = mesh
	inst.material_override = mat
	inst.position = pos
	inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(inst)
