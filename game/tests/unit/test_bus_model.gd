extends "res://tests/framework/test_case.gd"
## Bus model (assets/vehicles/bus-linz-ag/model.glb, tools/models/make_bus.py): node names from
## game/assets/vehicles/bus-linz-ag/README.md, wheels at the physics wheel positions, and its use in bus.gd.

const MODEL := preload("res://assets/vehicles/bus-linz-ag/model.glb")
const BUS_SCENE := preload("res://bus/bus.tscn")

const REQUIRED := ["Body_LOD0", "Body_LOD1", "Body_LOD2", "Wheel_FL", "Wheel_FR", "Wheel_RL", "Wheel_RR",
	"Door1_Front", "Door1_Rear", "Door2_Front", "Door2_Rear", "Door3_Front", "Door3_Rear",
	"Light_Head_L", "Light_Head_R", "Light_Tail_L", "Light_Tail_R",
	"Indicator_FL", "Indicator_FR", "Indicator_RL", "Indicator_RR",
	"Display_Front", "Display_Side", "Display_Rear", "ShadowProxy",
	"Mirror_L", "Mirror_R", "Wiper_L", "Wiper_R", "SteeringWheel"]
const WHEEL_NOMINAL_Y := 0.83 - 0.35  # suspension mount height - nominal length (bus_params.h)


func _model() -> Node3D:
	var m := MODEL.instantiate() as Node3D
	add_to_tree(m)
	return m


static func _omniabus(node: Node) -> Dictionary:
	var extras: Variant = node.get_meta("extras") if node.has_meta("extras") else null
	return extras.get("omniabus", {}) if extras is Dictionary else {}


func test_required_nodes_exist_once() -> void:
	var m := _model()
	for node_name in REQUIRED:
		var found := m.find_children(node_name, "", true, false)
		assert_eq(found.size(), 1, "exactly one node named " + node_name)
	var root := m.get_child(0)
	assert_eq(_omniabus(root).get("format", ""), "bus-model", "format tag on the model root")
	assert_eq(_omniabus(root).get("version", ""), "0.1", "format version")


func test_wheels_match_physics() -> void:
	var m := _model()
	var physics := BusVehicle.new()
	var names := ["Wheel_FL", "Wheel_FR", "Wheel_RL", "Wheel_RR"]
	for i in names.size():
		var info: Dictionary = physics.get_wheel_info(i)
		var wheel := m.find_child(names[i]) as Node3D
		var p: Vector3 = info.position
		assert_near(wheel.position.x, p.x, 1e-4, names[i] + " x")
		assert_near(wheel.position.z, p.z, 1e-4, names[i] + " z")
		assert_near(wheel.position.y, WHEEL_NOMINAL_Y, 1e-4, names[i] + " at nominal ride height")
		assert_near(float(_omniabus(wheel).radius), info.radius, 1e-4, names[i] + " radius tag")
		var lod0 := wheel.find_child(names[i] + "_LOD0") as MeshInstance3D
		var box := lod0.get_aabb()
		assert_near(box.size.y, 2.0 * info.radius, 0.01, names[i] + " tyre diameter")
		assert_near(box.get_center().y, 0.0, 0.005, names[i] + " mesh centred on the axle")
		# Outer tyre face stays inside the 2.55 m body width.
		assert_between(absf(p.x) + box.size.x * 0.5, 1.1, 1.275, names[i] + " outer face")
	physics.free()


func test_steering_wheel_faces_the_driver() -> void:
	var m := _model()
	var sw := m.find_child("SteeringWheel") as Node3D
	var axis := sw.basis.y.normalized()
	# The driver sits behind the wheel (+z, the bus faces -z): the column axis points up and back.
	assert_true(axis.z > 0.3, "steering column axis points back to the driver")
	assert_between(rad_to_deg(axis.angle_to(Vector3.UP)), 20.0, 50.0, "wheel tilted like a bus wheel")
	assert_true(sw.position.z < -5.0 and sw.position.x < 0.0, "wheel in front of the driver's seat, left")


