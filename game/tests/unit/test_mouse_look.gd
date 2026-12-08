extends "res://tests/framework/test_case.gd"
## MouseLook (core/mouse_look.gd): right button held looks, a click latches the look on, keys never
## end it; a click or release() does.


func _button(pressed: bool, button := MOUSE_BUTTON_RIGHT) -> InputEventMouseButton:
	var e := InputEventMouseButton.new()
	e.button_index = button
	e.pressed = pressed
	return e


func _motion(rel: Vector2) -> InputEventMouseMotion:
	var e := InputEventMouseMotion.new()
	e.relative = rel
	return e


func _key(key: Key, pressed := true) -> InputEventKey:
	var e := InputEventKey.new()
	e.physical_keycode = key
	e.pressed = pressed
	return e


func test_motion_turns_only_while_looking() -> void:
	var look := MouseLook.new()
	assert_eq(look.input(_motion(Vector2(10, 0))), Vector2.ZERO, "no look without the button")
	look.input(_button(true), 1000)
	assert_true(look.active, "held = looking")
	var turn := look.input(_motion(Vector2(100, -40)))
	assert_near(turn.x, -100 * MouseLook.SENSITIVITY, 1e-6, "mouse right = yaw right (negative)")
	assert_near(turn.y, 40 * MouseLook.SENSITIVITY, 1e-6, "mouse up = pitch up (positive)")


func test_a_long_hold_ends_on_release() -> void:
	var look := MouseLook.new()
	look.input(_button(true), 1000)
	look.input(_button(false), 1000 + MouseLook.CLICK_MS + 200)
	assert_false(look.active, "released after a hold")


func test_a_click_latches_until_the_next_click() -> void:
	var look := MouseLook.new()
	look.input(_button(true), 1000)
	look.input(_button(false), 1100)
	assert_true(look.active, "a click keeps looking")
	look.input(_button(true), 5000)
	assert_false(look.active, "the next click ends it")
	look.input(_button(false), 5080)
	assert_false(look.active, "its release does not start it again")
	look.input(_button(true), 9000)
	assert_true(look.active, "and a new press starts again")


func test_keys_and_other_buttons_never_end_it() -> void:
	for latched in [false, true]:
		var look := MouseLook.new()
		look.input(_button(true), 1000)
		if latched:
			look.input(_button(false), 1050)
		for key in [KEY_W, KEY_A, KEY_SPACE, KEY_C, KEY_1, KEY_F4]:
			look.input(_key(key))
			look.input(_key(key, false))
		look.input(_button(true, MOUSE_BUTTON_LEFT), 1100)
		look.input(_button(true, MOUSE_BUTTON_WHEEL_UP), 1100)
		assert_true(look.active, "still looking after keys (latched %s)" % latched)
		assert_true(look.input(_motion(Vector2(5, 0))) != Vector2.ZERO, "and still turning (latched %s)" % latched)


func test_release_ends_a_latched_look() -> void:
	var look := MouseLook.new()
	look.input(_button(true), 1000)
	look.input(_button(false), 1050)
	look.release()
	assert_false(look.active)
	look.input(_button(true), 2000)
	assert_true(look.active, "the next press starts a fresh look (no stale latch)")
