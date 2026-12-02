extends "res://tests/framework/test_case.gd"
## Game autoload (core/game.gd): settings defaults, presets, persistence, start time, apply_world.

const GAME_SCRIPT := preload("res://core/game.gd")
const PATH := "user://settings.cfg"

var _saved_settings := {}
var _saved_file: PackedByteArray
var _had_file := false
var _fresh: Node  # a Game instance outside the tree: no _ready, pure default settings


func before_each() -> void:
	_saved_settings = game().settings.duplicate()
	_had_file = FileAccess.file_exists(PATH)
	if _had_file:
		_saved_file = FileAccess.get_file_as_bytes(PATH)
	_fresh = GAME_SCRIPT.new()


func after_each() -> void:
	game().settings = _saved_settings
	game().apply_display()  # undo viewport changes of set_setting/apply_preset (no-op headless)
	if _had_file:
		var f := FileAccess.open(PATH, FileAccess.WRITE)
		f.store_buffer(_saved_file)
		f.close()
	elif FileAccess.file_exists(PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(PATH))
	_fresh.free()


func _expected_first_start() -> Dictionary:
	var d: Dictionary = _fresh.settings.duplicate()
	if RenderingServer.get_video_adapter_type() == RenderingDevice.DEVICE_TYPE_INTEGRATED_GPU:
		d.merge(GAME_SCRIPT.PRESETS.medium, true)
	return d


func test_defaults_are_the_high_preset() -> void:
	assert_eq(_fresh.current_preset(), "high")
	assert_eq(_fresh.settings.time_mode, "real")
	assert_eq(_fresh.settings.window_mode, "windowed")


func test_every_preset_is_recognised() -> void:
	for name: String in GAME_SCRIPT.PRESETS:
		_fresh.settings.merge(GAME_SCRIPT.PRESETS[name], true)
		assert_eq(_fresh.current_preset(), name)


func test_presets_cover_the_same_keys_and_exist_in_settings() -> void:
	var keys: Array = GAME_SCRIPT.PRESETS.high.keys()
	for name: String in GAME_SCRIPT.PRESETS:
		assert_eq(GAME_SCRIPT.PRESETS[name].keys(), keys, "keys of preset " + name)
		for key in keys:
			assert_true(_fresh.settings.has(key), "preset key %s is a setting" % key)


func test_changed_value_gives_custom() -> void:
	_fresh.settings.msaa = 2
	assert_eq(_fresh.current_preset(), "custom")


func test_bool_and_int_values_compare_like_numbers() -> void:
	# Settings read back from a ConfigFile may change int <-> float; bool compares as 0/1.
	_fresh.settings.merge(GAME_SCRIPT.PRESETS.medium, true)
	_fresh.settings.msaa = 2.0
	_fresh.settings.view_distance = 2000
	assert_eq(_fresh.current_preset(), "medium")


func test_missing_file_keeps_defaults() -> void:
	if FileAccess.file_exists(PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(PATH))
	var expected := _expected_first_start()
	_fresh.load_settings()
	assert_eq(_fresh.settings, expected)
	assert_false(FileAccess.file_exists(PATH), "loading does not create the file")


func test_set_setting_persists_and_emits() -> void:
	var emitted := [0]
	var on_changed := func() -> void: emitted[0] += 1
	game().settings_changed.connect(on_changed)
	game().set_setting("view_distance", 1500.0)
	game().settings_changed.disconnect(on_changed)
	assert_eq(emitted[0], 1, "settings_changed emitted once")
	_fresh.load_settings()
	assert_eq(_fresh.settings.view_distance, 1500.0, "value read back from disk")
	assert_eq(_fresh.settings.fixed_time, game().settings.fixed_time, "other values saved too")


func test_apply_preset_sets_values_and_persists() -> void:
	game().apply_preset("low")
	assert_eq(game().current_preset(), "low")
	_fresh.load_settings()
	assert_eq(_fresh.current_preset(), "low")
	assert_eq(_fresh.settings.ssao, false)


