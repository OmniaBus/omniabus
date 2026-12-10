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
	game()._env_original = {}
	game().apply_display()  # undo viewport changes of set_setting/apply_preset (no-op headless)
	if _had_file:
		var f := FileAccess.open(PATH, FileAccess.WRITE)
		f.store_buffer(_saved_file)
		f.close()
	elif FileAccess.file_exists(PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(PATH))
	_fresh.free()
	game().renderer_override = ""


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
	_fresh.settings.shadow_distance = 60.0
	var scene := _world_scene()
	_fresh.apply_world(scene)
	assert_eq(scene.get_node("Sun").directional_shadow_max_distance, 60.0)
	scene.free()
	var empty := Node.new()
	_fresh.apply_world(empty)  # a scene without sun/camera/environment is fine
	_fresh.apply_world(null)
	empty.free()
	assert_true(true)


# --- graphics settings ---

func test_presets_scale_up_monotonically() -> void:
	var names := ["low", "medium", "high", "ultra"]
	assert_eq(GAME_SCRIPT.PRESETS.keys(), names)
	for key in ["msaa", "shadows", "shadow_distance", "view_distance", "tree_quality", "terrain_quality", "render_scale"]:
		for i in range(1, names.size()):
			assert_true(float(GAME_SCRIPT.PRESETS[names[i]][key]) >= float(GAME_SCRIPT.PRESETS[names[i - 1]][key]),
				"%s does not drop from %s to %s" % [key, names[i - 1], names[i]])


func test_preset_values_are_valid() -> void:
	for name: String in GAME_SCRIPT.PRESETS:
		var p: Dictionary = GAME_SCRIPT.PRESETS[name]
		assert_true(p.msaa in [0, 2, 4], name + " msaa")
		assert_true(p.aa_post in ["off", "fxaa", "taa"], name + " aa_post")
		assert_true(p.upscaler in ["bilinear", "fsr1", "fsr2"], name + " upscaler")
		assert_between(p.render_scale, 0.5, 1.0, name + " render_scale")
		assert_true(p.shadows in [0, 1, 2], name + " shadows")
		assert_between(p.tree_quality, 0, GAME_SCRIPT.TREE_QUALITY.size() - 1, name + " tree_quality")
		assert_between(p.terrain_quality, 0, GAME_SCRIPT.TERRAIN_QUALITY.size() - 1, name + " terrain_quality")
		assert_true(p.upscaler != "fsr1" and p.upscaler != "fsr2", name + ": FSR costs ~6 ms on weak GPUs, opt-in only")


func test_tree_quality_tables_are_ordered() -> void:
	for q: Dictionary in GAME_SCRIPT.TREE_QUALITY:
		assert_eq(q.lods[0], 0.0)
		assert_true(q.lods[0] < q.lods[1] and q.lods[1] < q.lods[2] and q.lods[2] < q.range, "lods < range")


func test_string_options_make_custom() -> void:
	_fresh.settings.merge(GAME_SCRIPT.PRESETS.high, true)
	_fresh.settings.aa_post = "taa"
	assert_eq(_fresh.current_preset(), "custom")
	_fresh.settings.aa_post = "off"
	_fresh.settings.upscaler = "fsr1"
	assert_eq(_fresh.current_preset(), "custom")


func test_options_outside_the_presets_keep_the_preset() -> void:
	_fresh.settings.merge(GAME_SCRIPT.PRESETS.medium, true)
	_fresh.settings.vsync = false
	_fresh.settings.fps_limit = 60
	_fresh.settings.renderer = "mobile"
	assert_eq(_fresh.current_preset(), "medium")


func test_apply_preset_keeps_other_settings() -> void:
	game().set_setting("fps_limit", 90)
	game().set_setting("renderer", "forward_plus")
	game().apply_preset("ultra")
	assert_eq(game().current_preset(), "ultra")
	assert_eq(game().settings.fps_limit, 90)
	game().apply_preset("low")
	assert_eq(game().settings.fps_limit, 90)


