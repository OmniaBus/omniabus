extends "res://tests/framework/test_case.gd"
## Bus package loading (BusPackage, BusVehicle.apply_package) and the sandboxed vehicle scripts
## (VehicleScriptHost) as the bus scene uses them. Format: docs/formats/bus-package-v0.md.

const DEFAULT_DIR := "res://vehicles/default"
const BUS_SCENE := preload("res://bus/bus.tscn")
const SCRATCH := "user://bus_package_test"
const OUTSIDE := "user://bus_package_outside.lua"


func after_each() -> void:
	_remove_tree(SCRATCH)
	if FileAccess.file_exists(OUTSIDE):
		DirAccess.remove_absolute(OUTSIDE)


func _remove_tree(dir: String) -> void:
	if not DirAccess.dir_exists_absolute(dir):
		return
	for d in DirAccess.get_directories_at(dir):
		_remove_tree(dir.path_join(d))
	for f in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(dir.path_join(f))
	DirAccess.remove_absolute(dir)


func _default() -> BusPackage:
	var pkg := BusPackage.new()
	assert_eq(pkg.load(DEFAULT_DIR), OK, "default package loads: %s" % "\n".join(pkg.get_errors()))
	return pkg


func test_default_package_manifest() -> void:
	var m: Dictionary = _default().get_manifest()
	assert_eq(m.id, "omniabus.default-bus")
	assert_eq(m.format_version, "0.1")
	assert_eq(m.type, "vehicle")
	assert_eq(m.kind, "bus")
	assert_eq(m.model, "", "no glTF model: placeholder box")


func test_default_package_body_matches_scene() -> void:
	# bus.tscn keeps the built-in values as fallback; the package must carry the same.
	var scene_bus := BUS_SCENE.instantiate() as BusVehicle  # not in the tree: no _ready
	var body: Dictionary = _default().get_body()
	assert_near(body.mass, scene_bus.mass, 1e-9, "mass")
	assert_vec_near(body.center_of_mass, scene_bus.center_of_mass, 1e-6, "centre of mass")
	assert_vec_near(body.size, Vector3(2.55, 2.75, 12.135), 1e-6, "body size = bus.gd BODY_SIZE")
	assert_near(body.ground_clearance, 0.35, 1e-9, "ground clearance = bus.gd BODY_BOTTOM")
	assert_near(body.friction, scene_bus.physics_material_override.friction, 1e-6, "body friction")
	scene_bus.free()


func test_apply_package_keeps_builtin_parameters() -> void:
	var builtin := BusVehicle.new()
	var loaded := BusVehicle.new()
	var before: Dictionary = builtin.get_sim_params()
	assert_true(loaded.apply_package(_default()), "applies")
	var after: Dictionary = loaded.get_sim_params()
	for key in before:
		assert_near(float(after[key]), float(before[key]), 1e-9, key)
	assert_near(loaded.mass, 13000.0, 1e-9, "mass")
	assert_eq(loaded.center_of_mass_mode, RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM)
	assert_vec_near(loaded.center_of_mass, Vector3(0, 1.1, 0.54), 1e-6, "centre of mass in the vehicle frame")
	builtin.free()
	loaded.free()


func test_door_positions_in_vehicle_frame() -> void:
	var doors: Array = _default().get_doors()
	assert_eq(doors.size(), 3)
	assert_near(doors[0].z, -5.2, 1e-9, "front door ahead of the middle (-z = forward)")
	assert_eq(doors[0].side, "right")
	assert_eq(_default().get_script_paths(), PackedStringArray([DEFAULT_DIR + "/scripts/doors.lua"]))


