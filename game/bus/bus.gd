extends BusVehicle
## City bus: loads its bus package (docs/formats/bus-package-v0.md) and the exterior model,
## animates wheels, steering wheel and doors, runs the package's Lua scripts and maps keyboard
## input to the BusVehicle controls. Physics lives in C++ (src/bus_vehicle.cpp).

## Model nodes of the wheels, in BusVehicle wheel order (front left, front right, rear left, rear right).
const WHEEL_NODES: Array[String] = ["Wheel_FL", "Wheel_FR", "Wheel_RL", "Wheel_RR"]
## Steering wheel turns at full steering input (rad); about 1.75 turns lock to centre.
const STEERING_WHEEL_LOCK := 1.75 * TAU
## Built-in destination displays (packages that bind no display node): model node, which way it
## faces, whether it shows the destination text.
const DISPLAYS := [["Display_Front", Vector3.FORWARD, true], ["Display_Side", Vector3.RIGHT, true],
	["Display_Rear", Vector3.BACK, false]]
const DISPLAY_COLOR := Color(1.0, 0.93, 0.78)  # warm white LEDs
const DISPLAY_FONT_SIZE := 64

## Driver's eye in the vehicle frame when the model has no DriverEye node (seated driver of a
## low-floor city bus: cab floor ~0.6 m, eye ~1.3 m above it).
const DEFAULT_DRIVER_EYE := Vector3(-0.75, 1.95, -4.65)
## Lamps the scripts switch on bound model nodes; head, tail and brake lamps stay with bus_lights.gd.
const LAMP_COLORS := { "indicator_left": Color(1.0, 0.55, 0.1), "indicator_right": Color(1.0, 0.55, 0.1),
	"hazard": Color(1.0, 0.55, 0.1), "reverse": Color(1.0, 1.0, 0.95), "fog": Color(1.0, 0.3, 0.2),
	"interior": Color(1.0, 0.95, 0.85), "telltale": Color(1.0, 0.8, 0.3), "marker": Color(1.0, 0.6, 0.2),
	"high_beam": Color(1.0, 1.0, 0.95) }
# Built-in fallback when no package loads (the default package has the same values).
const BODY_SIZE := Vector3(2.55, 2.75, 12.135)  # width, height, length (m)
const BODY_BOTTOM := 0.35  # m above ground at nominal ride height
# Fixed game keys that package switches cannot take (driving, camera, fly mode, HUD, menu).
const RESERVED_KEYS: Array[Key] = [
	KEY_W, KEY_A, KEY_S, KEY_D, KEY_UP, KEY_DOWN, KEY_LEFT, KEY_RIGHT, KEY_1, KEY_2, KEY_3, KEY_F, KEY_R,
	KEY_SPACE, KEY_C, KEY_G, KEY_L, KEY_ESCAPE, KEY_F2, KEY_F3, KEY_F4, KEY_F6, KEY_F7, KEY_F8,
]
const GearSelector := preload("res://bus/gear_selector.gd")

## A D / N / R selection was refused: the wanted position (1, 0, -1) and a GearSelector.Refusal.
signal selector_refused(target: int, reason: int)
## The gearbox entered or left reverse: hook for the reversing beeper (sounds follow later).
signal reversing_changed(active: bool)


const STEER_SPEED := 0.9  # steering input units per second (full lock in ~1.1 s)
const STEER_RETURN_SPEED := 1.6
const PEDAL_SPEED := 2.5  # pedal travel per second

## Exterior model (glTF scene with the node names of game/assets/vehicles/bus-linz-ag/README.md).
@export var model_scene: PackedScene = preload("res://assets/vehicles/bus-linz-ag/model.glb")

## When true, controls are set by another script (tests, AI) instead of the keyboard.
var external_control := false
## The loaded bus package (VehicleCatalog: the chosen one, OMNIABUS_BUS overrides), null = the
## built-in bus.
var package: BusPackage
## The package's Lua scripts, null without package or scripts.
var scripts: VehicleScriptHost
var body_size := BODY_SIZE
var body_bottom := BODY_BOTTOM

## The instanced bus model (see game/assets/vehicles/bus-linz-ag/README.md for its node names).
var model: Node3D
## Driver's eye in the vehicle frame (model node DriverEye, else DEFAULT_DRIVER_EYE).
var driver_eye := DEFAULT_DRIVER_EYE
## Warning sounds of the package (bus/warning_sounds.gd), null without [[sounds]].
var sounds: Node

