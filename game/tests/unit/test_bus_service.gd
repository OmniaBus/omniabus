extends "res://tests/framework/test_case.gd"
## The bus side of the passenger service (ADR 0020 §1): door interlock and its releases, door
## requests of the game, route inputs for the scripts, door_portal().

const DEFAULT_DIR := "res://vehicles/default"
const BUS_SCENE := preload("res://bus/bus.tscn")
const SCRATCH := "user://bus_service_test"


func after_each() -> void:
	_remove_tree(SCRATCH)


func _remove_tree(dir: String) -> void:
	if not DirAccess.dir_exists_absolute(dir):
		return
	for d in DirAccess.get_directories_at(dir):
		_remove_tree(dir.path_join(d))
	for f in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(dir.path_join(f))
	DirAccess.remove_absolute(dir)


func _write(name: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(SCRATCH.path_join(name).get_base_dir())
	var f := FileAccess.open(SCRATCH.path_join(name), FileAccess.WRITE)
	f.store_string(text)
	f.close()


## A package like the default one with `script` as its only script and quick doors (0.4 s: the
## tests run in real time); `old` = format 0.1.
func _package(script: String, old := false) -> String:
	var manifest := FileAccess.get_file_as_string(DEFAULT_DIR.path_join("package.toml"))
	var vehicle := FileAccess.get_file_as_string(DEFAULT_DIR.path_join("vehicle.toml"))
	vehicle = vehicle.replace("open_time = 2.5", "open_time = 0.4").replace("close_time = 3.0", "close_time = 0.4")
	if old:
		manifest = manifest.replace('format_version = "0.2"', 'format_version = "0.1"')
		vehicle = vehicle.replace('[[sounds]]\nname = "stop_chime"\nkind = "chime"\n', "")
		vehicle = vehicle.replace('[[sounds]]\nname = "door_warning"\nkind = "buzzer"\n', "")
	_write("package.toml", manifest)
	_write("vehicle.toml", vehicle)
	_write("scripts/doors.lua", script)
	return SCRATCH


func _default_script() -> String:
	return FileAccess.get_file_as_string(DEFAULT_DIR.path_join("scripts/doors.lua"))


## The bus on flat ground, in D, held by the service brake (idle creep) until _drive().
func _bus(dir := "") -> BusVehicle:
	if dir.is_empty():
		dir = _package(_default_script())
	set_env("OMNIABUS_BUS", dir)
	var root := Node3D.new()
	var ground := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	shape.shape = WorldBoundaryShape3D.new()
	ground.add_child(shape)
	root.add_child(ground)
	var bus := BUS_SCENE.instantiate() as BusVehicle
	bus.external_control = true
	root.add_child(bus)
	add_to_tree(root)
	assert_true(bus.package != null, "the package loads")
	bus.parking_brake = false
	bus.brake = 1.0
	return bus


func _seconds(s: float) -> void:
	for i in ceili(s * Engine.physics_ticks_per_second):
		await tree.physics_frame


## Full throttle for `s` seconds; returns how far the bus moved.
func _drive(bus: BusVehicle, s: float) -> float:
	var from := bus.global_position
	bus.brake = 0.0
	bus.throttle = 1.0
	await _seconds(s)
	bus.throttle = 0.0
	return Vector2(bus.global_position.x - from.x, bus.global_position.z - from.z).length()


func test_open_doors_hold_the_bus() -> void:
	var bus := _bus()
	await _seconds(0.5)
	assert_false(bus.door_hold, "doors closed: free")
	bus.request_doors(true)
	await _seconds(0.5)
	assert_near(bus.door_position("rear"), 1.0, 1e-6, "service.doors_open opens the default bus")
	assert_true(bus.door_hold, "held while a door is open")
	bus.brake = 0.0
	await tree.process_frame
	await tree.process_frame
	assert_true(bus.get_node("Lights")._tail_mat.emission_energy_multiplier > 2.0, "the hold lights the brake lights")
	assert_true(await _drive(bus, 1.5) < 0.1, "full throttle does not move it")
	bus.request_doors(false)
	await _seconds(1.2)
	assert_between(bus.door_position("front"), 0.01, 0.99, "closing after the 1 s warning")
	assert_true(bus.door_hold, "held until every door is fully closed")
	await _seconds(0.5)
	assert_eq(bus.door_position("front"), 0.0, "closed")
	assert_false(bus.door_hold, "released")
	assert_true(await _drive(bus, 1.5) > 0.3, "drives off")


func test_door_requests_are_idempotent() -> void:
	var bus := _bus()
	await _seconds(0.1)
	bus.request_doors(false)
	await _seconds(0.1)
	assert_eq(bus.lamp("door_warning"), 0.0, "closing closed doors does nothing")
	bus.request_doors(true)
	bus.request_doors(true)
	await _seconds(0.5)
	assert_near(bus.door_position("front"), 1.0, 1e-6, "a second open request does not close them")
	bus.request_doors(false)
	await _seconds(0.2)
	bus.request_doors(true)
	await _seconds(1.3)
	assert_near(bus.door_position("front"), 1.0, 1e-6, "opening again cancels the closing warning")
	assert_eq(bus.lamp("door_warning"), 0.0, "and its lamp")


func test_a_failing_door_script_never_holds_the_bus() -> void:
	var bus := _bus(_package("""
function on_event(name, value)
	if name == 'service.doors_open' then
		for _, d in ipairs({'front', 'middle', 'rear'}) do vehicle.set('door.' .. d, true) end
	elseif name == 'service.doors_close' then
		error('broken')
	end
end"""))
	var notices := []
	bus.driver_notice.connect(func(text: String) -> void: notices.append(text))
	await _seconds(0.1)
	bus.request_doors(true)
	await _seconds(0.5)
	assert_near(bus.door_position("front"), 1.0, 1e-6, "open")
	bus.request_doors(false)
	assert_false(bus.scripts.is_script_enabled(0), "the script failed with its outputs frozen on open")
	assert_true(bool(bus.scripts.get_output("door.front")))
	await _seconds(0.5)
	assert_eq(bus.door_position("front"), 0.0, "the game closed the doors")
	assert_false(bus.door_hold, "and released the hold")
	assert_eq(notices.size(), 1, "one notice for the driver: %s" % [notices])
	assert_true(await _drive(bus, 1.5) > 0.3, "drives off")


func test_a_script_failing_while_loading_leaves_the_bus_drivable() -> void:
	var bus := _bus(_package("vehicle.set('door.front', true)\nerror('broken')"))
	await _seconds(0.5)
	assert_eq(bus.door_position("front"), 0.0)
	assert_true(await _drive(bus, 1.5) > 0.3, "drives off")


func test_a_dead_door_script_is_reported_with_closed_doors() -> void:
	for script in ["function on_event() error('broken') end",  # never set a door
			"function on_init() vehicle.set('door.front', false) end\nfunction on_event() error('broken') end"]:
		var bus := _bus(_package(script))
		var notices := []
		bus.driver_notice.connect(func(text: String) -> void: notices.append(text))
		await _seconds(0.1)
		assert_eq(notices.size(), 0, "healthy: %s" % [notices])
		bus.press_switch("doors")
		await _seconds(0.1)
		assert_eq(notices.size(), 1, "the door key is dead, the driver is told once: %s" % [notices])


func test_one_of_several_scripts_failing_while_loading_is_reported() -> void:
	var dir := _package("error('broken')")
	var vehicle := FileAccess.get_file_as_string(dir.path_join("vehicle.toml"))
	_write("vehicle.toml", vehicle.replace('files = ["scripts/doors.lua"]', 'files = ["scripts/doors.lua", "scripts/b.lua"]'))
	_write("scripts/b.lua", "function on_tick() end")
	set_env("OMNIABUS_BUS", dir)
	var bus := BUS_SCENE.instantiate() as BusVehicle
	bus.external_control = true
	var notices := []
	bus.driver_notice.connect(func(text: String) -> void: notices.append(text))
	add_to_tree(bus)
	await _seconds(0.1)
	assert_eq(notices.size(), 1, "told once although the other script lives: %s" % [notices])
	assert_true(notices.size() == 1 and String(notices[0]).contains("doors.lua"), "names the script: %s" % [notices])


func test_a_door_failure_is_reported_once_and_later_failures_by_name() -> void:
	var dir := _package("function on_event(n) if n == 'switch.doors' then vehicle.set('door.front', true) error('broken') end end")
	var vehicle := FileAccess.get_file_as_string(dir.path_join("vehicle.toml"))
	_write("vehicle.toml", vehicle.replace('files = ["scripts/doors.lua"]', 'files = ["scripts/doors.lua", "scripts/b.lua"]'))
	_write("scripts/b.lua", "function on_event(n) if n == 'switch.stop_request' then error('broken') end end")
	var bus := _bus(dir)
	var notices := []
	bus.driver_notice.connect(func(text: String) -> void: notices.append(text))
	await _seconds(0.1)
	bus.press_switch("doors")
	await _seconds(0.1)
	bus.press_switch("stop_request")
	await _seconds(0.1)
	assert_eq(notices.size(), 2, str(notices))
	assert_true(notices.size() == 2 and String(notices[0]).contains("Türsteuerung") and String(notices[1]).contains("b.lua"), str(notices))


func test_another_failing_script_does_not_touch_the_doors() -> void:
	var dir := _package(_default_script())
	var vehicle := FileAccess.get_file_as_string(dir.path_join("vehicle.toml"))
	_write("vehicle.toml", vehicle.replace('files = ["scripts/doors.lua"]', 'files = ["scripts/doors.lua", "scripts/b.lua"]'))
	_write("scripts/b.lua", "function on_event() error('broken') end")
	var bus := _bus(dir)
	await _seconds(0.1)
	bus.request_doors(true)
	await _seconds(0.5)
	assert_false(bus.scripts.is_script_enabled(1), "the other script failed")
	assert_near(bus.door_position("front"), 1.0, 1e-6, "the door script still works the doors")


func test_a_package_without_a_handler_drives() -> void:
	var bus := _bus(_package("function on_event(name) end"))
	await _seconds(0.1)
	bus.request_doors(true)
	bus.request_stop()
	await _seconds(0.5)
	assert_eq(bus.door_position("front"), 0.0, "ignores the request")
	assert_false(bus.door_hold)
	assert_true(await _drive(bus, 1.5) > 0.3, "drives off")


func test_an_old_format_0_1_package_drives_after_its_own_door_key() -> void:
	var bus := _bus(_package("""
local open = false
function on_event(name, pressed)
	if name == 'switch.doors' and pressed then
		open = not open
		vehicle.set('door.front', open)
	end
end""", true))
	assert_eq(bus.package.get_manifest().format_version, "0.1")
	await _seconds(0.1)
	bus.request_doors(true)
	bus.press_switch("doors")
	await _seconds(0.5)
	assert_true(bus.door_hold, "held for every package")
	bus.press_switch("doors")
	await _seconds(0.5)
	assert_true(await _drive(bus, 1.5) > 0.3, "drives off")


## A script that only closes the doors once the bus rolls could never close them behind the hold.
func test_steady_full_throttle_overrides_the_hold() -> void:
	var bus := _bus(_package("""
function on_event(name) if name == 'switch.doors' then vehicle.set('door.front', true) end end
function on_tick() if vehicle.get('speed') > 1 then vehicle.set('door.front', false) end end"""))
	var notices := []
	bus.driver_notice.connect(func(text: String) -> void: notices.append(text))
	assert_near(bus.hold_override_time, 10.0, 1e-9, "a deliberate, long press")
	bus.hold_override_time = 2.0
	await _seconds(0.1)
	bus.press_switch("doors")
	await _seconds(0.5)
	assert_true(await _drive(bus, 1.5) < 0.1, "held at first")
	assert_eq(notices.size(), 1, "the driver is told why: %s" % [notices])
	await _seconds(0.05)
	assert_true(await _drive(bus, 1.0) < 0.1, "lifting the pedal restarts the clock")
	await _seconds(0.05)
	assert_true(await _drive(bus, 2.0 + 2.5) > 1.0, "released")
	assert_eq(notices.size(), 2, "and a notice when the override triggers: %s" % [notices])
	assert_true(String(notices.back()).contains("überbrückt"), str(notices.back()))
	await _seconds(0.5)
	assert_eq(bus.door_position("front"), 0.0, "the script closed the door")
	bus.brake = 1.0
	await _seconds(1.5)
	bus.press_switch("doors")
	await _seconds(0.5)
	assert_true(bus.door_hold, "the interlock works again after the doors were closed")


func test_route_inputs() -> void:
	var bus := _bus(_package("""
function on_tick()
	vehicle.set('display.front', tostring(vehicle.get('route.next_stop')) .. '|' ..
			tostring(vehicle.get('route.next_stop_index')) .. '|' .. tostring(vehicle.get('route.at_stop')))
end"""))
	await _seconds(0.1)
	assert_eq(bus.scripts.get_output("display.front"), "|-1.0|false", "no service")
	bus.set_next_stop("Biegung", 3)
	bus.set_at_stop(true)
	await _seconds(0.1)
	assert_eq(bus.scripts.get_output("display.front"), "Biegung|3.0|true")
	bus.set_next_stop("", -1)
	bus.set_at_stop(false)
	await _seconds(0.1)
	assert_eq(bus.scripts.get_output("display.front"), "|-1.0|false")


func test_next_stop_set_before_the_bus_is_ready() -> void:
	set_env("OMNIABUS_BUS", _package("function on_init() end\nfunction on_tick() vehicle.set('display.front', vehicle.get('route.next_stop')) end"))
	var bus := BUS_SCENE.instantiate() as BusVehicle
	bus.external_control = true
	bus.set_next_stop("Rudolfstraße", 0)
	add_to_tree(bus)
	await _seconds(0.1)
	assert_eq(bus.scripts.get_output("display.front"), "Rudolfstraße")


func test_default_bus_stop_request_lamp_and_chime() -> void:
	var bus := _bus()
	await _seconds(0.1)
	bus.request_stop()
	await _seconds(0.1)
	assert_eq(bus.lamp("stop_request"), 1.0, "HALT lamp")
	assert_true(bus.sounds != null and bus.sounds._sounds.stop_chime.on, "chime")
	bus.request_doors(true)
	await _seconds(0.1)
	assert_eq(bus.lamp("stop_request"), 0.0, "cleared when the doors open")
	assert_false(bus.sounds._sounds.stop_chime.on, "ready to ring again")


func test_door_portal() -> void:
	var bus := _bus()
	await _seconds(1.0)
	var p: Dictionary = bus.door_portal("front")
	var outside: Vector3 = bus.global_transform.affine_inverse() * p.outside
	var inside: Vector3 = bus.global_transform.affine_inverse() * p.inside
	assert_vec_near(outside * Vector3(1, 0, 1), Vector3(2.55 / 2.0 + 1.0, 0.0, -5.2), 0.02, "1 m outside")
	assert_near(p.outside.y, 0.0, 1e-3, "on the ground")
	assert_true(inside.x < 2.55 / 2.0 and inside.x > 0.0, "inside the body: %s" % inside)
	assert_between(inside.y, 0.3, 0.4, "on the low floor")
	assert_near(inside.z, -5.2, 1e-3)
	assert_false(p.open)
	bus.rotate_y(PI / 2.0)
	var turned: Dictionary = bus.door_portal("front")
	assert_vec_near(bus.global_transform.affine_inverse() * turned.outside, outside, 0.02, "world space")
	bus.request_doors(true)
	await _seconds(0.25)
	assert_false(bus.door_portal("front").open, "half open")
	await _seconds(0.3)
	assert_true(bus.door_portal("front").open, "open from 0.9")
	assert_true(bus.door_portal("nope").is_empty(), "unknown door")


func test_door_portal_stays_on_the_ground_while_kneeling() -> void:
	var dir := _package("function on_init() vehicle.set('kneel', true) end")
	var vehicle := FileAccess.get_file_as_string(dir.path_join("vehicle.toml"))
	_write("vehicle.toml", vehicle.replace("damping_ratio = 0.3",
			"damping_ratio = 0.3\n[suspension.kneeling]\nside = \"right\"\nlowering = 0.07\nlower_time = 0.5\nraise_time = 0.5"))
	var bus := _bus(dir)
	await _seconds(2.0)
	assert_near(bus.get_kneel_position(), 1.0, 1e-6, "lowered")
	assert_near(bus.door_portal("front").outside.y, 0.0, 0.005, "on the ground, not on the tilted bus frame")


func test_door_portal_on_the_left() -> void:
	var dir := _package("")
	var vehicle := FileAccess.get_file_as_string(dir.path_join("vehicle.toml"))
	_write("vehicle.toml", vehicle.replace("side = \"right\"\nz = 3.6", "side = \"left\"\nz = 3.6"))
	var bus := _bus(dir)
	assert_true((bus.global_transform.affine_inverse() * bus.door_portal("rear").outside).x < -2.0)


func test_package_check_sends_the_door_requests() -> void:
	var r := PackageCheck.run(_package("function on_event(n) if n == 'service.doors_close' then error('boom') end end"))
	assert_eq(r.code, PackageCheck.EXIT_INVALID, "a broken handler does not pass the check")
	assert_true("\n".join(r.errors).contains("boom"), "\n".join(r.errors))
	r = PackageCheck.run(_package("function on_event() if vehicle.get('route.next_stop') == nil then error('no next stop') end end"))
	assert_eq(r.code, PackageCheck.EXIT_OK, "\n".join(r.errors))
