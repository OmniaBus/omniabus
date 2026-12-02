extends Node
## Game clock and sky: moves the sun to its real position for the game date/time at the
## world's location and adapts sunlight, sky and fog (day, twilight, night).
## Clouds (shaders/sky.gdshader) drift with the game time; cover and wind change per day.
## Keys: F6 / F7 = one hour back / forward, F8 = time speed (1x, 60x, 600x).

@export var sun_path: NodePath
@export var environment_path: NodePath
@export var world_path: NodePath  # optional TileWorld; its origin gives lat/lon

const SPEEDS := [1.0, 60.0, 600.0]
const DEFAULT_LAT := 48.3069  # Linz
const DEFAULT_LON := 14.2858
const CLOUD_SCALE := 6000.0  # m per repeat of the cloud noise (base layer)
const DETAIL_SCALE := 1400.0  # m per repeat (detail layer)

## Game time as UTC unix seconds. Starts at the real current time.
var unix_utc: float
var speed_index := 0
var lat := DEFAULT_LAT
var lon := DEFAULT_LON
var sun_elevation := 0.0
var sun_azimuth := 0.0
## 0 in daylight, 1 at night: drives street lights, lit windows and baked lamp light.
var night_level := 0.0
var season := {}
var _season_day := -1.0

var _sun: DirectionalLight3D
var _env: Environment
var _sky: ShaderMaterial
var _wind := Vector2(6.0, 2.0)  # m/s at cloud height, east/south
var _sky_elevation := 999.0  # sun elevation at the last sky colour update
var _sun_dir_applied := Vector3.ZERO  # sun direction last applied to the light (ZERO = none yet;
										# angle_to() against a zero vector is 0, so it needs the explicit check)
var _applied_time_setting := ""  # time_mode + fixed_time the clock was last set from


func _ready() -> void:
	add_to_group("game_clock")
	_sun = get_node(sun_path)
	_env = (get_node(environment_path) as WorldEnvironment).environment
	_sky = _env.sky.sky_material as ShaderMaterial
	_sky.set_shader_parameter("cloud_scale", CLOUD_SCALE)
	_sky.set_shader_parameter("detail_scale", DETAIL_SCALE)
	_apply_time_setting()
	if OS.has_environment("OMNIABUS_TIME"):  # e.g. 2026-06-21T05:30:00 (local Austrian time)
		var local := Time.get_unix_time_from_datetime_string(OS.get_environment("OMNIABUS_TIME"))
		unix_utc = local - 3600.0 * SunPosition.vienna_utc_offset(local)
	if not world_path.is_empty():
		var world := get_node(world_path)
		if world.tile.has("origin"):
			lat = world.tile.origin.lat
			lon = world.tile.origin.lon
	_update_sky()
	Game.settings_changed.connect(_on_settings_changed)


## Takes the start time from the settings: the fixed date/time, or the current real time.
func _apply_time_setting() -> void:
	_applied_time_setting = _time_setting_key()
	var chosen: float = Game.start_time_utc()
	unix_utc = chosen if chosen >= 0.0 else Time.get_unix_time_from_system()


func _time_setting_key() -> String:
	# fixed_time only matters in fixed mode; editing it in real mode must not move the clock.
	return "real" if Game.settings.time_mode != "fixed" else "fixed|%s" % Game.settings.fixed_time


## The player changed the date/time in the settings (also possible while paused): jump there
## and refresh everything now. Other settings leave the running clock alone.
func _on_settings_changed() -> void:
	if OS.has_environment("OMNIABUS_TIME") or _time_setting_key() == _applied_time_setting:
		return
	_apply_time_setting()
	refresh()


## Re-applies sun, sky, season and weather right away after a time jump. The normal update
## skips small sun movements and re-rolls the weather only once a day, to avoid expensive
## sky rebuilds every frame; a jump must bypass that.
func refresh() -> void:
	_sun_dir_applied = Vector3.ZERO
	_sky_elevation = 999.0
	_season_day = -1.0
	_update_sky()


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey and event.pressed and not event.echo):
		return
	match event.physical_keycode:
		KEY_F6:
			unix_utc -= 3600.0
			refresh()
		KEY_F7:
			unix_utc += 3600.0
			refresh()
		KEY_F8:
			speed_index = (speed_index + 1) % SPEEDS.size()


func _process(delta: float) -> void:
	unix_utc += delta * SPEEDS[speed_index]
	_update_sky()


func local_time_text() -> String:
	var local := unix_utc + 3600.0 * SunPosition.vienna_utc_offset(unix_utc)
	var d := Time.get_datetime_dict_from_unix_time(int(local))
	var days := ["So", "Mo", "Di", "Mi", "Do", "Fr", "Sa"]
	var speed := "" if speed_index == 0 else "  ×%d" % int(SPEEDS[speed_index])
	return "%s %02d.%02d. %02d:%02d%s" % [days[d.weekday], d.day, d.month, d.hour, d.minute, speed]


