extends Node
## Fly mode ("Flugmodus"): a ghost camera that flies freely through the world to look at it.
## G toggles between the bus and the ghost (pad: Back). While flying the bus stays where it is,
## held by its brakes (its own simulation keeps running); the bus camera keeps its view (chase or
## driver) and takes over again when the ghost lands. The ground masks of the TileWorld follow
## the ghost (`TileWorld.focus`) with the same reach and
## budgets as for the bus — nothing else loads.
##
## Keys: WASD fly along the view, E/Space up, Q/Ctrl down, right mouse button = look around (held,
## or a click latches it on: core/mouse_look.gd),
## mouse wheel = speed, Shift fast, Alt slow, H to the bus, T next stop.
## Pad: left stick fly, right stick look, RT/LT up/down, LB slow, RB fast, Y bus, X next stop.
## The ghost passes through buildings but stays CLEARANCE above terrain, roads and bridges.
## L (bus lights) keeps working: the bus ignores keys while it is held, so fly mode passes it on.

## Entered or left fly mode.
signal toggled(active: bool)

const TOGGLE_KEY := KEY_G
const BUS_KEY := KEY_H
const STOP_KEY := KEY_T
const CLEARANCE := 1.5  # m above terrain, roads and decks
const MAX_HEIGHT := 2000.0  # m above the ground below: the camera sees 3 km, higher shows only the region's edge
const RAY_TOP := 10000.0  # m scene y where top-down ground rays start (above any terrain)
const BASE_SPEED := 15.0  # m/s
const MIN_SPEED := 1.0
const MAX_SPEED := 400.0
const WHEEL_STEP := 1.25  # speed factor per wheel notch
const FAST := 5.0  # Shift / RB
const SLOW := 0.2  # Alt / LB
const PAD_LOOK := 2.2  # rad/s at full stick
const PAD_DEADZONE := 0.15
const MAX_PITCH := deg_to_rad(89.0)
const RAY_TRIES := 8  # building bodies skipped per ground ray

@export var bus_path: NodePath
@export var rig_path: NodePath
## Optional: the TileWorld whose focus follows the ghost and whose stops T visits.
@export var world_path: NodePath
## Optional: the HUD that shows notices (stop names).
@export var hud_path: NodePath

var active := false
var speed := BASE_SPEED
## The ghost's camera (current while flying).
var camera: Camera3D

var _bus: Node3D
var _rig: Camera3D
var _world: Node
var _hud: Node
var _yaw := 0.0
var _pitch := 0.0
var _look := MouseLook.new()  # right mouse button
var _held_bus := false  # we took the bus's controls (it was not under external control already)
var _stop := -1  # index of the last stop T jumped to


func _ready() -> void:
	add_to_group("fly_mode")
	_bus = get_node_or_null(bus_path) as Node3D
	_rig = get_node_or_null(rig_path) as Camera3D
	_world = get_node_or_null(world_path) if not world_path.is_empty() else null
	_hud = get_node_or_null(hud_path) if not hud_path.is_empty() else null
	camera = Camera3D.new()
	camera.name = "FlyCamera"
	camera.fov = 70.0
	add_child(camera)
	if OS.get_environment("OMNIABUS_FLY") == "1" or Game.start_place.get("fly", false):
		if _world and _world.get("loading"):  # menu start: the bus is placed when the region is in
			_world.load_finished.connect(func(err: Error) -> void:
				if err == OK:
					_start_flying(), CONNECT_ONE_SHOT)
		else:
			_start_flying.call_deferred()


## Starts flying behind the bus (a start in fly mode).
func _start_flying() -> void:
	enter()
	to_bus()


func _notification(what: int) -> void:
	if what in [NOTIFICATION_PAUSED, NOTIFICATION_EXIT_TREE, NOTIFICATION_APPLICATION_FOCUS_OUT]:
		_look.release()  # the pause menu, the main menu and other windows (alt-tab) need the mouse


## Starts flying where the bus camera is, looking the same way.
func enter() -> void:
	if active:
		return
	active = true
	_follow_view_distance()
	var from := _rig.global_transform if _rig else camera.global_transform
	_set_view(from.origin, -from.basis.z)
	camera.current = true
	if _rig:
		if _rig.has_method("release_look"):
			_rig.release_look()  # the ghost looks with its own mouse look
		_rig.set_process_unhandled_input(false)  # C would switch its view unseen
	if _bus and not _bus.get("external_control"):
		if _bus.has_method("release_held_switches"):
			_bus.release_held_switches()
		_held_bus = true
		_bus.set("external_control", true)
		_bus.set("throttle", 0.0)
		_bus.set("brake", 1.0)
	if _world:
		_world.set("focus", camera)
	toggled.emit(true)


