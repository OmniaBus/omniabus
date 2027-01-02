extends Node
## Global game service (autoload "Game"): settings (persisted in user://settings.cfg),
## the chosen start place, and switching between menu and world.

signal settings_changed

const SETTINGS_PATH := "user://settings.cfg"
const MENU_SCENE := "res://menu/main_menu.tscn"
const WORLD_SCENE := "res://linz.tscn"
const TEST_TRACK_SCENE := "res://main.tscn"

## Quality presets. msaa: 0 off, 2, 4. aa_post: off | fxaa | taa. upscaler: bilinear | fsr1 | fsr2
## (render_scale < 1 renders smaller and upscales; FSR 2 and TAA need Forward+). shadows: 0 off,
## 1 low, 2 high (atlas size + filter) up to shadow_distance (m). view_distance (m) = camera far +
## fog. tree_quality / terrain_quality index TREE_QUALITY / TERRAIN_QUALITY, water_quality
## world/water.gd QUALITY (0 opaque, sky reflection only; 1-2 screen-space reflections). FSR 1/2 and TAA cost
## 3-17 ms on an Intel UHD 630, so no preset uses them. Not part of a preset: window mode, vsync,
## fps_limit, renderer, time, audio.
const PRESETS := {
	"low": {"msaa": 0, "aa_post": "fxaa", "upscaler": "bilinear", "render_scale": 0.75, "shadows": 0,
		"shadow_distance": 60.0, "ssao": false, "view_distance": 1200.0, "tree_quality": 0, "terrain_quality": 0,
		"water_quality": 0},
	"medium": {"msaa": 2, "aa_post": "off", "upscaler": "bilinear", "render_scale": 1.0, "shadows": 1,
		"shadow_distance": 60.0, "ssao": false, "view_distance": 2000.0, "tree_quality": 1, "terrain_quality": 1,
		"water_quality": 0},
	"high": {"msaa": 4, "aa_post": "off", "upscaler": "bilinear", "render_scale": 1.0, "shadows": 2,
		"shadow_distance": 120.0, "ssao": true, "view_distance": 3000.0, "tree_quality": 2, "terrain_quality": 2,
		"water_quality": 1},
	"ultra": {"msaa": 4, "aa_post": "fxaa", "upscaler": "bilinear", "render_scale": 1.0, "shadows": 2,
		"shadow_distance": 250.0, "ssao": true, "view_distance": 5000.0, "tree_quality": 3, "terrain_quality": 3,
		"water_quality": 2},
}

const PRESET_LABELS := {"low": "Niedrig", "medium": "Mittel", "high": "Hoch", "ultra": "Ultra", "custom": "Benutzerdefiniert"}

## Tree LOD starts (m, LOD 0/1/2) and the distance beyond which trees fade out, per tree_quality.
## tile_world.gd tags every tree MultiMeshInstance3D with the meta "tree_lod".
const TREE_QUALITY := [
	{"lods": [0.0, 40.0, 110.0], "range": 380.0},
	{"lods": [0.0, 70.0, 180.0], "range": 500.0},
	{"lods": [0.0, 100.0, 250.0], "range": 650.0},
	{"lods": [0.0, 130.0, 320.0], "range": 850.0},
]

## End distance (m) of the finest (LOD 0) and middle (LOD 1) terrain chunks per terrain_quality.
## tile_world.gd tags terrain meshes with the meta "terrain_lod" (0..2).
const TERRAIN_QUALITY := [
	{"lod0": 100.0, "lod1": 700.0},
	{"lod0": 150.0, "lod1": 1000.0},
	{"lod0": 220.0, "lod1": 1200.0},
	{"lod0": 300.0, "lod1": 2000.0},
]

