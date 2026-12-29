extends CanvasLayer
## Live performance overlay (top right), off by default. F2 toggles it (setting `perf_overlay`; tools:
## OMNIABUS_SETTINGS="perf_overlay=1"), F4 cycles anti-aliasing modes (saved as
## the settings msaa + aa_post, like the settings screen).
## Shows FPS, frame times over the last second, CPU/GPU render time and draw calls.

const UPDATE_INTERVAL := 0.25  # s

## Anti-aliasing settings cycled with F4: [msaa, aa_post] (values of Game.settings).
const AA_CYCLE := [[0, "off"], [0, "fxaa"], [0, "taa"], [2, "off"], [4, "off"], [4, "fxaa"]]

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
	Game.settings_changed.connect(_apply_setting)
	_apply_setting()


func _apply_setting() -> void:
	visible = Game.settings.perf_overlay
	if visible:  # render times are only collected when requested (never switched off: Game measures too)
		RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey and event.pressed and not event.echo):
		return
	match event.physical_keycode:
		KEY_F2:
			Game.set_setting("perf_overlay", not visible)
		KEY_F4:
			var game := get_node("/root/Game")
			# FSR 2 brings its own temporal AA: a TAA step would change nothing on screen.
			var taa_ok: bool = game.supports_advanced_effects() and game.effective_graphics().upscaler != "fsr2"
			var next := next_aa(int(game.settings.msaa), String(game.settings.aa_post), taa_ok)
			game.set_settings({"msaa": next[0], "aa_post": next[1]})


## The F4 step after the setting pair (msaa, aa_post): the next entry of AA_CYCLE (TAA only where
## the renderer has it); a pair not in the cycle goes on with its first entry that has more MSAA.
static func next_aa(msaa: int, aa_post: String, taa_supported: bool) -> Array:
	var cycle := AA_CYCLE.filter(func(e: Array) -> bool: return taa_supported or e[1] != "taa")
	var at := cycle.find([msaa, aa_post])
	if at >= 0:
		return cycle[(at + 1) % cycle.size()]
	for e in cycle:
		if e[0] > msaa:
			return e
	return cycle[0]


## What the viewport really does, e.g. "MSAA 4× + FXAA", "TAA", "FSR 2", "aus".
static func aa_label(vp: Viewport) -> String:
	var parts: PackedStringArray = []
	match vp.msaa_3d:
		Viewport.MSAA_2X: parts.append("MSAA 2×")
		Viewport.MSAA_4X: parts.append("MSAA 4×")
		Viewport.MSAA_8X: parts.append("MSAA 8×")
	match vp.screen_space_aa:
		Viewport.SCREEN_SPACE_AA_FXAA: parts.append("FXAA")
		Viewport.SCREEN_SPACE_AA_SMAA: parts.append("SMAA")
	if vp.scaling_3d_mode == Viewport.SCALING_3D_MODE_FSR2:
		parts.append("FSR 2")  # temporal AA of its own (Godot ignores use_taa then)
	elif vp.use_taa:
		parts.append("TAA")
	return " + ".join(parts) if not parts.is_empty() else "aus"


func _process(delta: float) -> void:
	if not visible:
		_frame_times.clear()
		_last_ticks = 0
		return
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
	if _since_update < UPDATE_INTERVAL:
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
	var vsync := ""
	if DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED:
		vsync = "  (VSync, %d Hz)" % roundi(DisplayServer.screen_get_refresh_rate())

	_label.text = "%d FPS%s\nFrame %.1f ms  (max %.1f ms)\nRender CPU %.1f ms  GPU %.1f ms\nDraw Calls %d\nKantenglättung: %s (F4)" % [
		Engine.get_frames_per_second(), vsync,
		avg_ms, worst_ms, cpu_ms, gpu_ms, draws, aa_label(get_viewport()),
	]
	var fps := Engine.get_frames_per_second()
	_label.modulate = Color(0.6, 1.0, 0.6) if fps >= 55 else (Color(1.0, 0.9, 0.4) if fps >= 30 else Color(1.0, 0.5, 0.45))