var _package_model: Node3D  # the package's own model (runtime glTF), null = model_scene
var _reversing := false

var _wheels: Array[Node3D] = []
var _steering_wheel: Node3D
var _steering_rest := Basis.IDENTITY
var _display_labels: Array[Label3D] = []
var _destination := ["", ""]
# Displays the scripts write (package displays bound to a node): name, panel, kind, label, text.
var _script_displays: Array[Dictionary] = []
# Lamps on model nodes: [output name, [mesh state, …], lit material, lit?, kind]. Kind "reverse" also lights in R. Mesh state (shared
# by all lamps on that mesh): {mesh, original: material before any lamp lit it, lit: {material: true}}
var _lamp_nodes: Array = []
# Doors: name, open_time, close_time, position (0..1), leaves [[node, rest basis, open angle], …]
var _doors: Array[Dictionary] = []
var _switch_keys := {}  # physical keycode -> switch name
var _toggles := {}  # toggle switch name -> current position


func _ready() -> void:
	_load_package()
	_build_body()
	_build_model()
	_build_doors()
	_build_script_displays()
	_build_lamp_nodes()
	if package and not package.get_sounds().is_empty():
		sounds = preload("res://bus/warning_sounds.gd").new()
		sounds.name = "WarningSounds"
		add_child(sounds)
		sounds.setup(self, package.get_sounds())
	# A route set before _ready (the world places the bus first) reaches the scripts now.
	var route: Array = _destination
	_destination = ["", ""]
	set_destination(route[0], route[1])
	var lights := preload("res://bus/bus_lights.gd").new()
	lights.name = "Lights"
	add_child(lights)
	selector = 1  # start in D
	parking_brake = true  # do not creep away before the driver is ready (Space releases)


func _physics_process(delta: float) -> void:
	if not external_control:
		_read_keyboard(delta)
	var in_reverse := get_gear() < 0
	if in_reverse != _reversing:
		_reversing = in_reverse
		reversing_changed.emit(in_reverse)
	if not scripts:
		_update_lamp_nodes()
	_update_doors(delta)
	if scripts:
		_run_scripts(delta)
		_apply_script_outputs()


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
	if external_control:
		return
	if event is InputEventJoypadButton and event.pressed:
		_joypad_button(event.button_index)  # d-pad up = D, left = N, down = R (driving is keyboard only so far)
		return
	if not (event is InputEventKey and not event.echo):
		return
	if _switch_keys.has(event.physical_keycode):
		press_switch(_switch_keys[event.physical_keycode], event.pressed)
		return
	if not event.pressed:
		return
	match event.physical_keycode:
		KEY_1, KEY_F:
			request_selector(GearSelector.DRIVE)
		KEY_2:
			request_selector(GearSelector.NEUTRAL)
		KEY_3, KEY_R:
			request_selector(GearSelector.REVERSE)
		KEY_SPACE:
			parking_brake = not parking_brake


func _joypad_button(button: JoyButton) -> void:
	match button:
		JOY_BUTTON_DPAD_UP:
			request_selector(GearSelector.DRIVE)
		JOY_BUTTON_DPAD_LEFT:
			request_selector(GearSelector.NEUTRAL)
		JOY_BUTTON_DPAD_DOWN:
			request_selector(GearSelector.REVERSE)


## Selects D (1), N (0) or R (-1) if GearSelector allows it now; otherwise leaves the selector
## alone and emits `selector_refused`. Returns whether the selection was accepted.
func request_selector(target: int) -> bool:
	var reason := GearSelector.check(target, selector, get_speed(), brake, parking_brake)
	if reason != GearSelector.Refusal.NONE:
		selector_refused.emit(target, reason)
		return false
	selector = target
	return true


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


## Releases the push switches whose keys are held right now (their key-up would not reach the
## bus once something else takes the controls, e.g. the fly mode).
func release_held_switches() -> void:
	for code: Key in _switch_keys:
		if not _toggles.has(_switch_keys[code]) and Input.is_physical_key_pressed(code):
			press_switch(_switch_keys[code], false)


## A passenger pressed a stop button (event "passenger.stop_request" for the scripts).
func request_stop() -> void:
	if scripts:
		scripts.send_event("passenger.stop_request", true)


## Door opening 0 (closed) .. 1 (open).
func door_position(name: String) -> float:
	for door in _doors:
		if door.name == name:
			return door.position
	return 0.0