func test_only_passenger_windows_glow() -> void:
	# The "Window" material glows at night (lit interior): in no LOD may it cover the cab
	# (z < -4.25) or the painted-on doors of LOD 2 — else the glow pops at LOD switches.
	var m := _model()
	var doors := [Vector2(-5.75, -4.55), Vector2(-1.25, 0.05), Vector2(3.30, 4.60)]
	for lod in 3:
		var body := m.find_child("Body_LOD%d" % lod) as MeshInstance3D
		var found := false
		for i in body.mesh.get_surface_count():
			if body.mesh.surface_get_material(i).resource_name != "Window":
				continue
			found = true
			var arrays := body.mesh.surface_get_arrays(i)
			var v: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
			var bad := 0
			for t in range(0, idx.size(), 3):
				var c := (v[idx[t]] + v[idx[t + 1]] + v[idx[t + 2]]) / 3.0
				if c.z < -4.25:
					bad += 1
				elif c.x > 1.2 and c.y < 2.42 and doors.any(func(d): return c.z > d.x and c.z < d.y):
					bad += 1
			assert_eq(bad, 0, "LOD %d: no glowing window triangles in the cab or doors" % lod)
		assert_true(found, "LOD %d has passenger windows" % lod)


func test_door_leaves_hinge_at_the_opening_edges() -> void:
	var m := _model()
	for door in [1, 2, 3]:
		var front := m.find_child("Door%d_Front" % door) as MeshInstance3D
		var rear := m.find_child("Door%d_Rear" % door) as MeshInstance3D
		assert_true(front.position.z < rear.position.z, "door %d: front hinge ahead of rear hinge" % door)
		assert_true(front.position.x > 1.2, "door %d on the right side" % door)
		var leaves_width := front.get_aabb().size.z + rear.get_aabb().size.z
		assert_near(leaves_width, rear.position.z - front.position.z, 0.01, "door %d: leaves fill the opening" % door)
		assert_true(float(_omniabus(front).open_angle) < 0.0 and float(_omniabus(rear).open_angle) > 0.0,
			"door %d: leaves swing inwards" % door)


func test_open_door_leaves_stay_inside_the_body() -> void:
	var m := _model()
	for door in [1, 2, 3]:
		for side in ["Front", "Rear"]:
			var leaf := m.find_child("Door%d_%s" % [door, side]) as MeshInstance3D
			var open := Transform3D(leaf.basis * Basis(Vector3.UP, float(_omniabus(leaf).open_angle)), leaf.position)
			var box := open * leaf.get_aabb()
			assert_true(box.end.x <= 1.2751, "door %d %s: open leaf inside the body side" % [door, side])
			assert_true(box.position.x > 0.3, "door %d %s: open leaf clear of the aisle" % [door, side])


## Nearest hit of a ray on a mesh (either face side), or null.
static func _ray(mesh: Mesh, from: Vector3, dir: Vector3) -> Variant:
	var best: Variant = null
	for i in mesh.get_surface_count():
		var arrays := mesh.surface_get_arrays(i)
		var v: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
		for t in range(0, idx.size(), 3):
			var hit: Variant = Geometry3D.ray_intersects_triangle(from, dir, v[idx[t]], v[idx[t + 1]], v[idx[t + 2]])
			if hit != null and (best == null or from.distance_to(hit) < from.distance_to(best)):
				best = hit
	return best