## Valid ranges / options of the settings (anything else read from the file is reset).
const RANGES := {
	"render_scale": Vector2(0.5, 1.0), "shadow_distance": Vector2(30.0, 300.0),
	"view_distance": Vector2(800.0, 5000.0), "fps_limit": Vector2(0, 1000),
	"tree_quality": Vector2(0, 3), "terrain_quality": Vector2(0, 3), "water_quality": Vector2(0, 2),
	"shadows": Vector2(0, 2),
	"master_volume": Vector2(0.0, 1.0), "engine_volume": Vector2(0.0, 1.0),
	"surroundings_volume": Vector2(0.0, 1.0), "signals_volume": Vector2(0.0, 1.0),
}
const CHOICES := {
	"msaa": [0, 2, 4], "aa_post": ["off", "fxaa", "taa"], "upscaler": ["bilinear", "fsr1", "fsr2"],
	"renderer": ["forward_plus", "mobile"], "window_mode": ["windowed", "fullscreen", "borderless"],
	"time_mode": ["real", "fixed"],
	"service_realism": ServiceLevel.NAMES,
	"route_guidance": ["off", "arrow", "line"],
	"update_channel": ["", "test", "stable"],
	"world_cache_gb": [0.5, 1.0, 2.0, 5.0, 10.0, 20.0, 50.0, 0.0],
}

const SHADOW_ATLAS_SIZE := [0, 2048, 4096]  # by shadows level
const OVERRIDE_PATH := "user://override.cfg"  # project_settings_override: carries the renderer choice

var settings := {
	"window_mode": "windowed",  # windowed | fullscreen | borderless
	"vsync": true,
	"fps_limit": 0,  # 0 = unlimited
	"renderer": "forward_plus",  # forward_plus | mobile (applies after a restart)
	"msaa": 4,
	"aa_post": "off",
	"upscaler": "bilinear",
	"render_scale": 1.0,
	"shadows": 2,
	"shadow_distance": 120.0,
	"ssao": true,
	"view_distance": 3000.0,
	"tree_quality": 2,
	"terrain_quality": 2,
	"water_quality": 1,
	"auto_quality": true,  # QualityGovernor steps the preset down while the GPU cannot keep up
	"time_mode": "real",  # real | fixed
	"fixed_time": "2026-06-21T08:00:00",  # local Austrian time
	"weather_mode": "random",  # random | one of Weather.NAMES (fixed weather)
	"lightning": true,  # lightning flashes in thunderstorms (off for photosensitive players)
	"service_realism": ServiceLevel.DEFAULT,  # rules of the passenger service (ServiceLevel.NAMES, ADR 0020 §4)
	"route_guidance": "line",  # to the next stop: off | arrow (and stop marker) | line (arrow, marker and route line)
	"perf_overlay": false,  # frame rate and render times (F2)
	"master_volume": 0.8,
	"engine_volume": 1.0,  # audio bus Engine (core/audio_mix.gd): engine + drivetrain
	"surroundings_volume": 1.0,  # bus Surroundings: tyres, wind, air, doors, reversing beeper, rain, thunder
	"signals_volume": 1.0,  # bus Signals: door warning, stop chime, indicator relay, selector clicks
	"vehicle": "",  # package id of the bus (VehicleCatalog), "" = automatic
	"mods_allow_network": true,  # the mod browser may fetch the mod index and packages
	"mods_prerelease": false,  # offer pre-release versions of mods (ADR 0015 decision 11)
	"mods_index_url": "",  # development: another mod index URL ("" = the official one)
	"update_check": true,  # look for a newer version in the main menu (packages only, UpdateCheck)
	"update_channel": "",  # test | stable, "" = the channel of the package (ADR 0021)
	"world_cache_gb": 5.0,  # disk cap of the world tiles (ADR 0019 §4.7), 0 = unlimited
	"world_countries": [],  # catalogue countries to fetch (cc), [] = every country of the index
}

## Tests: pretend this renderer is running.
var renderer_override := ""

