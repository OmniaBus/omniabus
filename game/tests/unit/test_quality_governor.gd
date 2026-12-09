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


func test_custom_steps_to_medium() -> void:
	var g := QualityGovernor.new()
	assert_eq(_run(g, 20.0, 30.0, "custom"), ["medium"])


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