func test_door_leaves_swing_clear_of_the_interior() -> void:
	# Rays along each leaf at several opening angles and heights: nothing of the interior
	# (seats, poles, dash) may lie within the leaf's width. The first 6 cm (jambs) are skipped.
	var m := _model()
	var cab := (m.find_child("Cab") as MeshInstance3D).mesh
	for door in [1, 2, 3]:
		for side in ["Front", "Rear"]:
			var leaf := m.find_child("Door%d_%s" % [door, side]) as MeshInstance3D
			var box := leaf.get_aabb()
			var width := box.size.z
			var along := Vector3(0, 0, 1 if box.get_center().z > 0.0 else -1)
			var angle := float(_omniabus(leaf).open_angle)
			for k in 9:
				var turn := Basis(Vector3.UP, angle * k / 8.0)
				var dir := leaf.basis * turn * along
				var mid := leaf.basis * turn * Vector3(-0.015, 0, 0)  # middle of the 3 cm leaf
				for y in [0.45, 0.9, 1.5, 2.0, 2.22, 2.3]:  # (2.22 = the grab rails)
					var from := leaf.position + mid + Vector3(0, y - leaf.position.y, 0) + dir * 0.06
					var hit: Variant = _ray(cab, from, dir)
					assert_true(hit == null or from.distance_to(hit) > width - 0.06,
						"door %d %s at %d/8 open, y %.2f: leaf clear of the interior" % [door, side, k, y])


func test_no_seat_hangs_in_the_air() -> void:
	# Seats on the wheel housings stand on a podium under their whole cushion: looking up from
	# just above the floor, the first thing hit is never the underside of a raised seat (floor
	# seats' cushions are lower, podium tops are hit first).
	var m := _model()
	var cab := (m.find_child("Cab") as MeshInstance3D).mesh
	for x in [-1.1, -0.9, -0.5, 0.5, 0.9, 1.1]:
		for i in 205:
			var z := -4.2 + i * 0.05
			var up: Variant = _ray(cab, Vector3(x, 0.40, z), Vector3.UP)
			assert_true(up == null or up.y < 1.3 or up.y > 1.8, "seat at x %.1f z %.2f stands on something" % [x, z])


func test_passenger_places_are_on_cushions_and_on_the_floor() -> void:
	var m := _model()
	var cab := (m.find_child("Cab") as MeshInstance3D).mesh
	var taken := []
	for kind in ["Seat", "Stand"]:
		var places := m.find_children(kind + "_*", "", true, false)
		assert_true(places.size() >= 30, "%d %s nodes" % [places.size(), kind])
		for i in places.size():
			var node := m.find_child("%s_%d" % [kind, i + 1]) as Node3D
			assert_true(node != null, "%s_%d: numbered without gaps" % [kind, i + 1])
			var hit: Variant = _ray(cab, node.position + Vector3.UP * 0.25, Vector3.DOWN)
			assert_true(hit != null and absf(hit.y - node.position.y) < 0.02, "%s_%d rests on something: %s" % [kind, i + 1, hit])
			var head: Variant = _ray(cab, node.position + Vector3.UP * 0.05, Vector3.UP)
			assert_true(head == null or head.y > node.position.y + (0.9 if kind == "Seat" else 1.8), "%s_%d: room above" % [kind, i + 1])
			for other: Vector3 in taken:
				assert_true(other.distance_to(node.position) > 0.38, "%s_%d: nobody else there" % [kind, i + 1])
			taken.append(node.position)