## Lands in the bus again: the bus camera and controls are as they were.
func leave() -> void:
	if not active:
		return
	active = false
	_look.release()
	if _rig:
		_rig.set_process_unhandled_input(true)
		_rig.current = true
		if _rig.has_method("snap"):
			_rig.snap()
	if _held_bus:
		_held_bus = false
		_bus.set("external_control", false)  # the driver's pedals take over from here
	if _world:
		_world.set("focus", null)
	toggled.emit(false)


func toggle() -> void:
	if active:
		leave()
	else:
		enter()


## Moves the ghost behind and above the bus, looking at it.
func to_bus() -> void:
	if not _bus:
		return
	var xf := _bus.global_transform
	var back := xf.basis.z
	back.y = 0.0
	back = back.normalized() if back.length() > 0.01 else Vector3.BACK
	_look_from(xf.origin + back * 25.0 + Vector3.UP * 10.0, xf.origin + Vector3.UP * 2.0)


## Jumps to the next stop of the loaded region (in the region's order) and names it.
func next_stop() -> void:
	var stops: Array = _world.get("tile").get("stops", []) if _world and _world.get("tile") is Dictionary else []
	if stops.is_empty():
		return
	_stop = (_stop + 1) % stops.size()
	var s: Dictionary = stops[_stop]
	var p := Vector3(s.position[0], s.position[1], s.position[2])
	var back := -camera.global_transform.basis.z
	back.y = 0.0
	back = -back.normalized() if back.length() > 0.01 else Vector3.BACK
	_look_from(p + back * 20.0 + Vector3.UP * 8.0, p + Vector3.UP * 2.0)
	if _hud and _hud.has_method("show_notice"):
		_hud.show_notice(str(s.get("name", "")))


## Height of the ghost above the ground below it (m), INF without ground (outside the region).
func height_above_ground() -> float:
	var p := camera.global_position
	var hit := _ground_ray(p, p + Vector3.DOWN * 5000.0)
	return p.y - hit.position.y if not hit.is_empty() else INF


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.physical_keycode == TOGGLE_KEY \
			or event is InputEventJoypadButton and event.pressed and event.button_index == JOY_BUTTON_BACK:
		toggle()
		get_viewport().set_input_as_handled()
		return
	if not active:
		return
	if event is InputEventKey and event.pressed and not event.echo:
		match event.physical_keycode:
			BUS_KEY:
				to_bus()
			STOP_KEY:
				next_stop()
			KEY_L:
				_toggle_bus_lights()
	elif event is InputEventJoypadButton and event.pressed:
		match event.button_index:
			JOY_BUTTON_Y:
				to_bus()
			JOY_BUTTON_X:
				next_stop()
	elif event is InputEventMouseButton:
		match event.button_index:
			MOUSE_BUTTON_RIGHT:
				_look.input(event)
			MOUSE_BUTTON_WHEEL_UP:
				if event.pressed:
					speed = minf(speed * WHEEL_STEP, MAX_SPEED)
			MOUSE_BUTTON_WHEEL_DOWN:
				if event.pressed:
					speed = maxf(speed / WHEEL_STEP, MIN_SPEED)
	elif event is InputEventMouseMotion:
		var turn := _look.input(event)
		if turn != Vector2.ZERO:
			look(turn.x, turn.y)


func _process(delta: float) -> void:
	if not active:
		return
	_follow_view_distance()  # the settings may change it while flying
	var pad := Vector2(_axis(JOY_AXIS_RIGHT_X), _axis(JOY_AXIS_RIGHT_Y))
	if pad != Vector2.ZERO:
		look(-pad.x * PAD_LOOK * delta, -pad.y * PAD_LOOK * delta)
	var forward := _key(KEY_W) - _key(KEY_S) - _axis(JOY_AXIS_LEFT_Y)
	var right := _key(KEY_D) - _key(KEY_A) + _axis(JOY_AXIS_LEFT_X)
	var up := maxf(_key(KEY_E), _key(KEY_SPACE)) - maxf(_key(KEY_Q), _key(KEY_CTRL)) \
		+ Input.get_joy_axis(0, JOY_AXIS_TRIGGER_RIGHT) - Input.get_joy_axis(0, JOY_AXIS_TRIGGER_LEFT)
	fly(Vector3(right, up, -forward), current_speed() * delta)


## The speed with Shift/Alt (pad RB/LB) applied, m/s.
func current_speed() -> float:
	var factor := 1.0
	if Input.is_physical_key_pressed(KEY_SHIFT) or Input.is_joy_button_pressed(0, JOY_BUTTON_RIGHT_SHOULDER):
		factor *= FAST
	if Input.is_physical_key_pressed(KEY_ALT) or Input.is_joy_button_pressed(0, JOY_BUTTON_LEFT_SHOULDER):
		factor *= SLOW
	return speed * factor


