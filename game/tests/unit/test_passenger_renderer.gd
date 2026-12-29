extends "res://tests/framework/test_case.gd"
## PassengerRenderer (ADR 0020 §2): who gets the near and the far figure, blobs, dissolving; and the
## baked people themselves.

const Figures := preload("res://tests/framework/placeholder_figures.gd")
const CLIPS := ["idle", "wait", "phone", "hold", "talk", "walk", "sit", "sit_talk"]

var renderer: PassengerRenderer
var camera: Camera3D


func before_each() -> void:
	var figure := Figures.build(4, 1, 1.0)
	var body := {"near": figure.mesh, "near_material": figure.material, "far": figure.mesh, "far_material": figure.material, "clips": figure.clips}
	renderer = PassengerRenderer.new()
	add_to_tree(renderer)
	renderer.set_process(false)
	renderer.setup([body, body])
	camera = Camera3D.new()
	add_to_tree(camera)
	camera.position = Vector3(0.0, 1.6, 0.0)  # looks along -z


func _drawn(level: String) -> int:
	var n := 0
	for b: Dictionary in renderer._bodies:
		if b[level].visible:
			n += b[level].multimesh.visible_instance_count
	return n


func _at(z: float, x := 0.0) -> Transform3D:
	return Transform3D(Basis(), Vector3(x, 0.0, z))


func test_the_closest_get_the_near_figure() -> void:
	for k in 14:
		renderer.add(k % 2, _at(-3.0 - 0.2 * k), Color.RED, "idle")
	renderer.add(0, _at(-30.0), Color.RED, "idle")
	renderer.refresh(camera)
	assert_eq(_drawn("near"), renderer.near_max, "limited")
	assert_eq(_drawn("far"), 5, "the rest and the one far away")


func test_people_out_of_the_picture_or_too_far_are_not_drawn() -> void:
	renderer.add(0, _at(5.0), Color.RED, "idle")
	renderer.add(0, _at(-200.0), Color.RED, "idle")
	renderer.refresh(camera)
	assert_eq(_drawn("near") + _drawn("far"), 0)
	renderer.add(1, _at(-20.0), Color.RED, "idle")
	renderer.refresh(camera)
	assert_eq(_drawn("far"), 1)


func test_blobs_under_people_who_stand() -> void:
	var a := renderer.add(0, _at(-5.0), Color.RED, "idle")
	renderer.add(0, _at(-6.0), Color.RED, "sit")
	renderer.add(1, _at(-60.0), Color.RED, "walk")
	renderer.refresh(camera)
	assert_eq(renderer._blobs.multimesh.visible_instance_count, 1, "not when sitting, not far away")
	renderer.play(a, "sit")
	renderer.refresh(camera)
	assert_false(renderer._blobs.visible)


func test_fading_people_are_drawn_apart() -> void:
	var a := renderer.add(0, _at(-5.0), Color.RED, "walk")
	renderer.fade(a, 0.4)
	renderer.refresh(camera)
	assert_eq(_drawn("fading"), 1)
	assert_eq(_drawn("near"), 0)
	renderer.fade(a, 1.0)
	renderer.refresh(camera)
	assert_eq(_drawn("fading"), 0)
	assert_eq(_drawn("near"), 1)
	renderer.remove(a)
	renderer.refresh(camera)
	assert_eq(_drawn("near"), 0, "gone")


func test_baked_people() -> void:
	for n in PassengerBody.NAMES:
		var body: PassengerBody = load("%s/%s.res" % [PassengerBody.DIR, n])
		assert_between(body.height, 1.5, 1.95, n + " height")
		for clip in CLIPS:
			assert_true(body.clips.has(clip), "%s: clip %s" % [n, clip])
		var rows := int(body.positions.get_height())
		for c: Array in body.clips.values():
			assert_true(c[0] + c[1] < rows, n + ": the clip and its closing row lie in the texture")
		var near := body.near.surface_get_array_index_len(0) / 3
		var far := body.far.surface_get_array_index_len(0) / 3
		assert_between(near, 1200, 2200, n + " near triangles")
		assert_between(far, 250, 450, n + " far triangles")
		assert_between(body.clips.walk[3], 0.8, 2.2, n + " walking speed")


