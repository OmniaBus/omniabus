extends "res://tests/framework/test_case.gd"
## Fly mode (world/fly_mode.gd): G toggles a ghost camera; the bus is held and restored, the
## TileWorld's ground masks follow the ghost, the ghost stays above the ground.

const FLY := preload("res://world/fly_mode.gd")
const RIG := preload("res://bus/camera_rig.gd")
const TILE_WORLD := preload("res://world/tile_world.gd")
const REGION_TEST := preload("res://tests/unit/test_world_region.gd")  # fixture copy helpers
const EAST := "18/141476/90765"
const SEAM_X := 50.914  # x of the shared edge of the mini-region in the west frame


func _h(x: float, z: float) -> float:
	return 0.05 * x - 0.02 * z  # mini fixture terrain, see tests/fixtures/make_mini_tile.py


func before_each() -> void:
	game().start_place = {}
	set_env("OMNIABUS_FLY", "")
	set_env("OMNIABUS_CAMERA", "")
	set_env("OMNIABUS_TILE", fixture_tile_dir())


func after_each() -> void:
	game().start_place = {}
	tree.paused = false  # a background load pauses the tree
	REGION_TEST.new()._remove_tree(ProjectSettings.globalize_path(REGION_TEST.COPY))


## Bus stand-in (the controls fly mode touches), bus camera, TileWorld and fly mode like linz.tscn.
func _scene(collision_reach := -1.0, background := false) -> Node:
	var root := Node3D.new()
	var bus := Node3D.new()
	bus.name = "Bus"
	var controls := GDScript.new()
	controls.source_code = "extends Node3D\nvar external_control := false\nvar throttle := 0.0\nvar brake := 0.0\n" \
		+ "var released := 0\nfunc release_held_switches() -> void:\n\treleased += 1\n"
	controls.reload()
	bus.set_script(controls)
	root.add_child(bus)
	var lights := Node.new()
	lights.name = "Lights"
	var mode := GDScript.new()
	mode.source_code = "extends Node\nvar mode := 2\n"
	mode.reload()
	lights.set_script(mode)
	bus.add_child(lights)
	var world: Node3D = TILE_WORLD.new()
	world.name = "TileWorld"
	world.bus_path = NodePath("../Bus")
	if collision_reach >= 0.0:
		world.collision_reach = collision_reach
	world.async_load = background
	root.add_child(world)
	var rig: Camera3D = RIG.new()
	rig.name = "Camera"
	rig.target_path = NodePath("../Bus")
	rig.far = 2500.0
	rig.current = true
	root.add_child(rig)
	var fly: Node = FLY.new()
	fly.name = "FlyMode"
	fly.bus_path = NodePath("../Bus")
	fly.rig_path = NodePath("../Camera")
	fly.world_path = NodePath("../TileWorld")
	root.add_child(fly)
	add_to_tree(root)
	return fly


func _key(code: Key) -> InputEventKey:
	var e := InputEventKey.new()
	e.physical_keycode = code
	e.pressed = true
	return e


func _press(node: Node, code: Key) -> void:
	node._unhandled_input(_key(code))


func test_g_toggles_between_bus_and_ghost() -> void:
	var fly := _scene()
	var bus := fly.get_node("../Bus") as Node3D
	var rig := fly.get_node("../Camera") as Camera3D
	var world := fly.get_node("../TileWorld")
	_press(rig, KEY_C)  # driver's view: must still be there after the flight
	rig._process(0.016)
	bus.throttle = 0.6
	var start := rig.global_transform
	_press(fly, KEY_G)
	assert_true(fly.active, "G starts flying")
	assert_true(fly.camera.current, "the ghost camera renders")
	assert_vec_near(fly.camera.global_position, start.origin, 1e-4, "starts where the bus camera was")
	assert_true((-fly.camera.global_basis.z).dot(-start.basis.z) > 0.999, "looking the same way")
	assert_true(bus.external_control, "the driver's keys no longer reach the bus")
	assert_eq(bus.throttle, 0.0, "throttle released")
	assert_eq(bus.brake, 1.0, "the bus is held")
	assert_eq(world.focus_node(), fly.camera, "ground masks follow the ghost")
	assert_eq(fly.camera.far, 2500.0, "same view distance as the bus camera")
	assert_eq(bus.released, 1, "push switches held at the toggle are released")
	rig.far = 4000.0  # view distance changed in the settings while flying
	fly._process(0.016)
	assert_eq(fly.camera.far, 4000.0, "follows the view distance setting")
	var lights: Node = bus.get_node("Lights")
	_press(fly, KEY_L)
	assert_eq(lights.mode, 0, "L still cycles the bus lights")
	assert_false(rig.is_processing_unhandled_input(), "C does not switch the hidden bus camera")

	fly.fly(Vector3(0, 0, -1), 30.0)
	_press(fly, KEY_G)
	assert_false(fly.active, "G lands in the bus again")
	assert_true(rig.current, "the bus camera renders again")
	assert_eq(rig.mode, RIG.Mode.DRIVER, "in the view it had")
	assert_false(bus.external_control, "the driver has the bus again")
	assert_eq(world.focus_node(), bus, "ground masks follow the bus again")
	assert_true(rig.is_processing_unhandled_input(), "C works again")