## Values the settings had before an env override (see apply_env_overrides): saved instead of the
## override, until the player changes that setting.
var _env_original := {}
var _defaults := {}
var _save_timer: Timer
var _shadow_level := 0  # last applied shadow atlas level (the server calls are skipped when unchanged)
var _governor := QualityGovernor.new()
var _measuring := false  # GPU time measurement of the root viewport switched on for the governor
## A tool or test run (SceneTree --script) or headless: no automatic quality (set in _ready).
var _tool_run := true

## Where the session starts (ADR 0019 §6): from the menus a store start ({kind: "line", line, cc,
## variant, ref, towards, name, region} or {kind: "tile", tile, fly}, StoreStart); for the synthetic
## region fixtures (OMNIABUS_TILE, debug) {tile_dir, tile, position: Vector3, heading, line,
## towards}; {test_track: true}; or {} (OMNIABUS_START / the region spawn).
var start_place := {}

## True when started with --check-package (core/package_check.gd): check, print, quit.
var check_mode := false
## True when started with --smoke (core/smoke_run.gd): menu, a short drive, quit.
var smoke_mode := false

## A start from the menu is loading behind the loading screen (menu/loading_screen.gd).
var loading := false
## Hint about newer versions (packages only, ADR 0021).
var updates: UpdateCheck
## Read by TileWorld._ready: load the region in the background (set while start_at changes scene).
var async_world_load := false
var _loading_screen: CanvasLayer
## A message for the main menu's status line, taken once (take_menu_notice): {text, tone}
## (tones of MenuScreen.set_status). Set when the player goes back after a failed load.
var menu_notice := {}
const LOADING_FPS := 90  # frame cap while loading (no busy spinning between loading frames)


func _init() -> void:
	_defaults = settings.duplicate()
	var args := OS.get_cmdline_user_args()
	args.append_array(OS.get_cmdline_args())
	check_mode = args.has(PackageCheck.FLAG)
	smoke_mode = args.has(SmokeRun.FLAG)
	if smoke_mode:
		WorldData.override = WorldData.new()  # a menu without map data: no network


func _ready() -> void:
	if check_mode:
		_run_package_check.call_deferred()
		return
	_save_timer = Timer.new()
	_save_timer.one_shot = true
	_save_timer.wait_time = 0.6
	_save_timer.timeout.connect(save_settings)
	add_child(_save_timer)
	MenuStack.ensure_gamepad_actions()
	_tool_run = get_tree().get_script() != null or DisplayServer.get_name() == "headless"
	load_settings()
	apply_display()
	AudioMix.apply_volumes(settings)
	get_tree().process_frame.connect(AudioMix.leave_mix)  # also while paused or loading
	get_tree().node_added.connect(_on_node_added)
	updates = UpdateCheck.new()
	updates.settings = settings
	add_child(updates)
	if smoke_mode:
		add_child(SmokeRun.new())


func _run_package_check() -> void:
	var args := OS.get_cmdline_user_args()
	args.append_array(OS.get_cmdline_args())
	var dir: Variant = PackageCheck.requested_dir(args)
	var code := PackageCheck.report(PackageCheck.run(PackageCheck.absolute_dir(dir) if dir is String else ""))
	get_tree().quit(code)


func load_settings() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(SETTINGS_PATH) != OK:
		# First start: integrated GPUs get the medium preset (~15 ms on a Radeon Vega 8, ~23 ms on
		# an Intel UHD 630, where auto_quality steps it down to low while driving).
		if RenderingServer.get_video_adapter_type() == RenderingDevice.DEVICE_TYPE_INTEGRATED_GPU:
			settings.merge(PRESETS.medium, true)
	else:
		for key in settings:
			settings[key] = cfg.get_value("settings", key, settings[key])
		# A file from before auto_quality holds the player's own graphics choices: keep them.
		if not cfg.has_section_key("settings", "auto_quality"):
			settings.auto_quality = false
	sanitize_settings()
	apply_env_overrides()