func test_baked_people_stand_with_their_feet_together() -> void:
	# The clips' rig has other rest poses and narrower hips: carried over naively, everybody stands astride.
	for n in PassengerBody.NAMES:
		var body: PassengerBody = load("%s/%s.res" % [PassengerBody.DIR, n])
		var image := body.positions.get_image()
		for clip in ["idle", "wait", "phone", "talk"]:
			var low := INF
			var high := -INF
			for x in image.get_width():
				var p := image.get_pixel(x, int(body.clips[clip][0]))
				if p.g < 0.05:
					low = minf(low, p.r)
					high = maxf(high, p.r)
			assert_true(high > low, "%s %s: shoes on the ground" % [n, clip])
			assert_true(high - low < 0.42, "%s %s: outer edges of the shoes %.2f m apart" % [n, clip, high - low])


# Which way a hand would have to leave the body: a surface out there = the hand is inside.
const OUT := {"idle": ["side", "side"], "wait": ["front", "front"], "phone": ["side", "front"], "hold": ["side", ""],
	"talk": ["front", "front"], "walk": ["side", "side"], "sit": ["up", "up"], "sit_talk": ["up", "up"]}


func test_baked_people_keep_their_arms_in_shape() -> void:
	# A forearm twisted against the upper arm pinches the sleeve to a stub (LBS): the joint loses its girth.
	for n in PassengerBody.NAMES:
		var body: PassengerBody = load("%s/%s.res" % [PassengerBody.DIR, n])
		var image := body.positions.get_image()
		for joint: String in ["elbow_L", "elbow_R", "wrist_L", "wrist_R"]:
			var ring: PackedInt32Array = body.marks[joint]
			assert_true(ring.size() >= 6, "%s: vertices at %s" % [n, joint])
			for clip: String in CLIPS:
				for row in _rows(body, clip, 6):
					var middle := Vector3.ZERO
					for i in ring:
						middle += _at_row(image, i, row) / ring.size()
					var size := 0.0
					for i in ring:
						size += _at_row(image, i, row).distance_to(middle) / ring.size()
					var share: float = size / body.marks[joint + "_size"]
					# Bending costs some as well, most on the coarse mesh in the seat.
					var least := 0.7 if joint.begins_with("wrist") else 0.8 if clip.begins_with("sit") else 0.87
					assert_between(share, least, 1.15, "%s %s row %d: girth of %s" % [n, clip, row, joint])


func test_baked_people_have_their_hands_outside_the_body() -> void:
	for n in PassengerBody.NAMES:
		var body: PassengerBody = load("%s/%s.res" % [PassengerBody.DIR, n])
		var image := body.positions.get_image()
		var index: PackedInt32Array = body.near.surface_get_arrays(0)[Mesh.ARRAY_INDEX]
		for part: String in ["hand_L", "hand_R", "trunk", "legs"]:
			assert_true(body.marks[part].size() >= 20, "%s: marks of %s" % [n, part])
		for clip: String in CLIPS:
			for side in 2:
				var way: String = OUT[clip][side]
				if way == "":
					continue
				# People face -z: their left is -x.
				var out: Vector3 = {"side": Vector3.LEFT if side == 0 else Vector3.RIGHT, "front": Vector3.FORWARD, "up": Vector3.UP}[way]
				for row in _rows(body, clip, 3):
					var deep := _depth(image, row, body.marks["hand_" + "LR"[side]], index, body.marks["legs" if way == "up" else "trunk"], out)
					assert_true(deep < 0.012, "%s %s row %d: hand %s %.3f m inside" % [n, clip, row, "LR"[side], deep])
					if way == "up":  # it lies there: the lowest point touches, the highest is the back of the hand
						var over := _above(image, row, body.marks["hand_" + "LR"[side]], index, body.marks.legs)
						assert_between(over.x, -0.012, 0.02, "%s %s row %d: hand %s above the thigh" % [n, clip, row, "LR"[side]])
						assert_true(over.y < 0.10, "%s %s row %d: hand %s stands up %.3f m" % [n, clip, row, "LR"[side], over.y])