func test_a_bus_under_external_control_keeps_it() -> void:
	var fly := _scene()
	var bus := fly.get_node("../Bus") as Node3D
	bus.external_control = true  # autopilot
	bus.throttle = 0.4
	fly.enter()
	assert_eq(bus.throttle, 0.4, "the autopilot keeps driving")
	fly.leave()
	assert_true(bus.external_control, "and keeps the bus afterwards")


func test_pad_back_toggles() -> void:
	var fly := _scene()
	var e := InputEventJoypadButton.new()
	e.button_index = JOY_BUTTON_BACK
	e.pressed = true
	fly._unhandled_input(e)
	assert_true(fly.active)
	fly._unhandled_input(e)
	assert_false(fly.active)


func test_env_starts_in_fly_mode() -> void:
	set_env("OMNIABUS_FLY", "1")
	var fly := _scene()
	await tree.process_frame
	assert_true(fly.active, "OMNIABUS_FLY=1 starts flying")


func test_a_fly_start_waits_for_the_background_load() -> void:
	game().start_place = {"fly": true}  # "Welt ansehen" from the menu
	var fly := _scene(-1.0, true)
	var world := fly.get_node("../TileWorld")
	await tree.process_frame
	assert_false(fly.active, "not while the region is loading (the bus is not placed yet)")
	assert_eq(await world.load_finished, OK)
	await tree.process_frame
	assert_true(fly.active, "flying once the region is in")
	var bus := fly.get_node("../Bus") as Node3D
	var d: Vector3 = fly.camera.global_position - bus.global_position
	assert_between(Vector2(d.x, d.z).length(), 24.0, 26.0, "starts behind the placed bus")


func test_a_fly_start_stays_put_when_the_load_fails() -> void:
	expect_error("could not load the map")
	expect_error("manifest")
	game().start_place = {"fly": true}
	set_env("OMNIABUS_TILE", "/nonexistent/omniabus-region")
	var fly := _scene(-1.0, true)
	var world := fly.get_node("../TileWorld")
	var err: Error = await world.load_finished
	assert_true(err != OK, "the load failed")
	await tree.process_frame
	assert_false(fly.active, "no flight over a map that is not there (the loading screen shows the error)")


func test_look_and_speed() -> void:
	var fly := _scene()
	fly.enter()
	fly._set_view(Vector3(0, 20, 0), Vector3.FORWARD)
	fly.look(PI / 2.0, 0.0)
	assert_vec_near(-fly.camera.global_basis.z, Vector3.LEFT, 1e-4, "yaw left")
	fly.look(0.0, 10.0)
	assert_near(fly._pitch, deg_to_rad(89.0), 1e-5, "pitch stops short of straight up")
	var wheel := InputEventMouseButton.new()
	wheel.button_index = MOUSE_BUTTON_WHEEL_UP
	wheel.pressed = true
	fly._unhandled_input(wheel)
	assert_near(fly.speed, FLY.BASE_SPEED * FLY.WHEEL_STEP, 1e-4, "wheel up = faster")
	wheel.button_index = MOUSE_BUTTON_WHEEL_DOWN
	for i in 100:
		fly._unhandled_input(wheel)
	assert_near(fly.speed, FLY.MIN_SPEED, 1e-6, "never slower than MIN_SPEED")


func test_flies_along_the_view_and_up() -> void:
	var fly := _scene()
	await tree.physics_frame
	await tree.physics_frame
	fly.enter()
	fly._set_view(Vector3(-40, 30, 0), Vector3.FORWARD)
	fly.fly(Vector3(0, 0, -1), 10.0)
	assert_vec_near(fly.camera.global_position, Vector3(-40, 30, -10), 1e-3, "W: along the view")
	fly.fly(Vector3(1, 0, 0), 5.0)
	assert_vec_near(fly.camera.global_position, Vector3(-35, 30, -10), 1e-3, "D: to the right")
	fly.fly(Vector3(0, 1, 0), 4.0)
	assert_vec_near(fly.camera.global_position, Vector3(-35, 34, -10), 1e-3, "up: world up")