func test_open_doors_show_a_saloon_not_the_far_side() -> void:
	# Through an open door: a floor over the whole length, a ceiling and something in front of
	# the far wall — not the far-side wheels or the sky behind the bus.
	var m := _model()
	var cab := (m.find_child("Cab") as MeshInstance3D).mesh
	for z in [-5.5, -3.2, -0.6, 2.6, 3.9, 5.1]:
		var down: Variant = _ray(cab, Vector3(0.0, 2.0, z), Vector3.DOWN)  # the aisle
		assert_true(down != null and down.y > 0.36 and down.y < 0.8, "floor at z %.1f" % z)
		var up: Variant = _ray(cab, Vector3(0.0, 1.5, z), Vector3.UP)
		assert_true(up != null and up.y > 2.6, "ceiling at z %.1f" % z)
	# The threshold reaches the leaves' plane: no slit into the body at an open door.
	for door_z in [-5.15, -0.6, 3.95]:
		var sill: Variant = _ray(cab, Vector3(1.26, 2.0, door_z), Vector3.DOWN)
		assert_true(sill != null and absf(sill.y - 0.37) < 0.01, "threshold under the open door at z %.2f" % door_z)
	# Low across each door: the driver's platform (door 1), the far wall of the multi-purpose
	# area (door 2), a seat's pedestal (door 3); at 1 m at least the far wall. Higher up, the
	# far windows show the street.
	for target in [[-5.15, -0.5], [-0.6, -1.28], [3.95, -1.0]]:
		var low: Variant = _ray(cab, Vector3(1.4, 0.6, target[0]), Vector3.LEFT)
		assert_true(low != null and low.x > target[1], "inside seen low through the door at z %.2f" % target[0])
		var wall: Variant = _ray(cab, Vector3(1.4, 1.0, target[0]), Vector3.LEFT)
		assert_true(wall != null and wall.x > -1.28, "far wall seen through the door at z %.2f" % target[0])
	# Far LODs (no interior node) get an inward-facing box: floor and walls.
	for lod in [1, 2]:
		var body := (m.find_child("Body_LOD%d" % lod) as MeshInstance3D).mesh
		var down: Variant = _ray(body, Vector3(0.0, 2.0, -0.6), Vector3.DOWN)
		assert_true(down != null and down.y > 0.36, "LOD %d floor above the underbody" % lod)
		var across: Variant = _ray(body, Vector3(0.0, 1.5, -0.6), Vector3.LEFT)
		assert_true(across != null and across.x > -1.27, "LOD %d inner wall" % lod)


func test_windows_and_door_glass_are_see_through() -> void:
	var m := _model()
	var body := (m.find_child("Body_LOD0") as MeshInstance3D).mesh
	var window: BaseMaterial3D = null
	for i in body.get_surface_count():
		if body.surface_get_material(i).resource_name == "Window":
			window = body.surface_get_material(i)
	assert_true(window != null and window.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED, "side windows blend")
	assert_between(window.albedo_color.a, 0.5, 0.95, "tinted, not clear and not opaque")
	for door in [1, 2, 3]:
		var leaf := (m.find_child("Door%d_Front" % door) as MeshInstance3D).mesh
		var glass := false
		for i in leaf.get_surface_count():
			glass = glass or (leaf.surface_get_material(i) as BaseMaterial3D).transparency != BaseMaterial3D.TRANSPARENCY_DISABLED
		assert_true(glass, "door %d has see-through glass" % door)


func test_bus_applies_lod_ranges() -> void:
	var bus := add_to_tree(BUS_SCENE.instantiate()) as Node3D
	var expect := {"Body_LOD0": Vector2(0, 40), "Body_LOD1": Vector2(40, 150), "Body_LOD2": Vector2(150, 0),
		"Wheel_FL_LOD0": Vector2(0, 40), "Wheel_FL_LOD1": Vector2(40, 0), "Door1_Front": Vector2(0, 150),
		"SteeringWheel": Vector2(0, 40), "Cab": Vector2(0, 40), "Light_Head_L": Vector2(0, 0)}
	for node_name in expect:
		var g := bus.model.find_child(node_name) as GeometryInstance3D
		var r: Vector2 = expect[node_name]
		assert_near(g.visibility_range_begin, r.x, 1e-4, node_name + " range begin")
		assert_near(g.visibility_range_end, r.y, 1e-4, node_name + " range end")
	# One shadow-only proxy casts the near shadows; the far body casts its own.
	var shadows := {"ShadowProxy": GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY,
		"Body_LOD0": GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
		"Wheel_RR_LOD0": GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
		"Door2_Rear": GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
		"Body_LOD2": GeometryInstance3D.SHADOW_CASTING_SETTING_ON}
	for node_name in shadows:
		var g := bus.model.find_child(node_name) as GeometryInstance3D
		assert_eq(g.cast_shadow, shadows[node_name], node_name + " shadow casting")
	var proxy := bus.model.find_child("ShadowProxy") as GeometryInstance3D
	assert_near(proxy.visibility_range_end, 150.0, 1e-4, "proxy hands over to the far body")
	var paint := (bus.model.find_child("Body_LOD0") as MeshInstance3D).mesh.surface_get_material(0) as BaseMaterial3D
	assert_true(paint.vertex_color_use_as_albedo, "vertex colours carry the paint")