## Brings values read from a hand-edited or old file back into range (a wrong type or an unknown
## option falls back to the default).
func sanitize_settings() -> void:
	for key in _defaults:
		var d = _defaults[key]
		var v = settings[key]
		var number := typeof(d) in [TYPE_INT, TYPE_FLOAT]
		if (number and typeof(v) not in [TYPE_INT, TYPE_FLOAT]) or (not number and typeof(v) != typeof(d)):
			settings[key] = d
	for key in RANGES:
		settings[key] = clampf(float(settings[key]), RANGES[key].x, RANGES[key].y) if typeof(_defaults[key]) == TYPE_FLOAT \
				else clampi(int(settings[key]), int(RANGES[key].x), int(RANGES[key].y))
	for key in CHOICES:
		if settings[key] not in CHOICES[key]:
			settings[key] = _defaults[key]


## Tools (perf probes, screenshots), in memory only: OMNIABUS_PRESET=low|medium|high|ultra, then
## OMNIABUS_SETTINGS="key=value,key=value" (values converted to the type of the setting).
func apply_env_overrides() -> void:
	var forced := OS.get_environment("OMNIABUS_PRESET")
	for key in PRESETS.get(forced, {}):
		_remember_original(key)
	if PRESETS.has(forced):
		settings.merge(PRESETS[forced], true)
	for pair in OS.get_environment("OMNIABUS_SETTINGS").split(",", false):
		var kv := pair.split("=", true, 1)
		if kv.size() != 2 or not settings.has(kv[0]):
			push_warning("OMNIABUS_SETTINGS: ignoring '%s'" % pair)
			continue
		_remember_original(kv[0])
		match typeof(settings[kv[0]]):
			TYPE_BOOL: settings[kv[0]] = kv[1] in ["1", "true", "on"]
			TYPE_INT: settings[kv[0]] = int(kv[1])
			TYPE_FLOAT: settings[kv[0]] = float(kv[1])
			_: settings[kv[0]] = kv[1]


func _remember_original(key: String) -> void:
	if not _env_original.has(key):
		_env_original[key] = settings[key]


## The value of `key` that goes to disk: the player's, not an env override's.
func _saved_value(key: String):
	return _env_original.get(key, settings[key])


func save_settings() -> void:
	var cfg := ConfigFile.new()
	for key in settings:
		cfg.set_value("settings", key, _saved_value(key))
	cfg.save(SETTINGS_PATH)
	write_renderer_override()


## Applies a change at once. `persist` = false (sliders) defers the disk write by a moment, so a
## drag does not write the file on every tick.
func set_setting(key: String, value, persist := true) -> void:
	set_settings({key: value}, persist)


## set_setting for several keys at once (applied once).
## A graphics value chosen by hand switches auto_quality off: the player's choice wins.
func set_settings(values: Dictionary, persist := true) -> void:
	for key in values:
		settings[key] = values[key]
		_env_original.erase(key)
	if not values.has("auto_quality") and values.keys().any(func(k): return PRESETS.low.has(k)):
		settings.auto_quality = false
	_apply_all(persist)


## `automatic`: chosen by the QualityGovernor (keeps auto_quality on); by hand it switches it off.
func apply_preset(preset: String, automatic := false) -> void:
	settings.merge(PRESETS[preset], true)
	for key in PRESETS[preset]:
		_env_original.erase(key)
	if not automatic:
		settings.auto_quality = false
	_apply_all()


func _apply_all(persist := true) -> void:
	apply_display()
	AudioMix.apply_volumes(settings)
	apply_world(get_tree().current_scene)
	if persist or _save_timer == null:
		save_settings()
	else:
		_save_timer.start()
	settings_changed.emit()
	_governor.reset()


## Writes a pending (deferred) save now: before quitting or restarting.
func flush_settings() -> void:
	if _save_timer != null and not _save_timer.is_stopped():
		_save_timer.stop()
		save_settings()


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST or what == NOTIFICATION_PREDELETE:
		flush_settings()


