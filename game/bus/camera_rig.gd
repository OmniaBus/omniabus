extends Camera3D
## Follows the bus. C switches between chase and driver's seat view.
## Mouse (core/mouse_look.gd): right button held (or clicked to latch) looks around — the chase
## camera orbits the bus, in the cab the driver turns the head. The wheel moves the chase camera
## closer or further; the middle button centres the view again (switching with C starts centred).
## Keys keep driving.

enum Mode { CHASE, DRIVER }

## Driver's eye (vehicle frame) for targets without a `driver_eye` property.
const DEFAULT_EYE := Vector3(-0.75, 1.95, -4.65)
## Chase orbit: elevation above the bus (rad) and distance factor (mouse wheel) limits.
const CHASE_MIN_ELEVATION := deg_to_rad(8.0)
## The chase camera stays this far in front of terrain, roads and walls between it and the bus (m).
const CHASE_CLEARANCE := 0.3
const CHASE_MAX_ELEVATION := deg_to_rad(80.0)
const ZOOM_STEP := 1.15
const MIN_ZOOM := 0.4
const MAX_ZOOM := 2.5
## Driver head turn limits (rad): over the shoulder, and up/down.
const HEAD_MAX_YAW := deg_to_rad(160.0)
const HEAD_MAX_PITCH := deg_to_rad(60.0)

@export var target_path: NodePath
@export var chase_distance := 20.0
@export var chase_height := 6.0

var mode := Mode.CHASE
## Mouse look offsets of the current view: yaw (left positive) and pitch (up positive), radians.
var look_yaw := 0.0
var look_pitch := 0.0
## Chase distance factor (mouse wheel).
var zoom := 1.0
var _target: Node3D
var _chase_pos := Vector3.ZERO
var _look := MouseLook.new()
## Share of the bus → camera segment the chase camera uses (< 1 = pulled in front of an obstacle).
var _reach := 1.0


func _ready() -> void:
	_target = get_node(target_path)
	if OS.get_environment("OMNIABUS_CAMERA") == "driver":
		mode = Mode.DRIVER
	_chase_pos = _desired_chase_position()
	global_position = _chase_pos


func _notification(what: int) -> void:
	if what in [NOTIFICATION_PAUSED, NOTIFICATION_EXIT_TREE, NOTIFICATION_APPLICATION_FOCUS_OUT]:
		_look.release()  # the pause menu, the main menu and other windows (alt-tab) need the mouse


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.physical_keycode == KEY_C:
		mode = Mode.DRIVER if mode == Mode.CHASE else Mode.CHASE
		recentre()
	elif event is InputEventMouseButton:
		match event.button_index:
			MOUSE_BUTTON_RIGHT:
				_look.input(event)
			MOUSE_BUTTON_MIDDLE:
				if event.pressed:
					recentre()
			MOUSE_BUTTON_WHEEL_UP:
				if event.pressed and mode == Mode.CHASE:
					zoom = maxf(zoom / ZOOM_STEP, MIN_ZOOM)
			MOUSE_BUTTON_WHEEL_DOWN:
				if event.pressed and mode == Mode.CHASE:
					zoom = minf(zoom * ZOOM_STEP, MAX_ZOOM)
	elif event is InputEventMouseMotion:
		var turn := _look.input(event)
		if turn != Vector2.ZERO:
			look(turn.x, turn.y)


## Whether the mouse currently turns the view.
func looking() -> bool:
	return _look.active


## Ends mouse look (fly mode takes over the mouse).
func release_look() -> void:
	_look.release()


## Turns the view by `yaw` (left positive) and `pitch` (up positive), radians, within the limits
## of the current view.
func look(yaw: float, pitch: float) -> void:
	if mode == Mode.CHASE:
		look_yaw = wrapf(look_yaw + yaw, -PI, PI)
		look_pitch += pitch  # clamped against the elevation in _process
	else:
		look_yaw = clampf(look_yaw + yaw, -HEAD_MAX_YAW, HEAD_MAX_YAW)
		look_pitch = clampf(look_pitch + pitch, -HEAD_MAX_PITCH, HEAD_MAX_PITCH)