func test_wheels_and_steering_wheel_follow_the_vehicle() -> void:
	var bus := add_to_tree(BUS_SCENE.instantiate())
	bus.external_control = true
	bus.steering = 0.5
	await tree.physics_frame
	await tree.physics_frame
	bus._process(0.0)
	for i in bus.get_wheel_count():
		var info: Dictionary = bus.get_wheel_info(i)
		var wheel: Node3D = bus.model.find_child(bus.WHEEL_NODES[i])
		assert_vec_near(wheel.position, info.position, 1e-5, "wheel %d position" % i)
		# The axle (+x) turns with the steering only; the spin is about the axle.
		assert_vec_near(wheel.basis.x, Basis(Vector3.UP, info.steer).x, 1e-4, "wheel %d axle follows steer" % i)
		var spun := Basis(Vector3.UP, info.steer) * Basis(Vector3.RIGHT, -info.spin)
		assert_vec_near(wheel.basis.y, spun.y, 1e-4, "wheel %d spin about the axle" % i)
	assert_true(absf(bus.get_wheel_info(0).steer) > 0.1, "front wheels steered")
	var sw: Node3D = bus.model.find_child("SteeringWheel")
	var expected: Basis = bus._steering_rest * Basis(Vector3.UP, 0.5 * bus.STEERING_WHEEL_LOCK)
	assert_vec_near(sw.basis.y, expected.y, 1e-5, "steering wheel axis unchanged")
	assert_vec_near(sw.basis.x, expected.x, 1e-5, "steering wheel turned")


func test_destination_displays() -> void:
	var bus := add_to_tree(BUS_SCENE.instantiate())
	bus.set_destination("38", "Jäger im Tal")
	var front := bus.model.find_child("Display_Front_Text", true, false) as Label3D
	var rear := bus.model.find_child("Display_Rear_Text", true, false) as Label3D
	var side := bus.model.find_child("Display_Side_Text", true, false) as Label3D
	assert_eq(front.text, "38  Jäger im Tal", "front text")
	assert_eq(side.text, "38  Jäger im Tal", "side text")
	assert_eq(rear.text, "38", "rear shows the line only")
	# Text faces outwards and sits in front of its panel.
	var panel := front.get_parent() as MeshInstance3D
	assert_vec_near(front.basis.z, Vector3.FORWARD, 1e-5, "front text faces forward")
	assert_true(front.position.z < panel.get_aabb().position.z, "front text in front of the panel")
	assert_vec_near(side.basis.z, Vector3.RIGHT, 1e-5, "side text faces right")
	# A second call in the same frame replaces the texts under the same names.
	bus.set_destination("33", "Pleschinger See")
	front = bus.model.find_child("Display_Front_Text", true, false) as Label3D
	assert_eq(front.text, "33  Pleschinger See", "replaced in the same frame")
	assert_eq(bus.model.find_children("*_Text", "Label3D", true, false).size(), 3, "old labels gone")
	bus.set_destination("", "")
	await tree.process_frame
	assert_eq(bus.model.find_children("*_Text", "Label3D", true, false).size(), 0, "empty destination clears")