## The preset matching the current values, or "custom".
func current_preset() -> String:
	for name in PRESETS:
		var match_all := true
		for key in PRESETS[name]:
			var want = PRESETS[name][key]
			var have = settings[key]
			if want is String:
				match_all = match_all and have == want
			elif not is_equal_approx(float(have), float(want)):  # bool -> 0/1
				match_all = false
		if match_all:
			return name
	return "custom"


## "forward_plus" / "mobile" / "gl_compatibility": the renderer this process runs on.
func active_renderer() -> String:
	return renderer_override if renderer_override != "" else RenderingServer.get_current_rendering_method()


## The renderer setting differs from the running one (takes effect after a restart).
func needs_restart() -> bool:
	return String(settings.renderer) != active_renderer()


## Mobile renderer: no SSAO, FSR 2 and TAA are Forward+ only.
func supports_advanced_effects() -> bool:
	return active_renderer() == "forward_plus"


## Graphics values as actually applied: the settings with what the running renderer lacks removed.
func effective_graphics() -> Dictionary:
	var g := {
		"msaa": int(settings.msaa),
		"aa_post": String(settings.aa_post),
		"upscaler": String(settings.upscaler),
		"render_scale": clampf(float(settings.render_scale), 0.5, 1.0),
		"ssao": bool(settings.ssao),
	}
	if not supports_advanced_effects():
		g.ssao = false
		if g.aa_post == "taa":
			g.aa_post = "fxaa"
		if g.upscaler == "fsr2":
			g.upscaler = "fsr1"
	return g


## Renderer for the next start: user://override.cfg is read at startup through the project
## setting application/config/project_settings_override. Forward+ is the project default, so its
## choice just removes the file.
func write_renderer_override() -> void:
	if String(_saved_value("renderer")) == "mobile":
		var cfg := ConfigFile.new()
		cfg.set_value("rendering", "renderer/rendering_method", "mobile")
		cfg.save(OVERRIDE_PATH)
	elif FileAccess.file_exists(OVERRIDE_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(OVERRIDE_PATH))


## Command line for restarting the game: the current one minus an explicit --rendering-method,
## which would override the saved renderer choice.
static func restart_args(args: PackedStringArray) -> PackedStringArray:
	var out := PackedStringArray()
	var i := 0
	while i < args.size():
		if args[i] == "--rendering-method":
			i += 2
			continue
		out.append(args[i])
		i += 1
	return out


func restart() -> void:
	flush_settings()
	OS.create_process(OS.get_executable_path(), restart_args(OS.get_cmdline_args()))
	get_tree().quit()


func apply_display() -> void:
	apply_graphics(get_viewport())
	if DisplayServer.get_name() == "headless":
		return
	match settings.window_mode:
		"fullscreen":
			DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN)
		"borderless":
			DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_FULLSCREEN)
		_:
			if DisplayServer.window_get_mode() != DisplayServer.WINDOW_MODE_WINDOWED:
				DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
	apply_frame_pacing()


## VSync and fps limit from the settings; while loading behind the loading screen neither (the
## frames carry a fixed budget of loading work: a 30 Hz display would leave two thirds unused).
func apply_frame_pacing() -> void:
	if loading:
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
		Engine.max_fps = LOADING_FPS
		return
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED if settings.vsync else DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = maxi(0, int(settings.fps_limit))


