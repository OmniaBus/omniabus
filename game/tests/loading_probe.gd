# Loading probe: starts the Linz region like the menu does (loading screen, background load) or,
# with `-- sync`, the old way (scene loaded directly, region loaded in _ready), and prints the
# total time and the frame times while loading. On a display, `-- shots=<dir>` saves the loading
# screen at a few progress steps.
# Run: godot [--headless] --path game --script res://tests/loading_probe.gd [-- sync] [-- shots=/tmp/x]
extends SceneTree

var _sync := false
var _shots := ""
var _t0 := 0
var _last := 0
var _frames: PackedFloat32Array = []
var _texts: PackedStringArray = []  # loading screen text shown in each frame (what the frame did)
var _shot_at := [0.03, 0.2, 0.5, 0.8, 0.95]
var _started := false
var _done_frames := -1


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg == "sync":
			_sync = true
		elif arg.begins_with("shots="):
			_shots = arg.trim_prefix("shots=")
			DirAccess.make_dir_recursive_absolute(_shots)
	change_scene_to_file("res://menu/main_menu.tscn")


func _process(_d: float) -> bool:
	var now := Time.get_ticks_usec()
	if not _started:
		if current_scene == null:
			return false
		_started = true
		# OMNIABUS_WORLD_SOURCE + OMNIABUS_START=line:<id>/<relation> (ADR 0019 §4.1); without a start
		# place the region spawn of OMNIABUS_TILE (synthetic fixtures).
		var place := StoreStart.from_env()
		print("start place: %s" % [place if not place.is_empty() else "region spawn"])
		_t0 = now
		_last = now
		if _sync:
			root.get_node("Game").start_place = place
			change_scene_to_file("res://linz.tscn")
		else:
			root.get_node("Game").start_at(place)
		return false
	_frames.append((now - _last) / 1000.0)
	_last = now
	var game := root.get_node("Game")
	var screen := root.get_node_or_null("LoadingScreen")
	_texts.append(screen.text if screen else "")
	if screen and not _shots.is_empty() and not _shot_at.is_empty() and screen.fraction >= _shot_at[0]:
		var name := "%s/loading_%02d.png" % [_shots, roundi(screen.fraction * 100)]
		root.get_viewport().get_texture().get_image().save_png(name)
		print("saved %s (%s)" % [name, screen.text])
		while not _shot_at.is_empty() and screen.fraction >= _shot_at[0]:
			_shot_at.pop_front()
	var ready: bool = current_scene != null and current_scene.has_node("TileWorld") and not game.loading
	if ready and _done_frames < 0:
		_done_frames = _frames.size()
		_report((now - _t0) / 1000.0)
	if _done_frames >= 0 and _frames.size() > _done_frames + 30:
		if not _shots.is_empty():
			root.get_viewport().get_texture().get_image().save_png(_shots + "/world.png")
		quit(0)
	return false


func _report(total_ms: float) -> void:
	var sorted := _frames.duplicate()
	sorted.sort()
	var n := sorted.size()
	var sum := 0.0
	var over := 0
	for f in _frames:
		sum += f
		if f > 33.4:
			over += 1
	print("LOAD %s: %.0f ms, %d frames, mean %.1f ms (%.0f fps), median %.1f ms, p95 %.1f ms, max %.1f ms, %d frames > 33 ms"
		% ["sync" if _sync else "background", total_ms, n, sum / maxf(n, 1), 1000.0 * n / maxf(sum, 1.0),
		sorted[n / 2] if n > 0 else 0.0, sorted[mini(n - 1, int(n * 0.95))] if n > 0 else 0.0,
		sorted[n - 1] if n > 0 else 0.0, over])
	var slow := []
	for i in _frames.size():
		if _frames[i] > 33.4:
			slow.append("#%d %.0f ms after '%s'" % [i, _frames[i], _texts[i - 1] if i > 0 else ""])
	print("slow frames:\n  ", "\n  ".join(slow))