func test_destination_text_fits_the_panels() -> void:
	var bus := add_to_tree(BUS_SCENE.instantiate())
	bus.set_destination("38", "Linz Hauptbahnhof über Hinsenkampplatz und Rudolfstraße")
	for display in ["Display_Front", "Display_Side"]:
		var label := bus.model.find_child(display + "_Text", true, false) as Label3D
		var panel := label.get_parent() as MeshInstance3D
		var box := panel.get_aabb()
		var facing := label.basis.z
		var panel_width := absf(box.size.dot(facing.cross(Vector3.UP)))
		var text := label.font.get_string_size(label.text, HORIZONTAL_ALIGNMENT_LEFT, -1, label.font_size)
		assert_true(text.x * label.pixel_size <= 0.94 * panel_width + 1e-4, display + ": long text fits the width")
		assert_true(label.font_size * label.pixel_size <= 0.75 * box.size.y + 1e-4, display + ": text fits the height")
		assert_true(text.x * label.pixel_size > 0.5 * panel_width, display + ": long text fills the panel")


func test_text_keeps_the_panel_range() -> void:
	var bus := add_to_tree(BUS_SCENE.instantiate())
	bus.set_destination("38", "Jäger im Tal")
	var label := bus.model.find_child("Display_Front_Text", true, false) as Label3D
	var panel := label.get_parent() as GeometryInstance3D
	assert_near(label.visibility_range_end, panel.visibility_range_end, 1e-6, "same end as the panel")
	assert_near(label.visibility_range_end_margin, panel.visibility_range_end_margin, 1e-6, "same margin")


func test_tail_lamps_brake_and_lights() -> void:
	var bus := add_to_tree(BUS_SCENE.instantiate())
	bus.external_control = true
	var lights: Node = bus.get_node("Lights")
	lights.mode = 2  # OFF
	var tail := (bus.model.find_child("Light_Tail_L") as MeshInstance3D).material_override as BaseMaterial3D
	bus.brake = 0.0
	lights._process(0.0)
	assert_near(tail.emission_energy_multiplier, 0.0, 1e-6, "dark: no brake, lights off")
	bus.brake = 1.0
	lights._process(0.0)
	assert_true(tail.emission_energy_multiplier > 1.0, "brake light on even with the lights off")
	lights.mode = 1  # ON
	bus.brake = 0.0
	lights._process(0.0)
	var lit := tail.emission_energy_multiplier
	assert_true(lit > 0.0, "tail light on with the lights")
	bus.brake = 1.0
	lights._process(0.0)
	assert_true(tail.emission_energy_multiplier > lit, "braking brighter than the tail light")


func test_destination_before_ready_is_shown() -> void:
	var bus := BUS_SCENE.instantiate()
	bus.set_destination("33", "Pleschinger See")
	add_to_tree(bus)
	var front := bus.model.find_child("Display_Front_Text", true, false) as Label3D
	assert_eq(front.text, "33  Pleschinger See", "shown once the model exists")


func test_headlight_beams_at_the_lamps() -> void:
	var bus := add_to_tree(BUS_SCENE.instantiate())
	var lights: Node3D = bus.get_node("Lights")
	var beams := lights.find_children("*", "SpotLight3D", false, false)
	assert_eq(beams.size(), 2, "two headlight beams")
	for b in beams:
		var p: Vector3 = (b as Node3D).position
		assert_between(absf(p.x), 0.6, 1.1, "beam beside the centre line")
		assert_between(p.y, 0.6, 0.95, "beam at lamp height")
		assert_true(p.z < -6.0, "beam at the front face")
	var lamp := bus.model.find_child("Light_Tail_L") as MeshInstance3D
	assert_true(lamp.material_override != null, "tail lamp driven by bus_lights.gd")