## Turns the view by `yaw` (left positive) and `pitch` (up positive), radians.
func look(yaw: float, pitch: float) -> void:
	_yaw = wrapf(_yaw + yaw, -PI, PI)
	_pitch = clampf(_pitch + pitch, -MAX_PITCH, MAX_PITCH)
	camera.global_basis = Basis.from_euler(Vector3(_pitch, _yaw, 0.0))


## Flies `distance` metres in `input` direction (x right, y world up, -z along the view; length is
## capped at 1), kept above the ground.
func fly(input: Vector3, distance: float) -> void:
	if input.length() > 1.0:
		input = input.normalized()
	if input == Vector3.ZERO or distance <= 0.0:
		return
	var b := camera.global_basis
	var right := b.x
	right.y = 0.0
	right = right.normalized() if right.length() > 0.01 else Vector3.RIGHT
	var step := (right * input.x + Vector3.UP * input.y + b.z * input.z) * distance
	camera.global_position = clamped_move(camera.global_position, camera.global_position + step)


## The point `to` (coming from `from`) moved so that the ghost stays CLEARANCE above terrain,
## roads and decks: it slides along a surface it would pass through, and is lifted if it is
## closer than CLEARANCE above one, and climbs no higher than MAX_HEIGHT above the ground (outside
## the region: above the scene origin); the cap never pulls it down (region edge, cliffs). A ghost that comes back in below the terrain there is lifted onto it.
func clamped_move(from: Vector3, to: Vector3) -> Vector3:
	var motion := to - from
	if motion.length() > 1e-6:
		var hit := _ground_ray(from, to + motion.normalized() * CLEARANCE)
		if not hit.is_empty():
			var n: Vector3 = hit.normal
			var d: float = (to - hit.position).dot(n)
			if d < CLEARANCE:
				to += n * (CLEARANCE - d)
	var below := _ground_ray(to + Vector3.UP * 0.01, to + Vector3.DOWN * CLEARANCE)
	if not below.is_empty():
		to.y = below.position.y + CLEARANCE
		return to
	var ground := _ground_ray(to, to + Vector3.DOWN * 2.0 * RAY_TOP)
	if not ground.is_empty():
		to.y = minf(to.y, maxf(from.y, ground.position.y + MAX_HEIGHT))
		return to
	# Nothing below: outside the region, or under its terrain (no ray hits it from below).
	var top := _ground_ray(Vector3(to.x, RAY_TOP, to.z), to)
	if not top.is_empty():
		to.y = top.position.y + CLEARANCE
	else:
		to.y = minf(to.y, maxf(from.y, MAX_HEIGHT))
	return to


func _follow_view_distance() -> void:
	if _rig:
		camera.far = _rig.far  # Game.apply_world sets the view distance on the bus camera


func _toggle_bus_lights() -> void:
	var lights := _bus.get_node_or_null("Lights") if _bus else null
	if _held_bus and lights and "mode" in lights:
		lights.mode = (lights.mode + 1) % 3


func _look_from(eye: Vector3, at: Vector3) -> void:
	# Lift the eye above whatever is there (a bridge, a hill); from high above, not from the old place.
	var top := _ground_ray(Vector3(eye.x, RAY_TOP, eye.z), Vector3(eye.x, -RAY_TOP, eye.z))
	if not top.is_empty():
		eye.y = maxf(eye.y, top.position.y + CLEARANCE)
	_set_view(eye, at - eye)


func _set_view(eye: Vector3, dir: Vector3) -> void:
	dir = dir.normalized() if dir.length() > 1e-6 else Vector3.FORWARD
	_yaw = atan2(-dir.x, -dir.z)
	_pitch = clampf(asin(clampf(dir.y, -1.0, 1.0)), -MAX_PITCH, MAX_PITCH)
	camera.global_position = eye
	look(0.0, 0.0)


## First hit from `from` to `to` on anything the ghost cannot pass: not buildings (BuildingCollision
## bodies), not the bus, not server-side bodies (small placed objects).
func _ground_ray(from: Vector3, to: Vector3) -> Dictionary:
	if not camera.is_inside_tree():
		return {}
	var space := camera.get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(from, to)
	var exclude: Array[RID] = []
	if _bus is CollisionObject3D:
		exclude.append((_bus as CollisionObject3D).get_rid())
	for i in RAY_TRIES:
		q.exclude = exclude
		var hit := space.intersect_ray(q)
		if hit.is_empty():
			return {}
		var c: Object = hit.get("collider")
		if c != null and not (c is Node and String((c as Node).name) == "BuildingCollision"):
			return hit
		exclude.append(hit.rid)
	return {}


static func _key(key: Key) -> float:
	return 1.0 if Input.is_physical_key_pressed(key) else 0.0


static func _axis(axis: JoyAxis) -> float:
	var v := Input.get_joy_axis(0, axis)
	return v if absf(v) > PAD_DEADZONE else 0.0