func _update_season() -> void:
	var day := floorf(Season.day_of_year(unix_utc + 3600.0 * SunPosition.vienna_utc_offset(unix_utc)))
	if day == _season_day:
		return
	_season_day = day
	season = Season.at_day(day)
	for key in season:
		RenderingServer.global_shader_parameter_set("season_" + key, season[key])
	_update_weather(day)


## Cloud cover and wind for the day: random but fixed per date (OMNIABUS_CLOUDS overrides
## the cover, 0..1). Changing the cover rebuilds sky radiance, so this runs once a day.
func _update_weather(day: float) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(int(day) + 1000 * Time.get_datetime_dict_from_unix_time(int(unix_utc)).year)
	var cover := rng.randf_range(0.15, 0.6)
	if OS.has_environment("OMNIABUS_CLOUDS"):
		cover = clampf(OS.get_environment("OMNIABUS_CLOUDS").to_float(), 0.0, 1.0)
	_wind = Vector2.from_angle(rng.randf() * TAU) * rng.randf_range(3.0, 12.0)
	_sky.set_shader_parameter("cloud_coverage", cover)


func _update_clouds() -> void:
	var drift := _wind * fmod(unix_utc, 86400.0 * 365.0)
	var base := (drift / CLOUD_SCALE).posmod(1.0)
	var detail := (drift * 1.4 / DETAIL_SCALE).posmod(1.0)
	RenderingServer.global_shader_parameter_set("sky_cloud_offset", Vector4(-base.x, -base.y, -detail.x, -detail.y))


func _update_sky() -> void:
	_update_season()
	_update_clouds()
	var pos := SunPosition.compute(unix_utc, lat, lon)
	sun_elevation = pos.x
	sun_azimuth = pos.y
	var to_sun := SunPosition.direction(pos.x, pos.y)
	# Moving the sun makes Godot re-render the sky (the sun disc is part of it), which costs
	# several ms per frame: only follow the sun once it has moved by more than 0.1 deg.
	if _sun_dir_applied == Vector3.ZERO or _sun_dir_applied.angle_to(to_sun) > deg_to_rad(0.1):
		_sun_dir_applied = to_sun
		_sun.global_transform = Transform3D(Basis.looking_at(-to_sun, Vector3.UP if absf(to_sun.y) < 0.99 else Vector3.FORWARD), _sun.global_position)

	# Changing sky colours makes Godot rebuild the sky lighting (radiance), which is expensive:
	# only do it when the sun has moved noticeably. The light itself follows every frame.
	night_level = 1.0 - smoothstep(-4.0, 3.0, pos.x)
	RenderingServer.global_shader_parameter_set("night_level", night_level)
	var day_light := 1.25 * smoothstep(-1.0, 8.0, pos.x)
	_sun.light_energy = day_light
	var shadows: bool = pos.x > 0.5 and _sun.get_meta("shadows_allowed", true)
	if _sun.shadow_enabled != shadows:
		_sun.shadow_enabled = shadows
	if absf(pos.x - _sky_elevation) < 0.5:
		return
	_sky_elevation = pos.x

	# 0 at night, 1 in full daylight; twilight while the sun is between -6° and +10°.
	var day := smoothstep(-6.0, 10.0, pos.x)
	var low := 1.0 - smoothstep(2.0, 25.0, pos.x)  # warm light near the horizon
	_sun.light_color = Color(1.0, 0.97, 0.92).lerp(Color(1.0, 0.62, 0.36), low)
	_sky.set_shader_parameter("sky_top_color", Color(0.02, 0.03, 0.08).lerp(Color(0.35, 0.55, 0.85), day))
	# Night blue -> twilight violet -> day haze; an orange glow only while the sun is near the horizon.
	var twilight := 1.0 - absf(clampf(pos.x, -8.0, 8.0)) / 8.0
	var horizon := Color(0.05, 0.06, 0.12).lerp(Color(0.72, 0.8, 0.9), day)
	horizon = horizon.lerp(Color(0.55, 0.48, 0.62), twilight * (1.0 - day) * 0.9)
	horizon = horizon.lerp(Color(0.98, 0.62, 0.38), twilight * smoothstep(-3.0, 1.0, pos.x) * 0.7)
	_sky.set_shader_parameter("sky_horizon_color", horizon)
	_sky.set_shader_parameter("ground_horizon_color", horizon)
	_sky.set_shader_parameter("sky_energy", lerpf(0.15, 1.0, day))
	_sky.set_shader_parameter("cloud_glow", twilight * smoothstep(-6.0, 0.0, pos.x) * 0.9)
	_env.ambient_light_energy = lerpf(0.25, 1.0, day)
	_env.fog_light_color = horizon
