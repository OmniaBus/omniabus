extends BusVehicle
## City bus: loads its bus package (docs/formats/bus-package-v0.md) and the exterior model,
## animates wheels, steering wheel and doors, runs the package's Lua scripts and maps keyboard
## input to the BusVehicle controls. Physics lives in C++ (src/bus_vehicle.cpp).

## Model nodes of the wheels, in BusVehicle wheel order (front left, front right, rear left, rear right).
const WHEEL_NODES: Array[String] = ["Wheel_FL", "Wheel_FR", "Wheel_RL", "Wheel_RR"]
## Steering wheel turns at full steering input (rad); about 1.75 turns lock to centre.
const STEERING_WHEEL_LOCK := 1.75 * TAU
## Destination displays: model node, which way it faces, whether it shows the destination text.
const DISPLAYS := [["Display_Front", Vector3.FORWARD, true], ["Display_Side", Vector3.RIGHT, true],
	["Display_Rear", Vector3.BACK, false]]
const DISPLAY_COLOR := Color(1.0, 0.93, 0.78)  # warm white LEDs
const DISPLAY_FONT_SIZE := 64

const DEFAULT_PACKAGE := "res://vehicles/default"
# Built-in fallback when no package loads (the default package has the same values).
const BODY_SIZE := Vector3(2.55, 2.75, 12.135)  # width, height, length (m)
const BODY_BOTTOM := 0.35  # m above ground at nominal ride height
# Fixed game keys that package switches cannot take (driving, camera, HUD, menu).
const RESERVED_KEYS: Array[Key] = [
	KEY_W, KEY_A, KEY_S, KEY_D, KEY_UP, KEY_DOWN, KEY_LEFT, KEY_RIGHT, KEY_1, KEY_2, KEY_3, KEY_SPACE,
	KEY_C, KEY_L, KEY_ESCAPE, KEY_F2, KEY_F3, KEY_F4, KEY_F6, KEY_F7, KEY_F8,
]

const STEER_SPEED := 0.9  # steering input units per second (full lock in ~1.1 s)
const STEER_RETURN_SPEED := 1.6
const PEDAL_SPEED := 2.5  # pedal travel per second

## Exterior model (glTF scene with the node names of game/assets/vehicles/bus-linz-ag/README.md).
@export var model_scene: PackedScene = preload("res://assets/vehicles/bus-linz-ag/model.glb")

## When true, controls are set by another script (tests, AI) instead of the keyboard.
var external_control := false
## The loaded bus package (OMNIABUS_BUS = package directory), null = built-in bus.
var package: BusPackage
## The package's Lua scripts, null without package or scripts.
var scripts: VehicleScriptHost
var body_size := BODY_SIZE
var body_bottom := BODY_BOTTOM

## The instanced bus model (see game/assets/vehicles/bus-linz-ag/README.md for its node names).
var model: Node3D

var _wheels: Array[Node3D] = []
var _steering_wheel: Node3D
var _steering_rest := Basis.IDENTITY
var _display_labels: Array[Label3D] = []
var _destination := ["", ""]
# Doors: name, open_time, close_time, position (0..1), leaves [[node, rest basis, open angle], …]
var _doors: Array[Dictionary] = []
var _switch_keys := {}  # physical keycode -> switch name
var _toggles := {}  # toggle switch name -> current position


func _ready() -> void:
	_load_package()
	_build_body()
	_build_model()
	_build_doors()
	set_destination(_destination[0], _destination[1])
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


func _process(_delta: float) -> void:
	for i in get_wheel_count():
		var info: Dictionary = get_wheel_info(i)
		_wheels[i].position = info.position
		# Euler order YXZ: spin about the axle (+x) first, then steer about +y.
		# Rolling forward (-z) is a negative rotation about +x.
		_wheels[i].rotation = Vector3(-info.spin, info.steer, 0.0)
	if _steering_wheel:
		# Steering left (positive) turns the wheel counter-clockwise as the driver sees it.
		_steering_wheel.basis = _steering_rest * Basis(Vector3.UP, steering * STEERING_WHEEL_LOCK)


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


