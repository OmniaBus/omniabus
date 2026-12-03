extends BusVehicle
## Placeholder box bus: loads its bus package (docs/formats/bus-package-v0.md), builds its
## visuals, runs the package's Lua scripts and maps keyboard input to the BusVehicle controls.
## Physics lives in C++ (src/bus_vehicle.cpp).

const DEFAULT_PACKAGE := "res://vehicles/default"
# Built-in fallback when no package loads (the default package has the same values).
const BODY_SIZE := Vector3(2.55, 2.75, 12.135)  # width, height, length (m)
const BODY_BOTTOM := 0.35  # m above ground at nominal ride height
# Fixed game keys that package switches cannot take (driving, camera, HUD, menu).
const RESERVED_KEYS: Array[Key] = [
	KEY_W, KEY_A, KEY_S, KEY_D, KEY_UP, KEY_DOWN, KEY_LEFT, KEY_RIGHT, KEY_1, KEY_2, KEY_3, KEY_SPACE,
	KEY_C, KEY_L, KEY_ESCAPE, KEY_F2, KEY_F3, KEY_F4, KEY_F6, KEY_F7, KEY_F8,
]
const DOOR_SLIDE := 0.9  # placeholder doors slide rearwards by this share of their width

const STEER_SPEED := 0.9  # steering input units per second (full lock in ~1.1 s)
const STEER_RETURN_SPEED := 1.6
const PEDAL_SPEED := 2.5  # pedal travel per second

## When true, controls are set by another script (tests, AI) instead of the keyboard.
var external_control := false
## The loaded bus package (OMNIABUS_BUS = package directory), null = built-in bus.
var package: BusPackage
## The package's Lua scripts, null without package or scripts.
var scripts: VehicleScriptHost
var body_size := BODY_SIZE
var body_bottom := BODY_BOTTOM

var _wheel_pivots: Array[Node3D] = []
var _wheel_spinners: Array[Node3D] = []
var _doors: Array[Dictionary] = []  # name, open_time, close_time, position (0..1), node, closed_z
var _switch_keys := {}  # physical keycode -> switch name
var _toggles := {}  # toggle switch name -> current position


func _ready() -> void:
	_load_package()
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
	_update_doors(delta)
	if scripts:
		_run_scripts(delta)


## Accepted switch keys for help texts: [[key text, switch name], …].
func switch_key_help() -> Array:
	var out := []
	for code in _switch_keys:
		out.append([OS.get_keycode_string(code), _switch_keys[code]])
	return out


## Lamp state set by the scripts (0..1), 0 for unknown lamps.
func lamp(name: String) -> float:
	var value: Variant = scripts.get_output("lamp." + name) if scripts else null
	return float(value) if value is float or value is int else 0.0


## Presses or releases a switch of the package: the scripts get the event "switch.<name>" with
## true/false for push switches, the new position for toggle switches (flips on each press).
func press_switch(name: String, pressed := true) -> void:
	if not scripts:
		return
	if _toggles.has(name):
		if not pressed:
			return
		_toggles[name] = not _toggles[name]
		pressed = _toggles[name]
	scripts.send_event("switch." + name, pressed)


## Door opening 0 (closed) .. 1 (open).
func door_position(name: String) -> float:
	for door in _doors:
		if door.name == name:
			return door.position
	return 0.0


func _load_package() -> void:
	var dir := OS.get_environment("OMNIABUS_BUS")
	if dir.is_empty():
		dir = DEFAULT_PACKAGE
	var pkg := BusPackage.new()
	if pkg.load(dir) != OK:
		push_warning("Bus package %s not loaded, using the built-in bus:\n%s" % [dir, "\n".join(pkg.get_errors())])
		return
	if not apply_package(pkg):
		return
	package = pkg
	var body: Dictionary = pkg.get_body()
	body_size = body.size
	body_bottom = body.ground_clearance
	var material := PhysicsMaterial.new()
	material.friction = body.friction
	physics_material_override = material
	for s in pkg.get_switches():
		var code := OS.find_keycode_from_string(s.key) if not s.key.is_empty() else KEY_NONE
		if s.key.is_empty():
			pass
		elif code == KEY_NONE:
			push_warning("Bus package: switch %s: unknown key \"%s\"" % [s.name, s.key])
		elif code & KEY_MODIFIER_MASK:
			push_warning("Bus package: switch %s: key \"%s\": modifiers are not supported" % [s.name, s.key])
		elif RESERVED_KEYS.has(code) or _switch_keys.has(code):
			push_warning("Bus package: switch %s: key \"%s\" is already used" % [s.name, s.key])
		else:
			_switch_keys[code] = s.name
		if s.kind == "toggle":
			_toggles[s.name] = false
	scripts = VehicleScriptHost.new()
	if not scripts.load_package(pkg):
		_print_script_log()


