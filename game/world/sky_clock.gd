extends Node
## Game clock and sky: moves the sun to its real position for the game date/time at the
## world's location and adapts sunlight, sky and fog (day, twilight, night).
## Local weather (world/weather.gd) drives cloud cover, light, fog, rain/snow particles,
## lightning and the shader globals `weather_wetness`, `weather_snow` (cover of open ground),
## `weather_road_snow`, `weather_road_wet` (cleared roads: fresh layer, salt slush) and `wind`.
## Clouds (shaders/sky.gdshader) drift with the wind.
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
## Live weather; read wind, wetness etc. from here (see world/weather.gd).
var weather: Weather
var _season_day := -1.0

var _sun: DirectionalLight3D
var _env: Environment
var _sky: ShaderMaterial
var _cloud_drift := Vector2.ZERO  # m the clouds have moved (wrapped at CLOUD_SCALE)
var _precipitation: Node3D
var _base_fog_density := 0.0006
var _cover_applied := -1.0
var _gloom_applied := -1.0  # gloom at the last sky colour update
var _wet_applied := -1.0
var _snow_applied := -1.0
var _rain_applied := -1.0
var _ice_applied := -1.0
var _road_snow_applied := -1.0
var _road_wet_applied := -1.0
var _flash_applied := 0.0
var _sky_elevation := 999.0  # sun elevation at the last sky colour update
var _sun_dir_applied := Vector3.ZERO  # sun direction last applied to the light (ZERO = none yet;
										# angle_to() against a zero vector is 0, so it needs the explicit check)
var _applied_time_setting := ""  # time_mode + fixed_time the clock was last set from
var _applied_weather_setting := ""
var _override_cover := -1.0  # OMNIABUS_CLOUDS / _SNOW_COVER / _ROAD_SNOW / _FLASH (0..1), -1 = none
var _override_snow := -1.0
var _override_road_snow := -1.0
var _override_flash := -1.0


func _ready() -> void:
	add_to_group("game_clock")
	_sun = get_node(sun_path)
	_env = (get_node(environment_path) as WorldEnvironment).environment
	_sky = _env.sky.sky_material as ShaderMaterial
	_sky.set_shader_parameter("cloud_scale", CLOUD_SCALE)
	_sky.set_shader_parameter("detail_scale", DETAIL_SCALE)
	_base_fog_density = _env.fog_density
	# Screenshot/probe overrides are fixed for the run: read them once, not every frame.
	_override_cover = _env_override("OMNIABUS_CLOUDS")
	_override_snow = _env_override("OMNIABUS_SNOW_COVER")
	_override_road_snow = _env_override("OMNIABUS_ROAD_SNOW")
	_override_flash = _env_override("OMNIABUS_FLASH")
	_apply_time_setting()
	if OS.has_environment("OMNIABUS_TIME"):  # e.g. 2026-06-21T05:30:00 (local Austrian time)
		var local := Time.get_unix_time_from_datetime_string(OS.get_environment("OMNIABUS_TIME"))
		unix_utc = local - 3600.0 * SunPosition.vienna_utc_offset(local)
	if not world_path.is_empty():
		var world := get_node(world_path)
		if world.tile.has("origin"):
			lat = world.tile.origin.lat
			lon = world.tile.origin.lon
	_precipitation = preload("res://world/precipitation.gd").new()
	_precipitation.name = "Precipitation"
	add_child(_precipitation)
	_apply_weather_setting()
	_update_sky()
	Game.settings_changed.connect(_on_settings_changed)


## 0..1 from an environment variable, or -1 if it is not set.
static func _env_override(name: String) -> float:
	return clampf(OS.get_environment(name).to_float(), 0.0, 1.0) if OS.has_environment(name) else -1.0


## Weather source from the settings (random or a fixed type); OMNIABUS_WEATHER overrides it
## (e.g. rain, for screenshots and perf probes). The ground state (wet, snow) is settled.
func _apply_weather_setting() -> void:
	_applied_weather_setting = _weather_setting_key()
	var mode := str(Game.settings.weather_mode)  # settings.cfg may hold anything
	if OS.has_environment("OMNIABUS_WEATHER"):
		mode = OS.get_environment("OMNIABUS_WEATHER")
	var src := Weather.source_for(mode)
	src.lat = lat
	src.lon = lon
	if weather == null:
		weather = Weather.new(src)
	weather.source = src
	weather.lightning_enabled = bool(Game.settings.lightning)
	weather.settle(unix_utc)


func _weather_setting_key() -> String:
	return "%s|%s" % [Game.settings.weather_mode, Game.settings.lightning]


## Takes the start time from the settings: the fixed date/time, or the current real time.
func _apply_time_setting() -> void:
	_applied_time_setting = _time_setting_key()
	var chosen: float = Game.start_time_utc()
	unix_utc = chosen if chosen >= 0.0 else Time.get_unix_time_from_system()