func test_stays_above_the_ground_but_passes_buildings() -> void:
	var fly := _scene()
	await tree.physics_frame
	await tree.physics_frame
	fly.enter()
	fly._set_view(Vector3(-40, 20, 10), Vector3(0, -1, -0.2))
	fly.fly(Vector3(0, 0, -1), 200.0)  # dive straight into the ground
	var p: Vector3 = fly.camera.global_position
	assert_between(p.y - _h(p.x, p.z), FLY.CLEARANCE - 0.05, FLY.CLEARANCE + 0.3, "stopped above the terrain")
	fly.fly(Vector3(0, -1, 0), 50.0)
	p = fly.camera.global_position
	assert_between(p.y - _h(p.x, p.z), FLY.CLEARANCE - 0.05, FLY.CLEARANCE + 0.3, "down cannot push it under")
	# Through the box building (x 20..30, z -4..4, 9 m high) at 4 m: ghosts pass walls.
	fly._set_view(Vector3(10, _h(10, 0) + 4.0, 0), Vector3.RIGHT)
	fly.fly(Vector3(0, 0, -1), 30.0)
	assert_near(fly.camera.global_position.x, 40.0, 0.01, "flew through the building")
	# The terrain rises 1.5 m from x 10 to 40 (_h): 4 m - 1.5 m.
	assert_near(fly.height_above_ground(), 2.5, 0.05, "height above ground, not above roofs")


func test_h_and_t_jump_to_the_bus_and_the_stops() -> void:
	var fly := _scene()
	await tree.physics_frame
	await tree.physics_frame
	var bus := fly.get_node("../Bus") as Node3D
	var world := fly.get_node("../TileWorld")
	_press(fly, KEY_T)
	assert_false(fly.active, "T does nothing while driving")
	fly.enter()
	fly._set_view(Vector3(500, 300, 500), Vector3.FORWARD)
	_press(fly, KEY_T)
	var stop: Array = world.tile.stops[0].position
	var at := Vector3(stop[0], stop[1], stop[2])
	assert_between(fly.camera.global_position.distance_to(at), 15.0, 30.0, "near the first stop")
	assert_true((-fly.camera.global_basis.z).dot((at - fly.camera.global_position).normalized()) > 0.98,
		"looking at it")
	_press(fly, KEY_T)
	stop = world.tile.stops[1].position
	assert_between(fly.camera.global_position.distance_to(Vector3(stop[0], stop[1], stop[2])), 15.0, 30.0,
		"T again: the next stop")
	_press(fly, KEY_T)
	assert_between(fly.camera.global_position.distance_to(at), 15.0, 30.0, "and round again")
	_press(fly, KEY_H)
	var d: Vector3 = fly.camera.global_position - bus.global_position
	assert_between(Vector2(d.x, d.z).length(), 24.0, 26.0, "H: behind the bus")
	assert_true(d.z > 0.0, "behind = +z for a bus facing -z")
	assert_true(fly.active, "still flying")


func test_back_from_outside_the_region_lands_on_the_terrain() -> void:
	var fly := _scene()
	await tree.physics_frame
	await tree.physics_frame
	fly.enter()
	fly._set_view(Vector3(300, -80, 0), Vector3.LEFT)  # outside the fixture (±64 m), below its terrain
	fly.fly(Vector3(0, 0, -1), 300.0)  # back in, horizontally
	var p: Vector3 = fly.camera.global_position
	assert_near(p.x, 0.0, 0.01, "flew in")
	assert_near(p.y - _h(p.x, p.z), FLY.CLEARANCE, 0.1, "lifted onto the terrain (road at x 0: +5 cm), not stuck under it")


func test_height_is_capped_above_the_ground() -> void:
	var fly := _scene()
	await tree.physics_frame
	await tree.physics_frame
	fly.enter()
	fly._set_view(Vector3(20, 100, 30), Vector3.FORWARD)  # the fixture terrain: _h
	fly.fly(Vector3(0, 1, 0), 5000.0)
	var p: Vector3 = fly.camera.global_position
	assert_near(p.y, _h(p.x, p.z) + FLY.MAX_HEIGHT, 0.05, "climbs at most MAX_HEIGHT above the ground")
	fly._set_view(Vector3(300, 100, 0), Vector3.FORWARD)  # outside the fixture: no ground
	fly.fly(Vector3(0, 1, 0), 5000.0)
	assert_near(fly.camera.global_position.y, FLY.MAX_HEIGHT, 0.01, "outside the region: above the origin")
	# Above the cap (here: in from outside, where the origin counts) it is never pulled down.
	fly._set_view(Vector3(300, 2500, 0), Vector3.LEFT)
	fly.fly(Vector3(0, 0, -1), 300.0)  # into the region at 2500 m
	assert_near(fly.camera.global_position.y, 2500.0, 0.01, "no drop at the region edge")
	fly.fly(Vector3(0, 1, 0), 100.0)
	assert_near(fly.camera.global_position.y, 2500.0, 0.01, "but no further climb either")
	fly.fly(Vector3(0, -1, 0), 100.0)
	assert_near(fly.camera.global_position.y, 2400.0, 0.01, "down works")


