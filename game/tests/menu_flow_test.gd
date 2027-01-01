# Menu flow: Fahren → a line → first direction → bus page → Losfahren, then the pause menu.
# Needs a world source with that line (ADR 0019 §4.1: OMNIABUS_WORLD_SOURCE=file:///<CDN dir>).
# MENU_FLOW_SEARCH / MENU_FLOW_REF pick the line (default "Jäger im Tal" / "38"; the importer's
# mini-CDN fixture: "Westend" / "99"). On a display it saves screenshots to /tmp/ob_menu_*.png.
# Run: godot --path game --script res://tests/menu_flow_test.gd
extends SceneTree

var _step := 0
var _t := 0
var _fail := 0
var _target := {}
var _loaded_at := 0
var _go_msec := 0
var _wait_since := 0


func _initialize() -> void:
	change_scene_to_file("res://menu/main_menu.tscn")


func _process(_d: float) -> bool:
	_t += 1
	match _step:
		0:
			# The menu syncs in the background: open the picker once that sync is over (online, or
			# failed with an error), so a slow or real source is no different from a local one.
			if _t == 1:
				_wait_since = Time.get_ticks_msec()
			var st: Dictionary = WorldData.current().state()
			# A profile synced a moment ago is not synced again (main_menu.check_data).
			var recent: bool = st.has_data and int(st.last_sync) > 0
			var settled: bool = not st.syncing and (st.online or recent or not str(st.error).is_empty()) \
					and WorldData.current().catalogue_source() != null
			if _t < 30 or (not settled and not _waited_too_long(120000)):
				return false
			_ok(settled, "map data synced (%s)" % ("online" if st.online else str(st.error)))
			current_scene.open_lines()
			_step = 10
			_t = 0
			_wait_since = Time.get_ticks_msec()
		10:
			# The catalogue loads in the background.
			if menu_picker().shown.is_empty() and not _waited_too_long(60000):
				return false
			var picker: Control = menu_picker()
			picker.search.text = _env("MENU_FLOW_SEARCH", "Jäger im Tal")
			picker.refresh_lines()
			var ref := _env("MENU_FLOW_REF", "38")
			_ok(not picker.shown.is_empty() and picker.shown[0].ref == ref, "search finds line %s" % ref)
			picker.lines_list.select(0)
			var page: Control = picker.open_selected()
			_target = page.start_place()
			_ok(_target.kind == "line" and _target.ref == ref, "line %s start place" % ref)
			_shot("1_menu")
			var bus_page: Control = page.go_on()
			_ok(bus_page != null, "line %s is drivable" % ref)
			bus_page.go()
			_go_msec = Time.get_ticks_msec()
			_next()
		1:
			# The world loads in the background behind the loading screen.
			if _t == 3:
				_ok(root.has_node("LoadingScreen"), "loading screen shown")
				_ok(root.get_node("Game").loading, "loading in the background")
			if root.get_node("Game").loading:
				if _t == 20:
					_shot("1b_loading")
				if Time.get_ticks_msec() - _go_msec > 180000:  # far beyond the ~10 s a region takes
					_ok(false, "region loaded in time")
					quit(1)
				_loaded_at = _t
			elif _t == _loaded_at + 120:
				_ok(not root.has_node("LoadingScreen") or root.get_node("LoadingScreen").is_queued_for_deletion(),
					"loading screen gone")
				_ok(not paused, "running after the load")
				_ok(root.get_node("Game").start_place.get("variant", 0) == _target.variant, "started on the chosen direction")
				_ok(current_scene.has_node("PauseMenu"), "pause menu installed")
				_shot("2_world")
				var esc := InputEventKey.new()
				esc.physical_keycode = KEY_ESCAPE
				esc.pressed = true
				root.push_input(esc)
				_next()
		2:
			if _t == 20:
				_ok(paused, "Esc pauses the game")
				_shot("3_pause")
				var esc := InputEventKey.new()
				esc.physical_keycode = KEY_ESCAPE
				esc.keycode = KEY_ESCAPE
				esc.pressed = true
				root.push_input(esc)
			if _t == 30:
				_ok(not paused, "Esc again resumes")
				print("MENU FLOW TEST ", "PASSED" if _fail == 0 else "FAILED")
				quit(_fail)
	return false


func _waited_too_long(msec: int) -> bool:
	return Time.get_ticks_msec() - _wait_since > msec


func _next() -> void:
	_step = 1 if _step == 10 else _step + 1
	_t = 0


static func _env(name: String, fallback: String) -> String:
	return OS.get_environment(name) if OS.has_environment(name) else fallback


func menu_picker() -> Control:
	return current_scene._lines


func _ok(c: bool, what: String) -> void:
	print("  [%s] %s" % [" ok " if c else "FAIL", what])
	if not c:
		_fail += 1


func _shot(name: String) -> void:
	if DisplayServer.get_name() != "headless":
		root.get_viewport().get_texture().get_image().save_png("/tmp/ob_menu_%s.png" % name)