## Anti-aliasing, upscaling and shadow quality: everything that lives on the viewport / renderer.
func apply_graphics(vp: Viewport) -> void:
	var g := effective_graphics()
	vp.msaa_3d = {0: Viewport.MSAA_DISABLED, 2: Viewport.MSAA_2X, 4: Viewport.MSAA_4X}.get(g.msaa, Viewport.MSAA_4X)
	vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA if g.aa_post == "fxaa" else Viewport.SCREEN_SPACE_AA_DISABLED
	vp.use_taa = g.aa_post == "taa"
	vp.scaling_3d_mode = {"bilinear": Viewport.SCALING_3D_MODE_BILINEAR, "fsr1": Viewport.SCALING_3D_MODE_FSR,
		"fsr2": Viewport.SCALING_3D_MODE_FSR2}.get(g.upscaler, Viewport.SCALING_3D_MODE_BILINEAR)
	vp.scaling_3d_scale = g.render_scale
	var level := clampi(int(settings.shadows), 1, 2)
	if level == _shadow_level:
		return
	_shadow_level = level
	RenderingServer.directional_shadow_atlas_set_size(SHADOW_ATLAS_SIZE[level], true)
	RenderingServer.directional_soft_shadow_filter_set_quality(
		RenderingServer.SHADOW_QUALITY_SOFT_LOW if level == 1 else RenderingServer.SHADOW_QUALITY_SOFT_MEDIUM)


## Applies world-related settings to a freshly loaded scene (sun shadows, view distance, trees).
func apply_world(scene: Node) -> void:
	if scene == null:
		return
	var sun := scene.get_node_or_null("Sun") as DirectionalLight3D
	if sun:
		sun.set_meta("shadows_allowed", int(settings.shadows) > 0)
		sun.directional_shadow_max_distance = float(settings.shadow_distance)
		if int(settings.shadows) == 0:
			sun.shadow_enabled = false
	var cam := scene.get_node_or_null("Camera") as Camera3D
	if cam:
		cam.far = float(settings.view_distance)
	var env_node := scene.get_node_or_null("WorldEnvironment") as WorldEnvironment
	if env_node:
		# Fog closes the view at the chosen distance (3000 m -> the original density). The sky
		# clock adds weather fog on top of this base.
		var fog := 0.0006 * 3000.0 / float(settings.view_distance)
		env_node.environment.set_meta("base_fog_density", fog)
		env_node.environment.fog_density = fog
		env_node.environment.ssao_enabled = effective_graphics().ssao
	apply_tree_quality(scene)
	apply_terrain_quality(scene)
	preload("res://world/water.gd").apply_quality(scene, int(settings.water_quality))


## Distances at which the terrain chunks switch between their LODs.
## The LOD end distances of the current terrain_quality ({lod0, lod1}).
func terrain_lod_ranges() -> Dictionary:
	return TERRAIN_QUALITY[clampi(int(settings.get("terrain_quality", 2)), 0, TERRAIN_QUALITY.size() - 1)]


func apply_terrain_quality(scene: Node) -> void:
	var q := terrain_lod_ranges()
	for node in scene.find_children("*", "MeshInstance3D", true, false):  # terrain and the ground mesh (tile_world.gd)
		if not node.has_meta("terrain_lod"):
			continue
		match int(node.get_meta("terrain_lod")):
			0: node.visibility_range_end = q.lod0
			1:
				# A ground chunk whose LOD 0 is not built (tile_world.gd streams it) starts at 0 m.
				node.visibility_range_begin = q.lod0 if node.get_meta("ground_lod0", true) else 0.0
				node.visibility_range_end = q.lod1
			2: node.visibility_range_begin = q.lod1
	# Water strips sit on the finest terrain LOD; a coarser one would cover them.
	for node in scene.find_children("stream_*", "MeshInstance3D", true, false):
		node.visibility_range_end = q.lod0


## Tree LOD distances and fade-out range of every tree chunk below `scene`.
func apply_tree_quality(scene: Node) -> void:
	var q: Dictionary = TREE_QUALITY[clampi(int(settings.tree_quality), 0, TREE_QUALITY.size() - 1)]
	var lods: Array = q.lods
	for node in scene.find_children("*", "MultiMeshInstance3D", true, false):
		if not node.has_meta("tree_lod"):
			continue
		var lod: int = node.get_meta("tree_lod")
		node.visibility_range_begin = lods[lod]
		node.visibility_range_end = lods[lod + 1] if lod + 1 < lods.size() else q.range