func _time_setting_key() -> String:
	# fixed_time only matters in fixed mode; editing it in real mode must not move the clock.
	return "real" if Game.settings.time_mode != "fixed" else "fixed|%s" % Game.settings.fixed_time


## The player changed the date/time or the weather in the settings (also possible while
## paused): jump there and refresh everything now. Other settings leave the running clock
## alone (the fog is re-applied: its base density follows the view distance).
func _on_settings_changed() -> void:
	var time_changed := not OS.has_environment("OMNIABUS_TIME") and _time_setting_key() != _applied_time_setting
	var weather_changed := _weather_setting_key() != _applied_weather_setting
	if time_changed:
		_apply_time_setting()
	if weather_changed:
		_apply_weather_setting()
	if time_changed or weather_changed:
		refresh()
	else:
		_apply_weather()


## Re-applies sun, sky, season and weather right away after a time jump. The normal update
## skips small sun movements and re-rolls the weather only once a day, to avoid expensive
## sky rebuilds every frame; a jump must bypass that.
func refresh() -> void:
	_sun_dir_applied = Vector3.ZERO
	_sky_elevation = 999.0
	_season_day = -1.0
	weather.settle(unix_utc)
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
	var dt_game: float = delta * SPEEDS[speed_index]
	unix_utc += dt_game
	weather.update(unix_utc, dt_game, delta)
	_cloud_drift = (_cloud_drift + _cloud_wind() * dt_game).posmod(CLOUD_SCALE)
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


## Clouds move faster than the ground wind (m/s, world x/z), storm clouds race.
func _cloud_wind() -> Vector2:
	return weather.wind_direction * (4.0 + 2.5 * weather.wind_speed)


func _update_clouds() -> void:
	var base := (_cloud_drift / CLOUD_SCALE).posmod(1.0)
	var detail := (_cloud_drift * 1.4 / DETAIL_SCALE).posmod(1.0)
	RenderingServer.global_shader_parameter_set("sky_cloud_offset", Vector4(-base.x, -base.y, -detail.x, -detail.y))


## Applies the weather that is cheap to change every frame (shader globals, fog, particles,
## lightning) and the cloud cover, which rebuilds sky radiance: only on noticeable change.
## Returns true when the sky colours need an update (the gloom changed noticeably).
func _apply_weather() -> bool:
	var c := weather.conditions
	var gloom: float = c.gloom
	var cover: float = c.cover
	if _override_cover >= 0.0:
		cover = _override_cover
	if _changed(cover, _cover_applied, 0.03):
		_cover_applied = cover
		_sky.set_shader_parameter("cloud_coverage", cover)
	var snow := weather.snow_cover
	var road_snow := weather.road_snow
	var road_wet := weather.road_wetness
	if _override_snow >= 0.0:
		snow = _override_snow
		road_wet = maxf(road_wet, snow * 0.85)  # salt slush, as Weather would have it
	if _override_road_snow >= 0.0:
		road_snow = _override_road_snow
		road_wet = maxf(road_wet, road_snow)
	# The shaders skip their weather code at exactly 0: always push the final 0 (and 1).
	if _changed(weather.wetness, _wet_applied, 0.005):
		_wet_applied = weather.wetness
		RenderingServer.global_shader_parameter_set("weather_wetness", _wet_applied)
	if _changed(snow, _snow_applied, 0.005):
		_snow_applied = snow
		RenderingServer.global_shader_parameter_set("weather_snow", _snow_applied)
	if _changed(float(c.rain), _rain_applied, 0.02):  # rain ripples on water
		_rain_applied = c.rain
		RenderingServer.global_shader_parameter_set("weather_rain", _rain_applied)
	if _changed(weather.ice, _ice_applied, 0.01):  # frozen ponds
		_ice_applied = weather.ice
		RenderingServer.global_shader_parameter_set("water_ice", _ice_applied)
	if _changed(road_snow, _road_snow_applied, 0.005):
		_road_snow_applied = road_snow
		RenderingServer.global_shader_parameter_set("weather_road_snow", _road_snow_applied)
	if _changed(road_wet, _road_wet_applied, 0.005):
		_road_wet_applied = road_wet
		RenderingServer.global_shader_parameter_set("weather_road_wet", _road_wet_applied)
	var w := weather.wind
	RenderingServer.global_shader_parameter_set("wind", Vector4(weather.wind_direction.x, weather.wind_direction.y,
			weather.wind_speed, weather.gust_speed))

	# Fog: the base density follows the view distance setting (Game.apply_world); weather adds
	# to it, up to ~200 m visibility in thick fog.
	var base_fog: float = _env.get_meta("base_fog_density", _base_fog_density)
	var fog: float = c.fog
	var density := base_fog + 0.016 * pow(fog, 1.5)
	if not is_equal_approx(_env.fog_density, density):
		_env.fog_density = density
	var aerial := lerpf(0.6, 0.1, minf(fog * 2.0, 1.0))
	if not is_equal_approx(_env.fog_aerial_perspective, aerial):
		_env.fog_aerial_perspective = aerial

	var light := smoothstep(-6.0, 10.0, sun_elevation) * (1.0 - 0.3 * gloom)
	_precipitation.set_weather(c.rain, c.snow, w, light)

	# Lightning: a soft, brief brightening of sky and ambient light (no strobe, see Weather).
	# OMNIABUS_FLASH=0..1 holds a flash for screenshots.
	var flash := weather.flash
	if _override_flash >= 0.0:
		flash = _override_flash
	if flash != _flash_applied:
		_flash_applied = flash
		_env.background_energy_multiplier = 1.0 + 1.5 * _flash_applied
		_env.ambient_light_energy = _ambient_energy() * (1.0 + 2.0 * _flash_applied)

	return _changed(gloom, _gloom_applied, 0.03)


