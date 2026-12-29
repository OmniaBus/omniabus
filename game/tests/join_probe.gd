# Frame times while tiles join and leave the scene: the bus glides along route 0 at a fixed speed
# (kinematic, no autopilot that could get stuck: every run covers the same metres), the region
# streams as when driving, and every frame is logged with the main-thread streaming steps that
# ran in it (FrameSteps). Run on a display: tools/join_probe.sh (see there for the environment).
#   JOIN_SPEED=<m/s>     glide speed (default 12)
#   JOIN_LEGS=<n>        one-way passes: 1 = to the end (default), 2 = there and back, …; memory
#                        is printed at every turn (growth over a long drive)
#   JOIN_MAX_M=<m>       turn (or stop) after this distance along the route instead of its end
#   JOIN_OUT=<file>      per-frame CSV: time, m, frame ms and its split: nodes' process, flush
#                        (deferred calls, freeing) up to the draw, the draw (CPU), nodes' physics
#                        process, the rest (physics server, RenderingServer sync = render calls
#                        queued by worker threads, input, swap), physics steps, Godot's physics
#                        time (nodes + server); gpu, tiles, steps (FrameSteps: what=ms). Columns =
#                        the "slow:" lines.
#   JOIN_LEAVE=<n>       leave to the menu while the n-th tile join after the start is running
#                        (test for freeing a scene during a join), then quit
# The summary line "join probe: …" has the worst frame, the 99th percentile and the frames over
# 33 / 50 / 100 ms of the glide (the settle phase after loading is not counted).
extends SceneTree

const SETTLE_FRAMES := 60
const HEADER := "t_s;route_m;frame_ms;nodes_ms;flush_ms;draw_ms;phys_nodes_ms;rest_ms;phys_steps;physics_ms;gpu_ms;tiles;steps"

var _scene: Node
var _world: Node
var _speed := 12.0
var _legs := 1
var _max_m := INF
var _d := 0.0
var _dir := 1.0
var _turns := 0
var _driven := 0.0  # m over all legs
var _settled := 0
var _last_us := 0
var _t0 := 0
var _frames: PackedFloat32Array = PackedFloat32Array()
var _rows: PackedStringArray = PackedStringArray()
var _worst: Array = []  # [ms, row] of the slowest frames
var _leave_after := -1
var _joins := 0
var _was_building := false
var _left := false
var _leave_frames := 0
var _route_len := 0.0
var _pre_us := 0  # RenderingServer.frame_pre_draw of the last frame
var _post_us := 0  # frame_post_draw
var _start_us := 0  # this script's _process of the last frame (start of the scene process)
var _marks: Array = []  # [first, last] Mark: the nodes' process and physics process between them


## Runs first (or last) in the process and physics process of all nodes: brackets their time.
class Mark extends Node:
	var first: Mark  # null on the first mark itself
	var at := 0  # usec of the last _process
	var phys_at := 0
	var phys_ms := 0.0  # (last mark) the nodes' physics process, summed over the steps since the probe took it
	var phys_steps := 0

	func _process(_d: float) -> void:
		at = Time.get_ticks_usec()

	func _physics_process(_d: float) -> void:
		phys_at = Time.get_ticks_usec()
		if first:
			phys_ms += (phys_at - first.phys_at) / 1000.0
			phys_steps += 1