## auto_quality: a graphics value or preset chosen by hand switches it off, the governor's own
## step (apply_preset automatic) and other settings keep it.
func test_manual_graphics_choice_ends_auto_quality() -> void:
	assert_true(_fresh.settings.auto_quality, "on by default")
	game().set_setting("auto_quality", true)
	game().set_setting("fps_limit", 60)
	game().set_setting("master_volume", 0.5)
	assert_true(game().settings.auto_quality, "not a graphics value")
	game().apply_preset("medium", true)
	assert_true(game().settings.auto_quality, "the governor's own step")
	assert_eq(game().current_preset(), "medium")
	game().apply_preset("ultra")
	assert_false(game().settings.auto_quality, "a preset picked by hand")
	game().set_setting("auto_quality", true)
	game().set_setting("msaa", 2)
	assert_false(game().settings.auto_quality, "one graphics value by hand")
	game().set_settings({"msaa": 0, "auto_quality": true})
	assert_true(game().settings.auto_quality, "explicitly switched on together")


func test_panel_auto_quality_toggle_follows_manual_choices() -> void:
	var panel := _panel()
	game().set_setting("auto_quality", true)
	var cb: CheckButton = panel._rows["auto_quality"]
	assert_true(cb.button_pressed)
	_select(panel._rows["preset"], "low")
	assert_false(cb.button_pressed, "picking a preset by hand switches it off")
	cb.button_pressed = true
	assert_true(game().settings.auto_quality)
	assert_eq(game().current_preset(), "low", "the toggle keeps the preset")


## A settings file from before auto_quality keeps the player's choices: auto stays off.
func test_old_settings_file_keeps_auto_quality_off() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("settings", "msaa", 4)
	cfg.save(PATH)
	_fresh.load_settings()
	assert_false(_fresh.settings.auto_quality, "file without the key")
	cfg.set_value("settings", "auto_quality", true)
	cfg.save(PATH)
	_fresh.load_settings()
	assert_true(_fresh.settings.auto_quality, "saved on")


func test_new_settings_persist() -> void:
	game().set_setting("aa_post", "taa")
	game().set_setting("upscaler", "fsr2")
	game().set_setting("tree_quality", 0)
	game().set_setting("fps_limit", 144)
	game().set_setting("shadow_distance", 200.0)
	_fresh.load_settings()
	assert_eq(_fresh.settings.aa_post, "taa")
	assert_eq(_fresh.settings.upscaler, "fsr2")
	assert_eq(_fresh.settings.tree_quality, 0)
	assert_eq(_fresh.settings.fps_limit, 144)
	assert_eq(_fresh.settings.shadow_distance, 200.0)


func test_env_preset_overrides_in_memory_only() -> void:
	if FileAccess.file_exists(PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(PATH))
	set_env("OMNIABUS_PRESET", "low")
	_fresh.load_settings()
	assert_eq(_fresh.current_preset(), "low")
	assert_false(FileAccess.file_exists(PATH), "not written to disk")
	set_env("OMNIABUS_PRESET", "bogus")
	_fresh.settings = GAME_SCRIPT.new().settings
	_fresh.load_settings()
	# An unknown preset name changes nothing: the result is the first-start default (which is
	# "low" on an integrated GPU, so it cannot be compared with "low" directly).
	assert_eq(_fresh.settings, _expected_first_start())


func test_effective_graphics_on_forward_plus() -> void:
	_fresh.renderer_override = "forward_plus"
	_fresh.settings.merge({"aa_post": "taa", "upscaler": "fsr2", "ssao": true, "render_scale": 0.6}, true)
	var g: Dictionary = _fresh.effective_graphics()
	assert_eq(g.aa_post, "taa")
	assert_eq(g.upscaler, "fsr2")
	assert_true(g.ssao)
	assert_eq(g.render_scale, 0.6)


func test_effective_graphics_falls_back_on_mobile() -> void:
	_fresh.renderer_override = "mobile"
	_fresh.settings.merge({"aa_post": "taa", "upscaler": "fsr2", "ssao": true, "render_scale": 0.1}, true)
	var g: Dictionary = _fresh.effective_graphics()
	assert_eq(g.aa_post, "fxaa", "TAA is Forward+ only")
	assert_eq(g.upscaler, "fsr1", "FSR 2 is Forward+ only")
	assert_false(g.ssao)
	assert_eq(g.render_scale, 0.5, "render scale clamped")
	assert_eq(_fresh.settings.aa_post, "taa", "the stored choice is untouched")


func test_needs_restart_compares_renderer() -> void:
	_fresh.renderer_override = "forward_plus"
	_fresh.settings.renderer = "forward_plus"
	assert_false(_fresh.needs_restart())
	_fresh.settings.renderer = "mobile"
	assert_true(_fresh.needs_restart())