## Back to the default view: behind the bus, or the driver looking ahead.
func recentre() -> void:
	look_yaw = 0.0
	look_pitch = 0.0
	zoom = 1.0


func _process(delta: float) -> void:
	var xf := _target.global_transform
	match mode:
		Mode.CHASE:
			fov = 70.0
			_chase_pos = _chase_pos.lerp(_desired_chase_position(), 1.0 - exp(-4.0 * delta))
			var focus := xf.origin + Vector3.UP * 2.0
			var orbit := xf.origin + _orbit(_chase_pos - xf.origin)
			global_position = _unblocked(focus, orbit, delta)
			# Pulled all the way in (an obstacle right behind the focus): look the way the orbit
			# looks, look_at() refuses a target at the camera's own position.
			look_at(focus if not global_position.is_equal_approx(focus) else global_position + (focus - orbit),
				Vector3.UP)
		Mode.DRIVER:
			fov = 75.0
			# Driver sits front left (right-hand traffic); the bus knows its eye point (model
			# node DriverEye). Looking ~25 m ahead and slightly down, at the road.
			var local_eye: Vector3 = _target.get("driver_eye") if _target.get("driver_eye") is Vector3 else DEFAULT_EYE
			var eye := xf * local_eye
			var ahead := xf * Vector3(local_eye.x, local_eye.y - 0.7, local_eye.z - 25.0)
			global_position = eye
			look_at(ahead, xf.basis.y)
			if look_yaw != 0.0 or look_pitch != 0.0:  # the head turns about the bus's up, then nods
				global_basis = (Basis(xf.basis.y.normalized(), look_yaw) * global_basis) \
					* Basis(Vector3.RIGHT, look_pitch)


## Jumps the chase camera to its resting place behind the bus (after a teleport).
func snap() -> void:
	_chase_pos = _desired_chase_position()
	_reach = 1.0


## The chase camera's offset from the bus with the mouse orbit and zoom applied to `rest` (the
## smoothed offset behind the bus): turned by look_yaw about the vertical, raised by -look_pitch
## (looking up lowers the camera), the distance scaled by zoom. Clamps look_pitch to the limits.
func _orbit(rest: Vector3) -> Vector3:
	var flat := Vector3(rest.x, 0.0, rest.z)
	var horizontal := flat.length()
	var dir := flat / horizontal if horizontal > 1e-4 else Vector3.BACK
	var rest_elevation := atan2(rest.y, horizontal)
	# The limits bound the mouse offset only: the resting place itself (also while it catches up
	# with a turning bus) is always reachable.
	var elevation := clampf(rest_elevation - look_pitch, minf(CHASE_MIN_ELEVATION, rest_elevation),
		maxf(CHASE_MAX_ELEVATION, rest_elevation))
	look_pitch = rest_elevation - elevation
	dir = dir.rotated(Vector3.UP, look_yaw)
	return (dir * cos(elevation) + Vector3.UP * sin(elevation)) * rest.length() * zoom


## `to`, or pulled in toward `from` in front of the first thing in between (terrain on a slope,
## a wall while orbiting): the camera never ends up inside the ground or behind a building. It
## moves in at once and back out smoothly, so a pole passing through the view does not pop it.
func _unblocked(from: Vector3, to: Vector3, delta: float) -> Vector3:
	var reach := 1.0
	var length := from.distance_to(to)
	if is_inside_tree() and get_world_3d() != null and length > 1e-4:
		var query := PhysicsRayQueryParameters3D.create(from, to)
		if _target is CollisionObject3D:
			query.exclude = [(_target as CollisionObject3D).get_rid()]
		var hit := get_world_3d().direct_space_state.intersect_ray(query)
		if not hit.is_empty():
			reach = maxf(0.0, from.distance_to(hit.position) - CHASE_CLEARANCE) / length
	_reach = reach if reach < _reach else lerpf(_reach, reach, 1.0 - exp(-4.0 * delta))
	return from.lerp(to, _reach)


func _desired_chase_position() -> Vector3:
	var xf := _target.global_transform
	var back := xf.basis.z
	back.y = 0.0
	back = back.normalized() if back.length() > 0.01 else Vector3.BACK
	return xf.origin + back * chase_distance + Vector3.UP * chase_height
