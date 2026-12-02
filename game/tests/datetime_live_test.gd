# Changing the date/time in the settings applies immediately (sun, sky, season), also while
# the game is paused. Run: godot --headless --path game --script res://tests/datetime_live_test.gd
# Writes user://settings.cfg: run it with XDG_DATA_HOME=/tmp/<dir>/xdg so the real settings stay untouched.
extends SceneTree

var _step := 0
var _t := 0
var _fail := 0
var _saved := {}
var _had_file := false


func _initialize() -> void:
	_had_file = FileAccess.file_exists(_settings_path())
	change_scene_to_file("res://main.tscn")


func _settings_path() -> String:
	return "user://settings.cfg"


func _process(_d: float) -> bool:
	_t += 1
	if _t == 10 and _step == 0:
		_step = 1
		var game := root.get_node("Game")
		var clock := current_scene.get_node("SkyClock")
		_saved = game.settings.duplicate()
		_ok(clock.unix_utc > 0.0, "clock running")

		game.set_setting("fixed_time", "2026-06-21T12:00:00")
		game.set_setting("time_mode", "fixed")
		var summer := _snapshot(clock)
		_ok(summer.elev > 60.0, "summer noon: sun high (%.1f deg)" % summer.elev)
		_ok(summer.leaves > 0.99, "summer: trees in leaf")
		_ok(summer.night < 0.01, "summer noon: no night")
		_ok(clock.local_time_text().contains("21.06. 12:00"), "clock reads 21.06. 12:00 (%s)" % clock.local_time_text())

		paused = true  # the pause menu is where settings are changed in the world
		game.set_setting("fixed_time", "2026-12-21T17:00:00")
		var winter := _snapshot(clock)
		_ok(winter.elev < -5.0, "winter evening: sun below horizon (%.1f deg)" % winter.elev)
		_ok(winter.leaves < 0.01 and winter.dormant > 0.99, "winter: bare trees, dormant grass")
		_ok(winter.night > 0.9, "winter evening: night level up (%.2f)" % winter.night)
		_ok(winter.sun_y < 0.0 and summer.sun_y > 0.5, "sun light direction follows (summer %.2f, winter %.2f)" % [summer.sun_y, winter.sun_y])
		_ok(clock.local_time_text().contains("21.12. 17:00"), "clock reads 21.12. 17:00 (%s)" % clock.local_time_text())

		# A small change within the same sun-movement threshold must still apply.
		game.set_setting("fixed_time", "2026-12-21T17:01:00")
		_ok(clock.local_time_text().contains("17:01"), "one-minute change applies (%s)" % clock.local_time_text())

		# Unrelated settings must not reset the running clock.
		clock.unix_utc += 600.0
		var before: float = clock.unix_utc
		game.set_setting("msaa", 2)
		_ok(clock.unix_utc == before, "unrelated setting keeps the clock")

		# Back to real time: the clock jumps to now.
		game.set_setting("time_mode", "real")
		var now := Time.get_unix_time_from_system()
		_ok(absf(clock.unix_utc - now) < 5.0, "real-time mode returns to the current time")

		# Editing the fixed time while in real mode leaves the running clock alone (the settings
		# panel sets fixed_time first, then time_mode).
		clock.unix_utc += 600.0
		before = clock.unix_utc
		game.set_setting("fixed_time", "2026-03-01T09:00:00")
		_ok(clock.unix_utc == before, "fixed_time edit in real mode keeps the clock")
		game.set_setting("time_mode", "fixed")
		_ok(clock.local_time_text().contains("01.03. 09:00"), "switching to fixed applies it (%s)" % clock.local_time_text())

		# F6 / F7 jump by an hour and refresh at once.
		var elev_before: float = clock.sun_elevation
		var f7 := InputEventKey.new()
		f7.physical_keycode = KEY_F7
		f7.pressed = true
		clock._unhandled_input(f7)
		_ok(clock.local_time_text().contains("10:00") and clock.sun_elevation != elev_before, "F7 moves the sun by an hour right away")

		# Restore the user's settings.
		for key in _saved:
			game.settings[key] = _saved[key]
		if _had_file:
			game.save_settings()
		else:
			DirAccess.remove_absolute(ProjectSettings.globalize_path(_settings_path()))
		print("DATETIME LIVE TEST ", "PASSED" if _fail == 0 else "FAILED")
		quit(_fail)
	return false


func _snapshot(clock: Node) -> Dictionary:
	var sun := current_scene.get_node("Sun") as DirectionalLight3D
	return {
		"elev": clock.sun_elevation,
		"night": clock.night_level,
		"leaves": clock.season.leaves,
		"dormant": clock.season.dormant,
		"sun_y": (sun.global_transform.basis.z).y,  # light looks along -z: z points to the sun
	}


func _ok(c: bool, w: String) -> void:
	print("  [%s] %s" % [" ok " if c else "FAIL", w])
	if not c:
		_fail += 1