## Local start time as unix UTC, or -1 for "now".
func start_time_utc() -> float:
	if OS.has_environment("OMNIABUS_TIME") or settings.time_mode != "fixed":
		return -1.0
	var local := Time.get_unix_time_from_datetime_string(String(settings.fixed_time))
	return local - 3600.0 * SunPosition.vienna_utc_offset(local)


## Starts the world at `place` behind the loading screen: the scene loads on a resource thread,
## the region's tiles in the background (TileWorld._load_in_background), so the screen keeps
## drawing its progress. It goes once the world is complete and has been drawn.
func start_at(place: Dictionary) -> void:
	if loading:
		return
	start_place = place
	loading = true
	apply_frame_pacing()
	var path: String = TEST_TRACK_SCENE if place.get("test_track", false) else WORLD_SCENE
	var screen := LoadingScreen.new()
	screen.name = "LoadingScreen"
	screen.setup(place)
	screen.back_requested.connect(func() -> void:
		remember_load_failure(screen)
		to_menu())
	get_tree().root.add_child(screen)
	_loading_screen = screen
	screen.set_progress(0.0, "Lade Szene …")
	await get_tree().process_frame  # the screen is up before anything heavy starts
	var packed: PackedScene = null
	if ResourceLoader.load_threaded_request(path) == OK:
		var progress := []
		while ResourceLoader.load_threaded_get_status(path, progress) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			screen.set_progress(LoadingScreen.SCENE_SHARE * float(progress[0]) if progress.size() > 0 else 0.0, "Lade Szene …")
			await get_tree().process_frame
		packed = ResourceLoader.load_threaded_get(path) as PackedScene
	if packed == null:
		_loading_failed(screen, "Die Szene %s konnte nicht geladen werden." % path)
		return
	screen.set_progress(LoadingScreen.SCENE_SHARE, "Bus wird vorbereitet …")
	await get_tree().process_frame
	await get_tree().process_frame  # drawn before the scene instantiates (the bus loads its package)
	get_tree().root.disable_3d = true  # nothing 3D to see until the world is complete
	async_world_load = true
	var err := get_tree().change_scene_to_packed(packed)
	if err != OK:
		async_world_load = false
		get_tree().root.disable_3d = false
		_loading_failed(screen, "Die Szene %s konnte nicht gestartet werden (%s)." % [path, error_string(err)])
		return
	await get_tree().scene_changed
	async_world_load = false
	var scene := get_tree().current_scene
	var world: Node = scene.get_node_or_null("TileWorld") if scene else null
	if world and world.loading:
		world.load_progress.connect(screen.set_world_progress)
		screen.set_world_progress(world.load_fraction, world.load_text)
		await world.load_finished
	if not is_instance_valid(screen):  # left meanwhile (to_menu)
		return
	if world and world.load_error != OK:
		get_tree().root.disable_3d = false
		_loading_failed(screen, str(world.get("load_error_text")) if not str(world.get("load_error_text")).is_empty()
			else "Die Karte konnte nicht geladen werden (%s)." % error_string(world.load_error))
		return
	apply_world(scene)  # again: the tiles were not there when the scene entered the tree
	get_tree().root.disable_3d = false
	screen.set_progress(1.0, "Welt wird angezeigt …")
	for i in LoadingScreen.SHOW_FRAMES:  # the first frames compile the world's shaders
		await get_tree().process_frame
	loading = false
	apply_frame_pacing()
	if is_instance_valid(screen):
		screen.close()


## Whether the loading screen is up: loading, or showing why the world failed to load.
func loading_screen_shown() -> bool:
	return loading or (is_instance_valid(_loading_screen) and not _loading_screen.is_queued_for_deletion())


## The menu notice (menu_notice), cleared: the main menu shows it once.
func take_menu_notice() -> Dictionary:
	var notice := menu_notice
	menu_notice = {}
	return notice


## "Zurück zum Hauptmenü" on the loading screen after a failed load: the failure (the screen's
## text) is shown again in the menu.
func remember_load_failure(screen: CanvasLayer) -> void:
	if not screen.get("failed"):
		return  # "Abbrechen" during a region download: nothing failed
	menu_notice = {"text": str(screen.text), "tone": "error"}