func test_windows_glow_with_the_lights() -> void:
	var bus := add_to_tree(BUS_SCENE.instantiate())
	var lights: Node = bus.get_node("Lights")
	var body := bus.model.find_child("Body_LOD0") as MeshInstance3D
	var window: StandardMaterial3D = null
	for i in body.mesh.get_surface_count():
		if body.mesh.surface_get_material(i).resource_name == "Window":
			window = body.get_surface_override_material(i)
	assert_true(window != null, "window material hooked by bus_lights.gd")
	lights._apply(true)
	assert_true(window.emission_energy_multiplier > 0.0, "windows glow with the lights on")
	lights._apply(false)
	assert_near(window.emission_energy_multiplier, 0.0, 1e-6, "dark with the lights off")


func test_model_without_optional_nodes_does_not_crash() -> void:
	# A model missing a wheel and a lamp (e.g. a broken bus package) reports errors but runs.
	expect_error("bus model has no node Wheel_RR")
	expect_error("bus model has no lamp Light_Head_L")
	var broken := MODEL.instantiate()
	for node_name in ["Wheel_RR", "Light_Head_L"]:
		var n := broken.find_child(node_name)
		n.get_parent().remove_child(n)
		n.free()
	var scene := PackedScene.new()
	assert_eq(scene.pack(broken), OK, "pack the broken model")
	broken.free()
	var bus := BUS_SCENE.instantiate()
	bus.model_scene = scene
	add_to_tree(bus)
	bus._process(0.0)
	assert_eq(bus.get_node("Lights").find_children("*", "SpotLight3D", false, false).size(), 1, "one beam left")


func test_wheels_roll_forward_when_the_bus_drives_forward() -> void:
	var bus := add_to_tree(BUS_SCENE.instantiate())
	bus.external_control = true
	bus.parking_brake = false
	bus.throttle = 1.0
	for _i in 60:
		await tree.physics_frame
	# The spin angle wraps to [0, 2 pi): compare the change over one physics frame.
	var s0: float = bus.get_wheel_info(2).spin
	await tree.physics_frame
	var s1: float = bus.get_wheel_info(2).spin
	assert_true(wrapf(s1 - s0, -PI, PI) > 0.0, "spin angle grows driving forward")
	bus._process(0.0)
	# Rolling forward (-z) turns the wheel's +y towards -z: up = (0, cos s, -sin s).
	var wheel: Node3D = bus.model.find_child("Wheel_RL")
	assert_near(wheel.basis.y.z, -sin(s1), 1e-4, "top of the wheel moves forward")


func test_invalid_extras_are_ignored() -> void:
	expect_error("ignoring invalid visibility_range")
	var node := MeshInstance3D.new()
	node.mesh = BoxMesh.new()
	node.set_meta("extras", {"omniabus": {"visibility_range": ["far", 3], "cast_shadow": "no"}})
	var bad_range := MeshInstance3D.new()
	bad_range.set_meta("extras", {"omniabus": {"visibility_range": [50.0, 10.0]}})
	node.add_child(bad_range)
	var not_a_dict := MeshInstance3D.new()
	not_a_dict.set_meta("extras", {"omniabus": [1, 2]})
	node.add_child(not_a_dict)
	preload("res://bus/bus.gd")._apply_render_settings(node, Vector2(-1.0, -1.0), true)
	assert_near(node.visibility_range_end, 0.0, 1e-6, "wrong types: no range")
	assert_eq(node.cast_shadow, GeometryInstance3D.SHADOW_CASTING_SETTING_ON, "non-bool cast_shadow ignored")
	assert_near(bad_range.visibility_range_begin, 0.0, 1e-6, "begin > end rejected")
	node.free()


func test_missing_model_scene_does_not_crash() -> void:
	expect_error("bus model scene is missing")
	expect_error("bus model has no")  # the empty model has no wheels and lamps either
	var bus := BUS_SCENE.instantiate()
	bus.model_scene = null
	add_to_tree(bus)
	bus._process(0.0)
	assert_true(bus.model != null, "empty model in place")