func test_renderer_override_file() -> void:
	var path := ProjectSettings.globalize_path(GAME_SCRIPT.OVERRIDE_PATH)
	if FileAccess.file_exists(GAME_SCRIPT.OVERRIDE_PATH):
		DirAccess.remove_absolute(path)
	game().set_setting("renderer", "mobile")
	var cfg := ConfigFile.new()
	assert_eq(cfg.load(GAME_SCRIPT.OVERRIDE_PATH), OK)
	assert_eq(cfg.get_value("rendering", "renderer/rendering_method"), "mobile")
	game().set_setting("renderer", "forward_plus")
	assert_false(FileAccess.file_exists(GAME_SCRIPT.OVERRIDE_PATH), "Forward+ is the default: no override")


func test_project_reads_the_override_file() -> void:
	assert_eq(ProjectSettings.get_setting("application/config/project_settings_override"), GAME_SCRIPT.OVERRIDE_PATH)


func test_restart_args_drop_rendering_method() -> void:
	var args := PackedStringArray(["--path", "game", "--rendering-method", "mobile", "--resolution", "1600x900"])
	assert_eq(GAME_SCRIPT.restart_args(args), PackedStringArray(["--path", "game", "--resolution", "1600x900"]))
	assert_eq(GAME_SCRIPT.restart_args(PackedStringArray()), PackedStringArray())


func test_apply_graphics_sets_the_viewport_live() -> void:
	var vp := SubViewport.new()
	_fresh.renderer_override = "forward_plus"
	_fresh.settings.merge({"msaa": 2, "aa_post": "fxaa", "upscaler": "fsr1", "render_scale": 0.7}, true)
	_fresh.apply_graphics(vp)
	assert_eq(vp.msaa_3d, Viewport.MSAA_2X)
	assert_eq(vp.screen_space_aa, Viewport.SCREEN_SPACE_AA_FXAA)
	assert_false(vp.use_taa)
	assert_eq(vp.scaling_3d_mode, Viewport.SCALING_3D_MODE_FSR)
	assert_near(vp.scaling_3d_scale, 0.7, 1e-6)
	_fresh.settings.merge({"msaa": 0, "aa_post": "taa", "upscaler": "bilinear", "render_scale": 1.0}, true)
	_fresh.apply_graphics(vp)
	assert_eq(vp.msaa_3d, Viewport.MSAA_DISABLED)
	assert_eq(vp.screen_space_aa, Viewport.SCREEN_SPACE_AA_DISABLED)
	assert_true(vp.use_taa)
	assert_eq(vp.scaling_3d_mode, Viewport.SCALING_3D_MODE_BILINEAR)
	vp.free()


func _tree_scene() -> Node:
	var scene := Node.new()
	for lod in 3:
		var mmi := MultiMeshInstance3D.new()
		mmi.set_meta("tree_lod", lod)
		scene.add_child(mmi)
	var other := MultiMeshInstance3D.new()  # not a tree chunk: untouched
	other.visibility_range_end = 77.0
	scene.add_child(other)
	return scene


func test_tree_quality_sets_lod_ranges() -> void:
	var scene := _tree_scene()
	for level in GAME_SCRIPT.TREE_QUALITY.size():
		_fresh.settings.tree_quality = level
		_fresh.apply_world(scene)
		var q: Dictionary = GAME_SCRIPT.TREE_QUALITY[level]
		for lod in 3:
			var n: MultiMeshInstance3D = scene.get_child(lod)
			assert_eq(n.visibility_range_begin, q.lods[lod], "level %d lod %d begin" % [level, lod])
			assert_eq(n.visibility_range_end, q.lods[lod + 1] if lod < 2 else q.range, "level %d lod %d end" % [level, lod])
		assert_eq(scene.get_child(3).visibility_range_end, 77.0)
	scene.free()


func test_tree_quality_out_of_range_is_clamped() -> void:
	var scene := _tree_scene()
	_fresh.settings.tree_quality = 99
	_fresh.apply_world(scene)
	assert_eq(scene.get_child(2).visibility_range_end, GAME_SCRIPT.TREE_QUALITY.back().range)
	scene.free()


# --- settings panel ---

func _panel() -> MenuScreen:
	return add_to_tree(preload("res://menu/settings_screen.gd").new()) as MenuScreen