func _initialize() -> void:
	_speed = float(OS.get_environment("JOIN_SPEED")) if OS.has_environment("JOIN_SPEED") else 12.0
	_legs = maxi(1, int(OS.get_environment("JOIN_LEGS"))) if OS.has_environment("JOIN_LEGS") else 1
	if OS.has_environment("JOIN_MAX_M"):
		_max_m = float(OS.get_environment("JOIN_MAX_M"))
	if OS.has_environment("JOIN_LEAVE"):
		_leave_after = int(OS.get_environment("JOIN_LEAVE"))
	FrameSteps.enabled = true
	for i in 2:
		var m := Mark.new()
		m.first = null if i == 0 else _marks[0]
		m.process_priority = -1000000 if i == 0 else 1000000
		m.process_physics_priority = m.process_priority
		m.process_mode = Node.PROCESS_MODE_ALWAYS
		root.add_child.call_deferred(m)
		_marks.append(m)
	RenderingServer.frame_pre_draw.connect(func() -> void: _pre_us = Time.get_ticks_usec())
	RenderingServer.frame_post_draw.connect(func() -> void: _post_us = Time.get_ticks_usec())
	change_scene_to_file("res://linz.tscn")


func _process(delta: float) -> bool:
	var now := Time.get_ticks_usec()
	var dt := (now - _last_us) / 1000.0
	_last_us = now
	# Last frame split: the nodes' process (between the marks), what follows up to the draw
	# (deferred calls, freeing queued nodes), the draw (CPU side), the nodes' physics process,
	# and the rest after the draw (physics server steps, input, swap).
	var last: Mark = _marks[1]
	var nodes := (last.at - (_marks[0] as Mark).at) / 1000.0
	var flush := (_pre_us - last.at) / 1000.0
	var draw := (_post_us - _pre_us) / 1000.0
	var phys := last.phys_ms
	var steps_n := last.phys_steps
	last.phys_ms = 0.0
	last.phys_steps = 0
	var seg := PackedFloat32Array([nodes, flush, draw, phys, (now - _post_us) / 1000.0 - phys, steps_n])
	_start_us = now
	var steps := FrameSteps.take()
	if _left:
		_leave_frames += 1
		if _leave_frames == 120:
			print("join probe: left to the menu during a join; %d frames later still running" % _leave_frames)
			quit()
		return false
	if _scene == null:
		var s := current_scene
		if s == null or not s.has_node("TileWorld") or s.get_node("TileWorld").loading:
			return false
		_scene = s
		_world = s.get_node("TileWorld")
		var bus: RigidBody3D = s.get_node("Bus")
		bus.external_control = true
		bus.brake = 1.0
		bus.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
		bus.freeze = true
		RenderingServer.viewport_set_measure_render_time(root.get_viewport_rid(), true)
		print("join probe: %s, %s, %dx%d, settings %s, %.1f m/s, %d leg(s)" % [RenderingServer.get_video_adapter_name(),
			root.get_node("Game").active_renderer(), root.size.x, root.size.y, root.get_node("Game").current_preset(),
			_speed, _legs])
		_memory("start")
		return false
	if _settled < SETTLE_FRAMES:
		_place(_d)
		if _world.stream_busy() or _world.ground_pending() or _world.ground_masks_pending() or _world.stream_status().downloading:
			_settled = 0
		else:
			_settled += 1
		if _settled == SETTLE_FRAMES:
			_t0 = now
		return false
	var building: bool = not _world._building.is_empty()
	if building and not _was_building:
		_joins += 1
		if _joins == _leave_after:
			print("join probe: leaving to the menu while %s joins" % _world._building)
			_left = true
			root.get_node("Game").to_menu()
			return false
	_was_building = building
	_d += _dir * _speed * delta
	_driven += _speed * delta
	var end := _place(_d)
	_log(dt, seg, steps)
	if end:
		_turns += 1
		_memory("turn %d at %.0f m" % [_turns, _d])
		if _turns >= _legs:
			_summary()
			quit()
			return false
		_dir = -_dir
	return false