func _load_package() -> void:
	var game := get_node_or_null("/root/Game")
	var dir := VehicleCatalog.resolve(game.settings.get("vehicle", "") if game else "")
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
	if not pkg.get_manifest().model.is_empty():
		var loaded := PackageModel.load_model(pkg)
		if loaded.has("scene"):
			_package_model = loaded.scene
		else:
			push_warning("Bus package %s: model not loaded, using the built-in model: %s" % [dir, loaded.error])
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
	scripts.set_input("kneel.position", get_kneel_position())
	scripts.tick(delta)
	_print_script_log()


## Applies what the scripts set: kneeling, display texts, lamps on model nodes, sounds.
func _apply_script_outputs() -> void:
	kneel = bool(scripts.get_output("kneel")) if can_kneel() else false
	for d in _script_displays:
		var text: Variant = scripts.get_output(d.output)
		if text is String and text != d.text:
			d.text = text
			_show_script_display(d)
	_update_lamp_nodes()
	if sounds:
		sounds.update(scripts)


func _print_script_log() -> void:
	for line in scripts.drain_log():
		print("Vehicle script ", line)


## Sets the route: the scripts get the inputs route.line / route.destination and the event
## route.changed. Packages without script displays show it on the built-in displays (front and
## side: "38  Jäger im Tal", rear: the line only); both empty turns them dark.
func set_destination(line: String, towards: String) -> void:
	var changed := _destination != [line, towards]
	_destination = [line, towards]
	if scripts:
		scripts.set_input("route.line", line)
		scripts.set_input("route.destination", towards)
		if changed:
			scripts.send_event("route.changed", line)
	if model == null or not _script_displays.is_empty():
		return  # not ready yet (_ready() shows it) or the scripts drive the displays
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
		_display_labels.append(_make_label(panel, d[1], text))


## A Label3D with `text` on the display panel, facing `facing` (vehicle frame), fitted into it.
func _make_label(panel: MeshInstance3D, facing: Vector3, text: String) -> Label3D:
	var label := Label3D.new()
	label.name = panel.name + "_Text"
	label.font_size = DISPLAY_FONT_SIZE
	label.modulate = DISPLAY_COLOR
	label.font = ThemeDB.fallback_font  # the font measured in _fit_label
	label.outline_size = 0
	label.shaded = false
	# Opaque prepass: depth-sorted with the scene instead of the transparent pass.
	label.alpha_cut = Label3D.ALPHA_CUT_OPAQUE_PREPASS
	label.double_sided = false
	label.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# Same range as its panel, so the text never outlives or vanishes before it.
	label.visibility_range_end = panel.visibility_range_end
	label.visibility_range_end_margin = panel.visibility_range_end_margin
	# Label3D shows its text towards +z: turn it to the panel's facing.
	label.basis = Basis(Vector3.UP, atan2(facing.x, facing.z))
	var box := panel.get_aabb()
	# In front of the panel's outermost point (the front panel curves back into the roof).
	label.position = box.get_center() + facing * (absf(box.size.dot(facing)) * 0.5 + 0.004)
	_fit_label(label, panel, facing, text)
	panel.add_child(label)
	return label


## Sets the text and fits it into the panel (75 % of its height, at most 94 % of its width).
static func _fit_label(label: Label3D, panel: MeshInstance3D, facing: Vector3, text: String) -> void:
	var box := panel.get_aabb()
	label.text = text
	var width := maxf(absf(box.size.dot(facing.cross(Vector3.UP))), 0.01)
	var text_px := label.font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, DISPLAY_FONT_SIZE)
	label.pixel_size = minf(box.size.y * 0.75 / DISPLAY_FONT_SIZE, width * 0.94 / maxf(text_px.x, 1.0))


## Package displays bound to a model node: their text comes from the output display.<name>.
func _build_script_displays() -> void:
	if package == null or model == null:
		return
	for d in package.get_displays():
		if d.node.is_empty():
			continue
		var panel := model.find_child(d.node) as MeshInstance3D
		if panel == null:
			push_warning("Bus package: display %s: model has no mesh node %s" % [d.name, d.node])
			continue
		var entry := { "name": d.name, "output": "display." + d.name, "panel": panel,
				"facing": display_facing(d.kind, panel), "label": null, "text": d.text }
		_script_displays.append(entry)
		_show_script_display(entry)


func _show_script_display(d: Dictionary) -> void:
	var empty: bool = d.text.strip_edges().is_empty()
	if d.label:
		d.label.visible = not empty
		if not empty:
			_fit_label(d.label, d.panel, d.facing, d.text)  # in place: scripts may change it every tick
	elif not empty:
		d.label = _make_label(d.panel, d.facing, d.text)