func test_load_ignores_unknown_keys_and_keeps_missing_ones() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("settings", "msaa", 0)
	cfg.set_value("settings", "bogus", 42)
	cfg.set_value("other", "view_distance", 5.0)
	cfg.save(PATH)
	_fresh.load_settings()
	assert_eq(_fresh.settings.msaa, 0)
	assert_false(_fresh.settings.has("bogus"), "unknown key not added")
	assert_eq(_fresh.settings.view_distance, 3000.0, "other sections ignored, default kept")


func test_corrupt_file_counts_as_first_start() -> void:
	var f := FileAccess.open(PATH, FileAccess.WRITE)
	f.store_string("this is [not a config\n=")
	f.close()
	expect_error("ConfigFile parse error")
	var expected := _expected_first_start()
	_fresh.load_settings()
	assert_eq(_fresh.settings, expected)


func test_start_time_fixed_converts_local_to_utc() -> void:
	set_env("OMNIABUS_TIME", "")
	_fresh.settings.time_mode = "fixed"
	_fresh.settings.fixed_time = "2026-06-21T08:00:00"  # CEST
	assert_eq(_fresh.start_time_utc(), Time.get_unix_time_from_datetime_string("2026-06-21T06:00:00") * 1.0)
	_fresh.settings.fixed_time = "2026-12-21T08:00:00"  # CET
	assert_eq(_fresh.start_time_utc(), Time.get_unix_time_from_datetime_string("2026-12-21T07:00:00") * 1.0)


func test_start_time_real_or_env_override_is_now() -> void:
	set_env("OMNIABUS_TIME", "")
	assert_eq(_fresh.start_time_utc(), -1.0, "real mode")
	_fresh.settings.time_mode = "fixed"
	set_env("OMNIABUS_TIME", "2026-06-21T05:30:00")
	assert_eq(_fresh.start_time_utc(), -1.0, "OMNIABUS_TIME wins (handled by the sky clock)")


func _world_scene() -> Node:
	var scene := Node.new()
	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.shadow_enabled = true
	scene.add_child(sun)
	var cam := Camera3D.new()
	cam.name = "Camera"
	scene.add_child(cam)
	var env := WorldEnvironment.new()
	env.name = "WorldEnvironment"
	env.environment = Environment.new()
	scene.add_child(env)
	return scene


func test_apply_world_high() -> void:
	var scene := _world_scene()
	_fresh.apply_world(scene)
	var sun: DirectionalLight3D = scene.get_node("Sun")
	assert_eq(sun.get_meta("shadows_allowed"), true)
	assert_eq(sun.directional_shadow_max_distance, 120.0)
	assert_true(sun.shadow_enabled)
	assert_eq(scene.get_node("Camera").far, 3000.0)
	var env: Environment = scene.get_node("WorldEnvironment").environment
	assert_near(env.fog_density, 0.0006, 1e-9, "original fog density at 3000 m")
	assert_true(env.ssao_enabled)
	scene.free()


func test_apply_world_low() -> void:
	var scene := _world_scene()
	_fresh.settings.merge(GAME_SCRIPT.PRESETS.low, true)
	_fresh.apply_world(scene)
	var sun: DirectionalLight3D = scene.get_node("Sun")
	assert_eq(sun.get_meta("shadows_allowed"), false)
	assert_false(sun.shadow_enabled, "shadows off")
	assert_eq(scene.get_node("Camera").far, 1200.0)
	var env: Environment = scene.get_node("WorldEnvironment").environment
	assert_near(env.fog_density, 0.0006 * 3000.0 / 1200.0, 1e-9, "fog closes the view earlier")
	assert_false(env.ssao_enabled)
	scene.free()


func test_apply_world_near_shadows_and_missing_nodes() -> void:
	_fresh.settings.shadows = 1
	var scene := _world_scene()
	_fresh.apply_world(scene)
	assert_eq(scene.get_node("Sun").directional_shadow_max_distance, 60.0)
	scene.free()
	var empty := Node.new()
	_fresh.apply_world(empty)  # a scene without sun/camera/environment is fine
	_fresh.apply_world(null)
	empty.free()
	assert_true(true)
