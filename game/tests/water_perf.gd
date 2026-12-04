# GPU cost of the water per water_quality at fixed camera views (no VSync). Run on a display:
# tools/water_perf.sh [tile_dir]. Views "x,z,height,yaw,pitch" (scene frame, height above the
# ground, yaw from north towards west) separated by ";" in WATER_PERF_VIEWS; the defaults look
# at the Danube next to line 38 in the Linz region (bank level and from 60 m up).
extends SceneTree

const Water := preload("res://world/water.gd")
const DEFAULT_VIEWS := "-560,-560,6,180,-6;-560,-560,60,-150,-25"
const CASES := ["off", 0, 1, 2]
const WARMUP := 60
const FRAMES := 120
var _views: Array = []
var _view := 0
var _case := -1
var _frame := 0
var _gpu := 0.0
var _scene: Node3D
var _results := {}


func _initialize() -> void:
	for v in OS.get_environment("WATER_PERF_VIEWS").split(";", false) if OS.has_environment("WATER_PERF_VIEWS") \
			else DEFAULT_VIEWS.split(";"):
		_views.append(Array(v.split(",")).map(func(f: String) -> float: return f.to_float()))
	change_scene_to_file("res://linz.tscn")


func _process(_d: float) -> bool:
	if _scene == null:
		if current_scene == null or not current_scene.has_node("TileWorld"):
			return false
		var world: Node = current_scene.get_node("TileWorld")
		if world.ground_masks_pending():
			return false
		_scene = current_scene
		_scene.get_node("Bus").external_control = true
		var cam: Camera3D = _scene.get_node("Camera")
		cam.set_process(false)
		cam.set_physics_process(false)
		for n in ["HUD", "PerfOverlay"]:
			var layer := _scene.get_node_or_null(n) as CanvasLayer
			if layer:
				layer.visible = false
		RenderingServer.viewport_set_measure_render_time(root.get_viewport_rid(), true)
		_next()
		return false
	_frame += 1
	if _frame > WARMUP:
		_gpu += RenderingServer.viewport_get_measured_render_time_gpu(root.get_viewport_rid())
	if _frame >= WARMUP + FRAMES:
		_results["%d/%s" % [_view, CASES[_case]]] = _gpu / FRAMES
		_next()
	return false


func _next() -> void:
	_frame = 0
	_gpu = 0.0
	_case += 1
	if _case >= CASES.size():
		_case = 0
		_view += 1
	if _view >= _views.size():
		for v in _views.size():
			var off: float = _results["%d/off" % v]
			var line := "view %d %s: water off %.1f ms" % [v, _views[v], off]
			for q in [0, 1, 2]:
				line += ", q%d %+.1f" % [q, _results["%d/%d" % [v, q]] - off]
			print(line)
		quit()
		return
	var v: Array = _views[_view]
	var p := Vector3(v[0], 0.0, v[1])
	var hit: Dictionary = _scene.get_world_3d().direct_space_state.intersect_ray(
		PhysicsRayQueryParameters3D.create(p + Vector3.UP * 5000.0, p + Vector3.DOWN * 5000.0))
	p.y = hit.position.y if hit.has("position") else 0.0
	var cam: Camera3D = _scene.get_node("Camera")
	cam.global_position = p + Vector3.UP * float(v[2])
	cam.global_basis = Basis.from_euler(Vector3(deg_to_rad(v[4]), deg_to_rad(v[3]), 0.0))
	var bus: RigidBody3D = _scene.get_node("Bus")
	bus.global_transform = Transform3D(Basis.IDENTITY, p + Vector3.UP * 0.5)
	bus.visible = false
	var c: Variant = CASES[_case]
	for n: MeshInstance3D in get_nodes_in_group(Water.GROUP):
		n.visible = not (c is String)
	if not c is String:
		Water.apply_quality(_scene, c)