## The loading screen shows `message` with a way back to the menu.
func _loading_failed(screen: CanvasLayer, message: String) -> void:
	push_error(message)
	loading = false
	apply_frame_pacing()
	async_world_load = false
	screen.show_error(message)


## A SceneTree script (tests, tools) or a headless run drives the game, not a player.
func tool_run() -> bool:
	return _tool_run


func to_menu() -> void:
	var sync := get_node_or_null("/root/WorldSync")
	if sync:  # the menu downloads with 2 parallel requests (ADR 0019 §4.4); nothing is loaded now
		sync.downloader().parallel = TileDownloader.MENU_PARALLEL
		sync.store().set_scene_set([])
		sync.store().set_session_tiles([])
	if loading:
		loading = false
		apply_frame_pacing()
	async_world_load = false
	get_tree().root.disable_3d = false
	if is_instance_valid(_loading_screen):
		_loading_screen.queue_free()
	_loading_screen = null
	get_tree().paused = false
	get_tree().change_scene_to_file(MENU_SCENE)


## auto_quality: feeds the QualityGovernor with the GPU time of every frame while a world is
## driven (not while loading or paused) and applies the lower preset it asks for, with a notice
## in the HUD. Off for tool and test runs (a SceneTree script) and while OMNIABUS_PRESET /
## OMNIABUS_SETTINGS hold graphics values: measurements must keep their settings.
func _process(delta: float) -> void:
	if not auto_quality_active():
		_governor.reset()
		return
	if not _measuring:  # stays on (the perf overlay uses it too); costs a timestamp query
		_measuring = true
		RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)
	var preset := current_preset()
	var lower := _governor.feed(delta, RenderingServer.viewport_get_measured_render_time_gpu(
		get_viewport().get_viewport_rid()), preset if preset != "custom" else "custom:" + preset_below_custom())
	if lower.is_empty():
		return
	apply_preset(lower, true)
	var hud := get_tree().current_scene.get_node_or_null("HUD")
	if hud and hud.has_method("show_notice"):
		hud.show_notice(QualityGovernor.notice(PRESET_LABELS[lower], _governor.last_median_ms))


## For a custom mix: the highest preset that is nowhere above it (every graphics value <= the
## current one; aa_post off < fxaa < taa, upscaler and render_scale only as numbers / not compared
## when equal), or "" when every preset is above it somewhere. Stepping there never raises a value.
func preset_below_custom() -> String:
	var aa_rank := {"off": 0, "fxaa": 1, "taa": 2}
	for name: String in ["ultra", "high", "medium", "low"]:
		var below := true
		for key: String in PRESETS[name]:
			var want = PRESETS[name][key]
			var have = settings[key]
			if key == "aa_post":
				below = below and aa_rank.get(want, 0) <= aa_rank.get(have, 0)
			elif want is String:
				below = below and want == have
			else:
				below = below and float(want) <= float(have) + 1e-6
		if below:
			return name
	return ""


## Whether the QualityGovernor runs now: auto_quality on, a world scene driven (loaded, not
## paused), no tool run and no env override of a graphics value.
func auto_quality_active() -> bool:
	if not settings.auto_quality or loading or _tool_run or get_tree().paused:
		return false
	for key in _env_original:
		if PRESETS.low.has(key):
			return false
	var scene := get_tree().current_scene
	var world := scene.get_node_or_null("TileWorld") if scene else null
	return world != null and not world.loading


func _on_node_added(node: Node) -> void:
	# World scenes get the pause menu and the current settings.
	if node == get_tree().current_scene and node.has_node("Bus"):
		apply_world.call_deferred(node)
		if not node.has_node("PauseMenu"):
			var pause := preload("res://menu/pause_menu.gd").new()
			pause.name = "PauseMenu"
			node.add_child.call_deferred(pause)
