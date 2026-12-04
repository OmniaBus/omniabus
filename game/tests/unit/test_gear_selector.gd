extends "res://tests/framework/test_case.gd"
## D / N / R selector rules (bus/gear_selector.gd) and their use by the bus (keys, signals).

const GearSelector := preload("res://bus/gear_selector.gd")
const BUS_SCENE := preload("res://bus/bus.tscn")
const R := GearSelector.Refusal


func test_neutral_is_always_allowed() -> void:
	for speed in [-8.0, 0.0, 12.0]:
		assert_eq(GearSelector.check(0, 1, speed, 0.0, false), R.NONE, "N at %s m/s" % speed)
		assert_eq(GearSelector.check(0, -1, speed, 0.0, false), R.NONE, "N out of R at %s m/s" % speed)


func test_reverse_needs_standstill_and_brake() -> void:
	assert_eq(GearSelector.check(-1, 0, 0.0, 1.0, false), R.NONE, "R at standstill, pedal held")
	assert_eq(GearSelector.check(-1, 1, 0.0, 0.5, false), R.NONE, "D -> R at standstill, pedal held")
	assert_eq(GearSelector.check(-1, 0, 0.0, 0.0, true), R.NONE, "parking brake counts as held")
	assert_eq(GearSelector.check(-1, 0, 0.0, 0.0, false), R.NO_BRAKE, "refused without brake")
	assert_eq(GearSelector.check(-1, 0, 0.0, 0.2, false), R.NO_BRAKE, "a light touch is not held")
	assert_eq(GearSelector.check(-1, 1, 5.0, 1.0, false), R.MOVING, "refused while driving forward")
	assert_eq(GearSelector.check(-1, 0, -2.0, 1.0, false), R.MOVING, "refused while rolling backwards")
	assert_eq(GearSelector.check(-1, 0, 0.4, 1.0, false), R.NONE, "creeping below 0.5 m/s counts as standing")
	assert_eq(GearSelector.check(-1, 0, 0.6, 1.0, false), R.MOVING, "0.6 m/s does not")
	assert_eq(GearSelector.check(-1, -1, 5.0, 0.0, false), R.NONE, "re-selecting R is a no-op")


func test_drive_out_of_reverse_needs_standstill_and_brake() -> void:
	assert_eq(GearSelector.check(1, -1, 0.0, 1.0, false), R.NONE, "R -> D at standstill, pedal held")
	assert_eq(GearSelector.check(1, -1, 0.0, 0.0, false), R.NO_BRAKE, "R -> D without brake")
	assert_eq(GearSelector.check(1, -1, -3.0, 1.0, false), R.MOVING, "R -> D while reversing")


func test_drive_out_of_neutral() -> void:
	assert_eq(GearSelector.check(1, 0, 0.0, 0.0, false), R.NONE, "N -> D at standstill needs no brake")
	assert_eq(GearSelector.check(1, 0, 8.0, 0.0, false), R.NONE, "N -> D while rolling forward")
	assert_eq(GearSelector.check(1, 0, -2.0, 0.0, false), R.MOVING, "N -> D while rolling backwards")


func test_refusal_texts() -> void:
	assert_eq(GearSelector.refusal_text(-1, R.MOVING), "R nur im Stand")
	assert_eq(GearSelector.refusal_text(-1, R.NO_BRAKE), "R nur mit gehaltener Bremse")
	assert_eq(GearSelector.refusal_text(1, R.MOVING), "D nur im Stand")
	assert_eq(GearSelector.refusal_text(-1, R.NONE), "")


func _bus_in_tree() -> BusVehicle:
	var bus := BUS_SCENE.instantiate() as BusVehicle
	bus.external_control = true
	add_to_tree(bus)
	return bus


func _key(code: Key) -> InputEventKey:
	var e := InputEventKey.new()
	e.physical_keycode = code
	e.pressed = true
	return e


func test_bus_refuses_reverse_without_brake_and_signals() -> void:
	var bus := _bus_in_tree()
	bus.external_control = false  # keys count
	var refused := []
	bus.selector_refused.connect(func(target: int, reason: int) -> void: refused.append([target, reason]))
	bus.selector = 1
	bus.brake = 0.0
	bus.parking_brake = false
	bus._unhandled_input(_key(KEY_R))
	assert_eq(bus.selector, 1, "R refused without brake (stays in D)")
	assert_eq(refused, [[-1, R.NO_BRAKE]], "refusal signalled with the reason")
	bus.brake = 1.0
	bus._unhandled_input(_key(KEY_3))
	assert_eq(bus.selector, -1, "key 3 selects R with the brake held")
	bus._unhandled_input(_key(KEY_2))
	assert_eq(bus.selector, 0, "key 2 selects N")
	bus._unhandled_input(_key(KEY_F))
	assert_eq(bus.selector, 1, "key F selects D")
	assert_eq(refused.size(), 1, "accepted selections signal nothing")


func test_gamepad_dpad_selects() -> void:
	var bus := _bus_in_tree()
	bus.external_control = false
	bus.brake = 1.0
	var down := InputEventJoypadButton.new()
	down.button_index = JOY_BUTTON_DPAD_DOWN
	down.pressed = true
	bus._input(down)
	assert_eq(bus.selector, -1, "d-pad down = R")
	var up := InputEventJoypadButton.new()
	up.button_index = JOY_BUTTON_DPAD_UP
	up.pressed = true
	bus._input(up)
	assert_eq(bus.selector, 1, "d-pad up = D")


func test_reversing_changed_follows_the_gearbox() -> void:
	var bus := _bus_in_tree()
	var states := []
	bus.reversing_changed.connect(func(active: bool) -> void: states.append(active))
	bus.brake = 1.0
	bus.selector = -1
	for i in 5:
		await tree.physics_frame
	assert_eq(bus.get_gear(), -1, "gearbox in R")
	bus.selector = 0
	for i in 5:
		await tree.physics_frame
	assert_eq(states, [true, false], "signal on entering and leaving R")


func test_letter_n_stays_free_for_package_switches() -> void:
	# bus-linz-ag binds N (destination); the game must not reserve it.
	assert_false(preload("res://bus/bus.gd").RESERVED_KEYS.has(KEY_N), "N is not a reserved key")
	for k in [KEY_O, KEY_P, KEY_K, KEY_B]:
		assert_false(preload("res://bus/bus.gd").RESERVED_KEYS.has(k), "package key %s is free" % OS.get_keycode_string(k))
