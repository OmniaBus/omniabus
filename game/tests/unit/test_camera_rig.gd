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


func _rmb(cam: Camera3D, pressed: bool) -> void:
	var e := InputEventMouseButton.new()
	e.button_index = MOUSE_BUTTON_RIGHT
	e.pressed = pressed
	cam._unhandled_input(e)


func _move(cam: Camera3D, rel: Vector2) -> void:
	var e := InputEventMouseMotion.new()
	e.relative = rel
	cam._unhandled_input(e)


func test_mouse_orbits_the_chase_camera() -> void:
	var cam := _rig()
	_rmb(cam, true)
	assert_true(cam.looking(), "right button = look")
	cam.look(PI / 2.0, 0.0)  # a quarter turn left: the camera swings to the bus's right (+x)
	cam._process(0.0)
	assert_vec_near(cam.global_position, Vector3(20, 6, 0), 1e-3, "orbit keeps distance and height")
	var view := -cam.global_transform.basis.z
	assert_vec_near(view, (Vector3(0, 2, 0) - Vector3(20, 6, 0)).normalized(), 1e-4, "still looks at the bus")
	cam.look(-PI / 2.0, 0.3)  # back behind, looking up = camera lower
	cam._process(0.0)
	assert_true(cam.global_position.y < 6.0 - 1.0 and cam.global_position.z > 0.0, "looking up lowers the camera")
	cam.look(0.0, 10.0)
	cam._process(0.0)
	assert_true(cam.global_position.y > 0.0, "never below the bus")
	cam.look(0.0, -20.0)
	cam._process(0.0)
	assert_true(cam.global_position.y < 21.0, "never straight overhead")
	cam.look(0.0, 10.0)
	cam._process(0.0)
	assert_true(cam.global_position.y < 6.0, "the clamp does not store pitch beyond the limit")


func test_mouse_motion_turns_only_while_looking() -> void:
	var cam := _rig()
	_move(cam, Vector2(200, 0))
	assert_eq(cam.look_yaw, 0.0, "no look without the button")
	_rmb(cam, true)
	_move(cam, Vector2(200, 0))
	assert_near(cam.look_yaw, -200 * MouseLook.SENSITIVITY, 1e-6, "mouse right = yaw right")


func test_keys_keep_the_look_and_drive() -> void:
	var cam := _rig()
	_rmb(cam, true)
	for key in [KEY_W, KEY_A, KEY_D, KEY_S, KEY_SPACE]:
		var k := InputEventKey.new()
		k.physical_keycode = key
		k.pressed = true
		cam._unhandled_input(k)
		assert_false(cam.get_viewport().is_input_handled(), "the rig leaves %s to the bus" % OS.get_keycode_string(key))
	assert_true(cam.looking(), "keys do not end the look")
	_move(cam, Vector2(50, 0))
	assert_true(cam.look_yaw < 0.0, "still turning after the keys")


func test_driver_turns_the_head() -> void:
	var cam := _rig(Transform3D(Basis(Vector3.UP, PI), Vector3(10, 0, 10)))  # facing south (+z)
	cam.mode = RIG.Mode.DRIVER
	cam._process(0.016)
	var eye := cam.global_position
	cam.look(PI / 2.0, 0.0)  # head to the left of a south-facing driver = east (+x)
	cam._process(0.016)
	assert_vec_near(cam.global_position, eye, 1e-5, "the eye stays put")
	assert_true((-cam.global_transform.basis.z).x > 0.95, "looks left (east)")
	cam.look(10.0, 10.0)
	assert_near(cam.look_yaw, cam.HEAD_MAX_YAW, 1e-6, "head yaw limit")
	assert_near(cam.look_pitch, cam.HEAD_MAX_PITCH, 1e-6, "head pitch limit")


func test_c_and_middle_button_recentre_wheel_zooms() -> void:
	var cam := _rig()
	var wheel := InputEventMouseButton.new()
	wheel.button_index = MOUSE_BUTTON_WHEEL_DOWN
	wheel.pressed = true
	cam._unhandled_input(wheel)
	cam._process(0.0)
	assert_near(cam.global_position.length(), Vector3(0, 6, 20).length() * cam.ZOOM_STEP, 1e-3, "wheel down = further")
	cam.look(1.0, 0.1)
	var middle := InputEventMouseButton.new()
	middle.button_index = MOUSE_BUTTON_MIDDLE
	middle.pressed = true
	cam._unhandled_input(middle)
	cam._process(0.0)
	assert_vec_near(cam.global_position, Vector3(0, 6, 20), 1e-4, "middle button: behind the bus again")
	cam.look(1.0, 0.1)
	var c := InputEventKey.new()
	c.physical_keycode = KEY_C
	c.pressed = true
	cam._unhandled_input(c)
	assert_eq([cam.look_yaw, cam.look_pitch], [0.0, 0.0], "C: the new view starts centred")