## Shows the line and destination on the displays (front and side: "38  Jäger im Tal", rear: the
## line only); both empty turns them dark.
func set_destination(line: String, towards: String) -> void:
	_destination = [line, towards]
	if model == null:
		return  # not ready yet: _ready() shows it
	for label in _display_labels:
		# Out of the tree right away, so a new label can take the name in this frame.
		label.get_parent().remove_child(label)
		label.queue_free()
	_display_labels.clear()
	if line.is_empty() and towards.is_empty():
		return
	for d in DISPLAYS:
		var panel := model.find_child(d[0]) as MeshInstance3D
		var text := ("%s  %s" % [line, towards]).strip_edges() if d[2] else line
		if panel == null or text.is_empty():
			continue
		var box := panel.get_aabb()
		var facing: Vector3 = d[1]
		var label := Label3D.new()
		label.name = d[0] + "_Text"
		label.text = text
		label.font_size = DISPLAY_FONT_SIZE
		label.modulate = DISPLAY_COLOR
		label.font = ThemeDB.fallback_font  # the font measured below
		label.outline_size = 0
		label.shaded = false
		# Opaque prepass: depth-sorted with the scene instead of the transparent pass.
		label.alpha_cut = Label3D.ALPHA_CUT_OPAQUE_PREPASS
		label.double_sided = false
		label.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		# Same range as its panel, so the text never outlives or vanishes before it.
		label.visibility_range_end = panel.visibility_range_end
		label.visibility_range_end_margin = panel.visibility_range_end_margin
		# Fit the text into the panel (75 % of its height, at most 94 % of its width).
		var width := maxf(absf(box.size.dot(facing.cross(Vector3.UP))), 0.01)
		var text_px := label.font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, DISPLAY_FONT_SIZE)
		label.pixel_size = minf(box.size.y * 0.75 / DISPLAY_FONT_SIZE, width * 0.94 / maxf(text_px.x, 1.0))
		# Label3D shows its text towards +z: turn it to the panel's facing.
		label.basis = Basis(Vector3.UP, atan2(facing.x, facing.z))
		# In front of the panel's outermost point (the front panel curves back into the roof).
		label.position = box.get_center() + facing * (absf(box.size.dot(facing)) * 0.5 + 0.004)
		panel.add_child(label)
		_display_labels.append(label)


## Door leaves of the model: the package's door `nodes`, else the model's Door<n>_Front/_Rear
## (n = door number from the front). Each turns about its local +y by `open_angles` (package) or
## the node's extras `open_angle`.
func _build_doors() -> void:
	var defs: Array = package.get_doors() if package else []
	for n in defs.size():
		var d: Dictionary = defs[n]
		var names: PackedStringArray = d.nodes
		if names.is_empty():
			names = PackedStringArray(["Door%d_Front" % (n + 1), "Door%d_Rear" % (n + 1)])
		var leaves := []
		for k in names.size():
			var leaf := model.find_child(names[k]) as Node3D if model else null
			if leaf == null:
				continue
			var angle: Variant = d.open_angles[k] if k < d.open_angles.size() else _omniabus_tags(leaf).get("open_angle")
			if not (angle is float or angle is int):
				continue
			leaves.append([leaf, leaf.basis, float(angle)])
		_doors.append({ "name": d.name, "open_time": d.open_time, "close_time": d.close_time,
				"position": 0.0, "leaves": leaves })


func _update_doors(delta: float) -> void:
	for door in _doors:
		var open := scripts != null and bool(scripts.get_output("door." + door.name))
		var time: float = door.open_time if open else door.close_time
		door.position = move_toward(door.position, 1.0 if open else 0.0, delta / time)
		for leaf in door.leaves:
			leaf[0].basis = leaf[1] * Basis(Vector3.UP, leaf[2] * door.position)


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


