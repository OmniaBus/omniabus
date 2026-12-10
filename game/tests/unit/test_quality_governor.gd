extends "res://tests/framework/test_case.gd"
## QualityGovernor (core/quality_governor.gd): automatic preset step-down from the GPU time.


## Feeds `seconds` of 60 fps frames with GPU time `gpu_ms`; returns every non-empty decision.
func _run(g: QualityGovernor, seconds: float, gpu_ms: float, preset: String) -> Array:
	var out := []
	for i in roundi(seconds * 60.0):
		var r := g.feed(1.0 / 60.0, gpu_ms, preset)
		if not r.is_empty():
			out.append(r)
	return out


func test_fast_gpu_keeps_the_preset() -> void:
	var g := QualityGovernor.new()
	assert_eq(_run(g, 60.0, 12.0, "ultra"), [])
	assert_near(g.last_median_ms, 12.0, 0.01)


func test_slow_gpu_steps_down_once_per_window() -> void:
	var g := QualityGovernor.new()
	var w := QualityGovernor.WARMUP + QualityGovernor.WINDOW
	assert_eq(_run(g, w - 0.5, 39.0, "ultra"), [], "nothing before warm-up + one window")
	assert_eq(_run(g, 1.0, 39.0, "ultra"), ["high"])
	assert_near(g.last_median_ms, 39.0, 0.01)
	assert_eq(_run(g, w - 0.5, 37.0, "high"), [], "a new warm-up after a step")
	assert_eq(_run(g, 1.0, 37.0, "high"), ["medium"])
	assert_eq(_run(g, w + 0.5, 25.0, "medium"), ["low"])
	assert_eq(_run(g, 3.0 * w, 25.0, "low"), [], "never below low")


func test_custom_steps_to_the_preset_below_it() -> void:
	var g := QualityGovernor.new()
	assert_eq(_run(g, 20.0, 30.0, "custom:medium"), ["medium"])
	assert_eq(_run(g, 40.0, 30.0, "custom:"), [], "no preset below the mix: keep it")


## The custom step target never raises a value (round-2 review: a mix below medium went up).
func test_preset_below_custom_never_raises() -> void:
	var g := game()
	var saved: Dictionary = g.settings.duplicate()
	g.settings.merge(g.PRESETS.ultra, true)
	g.settings.ssao = false
	assert_eq(g.preset_below_custom(), "high" if not g.PRESETS.high.ssao else "medium", "ultra without SSAO")
	g.settings.merge(g.PRESETS.low, true)
	g.settings.shadows = 1
	assert_eq(g.preset_below_custom(), "low", "low plus shadows")
	g.settings.merge(g.PRESETS.low, true)
	g.settings.render_scale = 0.5
	assert_eq(g.preset_below_custom(), "", "below low: nothing to step to")
	g.settings.merge(g.PRESETS.medium, true)
	g.settings.aa_post = "fxaa"
	assert_eq(g.preset_below_custom(), "medium", "fxaa is above medium's off")
	g.settings = saved


func test_median_ignores_short_spikes() -> void:
	var g := QualityGovernor.new()
	_run(g, QualityGovernor.WARMUP, 10.0, "high")
	var out := []
	for i in roundi(QualityGovernor.WINDOW * 60.0) + 1:
		var r := g.feed(1.0 / 60.0, 80.0 if i % 5 == 0 else 10.0, "high")  # every 5th frame a spike
		if not r.is_empty():
			out.append(r)
	assert_eq(out, [])


func test_unmeasured_frames_and_reset() -> void:
	var g := QualityGovernor.new()
	assert_eq(_run(g, 30.0, 0.0, "ultra"), [], "no GPU time (headless): no decision")
	_run(g, QualityGovernor.WARMUP + QualityGovernor.WINDOW - 1.0, 40.0, "ultra")
	g.reset()
	assert_eq(_run(g, QualityGovernor.WARMUP + 0.5, 40.0, "ultra"), [], "reset starts a new warm-up")


func test_notice_names_preset_and_time() -> void:
	var t := QualityGovernor.notice("Mittel", 38.6)
	assert_true(t.contains("Mittel") and t.contains("39 ms"), t)


## Game.auto_quality_active: only while a loaded world is driven, never in tool runs, while paused
## or under an env override of a graphics value.
func test_game_runs_the_governor_only_while_driving() -> void:
	var g := game()
	var saved := {"auto": g.settings.auto_quality, "tool": g._tool_run, "env": g._env_original.duplicate(),
		"scene": tree.current_scene}
	var scene := Node.new()
	var script := GDScript.new()
	script.source_code = "extends Node\nvar loading := false\n"
	script.reload()
	var world: Node = script.new()
	world.name = "TileWorld"
	scene.add_child(world)
	add_to_tree(scene)
	tree.current_scene = scene
	g.settings.auto_quality = true
	g._env_original = {}
	g._tool_run = false
	assert_true(g.auto_quality_active(), "a loaded world")
	world.loading = true
	assert_false(g.auto_quality_active(), "world still loading")
	world.loading = false
	g._tool_run = true
	assert_false(g.auto_quality_active(), "tool run / headless")
	g._tool_run = false
	g._env_original = {"msaa": 4}
	assert_false(g.auto_quality_active(), "OMNIABUS_SETTINGS holds a graphics value")
	g._env_original = {"vsync": true}
	assert_true(g.auto_quality_active(), "a non-graphics override does not count")
	g.settings.auto_quality = false
	assert_false(g.auto_quality_active(), "switched off")
	g.settings.auto_quality = true
	tree.current_scene = null
	assert_false(g.auto_quality_active(), "no scene")
	tree.current_scene = saved.scene
	g.settings.auto_quality = saved.auto
	g._tool_run = saved.tool
	g._env_original = saved.env