func test_pause_and_release_end_the_look() -> void:
	var cam := _rig()
	_rmb(cam, true)
	_rmb(cam, false)  # a click: latched
	assert_true(cam.looking())
	cam._notification(Node.NOTIFICATION_PAUSED)
	assert_false(cam.looking(), "the pause menu frees the mouse")
	_rmb(cam, true)
	_rmb(cam, false)
	cam._notification(Node.NOTIFICATION_APPLICATION_FOCUS_OUT)
	assert_false(cam.looking(), "alt-tab frees the mouse")
	_rmb(cam, true)
	cam.release_look()
	assert_false(cam.looking(), "fly mode takes the mouse")


func test_chase_camera_stays_in_front_of_ground_and_walls() -> void:
	var cam := _rig()
	var wall := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(40, 40, 1)
	shape.shape = box
	wall.add_child(shape)
	wall.position = Vector3(0, 0, 10)  # between the bus and its chase camera (z = 20)
	cam.get_parent().add_child(wall)
	await tree.physics_frame
	await tree.physics_frame
	cam._process(0.0)
	assert_between(cam.global_position.z, 9.0, 9.5, "pulled in front of the wall")
	var view := -cam.global_transform.basis.z
	assert_vec_near(view, (Vector3(0, 2, 0) - cam.global_position).normalized(), 1e-4, "still looks at the bus")
	wall.queue_free()
	await tree.physics_frame
	await tree.physics_frame
	cam._process(0.1)
	assert_true(cam.global_position.z > 9.5 and cam.global_position.z < 19.0, "eases back out, no pop")
	cam.snap()
	cam.look(0.0, 10.0)  # look up as far as it goes: the camera stays above the bus's level
	cam._process(0.0)
	assert_true(cam.global_position.y > Vector3(0, 6, 20).length() * sin(cam.CHASE_MIN_ELEVATION) - 1e-3, "min elevation")


func test_the_ray_ignores_the_bus_itself() -> void:
	set_env("OMNIABUS_CAMERA", "")
	var root := Node3D.new()
	var bus := StaticBody3D.new()  # a bus body around the look target
	bus.name = "Bus"
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(2.5, 3.0, 4.0)
	shape.shape = box
	shape.position = Vector3(0, 2.0, 8.0)  # a body part the ray to the camera passes through
	bus.add_child(shape)
	root.add_child(bus)
	var cam: Camera3D = RIG.new()
	cam.target_path = NodePath("../Bus")
	root.add_child(cam)
	add_to_tree(root)
	await tree.physics_frame
	await tree.physics_frame
	cam._process(0.0)
	assert_vec_near(cam.global_position, Vector3(0, 6, 20), 1e-4, "not pulled onto the bus's own rear")


func test_chase_camera_pulled_onto_the_bus_still_looks_ahead() -> void:
	# Something right behind the focus (at the start of a drive: a pole, a wall, the ground of a
	# steep street) pulls the camera all the way in, onto the point it looks at: look_at() must
	# not be called with both at the same position ("Node origin and target are in the same
	# position, look_at() failed"); the camera keeps the direction it looked in from the orbit.
	var cam := _rig()
	var wall := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(40, 40, 0.2)
	shape.shape = box
	wall.add_child(shape)
	wall.position = Vector3(0, 0, 0.3)  # closer to the focus than the camera's clearance
	cam.get_parent().add_child(wall)
	await tree.physics_frame
	await tree.physics_frame
	cam._process(0.0)
	assert_vec_near(cam.global_position, Vector3(0, 2, 0), 1e-4, "pulled in onto the focus")
	assert_vec_near(-cam.global_transform.basis.z, (Vector3(0, 2, 0) - Vector3(0, 6, 20)).normalized(), 1e-4,
		"looks the way it did from behind the bus")
	wall.queue_free()
