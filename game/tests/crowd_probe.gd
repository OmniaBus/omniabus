# GPU cost of a full bus plus waiting people (ADR 0020, measurement gate: <= 1 ms on the UHD 630).
# Run via tools/crowd_probe.sh. In each view the crowd is switched off and on in turn, so load and
# clock drifts of the machine hit both sides; prints the median GPU time of each and their difference.
#   CROWD_INSIDE=100 CROWD_WAITING=40  numbers of people
#   CROWD_TRIS=<sides>x<rings>,<sides>x<rings>  near and far figure (default ~1.5k and ~400 triangles)
#   CROWD_LOD=<m>  camera distance where the near figure gives way to the far one (default 15)
#   CROWD_PRESETS=low,medium   CROWD_ROUNDS=4   CROWD_SHOTS=<dir>
extends SceneTree

const Figures := preload("res://tests/framework/placeholder_figures.gd")
const BODIES := 5
const SETTLE := 8
const MEASURE := 30
# View name -> [camera position, look-at] in the bus frame; [] = the game's own chase camera.
const VIEWS := { "chase": [], "driver": [Vector3(-0.75, 1.95, -4.65), Vector3(1.6, 1.3, -9.0)],
	"stop": [Vector3(6.5, 2.0, -11.0), Vector3(2.6, 1.2, -2.0)], "saloon": [Vector3(0.0, 1.9, -4.0), Vector3(0.0, 1.3, 3.0)] }

var _scene: Node
var _world: Node
var _bus: Node3D
var _game: Node
var _crowd: Node3D
var _camera := Camera3D.new()
var _jobs: Array = []  # [preset, view]
var _job := -1
var _on := false
var _round := 0
var _frame := 0
var _gpu := { false: [], true: [] }
var _info := {}
var _worst := 0.0


func _initialize() -> void:
	change_scene_to_file("res://linz.tscn")


func _process(_d: float) -> bool:
	if _scene == null:
		var s := current_scene
		if s == null or not s.has_node("TileWorld") or s.get_node("TileWorld").loading:
			return false
		_scene = s
		_world = s.get_node("TileWorld")
		_bus = s.get_node("Bus")
		_game = root.get_node("Game")
		_bus.external_control = true
		_bus.brake = 1.0
		RenderingServer.viewport_set_measure_render_time(root.get_viewport_rid(), true)
		for p in _env("CROWD_PRESETS", "low,medium").split(","):
			for v in VIEWS:
				_jobs.append([p, v])
		return false
	_frame += 1
	if _job < 0:
		if _frame < 90 or _world.ground_masks_pending() or _world.stream_status().downloading or _world.stream_busy() \
				or _world.ground_pending():
			return false
		_scene.add_child(_camera)
		_build_crowd()
		print("crowd probe: %s, %dx%d, start %s" % [RenderingServer.get_video_adapter_name(), root.size.x, root.size.y,
				OS.get_environment("OMNIABUS_START")])
		_next_job()
		return false
	if _frame > SETTLE:
		var vp := root.get_viewport_rid()
		_gpu[_on].append(RenderingServer.viewport_get_measured_render_time_gpu(vp))
		if _frame == SETTLE + 1:
			_info[_on] = [RenderingServer.viewport_get_render_info(vp, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_VISIBLE,
					RenderingServer.VIEWPORT_RENDER_INFO_DRAW_CALLS_IN_FRAME), RenderingServer.viewport_get_render_info(vp,
					RenderingServer.VIEWPORT_RENDER_INFO_TYPE_VISIBLE, RenderingServer.VIEWPORT_RENDER_INFO_PRIMITIVES_IN_FRAME)]
	if _frame < SETTLE + MEASURE:
		return false
	_frame = 0
	if _on and _round == 0 and OS.has_environment("CROWD_SHOTS"):
		root.get_texture().get_image().save_png(OS.get_environment("CROWD_SHOTS").path_join("%s_%s.png" % _jobs[_job]))
	_on = not _on
	_crowd.visible = _on
	if not _on:
		_round += 1
		if _round >= int(_env("CROWD_ROUNDS", "4")):
			_report()
			_next_job()
	return false


func _next_job() -> void:
	_job += 1
	if _job >= _jobs.size():
		print("worst crowd cost: %.2f ms GPU" % _worst)
		quit()
		return
	_game.settings.merge(_game.PRESETS[_jobs[_job][0]], true)
	_game.apply_graphics(root)
	_game.apply_world(_scene)
	var view: Array = VIEWS[_jobs[_job][1]]
	if view.is_empty():
		_camera.clear_current()
	else:
		_camera.fov = 70.0
		_camera.look_at_from_position(_bus.global_transform * view[0], _bus.global_transform * view[1])
		_camera.make_current()
	_gpu = { false: [], true: [] }
	_round = 0
	_frame = 0
	_on = false
	_crowd.visible = false


