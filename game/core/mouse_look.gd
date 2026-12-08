class_name MouseLook
extends RefCounted
## Right-mouse-button look, shared by the bus cameras (bus/camera_rig.gd) and fly mode
## (world/fly_mode.gd). Holding the button looks around while it is held; a short click latches
## the look on (the mouse stays captured) until the next click. Key presses never end it: only a
## click, the pause menu, leaving the window (alt-tab) or the scene do (`release()`). A latch matters on laptops, where
## the touchpad drops a held button as soon as a key is typed ("disable while typing").

const SENSITIVITY := 0.0025  # rad per pixel
## A press released sooner than this (ms) is a click: the look stays on.
const CLICK_MS := 300

## Looking: mouse motion turns the view, the cursor is captured.
var active := false
var _latched := false
var _pressed_at := -1  # Time.get_ticks_msec() of the press that started a held look, -1 = none


## Feeds an input event. Returns the view turn it asks for (x = yaw, left positive; y = pitch, up
## positive; radians), zero for events that do not turn the view. `now_ms` = event time (tests).
func input(event: InputEvent, now_ms := -1) -> Vector2:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_RIGHT:
		var now := Time.get_ticks_msec() if now_ms < 0 else now_ms
		if event.pressed:
			if _latched:
				release()  # a click ends a latched look
			else:
				_pressed_at = now
				_set_active(true)
		elif _pressed_at >= 0:
			if now - _pressed_at < CLICK_MS:
				_latched = true
			else:
				_set_active(false)
			_pressed_at = -1
	elif event is InputEventMouseMotion and active:
		return -event.relative * SENSITIVITY
	return Vector2.ZERO


## Ends looking and frees the mouse (pause menu, leaving the view or the scene).
func release() -> void:
	_latched = false
	_pressed_at = -1
	_set_active(false)


func _set_active(on: bool) -> void:
	var was := active
	active = on
	if (on or was) and DisplayServer.get_name() != "headless":
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if on else Input.MOUSE_MODE_VISIBLE
