# Measures what the renderer draws at a few spots along route 0 (primitives, draw calls,
# GPU time). Run on a display: tools/perf_probe.sh [tile_dir]
extends SceneTree

# Fractions along the route (0.55: tree-lined avenue, 0.735: spruce group). OMNIABUS_PERF_SPOTS
# ("0.7,0.8") measures other spots.
const SPOTS := [0.05, 0.35, 0.55, 0.65, 0.95]
var _spots: Array = SPOTS
var _frame := 0
var _spot := -1
var _bus: Node3D
var _cam: Camera3D
var _route: Array
var _acc := {}
var _world: Node


func _initialize() -> void:
	var env := OS.get_environment("OMNIABUS_PERF_SPOTS")
	if not env.is_empty():
		_spots = Array(env.split(",", false)).map(func(f: String) -> float: return f.to_float())
	change_scene_to_file("res://linz.tscn")


func _process(_d: float) -> bool:
	if _bus == null:
		var scene := current_scene
		if scene == null or not scene.has_node("TileWorld"):
			return false
		_bus = scene.get_node("Bus")
		_bus.external_control = true
		_bus.brake = 1.0
		_cam = scene.get_node("Camera")
		_world = scene.get_node("TileWorld")
		_route = _world.tile.routes[0].points
		RenderingServer.viewport_set_measure_render_time(root.get_viewport_rid(), true)
		_next()
		return false
	if _world.ground_masks_pending():  # their strips and read-backs would count in the first spots
		_frame = 0
		return false
	_frame += 1
	if _frame > 60:
		_acc.prims = _acc.get("prims", 0) + RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
		_acc.draws = _acc.get("draws", 0) + RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
		_acc.gpu = _acc.get("gpu", 0.0) + RenderingServer.viewport_get_measured_render_time_gpu(root.get_viewport_rid())
		_acc.n = _acc.get("n", 0) + 1
	if _frame >= 180:
		print("spot %.0f%%: %7.0f k triangles, %4.0f draw calls, GPU %.1f ms" % [
			_spots[_spot] * 100, _acc.prims / _acc.n / 1000.0, float(_acc.draws) / _acc.n, _acc.gpu / _acc.n])
		_next()
	return false


func _next() -> void:
	_spot += 1
	_frame = 0
	_acc = {}
	if _spot >= _spots.size():
		quit()
		return
	var i := int(_spots[_spot] * (_route.size() - 1))
	var p: Array = _route[i]
	var q: Array = _route[mini(i + 1, _route.size() - 1)]
	var heading := atan2(-(q[0] - p[0]), -(q[2] - p[2]))
	_bus.global_transform = Transform3D(Basis(Vector3.UP, heading), Vector3(p[0], p[1] + 0.5, p[2]))
