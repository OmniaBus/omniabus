extends Camera3D
## Follows the bus. C switches between chase and driver's seat view.

enum Mode { CHASE, DRIVER }

@export var target_path: NodePath
@export var chase_distance := 20.0
@export var chase_height := 6.0

var mode := Mode.CHASE
var _target: Node3D
var _chase_pos := Vector3.ZERO


func _ready() -> void:
	_target = get_node(target_path)
	if OS.get_environment("OMNIABUS_CAMERA") == "driver":
		mode = Mode.DRIVER
	_chase_pos = _desired_chase_position()
	global_position = _chase_pos


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.physical_keycode == KEY_C:
		mode = Mode.DRIVER if mode == Mode.CHASE else Mode.CHASE


func _process(delta: float) -> void:
	var xf := _target.global_transform
	match mode:
		Mode.CHASE:
			fov = 70.0
			_chase_pos = _chase_pos.lerp(_desired_chase_position(), 1.0 - exp(-4.0 * delta))
			global_position = _chase_pos
			look_at(xf.origin + Vector3.UP * 2.0, Vector3.UP)
		Mode.DRIVER:
			fov = 75.0
			# Driver sits front left (right-hand traffic), eye height ~2.3 m.
			var eye := xf * Vector3(-0.75, 2.3, -4.9)
			var ahead := xf * Vector3(-0.75, 1.6, -30.0)
			global_position = eye
			look_at(ahead, xf.basis.y)


## Jumps the chase camera to its resting place behind the bus (after a teleport).
func snap() -> void:
	_chase_pos = _desired_chase_position()


func _desired_chase_position() -> Vector3:
	var xf := _target.global_transform
	var back := xf.basis.z
	back.y = 0.0
	back = back.normalized() if back.length() > 0.01 else Vector3.BACK
	return xf.origin + back * chase_distance + Vector3.UP * chase_height
