extends "res://tests/framework/test_case.gd"
## The route line floats above what the bus drives on: roads and decks, not houses or what lies below.


class FakeWorld:
	extends Node3D
	var tile := {}


func after_each() -> void:
	game().settings.route_guidance = "line"


func _box(world: Node3D, center: Vector3, size: Vector3, name := "Road") -> void:
	var body := StaticBody3D.new()
	body.name = name
	var shape := CollisionShape3D.new()
	shape.shape = BoxShape3D.new()
	shape.shape.size = size
	body.add_child(shape)
	body.position = center
	world.add_child(body)


## A route to the north, 300 m, at the height 10 all along; the bus stands at its start.
func _world() -> FakeWorld:
	var world := FakeWorld.new()
	world.tile = {"routes": [{"points": [[0.0, 10.0, 0.0], [0.0, 10.0, -300.0]], "lane_offsets": [], "end": "end"}]}
	var bus := StaticBody3D.new()
	bus.name = "Bus"
	bus.position = Vector3(0.0, 10.0, -1.0)
	world.add_child(bus)
	return world


func _line(world: FakeWorld) -> RouteLine:
	var line := RouteLine.new()
	add_to_tree(world)
	line.setup(world, world.get_node("Bus"))
	world.add_child(line)
	for i in 30:
		await tree.physics_frame
	return line


## Height of the line `m` metres along the route, NAN where there is none.
func _y(line: RouteLine, m: float) -> float:
	var verts: PackedVector3Array = line.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	for v in verts:
		if absf(-v.z - m) < 1.6:
			return v.y
	return NAN


func test_one_metre_above_the_road() -> void:
	var world := _world()
	_box(world, Vector3(0, 9.5, -50.0), Vector3(20, 1, 100))  # road as high as the route
	_box(world, Vector3(0, 10.7, -150.0), Vector3(20, 1, 60))  # a crest the route's own height is below: top at 11.2
	_box(world, Vector3(0, 0.0, -230.0), Vector3(60, 1, 60))  # the valley far below a deck …
	_box(world, Vector3(0, 9.0, -230.0), Vector3(10, 1, 60))  # … and the deck, top at 9.5
	_box(world, Vector3(0, 14.5, -50.0), Vector3(20, 1, 20))  # another bridge above the road
	_box(world, Vector3(0, 11.0, -90.0), Vector3(5, 3, 5), "BuildingCollision")  # a house reaching over the lane
	var line := await _line(world)
	assert_near(_y(line, 30.0), 11.0, 0.02, "the road")
	assert_near(_y(line, 50.0), 11.0, 0.02, "below the other bridge")
	assert_near(_y(line, 90.0), 11.0, 0.02, "not on the house")
	assert_near(_y(line, 150.0), 12.2, 0.02, "over the crest")
	assert_near(_y(line, 230.0), 10.5, 0.02, "on the deck")
	assert_near(_y(line, 285.0), 11.0, 0.02, "no collision yet: above the route")


func test_a_deck_that_comes_after_the_ground() -> void:
	var world := _world()
	_box(world, Vector3(0, 3.5, -150.0), Vector3(60, 1, 320))  # the valley
	_box(world, Vector3(0, 7.9, -20.0), Vector3(60, 1, 30))  # the bank, less than RAY_DOWN below the deck
	var line := await _line(world)
	assert_near(_y(line, 150.0), 11.0, 0.02, "not down in the valley")
	_box(world, Vector3(0, 9.5, -150.0), Vector3(10, 1, 320))  # its collision is built
	line._wait = 0.0
	for i in 20:
		await tree.physics_frame
	assert_near(_y(line, 150.0), 11.0, 0.02)
	world.get_node("Bus").position.z = -12.0
	for i in 90:
		await tree.physics_frame
	assert_near(_y(line, 30.0), 11.0, 0.02, "what lay below was looked up again near the bus")


func test_with_a_service_until_the_run_is_over() -> void:
	var service := PassengerService.new()
	service.track.set_route({"points": [[0.0, 10.0, 0.0], [0.0, 10.0, -300.0]], "end": "end"})
	service.route_m = 40.0
	service.set_physics_process(false)
	var world := _world()
	var line := RouteLine.new()
	line.setup(world, world.get_node("Bus"))
	world.add_child(line)
	line._service = service
	line.track = service.track
	add_to_tree(world)
	await tree.physics_frame
	await tree.physics_frame
	assert_near(line.front, 40.0, 0.01, "the service knows where the bus is")
	assert_eq(line.mesh.get_surface_count(), 1)
	service.finished = true
	await tree.physics_frame
	await tree.physics_frame
	assert_eq(line.mesh.get_surface_count(), 0)
	line._service = null
	service.free()


func test_starts_ahead_of_the_bus() -> void:
	var line := await _line(_world())
	assert_near(line.front, 6.2, 0.3, "the front of a bus whose centre is 1 m along the route")
	assert_true(line.material_override.get_shader_parameter("start_m") >= line.front + RouteLine.START - 0.01)


func test_no_zigzag_where_the_lane_jumps_aside() -> void:
	var world := _world()
	world.tile.routes[0].points = [[0.0, 10.0, 0.0], [0.0, 10.0, -100.0], [0.0, 10.0, -101.0], [0.0, 10.0, -300.0]]
	world.tile.routes[0].lane_offsets = [0.0, 0.0, 3.0, 3.0]
	var line := await _line(world)
	var verts: PackedVector3Array = line.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	var most := 0.0
	for i in range(2, verts.size()):
		most = maxf(most, absf(verts[i].x - verts[i - 2].x))
	assert_true(most < 1.3, "%.2f m aside within %d m" % [most, RouteLine.STEP])


func test_setting() -> void:
	var line := await _line(_world())
	assert_true(line.visible, "the default")
	for level in ["arrow", "off"]:
		game().settings.route_guidance = level
		line._apply_setting()
		assert_false(line.visible, level)
