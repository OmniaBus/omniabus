extends BusVehicle
## City bus: loads the exterior model, animates wheels and steering wheel, and maps keyboard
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

const BODY_SIZE := Vector3(2.55, 2.75, 12.135)  # width, height, length (m)
const BODY_BOTTOM := 0.35  # m above ground at nominal ride height

const STEER_SPEED := 0.9  # steering input units per second (full lock in ~1.1 s)
const STEER_RETURN_SPEED := 1.6
const PEDAL_SPEED := 2.5  # pedal travel per second

## Exterior model (glTF scene with the node names of game/assets/vehicles/bus-linz-ag/README.md).
@export var model_scene: PackedScene = preload("res://assets/vehicles/bus-linz-ag/model.glb")

## When true, controls are set by another script (tests, AI) instead of the keyboard.
var external_control := false

## The instanced bus model (see game/assets/vehicles/bus-linz-ag/README.md for its node names).
var model: Node3D

var _wheels: Array[Node3D] = []
var _steering_wheel: Node3D
var _steering_rest := Basis.IDENTITY
var _display_labels: Array[Label3D] = []
var _destination := ["", ""]


func _ready() -> void:
	_build_body()
	_build_model()
	set_destination(_destination[0], _destination[1])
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
		_wheels[i].position = info.position
		# Euler order YXZ: spin about the axle (+x) first, then steer about +y.
		# Rolling forward (-z) is a negative rotation about +x.
		_wheels[i].rotation = Vector3(-info.spin, info.steer, 0.0)
	if _steering_wheel:
		# Steering left (positive) turns the wheel counter-clockwise as the driver sees it.
		_steering_wheel.basis = _steering_rest * Basis(Vector3.UP, steering * STEERING_WHEEL_LOCK)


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
