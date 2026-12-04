extends "res://tests/framework/test_case.gd"
## CameraRig (bus/camera_rig.gd): chase and driver views relative to the bus.

const RIG := preload("res://bus/camera_rig.gd")


func _rig(target_xf := Transform3D.IDENTITY) -> Camera3D:
	set_env("OMNIABUS_CAMERA", "")
	var root := Node3D.new()
	var target := Node3D.new()
	target.name = "Bus"
	target.transform = target_xf
	root.add_child(target)
	var cam: Camera3D = RIG.new()
	cam.target_path = NodePath("../Bus")
	root.add_child(cam)
	add_to_tree(root)
	return cam


func test_chase_starts_behind_and_above() -> void:
	# The bus faces -z (north): behind it is +z.
	var cam := _rig()
	assert_vec_near(cam.global_position, Vector3(0, 6, 20), 1e-5, "start position")
	cam._process(0.016)
	assert_vec_near(cam.global_position, Vector3(0, 6, 20), 1e-5, "stays while the bus stands")
	assert_near(cam.fov, 70.0, 1e-6, "chase fov")
	var look := -cam.global_transform.basis.z
	assert_vec_near(look, (Vector3(0, 2, 0) - Vector3(0, 6, 20)).normalized(), 1e-4, "looks at the bus")


func test_chase_follows_smoothly_and_snap_jumps() -> void:
	var cam := _rig()
	var bus := cam.get_node("../Bus") as Node3D
	bus.transform = Transform3D(Basis(Vector3.UP, PI / 2.0), Vector3(100, 0, 0))  # facing west
	cam._process(0.1)
	var desired := Vector3(120, 6, 0)  # behind a west-facing bus = east
	var d0 := Vector3(0, 6, 20).distance_to(desired)
	var d1 := cam.global_position.distance_to(desired)
	assert_near(d1 / d0, exp(-0.4), 1e-4, "exponential smoothing (rate 4/s)")
	cam.snap()
	cam._process(0.0)
	assert_vec_near(cam.global_position, desired, 1e-4, "snap jumps behind the bus")


func test_chase_ignores_pitch_and_handles_vertical_bus() -> void:
	var cam := _rig(Transform3D(Basis(Vector3.RIGHT, 0.3), Vector3.ZERO))  # nose up 0.3 rad
	assert_vec_near(cam.global_position, Vector3(0, 6, 20), 1e-4, "horizontal distance kept")
	var bus := cam.get_node("../Bus") as Node3D
	bus.transform = Transform3D(Basis(Vector3.RIGHT, PI / 2.0), Vector3.ZERO)  # standing on its tail
	cam.snap()
	cam._process(0.0)
	assert_vec_near(cam.global_position, Vector3(0, 6, 20), 1e-4, "falls back to +z")


func test_driver_view_and_toggle() -> void:
	var cam := _rig(Transform3D(Basis(Vector3.UP, PI), Vector3(10, 0, 10)))  # facing south (+z)
	var c := InputEventKey.new()
	c.physical_keycode = KEY_C
	c.pressed = true
	cam._unhandled_input(c)
	cam._process(0.016)
	assert_eq(cam.mode, RIG.Mode.DRIVER)
	# Default eye (-0.75, 1.95, -4.65) in bus coordinates, rotated by 180°.
	assert_vec_near(cam.global_position, Vector3(10.75, 1.95, 14.65), 1e-4, "eye position")
	assert_true((-cam.global_transform.basis.z).z > 0.95, "looks ahead (south)")
	assert_near(cam.fov, 75.0, 1e-6, "driver fov")
	cam._unhandled_input(c)
	assert_eq(cam.mode, RIG.Mode.CHASE, "C toggles back")


func test_driver_eye_comes_from_the_bus() -> void:
	set_env("OMNIABUS_CAMERA", "driver")
	var root := Node3D.new()
	var target := preload("res://tests/unit/fixtures/eyed_target.gd").new()
	target.name = "Bus"
	target.driver_eye = Vector3(-0.8, 1.7, -5.2)
	root.add_child(target)
	var cam: Camera3D = RIG.new()
	cam.target_path = NodePath("../Bus")
	root.add_child(cam)
	add_to_tree(root)
	cam._process(0.016)
	assert_vec_near(cam.global_position, Vector3(-0.8, 1.7, -5.2), 1e-4, "eye from the bus's driver_eye")
	var look := -cam.global_transform.basis.z
	assert_true(look.y < 0.0 and look.z < -0.99, "looks ahead and slightly down")


func test_env_starts_in_driver_view() -> void:
	set_env("OMNIABUS_CAMERA", "driver")
	var root := Node3D.new()
	var target := Node3D.new()
	target.name = "Bus"
	root.add_child(target)
	var cam: Camera3D = RIG.new()
	cam.target_path = NodePath("../Bus")
	root.add_child(cam)
	add_to_tree(root)
	assert_eq(cam.mode, RIG.Mode.DRIVER)