## True when `value` moved more than `step` from `applied`, or reached 0 or 1 exactly.
static func _changed(value: float, applied: float, step: float) -> bool:
	return absf(value - applied) > step or (value != applied and (value <= 0.0 or value >= 0.999))


## Ambient light for the sun elevation and the weather (without lightning).
func _ambient_energy() -> float:
	return lerpf(0.25, 1.0, smoothstep(-6.0, 10.0, sun_elevation)) * (1.0 - 0.25 * float(weather.conditions.gloom))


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
	var gloom: float = weather.conditions.gloom
	var sky_dirty := _apply_weather()
	# Overcast skies swallow most direct sunlight; the light that is left is diffuse.
	var day_light := 1.25 * smoothstep(-1.0, 8.0, pos.x) * (1.0 - 0.8 * gloom)
	if not is_equal_approx(_sun.light_energy, day_light):
		_sun.light_energy = day_light
	# Under a closed cloud deck shadows would be invisible anyway: switch them off (saves the
	# shadow pass) and fade them out on the way there.
	var shadows: bool = pos.x > 0.5 and _sun.get_meta("shadows_allowed", true) and gloom < 0.7
	if _sun.shadow_enabled != shadows:
		_sun.shadow_enabled = shadows
	var shadow_opacity := 1.0 - smoothstep(0.1, 0.7, gloom)
	if not is_equal_approx(_sun.shadow_opacity, shadow_opacity):
		_sun.shadow_opacity = shadow_opacity
	if absf(pos.x - _sky_elevation) < 0.5 and not sky_dirty:
		return
	_sky_elevation = pos.x
	_gloom_applied = gloom

	# 0 at night, 1 in full daylight; twilight while the sun is between -6° and +10°.
	var day := smoothstep(-6.0, 10.0, pos.x)
	var low := 1.0 - smoothstep(2.0, 25.0, pos.x)  # warm light near the horizon
	_sun.light_color = Color(1.0, 0.97, 0.92).lerp(Color(1.0, 0.62, 0.36), low * (1.0 - gloom)).lerp(Color(0.85, 0.88, 0.92), gloom * 0.6)
	# Grey weather: the blue drains out of the sky, it gets darker.
	var grey := Color(0.5, 0.53, 0.57) * lerpf(0.06, 1.0, day)
	var top := Color(0.02, 0.03, 0.08).lerp(Color(0.35, 0.55, 0.85), day).lerp(grey * 0.9, gloom * 0.9)
	_sky.set_shader_parameter("sky_top_color", top)
	# Night blue -> twilight violet -> day haze; an orange glow only while the sun is near the horizon.
	var twilight := 1.0 - absf(clampf(pos.x, -8.0, 8.0)) / 8.0
	var horizon := Color(0.05, 0.06, 0.12).lerp(Color(0.72, 0.8, 0.9), day)
	horizon = horizon.lerp(Color(0.55, 0.48, 0.62), twilight * (1.0 - day) * 0.9)
	horizon = horizon.lerp(Color(0.98, 0.62, 0.38), twilight * smoothstep(-3.0, 1.0, pos.x) * 0.7 * (1.0 - gloom))
	horizon = horizon.lerp(grey, gloom * 0.85)
	_sky.set_shader_parameter("sky_horizon_color", horizon)
	_sky.set_shader_parameter("ground_horizon_color", horizon)
	_sky.set_shader_parameter("sky_energy", lerpf(0.15, 1.0, day) * (1.0 - 0.35 * gloom))
	_sky.set_shader_parameter("cloud_glow", twilight * smoothstep(-6.0, 0.0, pos.x) * 0.9 * (1.0 - gloom))
	_sky.set_shader_parameter("cloud_shade", gloom)
	_env.ambient_light_energy = _ambient_energy() * (1.0 + 2.0 * _flash_applied)
	_env.fog_light_color = horizon
