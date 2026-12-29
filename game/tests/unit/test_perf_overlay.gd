extends "res://tests/framework/test_case.gd"
## Perf overlay (ui/perf_overlay.gd): the anti-aliasing line shows what the viewport really does,
## F4 steps through the settings' anti-aliasing choices and saves them.

const OVERLAY := preload("res://ui/perf_overlay.gd")
const PATH := "user://settings.cfg"

var _saved_settings := {}
var _saved_file: PackedByteArray
var _had_file := false


func before_each() -> void:
	_saved_settings = game().settings.duplicate()
	_had_file = FileAccess.file_exists(PATH)
	if _had_file:
		_saved_file = FileAccess.get_file_as_bytes(PATH)


func after_each() -> void:
	game().settings = _saved_settings
	game()._env_original = {}
	game().renderer_override = ""
	game().apply_display()
	if _had_file:  # F4 saved the settings: put the file back as it was (test_game_settings does the same)
		var f := FileAccess.open(PATH, FileAccess.WRITE)
		f.store_buffer(_saved_file)
		f.close()
	elif FileAccess.file_exists(PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(PATH))


func test_label_names_every_combination() -> void:
	var vp := SubViewport.new()
	add_to_tree(vp)
	assert_eq(OVERLAY.aa_label(vp), "aus")
	vp.msaa_3d = Viewport.MSAA_4X
	vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
	assert_eq(OVERLAY.aa_label(vp), "MSAA 4× + FXAA", "the Ultra preset is not 'aus'")
	vp.msaa_3d = Viewport.MSAA_DISABLED
	vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
	vp.use_taa = true
	assert_eq(OVERLAY.aa_label(vp), "TAA")
	vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR2
	assert_eq(OVERLAY.aa_label(vp), "FSR 2", "FSR 2 is temporal AA itself, not 'aus'")


func test_next_aa_cycles_the_settings_choices() -> void:
	assert_eq(OVERLAY.next_aa(0, "off", true), [0, "fxaa"])
	assert_eq(OVERLAY.next_aa(0, "fxaa", true), [0, "taa"])
	assert_eq(OVERLAY.next_aa(0, "fxaa", false), [2, "off"], "no TAA on the mobile renderer")
	assert_eq(OVERLAY.next_aa(4, "off", true), [4, "fxaa"])
	assert_eq(OVERLAY.next_aa(4, "fxaa", true), [0, "off"], "wraps around")
	assert_eq(OVERLAY.next_aa(2, "fxaa", true), [4, "off"], "a pair outside the cycle goes on with more MSAA")
	assert_eq(OVERLAY.next_aa(4, "taa", true), [0, "off"])
	for e in OVERLAY.AA_CYCLE:
		assert_true(e[0] in game().CHOICES.msaa and e[1] in game().CHOICES.aa_post, "%s is a settings choice" % [e])


func test_the_settings_reach_the_viewport_and_f4_saves() -> void:
	game().set_settings({"msaa": 4, "aa_post": "fxaa"})
	var vp := tree.root
	assert_eq(vp.msaa_3d, Viewport.MSAA_4X, "settings applied to the window")
	var overlay: CanvasLayer = OVERLAY.new()
	add_to_tree(overlay)
	assert_eq(OVERLAY.aa_label(vp), "MSAA 4× + FXAA", "the overlay shows the setting")
	var f4 := InputEventKey.new()
	f4.physical_keycode = KEY_F4
	f4.pressed = true
	overlay._unhandled_input(f4)
	assert_eq([game().settings.msaa, game().settings.aa_post], [0, "off"], "F4 steps from the setting")
	assert_eq(OVERLAY.aa_label(vp), "aus", "and applies it")
	var cfg := ConfigFile.new()
	assert_eq(cfg.load(PATH), OK)
	assert_eq([cfg.get_value("settings", "msaa"), cfg.get_value("settings", "aa_post")], [0, "off"], "saved")
	overlay._unhandled_input(f4)
	assert_eq(OVERLAY.aa_label(vp), "FXAA")
	game().renderer_override = "forward_plus"
	game().set_setting("upscaler", "fsr2")
	overlay._unhandled_input(f4)
	assert_eq([game().settings.msaa, game().settings.aa_post], [2, "off"], "with FSR 2 the TAA step is skipped")
	game().renderer_override = ""


func test_off_by_default_and_f2_is_remembered() -> void:
	assert_eq(game()._defaults.perf_overlay, false)
	game().settings.perf_overlay = false
	var overlay: CanvasLayer = add_to_tree(OVERLAY.new())
	assert_false(overlay.visible)
	var e := InputEventKey.new()
	e.physical_keycode = KEY_F2
	e.pressed = true
	overlay._unhandled_input(e)
	assert_true(overlay.visible)
	var cfg := ConfigFile.new()
	cfg.load(PATH)
	assert_eq(cfg.get_value("settings", "perf_overlay"), true)
	game().set_setting("perf_overlay", false)
	assert_false(overlay.visible, "switched off in the settings")
