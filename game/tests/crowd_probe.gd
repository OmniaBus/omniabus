# GPU cost of a full bus plus waiting people (ADR 0020, measurement gate: <= 1 ms on the UHD 630).
# Run via tools/crowd_probe.sh. In each view the crowd is switched off and on in turn, so load and
# clock drifts of the machine hit both sides; prints the median GPU time of each and their difference.
#   CROWD_INSIDE=<n> CROWD_WAITING=40  numbers of people (default inside: every place, as in the game;
#   more are squeezed into the aisle, partly into each other)
#   CROWD_TRIS=<sides>x<rings>,<sides>x<rings>  placeholders of this size instead of the real people
#   CROWD_NEAR=<m> CROWD_NEAR_MAX=<n>  who gets the near figure (default: PassengerRenderer's)
#   CROWD_BLOBS_INSIDE=1  CROWD_VIEWS=chase,driver,…  (default all)
#   CROWD_PRESETS=low,medium   CROWD_ROUNDS=4   CROWD_SHOTS=<dir>
extends SceneTree

const Figures := preload("res://tests/framework/placeholder_figures.gd")
const SETTLE := 8
const MEASURE := 30
# View name -> [camera position, look-at] in the bus frame; [] = the game's own chase camera.
const VIEWS := { "chase": [], "driver": [Vector3(-0.75, 1.95, -4.65), Vector3(1.6, 1.3, -9.0)],
	"stop": [Vector3(6.5, 2.0, -11.0), Vector3(2.6, 1.2, -2.0)], "saloon": [Vector3(0.55, 1.9, -4.75), Vector3(0.0, 1.3, 3.0)] }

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
			for v in _env("CROWD_VIEWS", ",".join(VIEWS.keys())).split(","):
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


## Inside: every place, the rest squeezed into the aisle. Waiting: a ring beside the
## front door on the ground.
func _build_crowd() -> void:
	_crowd = Node3D.new()
	_crowd.name = "Crowd"
	_scene.add_child(_crowd)
	var tris := _env("CROWD_TRIS", "").split(",", false)
	var bodies := PassengerBody.load_all() if tris.is_empty() else []
	for b in 0 if tris.is_empty() else 5:
		var levels := []
		for l in 2:
			var size := tris[l].split("x")
			levels.append(Figures.build(int(size[0]), int(size[1]), 0.92 + 0.04 * b))
			if b == 0:
				print("figure LOD %d: %d triangles" % [l, levels[l].triangles])
		bodies.append({ "near": levels[0].mesh, "near_material": levels[0].material, "far": levels[1].mesh,
				"far_material": levels[1].material, "clips": levels[0].clips })
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var inside := _renderer(bodies)
	inside.global_transform = _bus.global_transform
	inside.blobs = OS.has_environment("CROWD_BLOBS_INSIDE")
	for place: RefCounted in load("res://service/passenger_crowd.gd").places_of(_bus):
		_person(inside, place.at, "sit" if place.sit else "idle", rng)
	while inside.count() < int(_env("CROWD_INSIDE", "0")):
		_person(inside, Transform3D(Basis(Vector3.UP, rng.randf() * TAU), Vector3(rng.randf_range(-0.25, 0.25)
				+ (rng.randf_range(0, 0.8) if rng.randf() < 0.4 else 0.0), 0.37, rng.randf_range(-3.8, 4.0))), "idle", rng)
	var waiting := _renderer(bodies)
	var space := (_scene as Node3D).get_world_3d().direct_space_state
	for i in int(_env("CROWD_WAITING", "40")):
		var at := _bus.global_transform * Vector3(rng.randf_range(2.4, 5.0), 0.0, rng.randf_range(-7.5, 1.5))
		var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(at + Vector3.UP * 2.0, at + Vector3.DOWN * 3.0,
				0xFFFFFFFF, [_bus.get_rid()]))
		if not hit.is_empty():
			at = hit.position
		_person(waiting, Transform3D(_bus.global_basis * Basis(Vector3.UP, PI / 2 + rng.randf_range(-0.7, 0.7)), at),
				"walk" if i % 5 == 0 else "idle", rng)


func _renderer(bodies: Array) -> PassengerRenderer:
	var r := PassengerRenderer.new()
	r.near_max = int(_env("CROWD_NEAR_MAX", str(r.near_max)))
	r.near_range = float(_env("CROWD_NEAR", str(r.near_range)))
	_crowd.add_child(r)
	r.setup(bodies)
	return r


func _person(r: PassengerRenderer, at: Transform3D, clip: String, rng: RandomNumberGenerator) -> void:
	r.add(r.count() % r.body_count(), at, PassengerBody.DYES[rng.randi() % PassengerBody.DYES.size()], clip,
			1.0 if clip == "walk" else 0.3, rng.randf())