## Which way a display of `kind` faces: front for destination/route number, back for rear,
## interior and dashboard (seen from inside, looking forward), side displays to their side.
static func display_facing(kind: String, panel: MeshInstance3D) -> Vector3:
	match kind:
		"side":
			var centre := panel.position + panel.get_aabb().get_center()
			return Vector3.LEFT if centre.x < 0.0 else Vector3.RIGHT
		"rear", "interior", "dashboard":
			return Vector3.BACK
	return Vector3.FORWARD


## Lamps bound to model nodes glow while their output lamp.<name> is above 0.5.
func _build_lamp_nodes() -> void:
	if package == null or model == null:
		return
	var states := {}  # MeshInstance3D -> shared mesh state
	for l in package.get_lights():
		if l.nodes.is_empty() or not LAMP_COLORS.has(l.kind):
			continue
		var meshes := []
		for node_name in l.nodes:
			var mesh := model.find_child(node_name) as MeshInstance3D
			if mesh:
				if not states.has(mesh):
					states[mesh] = { "mesh": mesh, "original": null, "lit": {} }
				meshes.append(states[mesh])
			else:
				push_warning("Bus package: light %s: model has no mesh node %s" % [l.name, node_name])
		if meshes.is_empty():
			continue
		var mat := StandardMaterial3D.new()
		mat.albedo_color = LAMP_COLORS[l.kind]
		mat.emission_enabled = true
		mat.emission = LAMP_COLORS[l.kind]
		mat.emission_energy_multiplier = 3.0
		_lamp_nodes.append(["lamp." + l.name, meshes, mat, false, l.kind])


## Glows the lamp nodes of the package: by their script output lamp.<name> above 0.5; lamps of
## kind "reverse" also while the gearbox is in reverse (the game drives them, scripts may too).
func _update_lamp_nodes() -> void:
	for lamp_node in _lamp_nodes:
		var value: Variant = scripts.get_output(lamp_node[0]) if scripts else null
		var lit: bool = (value is float or value is int) and value > 0.5
		lit = lit or (lamp_node[4] == "reverse" and _reversing)
		if lit != lamp_node[3]:
			lamp_node[3] = lit
			for m in lamp_node[1]:
				_set_lamp_mesh(m, lamp_node[2], lit)


## Lights or unlights one lamp on a mesh several lamps may share: the mesh glows while any of
## them is lit and gets back the material it had before (bus_lights.gd may own it).
static func _set_lamp_mesh(state: Dictionary, mat: Material, lit: bool) -> void:
	if lit:
		if state.lit.is_empty():
			state.original = state.mesh.material_override
		state.lit[mat] = true
	else:
		state.lit.erase(mat)
	state.mesh.material_override = state.original if state.lit.is_empty() else state.lit.keys().back()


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
	var root: Node = _package_model if _package_model else (model_scene.instantiate() if model_scene else null)
	model = root as Node3D
	if model == null:
		push_error("bus model scene is missing or its root is not a Node3D")
		if root:
			root.free()
		model = Node3D.new()  # empty model: the bus still drives, just invisible
	model.name = "Model"
	add_child(model)
	_apply_render_settings(model, Vector2(-1.0, -1.0), true)
	var wheel_names := WHEEL_NODES.duplicate()
	var steering_name := "SteeringWheel"
	for b in package.get_node_bindings() if package else []:
		if b.key.begins_with("axles[") and b.key.contains("wheel_nodes["):
			# "axles[<a>].wheel_nodes[<side>]": BusVehicle order is axle by axle, left then right.
			var index := int(b.key.get_slice("[", 1)) * 2 + int(b.key.get_slice("[", 2))
			if index < wheel_names.size():
				wheel_names[index] = b.node
		elif b.key == "steering.wheel_node":
			steering_name = b.node
	for wheel_name in wheel_names:
		var wheel := model.find_child(wheel_name) as Node3D
		if wheel == null:
			push_error("bus model has no node %s" % wheel_name)
			wheel = Node3D.new()  # placeholder keeps the wheel indices intact
			model.add_child(wheel)
		_wheels.append(wheel)
	_steering_wheel = model.find_child(steering_name) as Node3D
	if _steering_wheel:
		_steering_rest = _steering_wheel.basis
	var eye := model.find_child("DriverEye") as Node3D
	if eye:
		driver_eye = to_local(eye.global_position) if is_inside_tree() else eye.position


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
