extends BusVehicle
## Placeholder box bus: builds its visuals and maps keyboard input to the
## BusVehicle controls. Physics lives in C++ (src/bus_vehicle.cpp).

const BODY_SIZE := Vector3(2.55, 2.75, 12.135)  # width, height, length (m)
const BODY_BOTTOM := 0.35  # m above ground at nominal ride height

const STEER_SPEED := 0.9  # steering input units per second (full lock in ~1.1 s)
const STEER_RETURN_SPEED := 1.6
const PEDAL_SPEED := 2.5  # pedal travel per second

## When true, controls are set by another script (tests, AI) instead of the keyboard.
var external_control := false

var _wheel_pivots: Array[Node3D] = []
var _wheel_spinners: Array[Node3D] = []


func _ready() -> void:
	_build_body()
	_build_wheels()
	var lights := preload("res://bus/bus_lights.gd").new()
	lights.name = "Lights"
	add_child(lights)
	selector = 1  # start in D
	parking_brake = true  # do not creep away before the driver is ready (Space releases)


func _physics_process(delta: float) -> void:
	if not external_control:
		_read_keyboard(delta)


func _process(_delta: float) -> void:
	for i in get_wheel_count():
		var info: Dictionary = get_wheel_info(i)
		_wheel_pivots[i].position = info.position
		_wheel_pivots[i].rotation = Vector3(0.0, info.steer, 0.0)
		# Rolling forward (-z) is a negative rotation about +x.
		_wheel_spinners[i].rotation = Vector3(-info.spin, 0.0, 0.0)


func _unhandled_input(event: InputEvent) -> void:
	if external_control or not (event is InputEventKey and event.pressed and not event.echo):
		return
	match event.physical_keycode:
		KEY_1:
			selector = 1
		KEY_2:
			selector = 0
		KEY_3:
			selector = -1
		KEY_SPACE:
			parking_brake = not parking_brake


func _read_keyboard(delta: float) -> void:
	var accel := Input.is_physical_key_pressed(KEY_W) or Input.is_physical_key_pressed(KEY_UP)
	var decel := Input.is_physical_key_pressed(KEY_S) or Input.is_physical_key_pressed(KEY_DOWN)
	throttle = move_toward(throttle, 1.0 if accel else 0.0, PEDAL_SPEED * delta)
	brake = move_toward(brake, 1.0 if decel else 0.0, PEDAL_SPEED * delta)

	var left := Input.is_physical_key_pressed(KEY_A) or Input.is_physical_key_pressed(KEY_LEFT)
	var right := Input.is_physical_key_pressed(KEY_D) or Input.is_physical_key_pressed(KEY_RIGHT)
	var target := (1.0 if left else 0.0) - (1.0 if right else 0.0)
	var rate := STEER_SPEED if target != 0.0 else STEER_RETURN_SPEED
	steering = move_toward(steering, target, rate * delta)