func _run_scripts(delta: float) -> void:
	scripts.set_input("speed", get_speed())
	scripts.set_input("engine_rpm", get_engine_rpm())
	scripts.set_input("gear", get_gear())
	scripts.set_input("selector", selector)
	scripts.set_input("throttle", throttle)
	scripts.set_input("brake", brake)
	scripts.set_input("steering", steering)
	scripts.set_input("parking_brake", parking_brake)
	for door in _doors:
		scripts.set_input("door.%s.position" % door.name, door.position)
	scripts.tick(delta)
	_print_script_log()


func _print_script_log() -> void:
	for line in scripts.drain_log():
		print("Vehicle script ", line)


func _update_doors(delta: float) -> void:
	for door in _doors:
		var open := scripts != null and bool(scripts.get_output("door." + door.name))
		var time: float = door.open_time if open else door.close_time
		door.position = move_toward(door.position, 1.0 if open else 0.0, delta / time)
		if door.node:
			door.node.position.z = door.closed_z + door.width * DOOR_SLIDE * door.position


func _process(_delta: float) -> void:
	for i in get_wheel_count():
		var info: Dictionary = get_wheel_info(i)
		_wheel_pivots[i].position = info.position
		_wheel_pivots[i].rotation = Vector3(0.0, info.steer, 0.0)
		# Rolling forward (-z) is a negative rotation about +x.
		_wheel_spinners[i].rotation = Vector3(-info.spin, 0.0, 0.0)


func _unhandled_input(event: InputEvent) -> void:
	if external_control or not (event is InputEventKey and not event.echo):
		return
	if _switch_keys.has(event.physical_keycode):
		press_switch(_switch_keys[event.physical_keycode], event.pressed)
		return
	if not event.pressed:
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
	shape.size = body_size
	var collision := CollisionShape3D.new()
	collision.shape = shape
	collision.position.y = body_bottom + body_size.y * 0.5
	add_child(collision)

	var paint := _material(Color(0.93, 0.93, 0.9))
	var glass := _material(Color(0.08, 0.1, 0.12), 0.2)
	var skirt := _material(Color(0.25, 0.27, 0.3))
	var half_len := body_size.z * 0.5

	_box(body_size, Vector3(0, collision.position.y, 0), paint)
	# Glass and the destination display are one-sided quads facing outwards,
	# so the driver's camera inside the body can see through them.
	_box(Vector3(body_size.x + 0.02, 1.05, body_size.z - 1.2), Vector3(0, 2.25, 0.2), glass)
	_panel(Vector2(body_size.x - 0.3, 1.7), Vector3(0, 1.95, -half_len - 0.01), Vector3.FORWARD, glass)
	_panel(Vector2(body_size.x - 0.4, 0.8), Vector3(0, 2.4, half_len + 0.01), Vector3.BACK, glass)
	_box(Vector3(body_size.x, 0.35, 0.1), Vector3(0, 0.55, -half_len - 0.03), skirt)
	_box(Vector3(body_size.x, 0.35, 0.1), Vector3(0, 0.55, half_len + 0.03), skirt)
	var display := _material(Color(1.0, 0.6, 0.1))
	display.emission_enabled = true
	display.emission = Color(1.0, 0.55, 0.05)
	display.emission_energy_multiplier = 1.5
	_panel(Vector2(1.9, 0.28), Vector3(0, 2.92, -half_len - 0.02), Vector3.FORWARD, display)
	# Doors: from the package, else the built-in three on the right side.
	var doors: Array = package.get_doors() if package else [
		{ "name": "front", "side": "right", "z": -5.2, "width": 1.25, "height": 2.4, "open_time": 2.5, "close_time": 3.0 },
		{ "name": "middle", "side": "right", "z": -0.6, "width": 1.25, "height": 2.4, "open_time": 2.5, "close_time": 3.0 },
		{ "name": "rear", "side": "right", "z": 3.6, "width": 1.25, "height": 2.4, "open_time": 2.5, "close_time": 3.0 },
	]
	for d in doors:
		var side: float = 1.0 if d.side == "right" else -1.0
		var facing := Vector3.RIGHT * side
		var y: float = body_bottom + 0.05 + d.height * 0.5
		# Dark opening behind the leaf, visible when the door slides away.
		_panel(Vector2(d.width, d.height), Vector3(side * (body_size.x * 0.5 + 0.005), y, d.z), facing, skirt)
		var leaf := _panel(Vector2(d.width, d.height), Vector3(side * (body_size.x * 0.5 + 0.02), y, d.z), facing, glass)
		_doors.append({ "name": d.name, "open_time": d.open_time, "close_time": d.close_time, "width": d.width,
				"position": 0.0, "node": leaf, "closed_z": d.z })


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
