extends CanvasLayer
## Live performance overlay (top right). F2 toggles it, F4 cycles anti-aliasing modes.
## Shows FPS, frame times over the last second, CPU/GPU render time and draw calls.

const UPDATE_INTERVAL := 0.25  # s

## Anti-aliasing modes cycled with F4: [name, MSAA, screen-space AA].
const AA_MODES := [
	["aus", Viewport.MSAA_DISABLED, Viewport.SCREEN_SPACE_AA_DISABLED],
	["FXAA", Viewport.MSAA_DISABLED, Viewport.SCREEN_SPACE_AA_FXAA],
	["SMAA", Viewport.MSAA_DISABLED, Viewport.SCREEN_SPACE_AA_SMAA],
	["MSAA 2x", Viewport.MSAA_2X, Viewport.SCREEN_SPACE_AA_DISABLED],
	["MSAA 4x", Viewport.MSAA_4X, Viewport.SCREEN_SPACE_AA_DISABLED],
	["MSAA 4x + SMAA", Viewport.MSAA_4X, Viewport.SCREEN_SPACE_AA_SMAA],
]

var _label: Label
var _frame_times: Array[float] = []  # real frame times (s) over the last second
var _last_ticks := 0
var _since_update := 0.0


func _ready() -> void:
	layer = 10
	_label = Label.new()
	_label.add_theme_font_size_override("font_size", 15)
	_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_label.add_theme_constant_override("outline_size", 6)
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_label.anchor_left = 1.0
	_label.anchor_right = 1.0
	_label.offset_left = -320
	_label.offset_right = -16
	_label.offset_top = 12
	add_child(_label)
	# GPU/CPU render timings are only collected when requested.
	RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey and event.pressed and not event.echo):
		return
	match event.physical_keycode:
		KEY_F2:
			visible = not visible
		KEY_F4:
			var next := (_aa_index() + 1) % AA_MODES.size()
			get_viewport().msaa_3d = AA_MODES[next][1]
			get_viewport().screen_space_aa = AA_MODES[next][2]


func _aa_index() -> int:
	var vp := get_viewport()
	for i in AA_MODES.size():
		if AA_MODES[i][1] == vp.msaa_3d and AA_MODES[i][2] == vp.screen_space_aa:
			return i
	return 0


func _process(delta: float) -> void:
	# Measure with the wall clock: Godot smooths `delta` by default, which
	# would hide stutter in the max value.
	var now := Time.get_ticks_usec()
	if _last_ticks > 0:
		_frame_times.append((now - _last_ticks) / 1000000.0)
	_last_ticks = now
	if _frame_times.is_empty():
		return
	var total := 0.0
	for t in _frame_times:
		total += t
	while total > 1.0 and _frame_times.size() > 1:
		total -= _frame_times.pop_front()

	_since_update += delta
	if not visible or _since_update < UPDATE_INTERVAL:
		return
	_since_update = 0.0

	var avg_ms := total / _frame_times.size() * 1000.0
	var worst_ms := 0.0
	for t in _frame_times:
		worst_ms = maxf(worst_ms, t * 1000.0)
	var rid := get_viewport().get_viewport_rid()
	var cpu_ms := RenderingServer.viewport_get_measured_render_time_cpu(rid)
	var gpu_ms := RenderingServer.viewport_get_measured_render_time_gpu(rid)
	var draws := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
	var physics_ms := Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0
	var vsync := ""
	if DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED:
		vsync = "  (VSync, %d Hz)" % roundi(DisplayServer.screen_get_refresh_rate())

	_label.text = "%d FPS%s\nFrame %.1f ms  (max %.1f ms)\nRender CPU %.1f ms  GPU %.1f ms\nPhysik %.1f ms   Draw Calls %d\nKantenglättung: %s (F4)" % [
		Engine.get_frames_per_second(), vsync,
		avg_ms, worst_ms, cpu_ms, gpu_ms, physics_ms, draws, AA_MODES[_aa_index()][0],
	]
	var fps := Engine.get_frames_per_second()
	_label.modulate = Color(0.6, 1.0, 0.6) if fps >= 55 else (Color(1.0, 0.9, 0.4) if fps >= 30 else Color(1.0, 0.5, 0.45))