func _report() -> void:
	var off := _median(_gpu[false])
	var on := _median(_gpu[true])
	_worst = maxf(_worst, on - off)
	print("%-7s %-7s gpu %6.2f -> %6.2f ms  crowd %+5.2f ms   draws %+d, k prims %+.0f" % [_jobs[_job][0], _jobs[_job][1], off, on,
			on - off, _info[true][0] - _info[false][0], (_info[true][1] - _info[false][1]) / 1000.0])


static func _median(a: Array) -> float:
	var b := a.duplicate()
	b.sort()
	return b[b.size() / 2]


static func _env(name: String, fallback: String) -> String:
	return OS.get_environment(name) if OS.has_environment(name) else fallback


## Inside: every seat, the rest standing in the aisle and at the doors. Waiting: a ring beside the
## front door on the ground. One MultiMesh per body and level of detail and place.
func _build_crowd() -> void:
	_crowd = Node3D.new()
	_crowd.name = "Crowd"
	_scene.add_child(_crowd)
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var inside: Array = []  # [Transform3D in the bus frame, clip]
	for side in [[[-4.0, -3.2, -2.4, 0.5, 1.3, 2.1, 2.9, 3.7, 4.75], -1.0], [[-3.7, -2.9, -2.1, 0.4, 1.15, 1.9, 2.55, 4.75], 1.0]]:
		for z in side[0]:
			for x in [0.52, 0.95]:
				inside.append([Transform3D(Basis(), Vector3(side[1] * x, 0.37 + (0.35 if z > 4.0 else 0.0), z + 0.25)), "sit"])
	while inside.size() < int(_env("CROWD_INSIDE", "100")):
		inside.append([Transform3D(Basis(Vector3.UP, rng.randf() * TAU),
				Vector3(rng.randf_range(-0.25, 0.25) + (rng.randf_range(0, 0.8) if rng.randf() < 0.4 else 0.0), 0.37, rng.randf_range(-3.8, 4.0))), "idle"])
	inside.resize(int(_env("CROWD_INSIDE", "100")))
	var waiting: Array = []
	var space := (_scene as Node3D).get_world_3d().direct_space_state
	for i in int(_env("CROWD_WAITING", "40")):
		var at := _bus.global_transform * Vector3(rng.randf_range(2.4, 5.0), 0.0, rng.randf_range(-7.5, 1.5))
		var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(at + Vector3.UP * 2.0, at + Vector3.DOWN * 3.0,
				0xFFFFFFFF, [_bus.get_rid()]))
		if not hit.is_empty():
			at = hit.position
		waiting.append([Transform3D(_bus.global_basis * Basis(Vector3.UP, PI / 2 + rng.randf_range(-0.7, 0.7)), at),
				"walk" if i % 5 == 0 else "idle"])
	for i in inside.size():
		inside[i][0] = _bus.global_transform * inside[i][0]
	var tris := _env("CROWD_TRIS", "11x7,6x3").split(",")
	var lod := float(_env("CROWD_LOD", "15"))
	for b in BODIES:
		for l in 2:
			var size := tris[l].split("x")
			var figure := Figures.build(int(size[0]), int(size[1]), 0.92 + 0.04 * b)
			if b == 0:
				print("figure LOD %d: %d triangles" % [l, figure.triangles])
			for group: Array in [inside, waiting]:
				_add_group(figure, group, b, l, lod, rng)


func _add_group(figure: Dictionary, people: Array, body: int, level: int, lod: float, rng: RandomNumberGenerator) -> void:
	var mine: Array = []
	for i in people.size():
		if i % BODIES == body:
			mine.append(people[i])
	if mine.is_empty():
		return
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = figure.mesh
	mm.instance_count = mine.size()
	var origin: Vector3 = mine[0][0].origin
	for i in mine.size():
		var x: Transform3D = mine[i][0]
		x.origin -= origin
		mm.set_instance_transform(i, x)
		mm.set_instance_color(i, Color.from_hsv(rng.randf(), 0.5, rng.randf_range(0.25, 0.9)))
		var clip: Array = figure.clips[mine[i][1]]
		mm.set_instance_custom_data(i, Color(clip[0], clip[1], rng.randf(), 1.0 if mine[i][1] == "walk" else 0.3))
	var node := MultiMeshInstance3D.new()
	node.multimesh = mm
	node.material_override = figure.material
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	node.position = origin
	if level == 0:
		node.visibility_range_end = lod
	else:
		node.visibility_range_begin = lod
	_crowd.add_child(node)
