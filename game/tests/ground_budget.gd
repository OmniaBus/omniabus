# Budget probe of the constrained ground (ADR 0018 stage 3): starts the region like the menu does
# (background load), then reports the load time, video memory, resident memory, and the frame
# times at spots along route 0 (bus parked, chase camera). Compare a run with
# OMNIABUS_DEBUG_NO_GROUND=1 (today's terrain + road meshes) against one without.
# Run on a display: tools/ground_budget.sh [tile_dir]   (OMNIABUS_PERF_SPOTS="0.1,0.5" = other spots)
extends SceneTree

const SPOTS := [0.05, 0.2, 0.35, 0.5, 0.65, 0.8, 0.95]
const SETTLE := 90  # frames after a jump before measuring (streaming, masks)
const MEASURE := 120  # frames measured per spot

var _spots: Array = SPOTS
var _t0 := 0
var _started := false
var _loaded := false
var _world: Node
var _bus: Node3D
var _route: Array
var _spot := -1
var _frame := 0
var _acc := {}
var _total := {}


func _initialize() -> void:
	var env := OS.get_environment("OMNIABUS_PERF_SPOTS")
	if not env.is_empty():
		_spots = Array(env.split(",", false)).map(func(f: String) -> float: return f.to_float())
	change_scene_to_file("res://menu/main_menu.tscn")


static func rss_mb() -> float:
	var f := FileAccess.open("/proc/self/status", FileAccess.READ)
	if f == null:
		return -1.0
	while not f.eof_reached():  # procfs files report length 0: read line by line
		var line := f.get_line()
		if line.begins_with("VmRSS:"):
			return line.trim_prefix("VmRSS:").strip_edges().split(" ")[0].to_float() / 1024.0
	return -1.0


static func vram_mb() -> Array:
	return [RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED) / 1048576.0,
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_BUFFER_MEM_USED) / 1048576.0,
		RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TEXTURE_MEM_USED) / 1048576.0]


func _process(_delta: float) -> bool:
	var game := root.get_node("Game")
	if not _started:
		if current_scene == null:
			return false
		_started = true
		# OMNIABUS_WORLD_SOURCE + OMNIABUS_START=line:<id>/<relation> (ADR 0019 §4.1); without a start
		# place the region spawn of OMNIABUS_TILE (synthetic fixtures).
		var place := StoreStart.from_env()
		print("start place: %s" % [place if not place.is_empty() else "region spawn"])
		_t0 = Time.get_ticks_usec()
		game.start_at(place)
		return false
	if not _loaded:
		if current_scene == null or not current_scene.has_node("TileWorld") or game.loading:
			return false
		_loaded = true
		print("BUDGET load %.0f ms" % ((Time.get_ticks_usec() - _t0) / 1000.0))
		_world = current_scene.get_node("TileWorld")
		_bus = current_scene.get_node("Bus")
		_bus.external_control = true
		_bus.brake = 1.0
		_route = _world.tile.routes[0].points
		RenderingServer.viewport_set_measure_render_time(root.get_viewport_rid(), true)
		_next()
		return false
	if _world.ground_masks_pending():
		_frame = 0
		return false
	_frame += 1
	if _frame > SETTLE:
		# Main-thread CPU per frame: process + physics + render submission (frames may be capped).
		_acc.cpu = _acc.get("cpu", 0.0) + (Performance.get_monitor(Performance.TIME_PROCESS)
			+ Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS)) * 1000.0 \
			+ RenderingServer.viewport_get_measured_render_time_cpu(root.get_viewport_rid())
		_acc.gpu = _acc.get("gpu", 0.0) + RenderingServer.viewport_get_measured_render_time_gpu(root.get_viewport_rid())
		_acc.prims = _acc.get("prims", 0) + RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
		_acc.n = _acc.get("n", 0) + 1
	if _frame >= SETTLE + MEASURE:
		var n: int = _acc.n
		print("BUDGET spot %.0f%%: CPU %.2f ms, GPU %.2f ms, %.0f k triangles" % [
			_spots[_spot] * 100, _acc.cpu / n, _acc.gpu / n, _acc.prims / n / 1000.0])
		for k in ["cpu", "gpu"]:
			_total[k] = _total.get(k, 0.0) + _acc[k] / n
		_next()
	return false


func _next() -> void:
	var v := vram_mb()
	print("BUDGET memory: RSS %.0f MB, video %.0f MB (buffers %.0f, textures %.0f)" % [rss_mb(), v[0], v[1], v[2]])
	_spot += 1
	_frame = 0
	_acc = {}
	if _spot >= _spots.size():
		print("BUDGET mean over %d spots: CPU %.2f ms, GPU %.2f ms" % [_spots.size(),
			_total.cpu / _spots.size(), _total.gpu / _spots.size()])
		quit()
		return
	var i := int(_spots[_spot] * (_route.size() - 1))
	var p: Array = _route[i]
	var q: Array = _route[mini(i + 1, _route.size() - 1)]
	var heading := atan2(-(q[0] - p[0]), -(q[2] - p[2]))
	_bus.global_transform = Transform3D(Basis(Vector3.UP, heading), Vector3(p[0], p[1] + 0.5, p[2]))
	_bus.linear_velocity = Vector3.ZERO
	_bus.angular_velocity = Vector3.ZERO