func _write(name: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(SCRATCH.path_join(name).get_base_dir())
	var f := FileAccess.open(SCRATCH.path_join(name), FileAccess.WRITE)
	f.store_string(text)
	f.close()


func test_broken_packages_report_errors() -> void:
	var pkg := BusPackage.new()
	assert_eq(pkg.load("user://does_not_exist"), ERR_FILE_NOT_FOUND)
	assert_true(pkg.get_errors()[0].contains("cannot open"), "missing package")
	assert_false(pkg.is_loaded())

	var manifest := FileAccess.get_file_as_string(DEFAULT_DIR.path_join("package.toml"))
	var vehicle := FileAccess.get_file_as_string(DEFAULT_DIR.path_join("vehicle.toml"))
	_write("package.toml", manifest)
	_write("vehicle.toml", vehicle.replace("mass = 13000.0", "mass = -1.0"))
	assert_eq(pkg.load(SCRATCH), ERR_PARSE_ERROR)
	assert_true(pkg.get_errors()[0].begins_with("vehicle.toml:13: body.mass: must be > 0"), pkg.get_errors()[0])

	_write("vehicle.toml", vehicle)
	assert_eq(pkg.load(SCRATCH), ERR_FILE_NOT_FOUND, "scripts/doors.lua is missing in the copy")
	assert_true(pkg.get_errors()[0].contains("scripts/doors.lua not found"), pkg.get_errors()[0])
	var bus := BusVehicle.new()
	expect_error("package not loaded")
	assert_false(bus.apply_package(pkg), "an unloaded package is refused")
	bus.free()


func test_script_host_limits_and_isolation() -> void:
	var host := VehicleScriptHost.new()
	host.declare_output("lamp.x", 0.0)
	assert_true(host.add_script("ok.lua", "function on_tick(dt) vehicle.set('lamp.x', vehicle.get('speed')) end"))
	assert_true(host.add_script("loop.lua", "function on_tick() while true do end end"), "loads, loops later")
	assert_false(host.add_script("io.lua", "io.open('/etc/passwd')"), "no io library")
	host.set_input("speed", 7.5)
	host.tick(0.01)
	assert_near(host.get_output("lamp.x"), 7.5, 1e-9, "working script runs")
	assert_false(host.is_script_enabled(1), "endless loop disabled")
	assert_true(host.get_script_error(1).contains("CPU budget"), host.get_script_error(1))
	assert_true(host.get_script_error(2).contains("attempt to index a nil value (global 'io')"), host.get_script_error(2))
	assert_true(host.is_script_enabled(0), "the others keep running")
	assert_true(host.drain_log().size() >= 2, "errors are logged")


func _bus_in_tree() -> BusVehicle:
	var bus := BUS_SCENE.instantiate() as BusVehicle
	bus.external_control = true
	add_to_tree(bus)
	return bus


func _frames(n: int) -> void:
	for i in n:
		await tree.physics_frame


func test_bus_scene_runs_the_door_script() -> void:
	var bus := _bus_in_tree()
	assert_true(bus.package != null, "bus.tscn loads the default package")
	assert_true(bus.scripts != null and bus.scripts.get_script_count() == 1, "with its script")
	assert_true(bus.scripts.is_script_enabled(0), bus.scripts.get_script_error(0))

	bus.press_switch("stop_request")
	await _frames(2)
	assert_eq(bus.lamp("stop_request"), 1.0, "stop request lamp")

	bus.press_switch("doors")
	await _frames(60)  # 0.5 s at 120 Hz
	assert_between(bus.door_position("front"), 0.1, 0.5, "doors open over open_time (2.5 s)")
	assert_eq(bus.lamp("door_open"), 1.0, "door telltale")
	var leaves: Array = bus._doors[0].leaves
	assert_eq(leaves.size(), 2, "both leaves of the model's front door are driven")
	assert_false(leaves[0][0].basis.is_equal_approx(leaves[0][1]), "and swing open")
	assert_eq(bus.lamp("stop_request"), 0.0, "opening the doors clears the stop request")

	bus.press_switch("doors")
	await _frames(15)
	assert_eq(bus.lamp("door_warning"), 1.0, "warning before closing")
	await _frames(120)  # warning 1 s, then closing starts
	var closing_from: float = bus.door_position("front")
	await _frames(30)
	assert_true(bus.door_position("front") < closing_from - 0.05, "doors closing")
	assert_eq(bus.lamp("door_warning"), 0.0, "warning off while closing")
	assert_true(bus.scripts.is_script_enabled(0), bus.scripts.get_script_error(0))


func test_bus_falls_back_to_builtin_without_package() -> void:
	set_env("OMNIABUS_BUS", "user://no_such_package")
	var bus := _bus_in_tree()
	assert_true(bus.package == null, "no package")
	assert_eq(bus.lamp("stop_request"), 0.0, "no scripts, no lamps")
	assert_near(bus.mass, 13000.0, 1e-9, "built-in mass from bus.tscn")
	var builtin := BusVehicle.new()
	assert_eq(bus.get_sim_params(), builtin.get_sim_params(), "built-in simulation parameters")
	builtin.free()


func test_package_without_lights_or_scripts() -> void:
	# Lights and scripts are optional: the HUD asks for lamps the package may not declare.
	var vehicle := FileAccess.get_file_as_string(DEFAULT_DIR.path_join("vehicle.toml"))
	vehicle = vehicle.substr(0, vehicle.find("# Lamps scripts may switch"))
	_write("package.toml", FileAccess.get_file_as_string(DEFAULT_DIR.path_join("package.toml")))
	_write("vehicle.toml", vehicle)
	set_env("OMNIABUS_BUS", SCRATCH)
	var bus := _bus_in_tree()
	assert_true(bus.package != null, "loads: lights, displays, switches and scripts are optional")
	assert_eq(bus.lamp("stop_request"), 0.0, "undeclared lamps read as off")
	assert_eq(bus.scripts.get_script_count(), 0)


## A scratch copy of the default package with `vehicle.toml` edited by `edit` and `script` as the
## only script.
func _scratch_package(edit: Callable, script: String) -> void:
	_write("package.toml", FileAccess.get_file_as_string(DEFAULT_DIR.path_join("package.toml")))
	_write("vehicle.toml", edit.call(FileAccess.get_file_as_string(DEFAULT_DIR.path_join("vehicle.toml"))))
	_write("scripts/doors.lua", script)


func test_symlink_out_of_the_package_is_refused() -> void:
	_scratch_package(func(t: String) -> String: return t, "")
	DirAccess.remove_absolute(SCRATCH.path_join("scripts/doors.lua"))
	var f := FileAccess.open(OUTSIDE, FileAccess.WRITE)
	f.store_string("secret = 1")
	f.close()
	assert_eq(DirAccess.open(SCRATCH).create_link(ProjectSettings.globalize_path(OUTSIDE),
			ProjectSettings.globalize_path(SCRATCH.path_join("scripts/doors.lua"))), OK, "symlink created")
	var pkg := BusPackage.new()
	assert_eq(pkg.load(SCRATCH), OK, "the definition itself is fine")
	var host := VehicleScriptHost.new()
	assert_false(host.load_package(pkg), "the script behind the symlink is not loaded")
	assert_eq(host.get_script_count(), 0)


func test_toggle_switch_keys_and_left_doors() -> void:
	_scratch_package(func(t: String) -> String:
		t = t.replace("side = \"right\"\nz = 3.6", "side = \"left\"\nz = 3.6")
		return t + "\n[[switches]]\nname = \"hazard\"\nkind = \"toggle\"\nkey = \"H\"\n" \
				+ "\n[[switches]]\nname = \"taken\"\nkind = \"push\"\nkey = \"1\"\n",
		"function on_event(name, value) vehicle.set('display.front', name .. '=' .. tostring(value)) end")
	set_env("OMNIABUS_BUS", SCRATCH)
	var bus := _bus_in_tree()
	assert_true(bus.package != null, "loads")
	bus.press_switch("hazard")
	assert_eq(bus.scripts.get_output("display.front"), "switch.hazard=true", "toggle on")
	bus.press_switch("hazard", false)
	assert_eq(bus.scripts.get_output("display.front"), "switch.hazard=true", "releasing a toggle sends nothing")
	bus.external_control = false
	var key := InputEventKey.new()
	key.physical_keycode = KEY_H
	key.pressed = true
	bus._unhandled_input(key)
	assert_eq(bus.scripts.get_output("display.front"), "switch.hazard=false", "key H toggles off")
	var one := InputEventKey.new()
	one.physical_keycode = KEY_1
	one.pressed = true
	bus.selector = 0
	bus._unhandled_input(one)
	assert_eq(bus.selector, 1, "a switch cannot take a fixed driving key")
	assert_eq(bus.scripts.get_output("display.front"), "switch.hazard=false", "and gets no event")
	assert_eq(bus.package.get_doors()[2].side, "left", "left door from the package")


func test_scripts_share_the_tick_budget_but_load_with_their_own() -> void:
	_scratch_package(func(t: String) -> String:
		return t.replace('files = ["scripts/doors.lua"]', 'files = ["scripts/doors.lua", "scripts/second.lua"]') \
				+ "\n[[switches]]\nname = \"mod\"\nkind = \"push\"\nkey = \"Shift+O\"\n",
		"local n = 0 function on_init() for i = 1, 30000 do n = n + i end end")
	_write("scripts/second.lua", "function on_tick() for i = 1, 15000 do end end")
	set_env("OMNIABUS_BUS", SCRATCH)
	var bus := _bus_in_tree()
	assert_eq(bus.scripts.get_script_count(), 2)
	assert_true(bus.scripts.is_script_enabled(0), "a big on_init loads: " + bus.scripts.get_script_error(0))
	await _frames(2)
	assert_false(bus.scripts.is_script_enabled(1), "two scripts share 20 000 instructions per tick (15 000 alone would fit)")
	assert_true(bus.scripts.get_script_error(1).contains("CPU budget"), bus.scripts.get_script_error(1))
	assert_false(bus._switch_keys.values().has("mod"), "keys with modifiers are not mapped")


func test_vehicle_cpu_budget_spares_healthy_scripts() -> void:
	var host := VehicleScriptHost.new()
	host.set_limits(512 * 1024, 10000000, 50.0, 0.05)  # 0.05 ms per second for the whole vehicle
	assert_true(host.add_script("heavy.lua", "function on_tick() local n = 0 for i = 1, 200000 do n = n + i end end"))
	assert_true(host.add_script("light.lua", "function on_tick() end"))
	host.tick(0.01)
	assert_false(host.is_script_enabled(0), "the heavy script is stopped")
	for i in 5:
		host.tick(0.01)
	assert_true(host.is_script_enabled(1), "the dead script's CPU history does not get the light one disabled: "
			+ host.get_script_error(1))


func test_semver_helpers_for_the_mod_index() -> void:
	assert_true(BusPackage.is_version("1.2.3"))
	assert_true(BusPackage.is_version("1.2.3-beta.1"))
	assert_false(BusPackage.is_version("1.2.3+build"), "the index refuses build metadata")
	assert_false(BusPackage.is_version("1.2"))
	assert_true(BusPackage.is_requirement(">=1.2, <2"))
	assert_true(BusPackage.is_requirement("*"))
	assert_false(BusPackage.is_requirement("soon"))
	assert_eq(BusPackage.compare_versions("1.10.0", "1.9.0"), 1)
	assert_eq(BusPackage.compare_versions("1.0.0-beta", "1.0.0"), -1)
	assert_eq(BusPackage.compare_versions("1.0.0", "1.0.0"), 0)
	assert_eq(BusPackage.compare_versions("junk", "0.0.1"), -1, "malformed sorts first")
	assert_true(BusPackage.is_format_supported("0.1"))
	assert_true(BusPackage.is_format_supported("0.2"))
	assert_true(BusPackage.is_format_supported("0.3"))
	assert_false(BusPackage.is_format_supported("0.4"))
	assert_false(BusPackage.is_format_supported("1.0"))
	assert_false(BusPackage.is_format_supported("0.x"))
