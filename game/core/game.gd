extends Node
## Global game service (autoload "Game"): settings (persisted in user://settings.cfg),
## the chosen start place, and switching between menu and world.

signal settings_changed

const SETTINGS_PATH := "user://settings.cfg"
const MENU_SCENE := "res://menu/main_menu.tscn"
const WORLD_SCENE := "res://linz.tscn"
const TEST_TRACK_SCENE := "res://main.tscn"

## Quality presets: msaa (0 off, 2, 4), shadows (0 off, 1 near, 2 far), view distance (m),
## render scale.
const PRESETS := {
	"low": {"msaa": 0, "shadows": 0, "ssao": false, "view_distance": 1200.0, "render_scale": 0.75},
	"medium": {"msaa": 2, "shadows": 1, "ssao": false, "view_distance": 2000.0, "render_scale": 1.0},
	"high": {"msaa": 4, "shadows": 2, "ssao": true, "view_distance": 3000.0, "render_scale": 1.0},
}

var settings := {
	"window_mode": "windowed",  # windowed | fullscreen | borderless
	"vsync": true,
	"msaa": 4,
	"shadows": 2,
	"ssao": true,
	"view_distance": 3000.0,
	"render_scale": 1.0,
	"time_mode": "real",  # real | fixed
	"fixed_time": "2026-06-21T08:00:00",  # local Austrian time
	"weather_mode": "random",  # random | one of Weather.NAMES (fixed weather)
	"lightning": true,  # lightning flashes in thunderstorms (off for photosensitive players)
	"master_volume": 0.8,
}

## Place chosen in the menu: {tile_dir, name, position: Vector3, heading: float} or {}.
var start_place := {}


func _ready() -> void:
	load_settings()
	apply_display()
	get_tree().node_added.connect(_on_node_added)


func load_settings() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(SETTINGS_PATH) != OK:
		# First start: integrated GPUs get the medium preset.
		if RenderingServer.get_video_adapter_type() == RenderingDevice.DEVICE_TYPE_INTEGRATED_GPU:
			for key in PRESETS.medium:
				settings[key] = PRESETS.medium[key]
		return
	for key in settings:
		settings[key] = cfg.get_value("settings", key, settings[key])


func save_settings() -> void:
	var cfg := ConfigFile.new()
	for key in settings:
		cfg.set_value("settings", key, settings[key])
	cfg.save(SETTINGS_PATH)


func set_setting(key: String, value) -> void:
	settings[key] = value
	apply_display()
	apply_world(get_tree().current_scene)
	save_settings()
	settings_changed.emit()


func apply_preset(preset: String) -> void:
	for key in PRESETS[preset]:
		settings[key] = PRESETS[preset][key]
	apply_display()
	apply_world(get_tree().current_scene)
	save_settings()
	settings_changed.emit()


## The preset matching the current values, or "custom".
func current_preset() -> String:
	for name in PRESETS:
		var match_all := true
		for key in PRESETS[name]:
			if not is_equal_approx(float(settings[key]), float(PRESETS[name][key])):  # bool -> 0/1
				match_all = false
		if match_all:
			return name
	return "custom"


func apply_display() -> void:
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
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED if settings.vsync else DisplayServer.VSYNC_DISABLED)
	var vp := get_viewport()
	vp.msaa_3d = {0: Viewport.MSAA_DISABLED, 2: Viewport.MSAA_2X, 4: Viewport.MSAA_4X}.get(int(settings.msaa), Viewport.MSAA_4X)
	vp.scaling_3d_scale = float(settings.render_scale)


## Applies world-related settings to a freshly loaded scene (sun shadows, view distance).
func apply_world(scene: Node) -> void:
	if scene == null:
		return
	var sun := scene.get_node_or_null("Sun") as DirectionalLight3D
	if sun:
		sun.set_meta("shadows_allowed", int(settings.shadows) > 0)
		sun.directional_shadow_max_distance = 60.0 if int(settings.shadows) == 1 else 120.0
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
		env_node.environment.ssao_enabled = bool(settings.ssao)


## Local start time as unix UTC, or -1 for "now".
func start_time_utc() -> float:
	if OS.has_environment("OMNIABUS_TIME") or settings.time_mode != "fixed":
		return -1.0
	var local := Time.get_unix_time_from_datetime_string(String(settings.fixed_time))
	return local - 3600.0 * SunPosition.vienna_utc_offset(local)


func start_at(place: Dictionary) -> void:
	start_place = place
	get_tree().change_scene_to_file(TEST_TRACK_SCENE if place.get("test_track", false) else WORLD_SCENE)


func to_menu() -> void:
	get_tree().paused = false
	get_tree().change_scene_to_file(MENU_SCENE)


func _on_node_added(node: Node) -> void:
	# World scenes get the pause menu and the current settings.
	if node == get_tree().current_scene and node.has_node("Bus"):
		apply_world.call_deferred(node)
		if not node.has_node("PauseMenu"):
			var pause := preload("res://menu/pause_menu.gd").new()
			pause.name = "PauseMenu"
			node.add_child.call_deferred(pause)