func _select(ob: OptionButton, value) -> void:
	for i in ob.item_count:
		if ob.get_item_metadata(i) == value:
			ob.select(i)
			ob.item_selected.emit(i)
			return
	fail("no item %s" % str(value))


func test_panel_preset_choice_applies_every_preset_value() -> void:
	var panel := _panel()
	var preset: OptionButton = panel._rows["preset"]
	_select(preset, "low")
	assert_eq(game().current_preset(), "low")
	assert_eq((panel._rows["tree_quality"] as OptionButton).get_item_metadata((panel._rows["tree_quality"] as OptionButton).selected), 0)
	_select(preset, "ultra")
	assert_eq(game().current_preset(), "ultra")
	assert_eq(game().settings.view_distance, 5000.0)


func test_panel_single_option_switches_preset_to_custom() -> void:
	var panel := _panel()
	game().apply_preset("high")
	_select(panel._rows["msaa"], 2)
	assert_eq(game().settings.msaa, 2)
	var preset: OptionButton = panel._rows["preset"]
	assert_eq(preset.get_item_metadata(preset.selected), "custom")


func test_panel_follows_settings_and_flags_restart() -> void:
	var panel := _panel()
	game().renderer_override = "forward_plus"
	game().set_setting("renderer", "mobile")
	assert_true((panel._rows["restart_row"] as Control).visible, "restart note shown")
	game().set_setting("renderer", "forward_plus")
	assert_false((panel._rows["restart_row"] as Control).visible)
	game().renderer_override = ""
	game().set_setting("vsync", false)
	assert_false((panel._rows["vsync"] as CheckButton).button_pressed)


func test_panel_greys_out_forward_plus_options_on_mobile() -> void:
	var panel := _panel()
	game().renderer_override = "mobile"
	game()._apply_all()
	var aa: OptionButton = panel._rows["aa_post"]
	for i in aa.item_count:
		assert_eq(aa.is_item_disabled(i), aa.get_item_metadata(i) == "taa")
	assert_true((panel._rows["ssao"] as CheckButton).disabled)
	game().renderer_override = ""
	game()._apply_all()
	assert_false((panel._rows["ssao"] as CheckButton).disabled)


func test_env_settings_override_with_typed_values() -> void:
	set_env("OMNIABUS_SETTINGS", "msaa=2,render_scale=0.6,ssao=off,aa_post=taa,bogus=1,view_distance")
	expect_error("OMNIABUS_SETTINGS: ignoring 'bogus=1'")
	expect_error("OMNIABUS_SETTINGS: ignoring 'view_distance'")
	_fresh.apply_env_overrides()
	assert_eq(_fresh.settings.msaa, 2)
	assert_eq(_fresh.settings.render_scale, 0.6)
	assert_false(_fresh.settings.ssao)
	assert_eq(_fresh.settings.aa_post, "taa")
	assert_eq(_fresh.settings.view_distance, 3000.0, "malformed pair ignored")


func _terrain_scene() -> Node:
	var scene := Node.new()
	for lod in 3:
		var mi := MeshInstance3D.new()
		mi.name = "terrain_a_b_lod%d" % lod
		mi.set_meta("terrain_lod", lod)
		scene.add_child(mi)
	var other := MeshInstance3D.new()  # untagged terrain-like mesh: untouched
	other.name = "terrain_x_y_lodX"
	other.visibility_range_end = 77.0
	scene.add_child(other)
	return scene


func test_terrain_quality_sets_chunk_switch_distances() -> void:
	var scene := _terrain_scene()
	for level in GAME_SCRIPT.TERRAIN_QUALITY.size():
		_fresh.settings.terrain_quality = level
		_fresh.apply_world(scene)
		var q: Dictionary = GAME_SCRIPT.TERRAIN_QUALITY[level]
		var lod0: MeshInstance3D = scene.get_child(0)
		var lod1: MeshInstance3D = scene.get_child(1)
		var lod2: MeshInstance3D = scene.get_child(2)
		assert_eq(lod0.visibility_range_end, q.lod0)
		assert_eq(lod1.visibility_range_begin, q.lod0)
		assert_eq(lod1.visibility_range_end, q.lod1)
		assert_eq(lod2.visibility_range_begin, q.lod1)
		assert_eq(lod2.visibility_range_end, 0.0, "the far chunk has no upper limit")
		assert_eq(scene.get_child(3).visibility_range_end, 77.0)
	_fresh.settings.terrain_quality = -4
	_fresh.apply_world(scene)
	assert_eq(scene.get_child(0).visibility_range_end, GAME_SCRIPT.TERRAIN_QUALITY[0].lod0, "clamped")
	scene.free()