func test_masks_follow_the_ghost_collision_stays_with_the_bus() -> void:
	set_env("OMNIABUS_TILE", fixture_tile_dir("mini-region"))
	var fly := _scene(20.0)  # spawn at x -33: the east tile (x > 51) is out of reach
	var east := fly.get_node("../TileWorld/Tile_" + EAST.replace("/", "_"))
	assert_eq(east.get_node("RoadCollision").get_child_count(), 0, "the far tile waits")
	fly.enter()
	fly._set_view(Vector3(SEAM_X + 30.0, 300.0, 0.0), Vector3.DOWN)
	for i in 40:
		await tree.physics_frame
	assert_eq(east.get_node("RoadCollision").get_child_count(), 0, "road collision stays with the bus")
	assert_eq(fly.get_node("../TileWorld")._focus_xz(), Vector2(SEAM_X + 30.0, 0.0), "masks follow the ghost")
	fly.leave()
	var bus := fly.get_node("../Bus") as Node3D
	assert_eq(fly.get_node("../TileWorld")._focus_xz(), Vector2(bus.global_position.x, bus.global_position.z),
		"and the bus again")


func test_hud_shows_the_fly_status_and_keys() -> void:
	# The real bus and HUD (no TileWorld, like the test track): the HUD swaps to fly mode and back.
	var root := Node3D.new()
	var bus := (preload("res://bus/bus.tscn").instantiate()) as Node3D
	bus.name = "Bus"
	root.add_child(bus)
	var rig: Camera3D = RIG.new()
	rig.name = "Camera"
	rig.target_path = NodePath("../Bus")
	root.add_child(rig)
	var fly: Node = FLY.new()
	fly.name = "FlyMode"
	fly.bus_path = NodePath("../Bus")
	fly.rig_path = NodePath("../Camera")
	fly.hud_path = NodePath("../HUD")
	root.add_child(fly)
	var hud: CanvasLayer = preload("res://ui/hud.gd").new()
	hud.name = "HUD"
	hud.bus_path = NodePath("../Bus")
	root.add_child(hud)
	add_to_tree(root)
	await tree.process_frame
	assert_true(hud._panel.visible, "driving: the bus panel")
	assert_true(hud._help.text.contains("G Flugmodus"), "the drive help names the fly key")
	fly.enter()
	assert_true(bus.external_control, "the real bus is held")
	assert_false(hud._panel.visible, "flying: no bus panel")
	assert_true(hud._fly_status.visible, "flying: the fly status")
	assert_eq(hud._help.text, hud.FLY_HELP, "flying: the fly keys")
	hud._process(0.016)
	assert_true(hud._fly_status.text.begins_with("Flugmodus   15 m/s"), "status: %s" % hud._fly_status.text)
	fly.speed = FLY.MIN_SPEED
	hud._process(0.016)
	assert_true(hud._fly_status.text.begins_with("Flugmodus   1.0 m/s"), "slow speeds with a decimal: %s" % hud._fly_status.text)
	fly.leave()
	assert_false(bus.external_control, "the driver has the bus again")
	assert_true(hud._panel.visible, "back: the bus panel")
	assert_false(hud._fly_status.visible, "back: no fly status")
	assert_true(hud._help.text.contains("W/S Gas/Bremse"), "back: the drive help")


func test_mouse_look_survives_keys_and_ends_with_the_flight() -> void:
	var fly := _scene()
	var rig := fly.get_node("../Camera") as Camera3D
	var rmb := InputEventMouseButton.new()
	rmb.button_index = MOUSE_BUTTON_RIGHT
	rmb.pressed = true
	rig._unhandled_input(rmb)
	assert_true(rig.looking(), "looking around from the bus")
	_press(fly, KEY_G)
	assert_false(rig.looking(), "the bus camera lets go of the mouse when the ghost takes over")
	fly._unhandled_input(rmb)
	rmb.pressed = false
	fly._unhandled_input(rmb)  # a click: the look stays on
	for key in [KEY_W, KEY_E, KEY_SHIFT, KEY_H]:
		_press(fly, key)
	var motion := InputEventMouseMotion.new()
	motion.relative = Vector2(100, 0)
	var yaw: float = fly._yaw
	fly._unhandled_input(motion)
	assert_near(fly._yaw, wrapf(yaw - 100 * MouseLook.SENSITIVITY, -PI, PI), 1e-6, "keys did not end the look")
	fly._notification(Node.NOTIFICATION_PAUSED)
	fly._unhandled_input(motion)
	assert_near(fly._yaw, wrapf(yaw - 100 * MouseLook.SENSITIVITY, -PI, PI), 1e-6, "the pause menu ended it")