## Instances the bus model (tools/models/make_bus.py, node names in
## game/assets/vehicles/bus-linz-ag/README.md) and applies the render settings stored in its nodes.
func _build_model() -> void:
	var root: Node = model_scene.instantiate() if model_scene else null
	model = root as Node3D
	if model == null:
		push_error("bus model scene is missing or its root is not a Node3D")
		if root:
			root.free()
		model = Node3D.new()  # empty model: the bus still drives, just invisible
	model.name = "Model"
	add_child(model)
	_apply_render_settings(model, Vector2(-1.0, -1.0), true)
	for wheel_name in WHEEL_NODES:
		var wheel := model.find_child(wheel_name) as Node3D
		if wheel == null:
			push_error("bus model has no node %s" % wheel_name)
			wheel = Node3D.new()  # placeholder keeps the wheel indices intact
			model.add_child(wheel)
		_wheels.append(wheel)
	_steering_wheel = model.find_child("SteeringWheel") as Node3D
	if _steering_wheel:
		_steering_rest = _steering_wheel.basis


## Applies `visibility_range` and `cast_shadow` from the model's node extras (both inherited
## by the meshes below a node) and `shadow_only` (that node only); turns on vertex colours.
static func _apply_render_settings(node: Node, inherited: Vector2, shadow: bool) -> void:
	var range_ := inherited
	var shadow_only := false
	var tags := _omniabus_tags(node)
	if tags.has("visibility_range"):
		var r: Variant = tags.visibility_range
		if _valid_range(r):
			range_ = Vector2(r[0], r[1])
		else:
			push_warning("bus model node %s: ignoring invalid visibility_range %s" % [node.name, r])
	if tags.get("cast_shadow") is bool:
		shadow = tags.cast_shadow
	if tags.get("shadow_only") is bool:
		shadow_only = tags.shadow_only
	if node is MeshInstance3D and (node as MeshInstance3D).mesh:
		_use_vertex_colours((node as MeshInstance3D).mesh)
	if node is GeometryInstance3D:
		var g := node as GeometryInstance3D
		if range_.x >= 0.0:
			g.visibility_range_begin = range_.x
			g.visibility_range_end = range_.y
			# A short hysteresis margin keeps LODs from flickering at the switch distance.
			g.visibility_range_begin_margin = 2.0 if range_.x > 0.0 else 0.0
			g.visibility_range_end_margin = 2.0 if range_.y > 0.0 else 0.0
		if shadow_only:
			g.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
		elif not shadow:
			g.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	for child in node.get_children():
		_apply_render_settings(child, range_, shadow)


## The node's `extras.omniabus` dictionary from the glTF (empty if missing or malformed).
static func _omniabus_tags(node: Node) -> Dictionary:
	var extras: Variant = node.get_meta("extras") if node.has_meta("extras") else null
	if extras is Dictionary and extras.get("omniabus") is Dictionary:
		return extras.omniabus
	return {}


## [begin, end] in metres: finite, begin >= 0, end 0 (= unlimited) or > begin.
static func _valid_range(r: Variant) -> bool:
	if not (r is Array and r.size() == 2 and (r[0] is float or r[0] is int) and (r[1] is float or r[1] is int)):
		return false
	var b := float(r[0])
	var e := float(r[1])
	return is_finite(b) and is_finite(e) and b >= 0.0 and (e == 0.0 or e > b)


## glTF vertex colours (COLOR_0) carry the paint colours, but Godot's importer does not turn
## them on: enable them for every surface that has them (materials are shared, so once).
static func _use_vertex_colours(mesh: Mesh) -> void:
	for i in mesh.get_surface_count():
		var mat := mesh.surface_get_material(i) as BaseMaterial3D
		if mat and mesh.surface_get_format(i) & Mesh.ARRAY_FORMAT_COLOR:
			mat.vertex_color_use_as_albedo = true
