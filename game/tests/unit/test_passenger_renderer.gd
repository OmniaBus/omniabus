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
			assert_true(high - low < 0.42, "%s %s: outer edges of the shoes %.2f m apart" % [n, clip, high - low])