func _rows(body: PassengerBody, clip: String, count: int) -> Array:
	var c: Array = body.clips[clip]
	return range(count).map(func(k: int) -> int: return int(c[0]) + int(c[1]) * k / count)


func _at_row(image: Image, x: int, row: int) -> Vector3:
	var p := image.get_pixel(x, row)
	return Vector3(p.r, p.g, p.b)


# How far (m) the deepest of these vertices lies below a surface, seen along `out`.
func _depth(image: Image, row: int, vertices: PackedInt32Array, index: PackedInt32Array, triangles: PackedInt32Array, out: Vector3) -> float:
	var hand: Array[Vector3] = []
	var box := AABB()
	for k in range(0, vertices.size(), 4):
		hand.append(_at_row(image, vertices[k], row))
		box = AABB(hand[0], Vector3.ZERO) if k == 0 else box.expand(hand[-1])
	box = box.expand(box.end + out).expand(box.position + out)
	var deep := 0.0
	for t in triangles:
		var a := _at_row(image, index[3 * t], row)
		var b := _at_row(image, index[3 * t + 1], row)
		var c := _at_row(image, index[3 * t + 2], row)
		if not box.intersects(AABB(a, Vector3.ZERO).expand(b).expand(c).grow(0.001)):
			continue
		for p in hand:
			var hit: Variant = Geometry3D.ray_intersects_triangle(p, out, a, b, c)
			if hit != null:
				deep = maxf(deep, (hit as Vector3 - p).dot(out))
	return deep


# Lowest of these vertices above the thighs, and what nine in ten stay below (m): a finger tip may reach
# over the edge of the thigh, with nothing but the seat far below it.
func _above(image: Image, row: int, vertices: PackedInt32Array, index: PackedInt32Array, triangles: PackedInt32Array) -> Vector2:
	var faces: Array[PackedVector3Array] = []
	for t in triangles:
		faces.append(PackedVector3Array([_at_row(image, index[3 * t], row), _at_row(image, index[3 * t + 1], row), _at_row(image, index[3 * t + 2], row)]))
	var heights := PackedFloat32Array()
	for k in vertices.size():
		var p := _at_row(image, vertices[k], row)
		var top := -INF
		for f in faces:
			if minf(minf(f[0].x, f[1].x), f[2].x) > p.x or maxf(maxf(f[0].x, f[1].x), f[2].x) < p.x:
				continue
			var hit: Variant = Geometry3D.ray_intersects_triangle(p + Vector3.UP, Vector3.DOWN, f[0], f[1], f[2])
			if hit != null:
				top = maxf(top, (hit as Vector3).y)
		if top > -INF:
			heights.append(p.y - top)
	if heights.is_empty():
		return Vector2(INF, INF)  # not over the thighs at all
	heights.sort()
	return Vector2(heights[0], heights[int(heights.size() * 0.9)])


func test_people_stand_still_while_the_game_is_paused() -> void:
	for shader: String in ["passenger.gdshaderinc", "passenger.gdshader", "passenger_fade.gdshader"]:
		var code := FileAccess.get_file_as_string("res://shaders/" + shader)
		assert_false(RegEx.create_from_string("\\bTIME\\b").search(code) != null, shader + ": TIME runs on behind the pause menu")
	var second := PassengerRenderer.new()  # the people inside have a renderer of their own
	add_to_tree(second)
	second.setup([])
	second.set_process(false)
	var tree := renderer.get_tree()
	await tree.process_frame
	var before := PassengerRenderer.clock
	renderer._process(0.25)
	second._process(0.25)
	assert_near(PassengerRenderer.clock - before, 0.25, 1e-6, "once per frame, not once per renderer")
	renderer.set_process(true)
	for i in 3:
		await tree.process_frame
	assert_true(PassengerRenderer.clock - before > 0.25, "runs with the game")
	tree.paused = true
	before = PassengerRenderer.clock
	for i in 5:
		await tree.process_frame
	assert_eq(PassengerRenderer.clock, before, "stands still while paused")
	tree.paused = false