## Puts the bus `d` m along route 0 (re-read every frame: it grows while tiles stream in). True
## at an end (route end, JOIN_MAX_M or, driving back, the start); `_d` is clamped there.
func _place(d: float) -> bool:
	var route: Dictionary = _world.tile.routes[0]
	var pts: Array = route.points
	var total := 0.0
	var a := 0
	var along := 0.0
	var found := false
	for i in pts.size() - 1:
		var seg := Vector2(pts[i + 1][0] - pts[i][0], pts[i + 1][2] - pts[i][2]).length()
		if not found and along + seg >= d:
			a = i
			found = true
		if not found:
			along += seg
		total += seg
	if not found:
		a = pts.size() - 2
		along = total - Vector2(pts[a + 1][0] - pts[a][0], pts[a + 1][2] - pts[a][2]).length()
	_route_len = total
	var p0 := Vector3(pts[a][0], pts[a][1], pts[a][2])
	var p1 := Vector3(pts[a + 1][0], pts[a + 1][1], pts[a + 1][2])
	var seg_len := maxf(Vector2(p1.x - p0.x, p1.z - p0.z).length(), 0.001)
	var at := p0.lerp(p1, clampf((d - along) / seg_len, 0.0, 1.0))
	var yaw := atan2(-(p1.x - p0.x), -(p1.z - p0.z)) + (PI if _dir < 0.0 else 0.0)
	(_scene.get_node("Bus") as Node3D).global_transform = Transform3D(Basis(Vector3.UP, yaw), at + Vector3.UP * 0.5)
	var open: bool = str(route.get("end", "end")) == "open"
	if _dir > 0.0 and (d >= minf(total, _max_m) and not open or d >= _max_m):
		_d = minf(d, minf(total, _max_m))
		return true
	if _dir < 0.0 and d <= 0.0:
		_d = 0.0
		return true
	return false


func _log(dt: float, seg: PackedFloat32Array, steps: Array) -> void:
	var vp := root.get_viewport_rid()
	_frames.append(dt)
	var parts := PackedStringArray()
	for s: Array in steps:
		parts.append("%s=%.1f" % [String(s[0]).replace(";", ","), s[1]])
	var row := "%.3f;%.1f;%.2f;%.2f;%.2f;%.2f;%.2f;%.2f;%d;%.2f;%.2f;%d;%s" % [(Time.get_ticks_usec() - _t0) / 1e6, _d, dt,
		seg[0], seg[1], seg[2], seg[3], seg[4], int(seg[5]), Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0,
		RenderingServer.viewport_get_measured_render_time_gpu(vp), _world.scene_set().size(), " ".join(parts)]
	_rows.append(row)
	if dt > 33.0:
		_worst.append([dt, row])


func _memory(what: String) -> void:
	print("join probe memory (%s): static %.0f MB, video %.0f MB, objects %d, nodes %d, resources %d, tiles %d" % [what,
		OS.get_static_memory_usage() / 1048576.0, Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0,
		Performance.get_monitor(Performance.OBJECT_COUNT), Performance.get_monitor(Performance.OBJECT_NODE_COUNT),
		Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT), _world.scene_set().size()])


func _summary() -> void:
	var sorted := _frames.duplicate()
	sorted.sort()
	var n := sorted.size()
	var over := func(ms: float) -> int: return n - sorted.bsearch(ms, false)
	var total := 0.0
	for f in sorted:
		total += f
	print("join probe: %d frames over %.0f m in %.1f s (%d joins): mean %.1f ms, p50 %.1f, p99 %.1f, worst %.1f, >33 ms %d, >50 ms %d, >100 ms %d"
		% [n, _driven, (Time.get_ticks_usec() - _t0) / 1e6, _joins, total / maxi(n, 1),
		sorted[n / 2], sorted[mini(n - 1, int(n * 0.99))], sorted[n - 1], over.call(33.0), over.call(50.0), over.call(100.0)])
	_worst.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	print("  slow: " + HEADER)
	for w: Array in _worst.slice(0, 12):
		print("  slow: " + String(w[1]))
	var out := OS.get_environment("JOIN_OUT")
	if not out.is_empty():
		var f := FileAccess.open(out, FileAccess.WRITE)
		f.store_line(HEADER)
		for r in _rows:
			f.store_line(r)