# --- review round 1: env overrides, validation, deferred save ---

func test_env_override_is_not_saved_but_player_changes_are() -> void:
	var g := game()
	g.settings.merge(GAME_SCRIPT.PRESETS.high, true)
	g.settings.renderer = "forward_plus"
	set_env("OMNIABUS_PRESET", "low")
	set_env("OMNIABUS_SETTINGS", "renderer=mobile")
	g.apply_env_overrides()
	assert_eq(g.settings.renderer, "mobile", "override active in memory")
	g.set_setting("vsync", false)  # an unrelated change saves the file
	var cfg := ConfigFile.new()
	assert_eq(cfg.load(PATH), OK)
	assert_eq(cfg.get_value("settings", "renderer"), "forward_plus", "override not on disk")
	assert_eq(cfg.get_value("settings", "msaa"), 4, "preset override not on disk")
	assert_eq(cfg.get_value("settings", "vsync"), false, "the player's change is saved")
	assert_false(FileAccess.file_exists(GAME_SCRIPT.OVERRIDE_PATH), "no renderer override file either")
	g.set_setting("msaa", 2)
	cfg.load(PATH)
	assert_eq(cfg.get_value("settings", "msaa"), 2, "a key the player changed is saved")
	assert_eq(cfg.get_value("settings", "shadows"), 2, "other overridden keys still original")


func test_apply_preset_overwrites_env_override_on_disk() -> void:
	set_env("OMNIABUS_SETTINGS", "msaa=0")
	game().apply_env_overrides()
	game().apply_preset("medium")
	var cfg := ConfigFile.new()
	assert_eq(cfg.load(PATH), OK)
	assert_eq(cfg.get_value("settings", "msaa"), 2)


func test_load_sanitizes_out_of_range_and_unknown_values() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("settings", "view_distance", 0.0)
	cfg.set_value("settings", "render_scale", 7.0)
	cfg.set_value("settings", "renderer", "vulkan9")
	cfg.set_value("settings", "msaa", 3)
	cfg.set_value("settings", "aa_post", 5)
	cfg.set_value("settings", "tree_quality", 99)
	cfg.set_value("settings", "fps_limit", -5)
	cfg.save(PATH)
	_fresh.load_settings()
	assert_eq(_fresh.settings.view_distance, 800.0)
	assert_eq(_fresh.settings.render_scale, 1.0)
	assert_eq(_fresh.settings.renderer, "forward_plus")
	assert_eq(_fresh.settings.msaa, 4)
	assert_eq(_fresh.settings.aa_post, "off")
	assert_eq(_fresh.settings.tree_quality, 3)
	assert_eq(_fresh.settings.fps_limit, 0)
	assert_false(_fresh.needs_restart() and _fresh.renderer_override == "forward_plus")


func test_valid_values_survive_sanitizing() -> void:
	_fresh.settings.merge(GAME_SCRIPT.PRESETS.ultra, true)
	_fresh.settings.msaa = 2.0
	_fresh.sanitize_settings()
	assert_eq(_fresh.current_preset(), "ultra")


func test_slider_changes_save_after_a_pause() -> void:
	game().set_setting("view_distance", 1111.0)  # persisted
	game().set_setting("view_distance", 1500.0, false)
	var cfg := ConfigFile.new()
	cfg.load(PATH)
	assert_eq(cfg.get_value("settings", "view_distance"), 1111.0, "not written during the drag")
	assert_eq(game().settings.view_distance, 1500.0, "but applied")
	assert_false(game()._save_timer.is_stopped())
	game()._save_timer.timeout.emit()
	cfg.load(PATH)
	assert_eq(cfg.get_value("settings", "view_distance"), 1500.0)
	game()._save_timer.stop()


func test_flush_writes_a_pending_slider_save() -> void:
	game().set_setting("view_distance", 1111.0)
	game().set_setting("view_distance", 1700.0, false)
	game().flush_settings()
	var cfg := ConfigFile.new()
	cfg.load(PATH)
	assert_eq(cfg.get_value("settings", "view_distance"), 1700.0)
	assert_true(game()._save_timer.is_stopped())
	game().flush_settings()  # nothing pending: harmless