func _build_body() -> void:
	var shape := BoxShape3D.new()
	shape.size = BODY_SIZE
	var collision := CollisionShape3D.new()
	collision.shape = shape
	collision.position.y = BODY_BOTTOM + BODY_SIZE.y * 0.5
	add_child(collision)

	var paint := _material(Color(0.93, 0.93, 0.9))
	var glass := _material(Color(0.08, 0.1, 0.12), 0.2)
	var skirt := _material(Color(0.25, 0.27, 0.3))
	var half_len := BODY_SIZE.z * 0.5

	_box(BODY_SIZE, Vector3(0, collision.position.y, 0), paint)
	# Glass and the destination display are one-sided quads facing outwards,
	# so the driver's camera inside the body can see through them.
	_box(Vector3(BODY_SIZE.x + 0.02, 1.05, BODY_SIZE.z - 1.2), Vector3(0, 2.25, 0.2), glass)
	_panel(Vector2(BODY_SIZE.x - 0.3, 1.7), Vector3(0, 1.95, -half_len - 0.01), Vector3.FORWARD, glass)
	_panel(Vector2(BODY_SIZE.x - 0.4, 0.8), Vector3(0, 2.4, half_len + 0.01), Vector3.BACK, glass)
	_box(Vector3(BODY_SIZE.x, 0.35, 0.1), Vector3(0, 0.55, -half_len - 0.03), skirt)
	_box(Vector3(BODY_SIZE.x, 0.35, 0.1), Vector3(0, 0.55, half_len + 0.03), skirt)
	var display := _material(Color(1.0, 0.6, 0.1))
	display.emission_enabled = true
	display.emission = Color(1.0, 0.55, 0.05)
	display.emission_energy_multiplier = 1.5
	_panel(Vector2(1.9, 0.28), Vector3(0, 2.92, -half_len - 0.02), Vector3.FORWARD, display)
	# Doors on the right side (front, middle, rear).
	for z in [-5.2, -0.6, 3.6]:
		_panel(Vector2(1.25, 2.4), Vector3(BODY_SIZE.x * 0.5 + 0.02, 1.6, z), Vector3.RIGHT, glass)


func _build_wheels() -> void:
	var tyre := _material(Color(0.08, 0.08, 0.08), 0.9)
	var rim := _material(Color(0.7, 0.7, 0.72), 0.4)
	var marker := _material(Color(0.9, 0.2, 0.1))
	for i in get_wheel_count():
		var info: Dictionary = get_wheel_info(i)
		var radius: float = info.radius
		var width := 0.3 if i < 2 else 0.6  # rear: twin tyres
		var side := -1.0 if i % 2 == 0 else 1.0  # outer side of the wheel

		var pivot := Node3D.new()
		var spinner := Node3D.new()
		pivot.add_child(spinner)
		add_child(pivot)

		var tyre_mesh := CylinderMesh.new()
		tyre_mesh.top_radius = radius
		tyre_mesh.bottom_radius = radius
		tyre_mesh.height = width
		var t := MeshInstance3D.new()
		t.mesh = tyre_mesh
		t.material_override = tyre
		t.rotation_degrees.z = 90.0
		spinner.add_child(t)

		var rim_mesh := CylinderMesh.new()
		rim_mesh.top_radius = radius * 0.6
		rim_mesh.bottom_radius = radius * 0.6
		rim_mesh.height = width + 0.02
		var r := MeshInstance3D.new()
		r.mesh = rim_mesh
		r.material_override = rim
		r.rotation_degrees.z = 90.0
		spinner.add_child(r)

		# Marker on the outer face so wheel rotation is visible.
		var m := MeshInstance3D.new()
		var marker_mesh := BoxMesh.new()
		marker_mesh.size = Vector3(0.02, radius * 0.5, 0.08)
		m.mesh = marker_mesh
		m.material_override = marker
		m.position = Vector3(side * (width * 0.5 + 0.015), radius * 0.3, 0.0)
		spinner.add_child(m)

		_wheel_pivots.append(pivot)
		_wheel_spinners.append(spinner)


func _box(size: Vector3, pos: Vector3, material: Material) -> MeshInstance3D:
	var mesh := BoxMesh.new()
	mesh.size = size
	var inst := MeshInstance3D.new()
	inst.mesh = mesh
	inst.material_override = material
	inst.position = pos
	add_child(inst)
	return inst


## One-sided quad whose visible face points along `facing`.
func _panel(size: Vector2, pos: Vector3, facing: Vector3, material: Material) -> MeshInstance3D:
	var mesh := QuadMesh.new()
	mesh.size = size
	var inst := MeshInstance3D.new()
	inst.mesh = mesh
	inst.material_override = material
	inst.position = pos
	# QuadMesh faces +z; turn it to face the requested direction.
	inst.rotation.y = atan2(facing.x, facing.z)
	add_child(inst)
	return inst


func _material(color: Color, roughness := 0.5) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = roughness
	return m
