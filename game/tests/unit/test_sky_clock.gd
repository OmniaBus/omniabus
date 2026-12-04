extends "res://tests/framework/test_case.gd"
## SkyClock (world/sky_clock.gd): game time, local time text, night level, sun light, weather.

const SKY_CLOCK := preload("res://world/sky_clock.gd")

var _saved := {}


func before_each() -> void:
	_saved = game().settings.duplicate()
	set_env("OMNIABUS_TIME", "")
	set_env("OMNIABUS_CLOUDS", "")
	set_env("OMNIABUS_WEATHER", "")
	set_env("OMNIABUS_SNOW_COVER", "")
	game().settings.weather_mode = "random"
	game().settings.lightning = true


func after_each() -> void:
	game().settings = _saved


## A minimal world: sun, environment with the sky shader material, the clock; optionally a
## world node with a tile origin. The clock starts at `local_time` (fixed time setting).
func _clock(local_time: String, origin := {}, weather := "clear") -> Node:
	game().settings.weather_mode = weather
	game().settings.time_mode = "fixed"
	game().settings.fixed_time = local_time
	var root := Node3D.new()
	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	root.add_child(sun)
	var env := WorldEnvironment.new()
	env.name = "Env"
	env.environment = Environment.new()
	env.environment.sky = Sky.new()
	env.environment.sky.sky_material = load("res://world/sky_material.tres")
	root.add_child(env)
	var clock: Node = SKY_CLOCK.new()
	clock.name = "Clock"
	clock.sun_path = NodePath("../Sun")
	clock.environment_path = NodePath("../Env")
	if origin:
		var world_script := GDScript.new()
		world_script.source_code = "extends Node\nvar tile := {}\n"
		world_script.reload()
		var world: Node = world_script.new()
		world.name = "World"
		world.tile = {"origin": origin}
		root.add_child(world)
		clock.world_path = NodePath("../World")
	root.add_child(clock)
	add_to_tree(root)
	return clock


func _unix_local(iso: String) -> float:
	var local := Time.get_unix_time_from_datetime_string(iso)
	return local - 3600.0 * SunPosition.vienna_utc_offset(local)


func test_starts_at_the_fixed_time() -> void:
	var clock := _clock("2026-12-02T12:00:00")
	assert_near(clock.unix_utc, _unix_local("2026-12-02T12:00:00"), 1.0, "UTC start time")
	assert_eq(clock.local_time_text(), "Mi 02.12. 12:00")


func test_local_time_text_in_summer_time() -> void:
	var clock := _clock("2026-07-04T23:59:00")
	assert_eq(clock.local_time_text(), "Sa 04.07. 23:59")


func test_env_time_overrides_the_setting() -> void:
	set_env("OMNIABUS_TIME", "2026-06-21T05:30:00")
	var clock := _clock("2026-12-02T12:00:00")
	assert_eq(clock.local_time_text(), "So 21.06. 05:30")


func test_day_and_night() -> void:
	var noon := _clock("2026-06-21T13:00:00")
	assert_near(noon.night_level, 0.0, 1e-6, "summer noon")
	var sun := noon.get_node("../Sun") as DirectionalLight3D
	assert_near(sun.light_energy, 1.25, 1e-6, "full daylight")
	assert_true(sun.shadow_enabled, "sun casts shadows")
	assert_true(sun.global_transform.basis.z.y > 0.8, "light points down from a high sun")
	var night := _clock("2026-12-21T22:00:00")
	assert_near(night.night_level, 1.0, 1e-6, "winter night")
	var moon_sun := night.get_node("../Sun") as DirectionalLight3D
	assert_near(moon_sun.light_energy, 0.0, 1e-6, "no sunlight")
	assert_false(moon_sun.shadow_enabled, "no shadows at night")


func test_shadows_respect_the_setting() -> void:
	var clock := _clock("2026-06-21T13:00:00")
	var sun := clock.get_node("../Sun") as DirectionalLight3D
	sun.set_meta("shadows_allowed", false)
	clock.refresh()
	assert_false(sun.shadow_enabled)


func test_season_follows_the_date() -> void:
	assert_true(_clock("2026-07-15T12:00:00").season.leaves > 0.99, "July leaves")
	assert_true(_clock("2026-01-15T12:00:00").season.dormant > 0.99, "January dormant")


func test_tile_origin_sets_the_location() -> void:
	# Sydney: 03:00 in Vienna is 13:00 there, a high summer sun in the north.
	var clock := _clock("2026-12-21T03:00:00", {"lat": -33.87, "lon": 151.21})
	assert_eq(clock.lat, -33.87)
	assert_eq(clock.lon, 151.21)
	assert_true(clock.sun_elevation > 70.0, "Sydney noon sun (%.1f deg)" % clock.sun_elevation)
	assert_true(clock.sun_azimuth < 30.0 or clock.sun_azimuth > 330.0, "in the north (%.0f deg)" % clock.sun_azimuth)


func test_hour_keys_and_speed() -> void:
	var clock := _clock("2026-12-02T12:00:00")
	var key := func(code: Key) -> InputEventKey:
		var e := InputEventKey.new()
		e.physical_keycode = code
		e.pressed = true
		return e
	clock._unhandled_input(key.call(KEY_F7))
	assert_eq(clock.local_time_text(), "Mi 02.12. 13:00", "F7 +1 h")
	clock._unhandled_input(key.call(KEY_F6))
	clock._unhandled_input(key.call(KEY_F6))
	assert_eq(clock.local_time_text(), "Mi 02.12. 11:00", "F6 -1 h")
	clock._unhandled_input(key.call(KEY_F8))
	assert_eq(clock.local_time_text(), "Mi 02.12. 11:00  ×60", "F8 shows the speed")
	var before: float = clock.unix_utc
	clock._process(1.0)
	assert_near(clock.unix_utc - before, 60.0, 1e-6, "60x speed")
	clock._unhandled_input(key.call(KEY_F8))
	clock._unhandled_input(key.call(KEY_F8))
	assert_eq(clock.speed_index, 0, "F8 wraps back to real time")


func test_random_weather_is_deterministic() -> void:
	var a := _clock("2026-05-10T09:00:00", {}, "random")
	var b := _clock("2026-05-10T09:00:00", {}, "random")
	assert_eq(a._sky.get_shader_parameter("cloud_coverage"), a.weather.conditions.cover, "cover from the weather")
	assert_eq(a.weather.type_name(), b.weather.type_name(), "same weather at the same time")
	assert_eq(a.weather.wetness, b.weather.wetness)


func test_fixed_weather_drives_sky_light_and_fog() -> void:
	# The sky material is shared: check its parameters right after each clock is made.
	var clear := _clock("2026-06-21T13:00:00")
	var rain := _clock("2026-06-21T13:00:00", {}, "heavy_rain")
	assert_near(rain._sky.get_shader_parameter("cloud_coverage"), 1.0, 1e-6, "full cover")
	assert_true(rain._sky.get_shader_parameter("cloud_shade") > 0.5, "dark clouds")
	var fog := _clock("2026-06-21T13:00:00", {}, "fog")
	var sun_clear := clear.get_node("../Sun") as DirectionalLight3D
	var sun_rain := rain.get_node("../Sun") as DirectionalLight3D
	assert_true(sun_clear.shadow_enabled, "shadows in sunshine")
	assert_false(sun_rain.shadow_enabled, "no shadows under a closed cloud deck")
	assert_true(sun_rain.light_energy < 0.5 * sun_clear.light_energy, "overcast swallows sunlight")
	var env_clear: Environment = clear._env
	var env_fog: Environment = fog._env
	assert_true(env_fog.fog_density > env_clear.fog_density + 0.012, "thick fog")
	assert_true(rain._env.fog_density > env_clear.fog_density, "rain haze")
	assert_near(rain.weather.wetness, 1.0, 1e-6, "soaked")
	assert_near(rain._wet_applied, 1.0, 1e-6, "wetness global")
	assert_true(rain._precipitation.get_node("Rain").emitting, "rain particles")
	assert_false(rain._precipitation.get_node("Snow").emitting, "no snow particles")
	assert_false(clear._precipitation.get_node("Rain").emitting, "dry")


func test_fog_base_follows_the_view_distance() -> void:
	var clock := _clock("2026-06-21T13:00:00", {}, "fog")
	var env: Environment = clock._env
	var before := env.fog_density
	env.set_meta("base_fog_density", 0.01)
	game().settings_changed.emit()
	assert_near(env.fog_density - before, 0.01 - clock._base_fog_density, 1e-6, "weather fog on top of the new base")


func test_weather_setting_applies_live() -> void:
	var clock := _clock("2026-01-15T12:00:00")
	assert_near(clock.weather.snow_cover, 0.0, 1e-6, "fixed clear: no snow")
	game().settings.weather_mode = "snow"
	game().settings_changed.emit()
	assert_eq(clock.weather.type_name(), "snow")
	assert_true(clock.weather.snow_cover > 0.99, "settled snow cover")
	assert_true(clock._precipitation.get_node("Snow").emitting, "snowing")
	game().settings.lightning = false
	game().settings_changed.emit()
	assert_false(clock.weather.lightning_enabled, "lightning setting")


func test_weather_env_override() -> void:
	set_env("OMNIABUS_WEATHER", "storm")
	var clock := _clock("2026-06-21T13:00:00")
	assert_eq(clock.weather.type_name(), "storm")
	assert_true(clock.weather.wind_speed > 13.0, "storm wind")


func test_clouds_drift_with_the_wind() -> void:
	var clock := _clock("2026-06-21T13:00:00", {}, "storm")
	clock._cloud_drift = Vector2(3000.0, 3000.0)  # away from the wrap-around
	var before: Vector2 = clock._cloud_drift
	clock._process(1.0)
	var moved: Vector2 = clock._cloud_drift - before
	assert_true(moved.length() > 30.0, "fast storm clouds (%.1f m/s)" % moved.length())
	assert_true(moved.normalized().dot(clock.weather.wind_direction) > 0.99, "downwind")


func test_snow_cover_override() -> void:
	set_env("OMNIABUS_SNOW_COVER", "0.7")
	assert_near(_clock("2026-06-21T13:00:00")._snow_applied, 0.7, 1e-6, "override")


func test_road_snow_globals() -> void:
	var clock := _clock("2026-01-15T12:00:00", {}, "snow")
	assert_true(clock.weather.road_snow > 0.2, "heavy snowfall: a layer on the roads")
	assert_near(clock._road_snow_applied, clock.weather.road_snow, 1e-6, "road snow global")
	assert_near(clock._road_wet_applied, clock.weather.road_wetness, 1e-6, "road wetness global")
	clock.weather.road_snow = 0.003
	clock._apply_weather()
	clock.weather.road_snow = 0.0
	clock._apply_weather()
	assert_eq(clock._road_snow_applied, 0.0, "the final 0 is applied (cleared roads)")


func test_road_snow_overrides() -> void:
	set_env("OMNIABUS_SNOW_COVER", "0.8")
	var clock := _clock("2026-06-21T13:00:00")
	assert_eq(clock._road_snow_applied, 0.0, "cleared roads")
	assert_near(clock._road_wet_applied, 0.68, 1e-6, "salt slush with the snow cover override")
	set_env("OMNIABUS_ROAD_SNOW", "0.5")
	assert_near(_clock("2026-06-22T13:00:00")._road_snow_applied, 0.5, 1e-6, "road snow override")


func test_cloud_override() -> void:
	set_env("OMNIABUS_CLOUDS", "0.9")
	assert_near(_clock("2026-05-10T09:00:00")._sky.get_shader_parameter("cloud_coverage"), 0.9, 1e-6, "override")
	set_env("OMNIABUS_CLOUDS", "7")
	assert_near(_clock("2026-05-11T09:00:00")._sky.get_shader_parameter("cloud_coverage"), 1.0, 1e-6, "clamped")


func test_drying_ground_reaches_exactly_zero() -> void:
	var clock := _clock("2026-06-21T13:00:00", {}, "heavy_rain")
	assert_near(clock._wet_applied, 1.0, 1e-6, "wet")
	clock.weather.wetness = 0.003
	clock._apply_weather()
	clock.weather.wetness = 0.0
	clock._apply_weather()
	assert_eq(clock._wet_applied, 0.0, "the final 0 is applied (shaders skip their wet code)")


func test_lightning_brightens_and_returns() -> void:
	var clock := _clock("2026-07-20T17:00:00", {}, "thunderstorm")
	var env: Environment = clock._env
	var ambient := env.ambient_light_energy
	clock.weather.flash = 1.0
	clock._apply_weather()
	assert_near(env.background_energy_multiplier, 2.5, 1e-6, "brighter sky")
	assert_near(env.ambient_light_energy, ambient * 3.0, 1e-4, "brighter ambient light")
	clock.weather.flash = 0.0
	clock._apply_weather()
	assert_near(env.background_energy_multiplier, 1.0, 1e-6, "sky back to normal")
	assert_near(env.ambient_light_energy, ambient, 1e-4, "ambient back to normal")


func test_invalid_weather_setting_falls_back_to_random() -> void:
	var clock := _clock("2026-06-21T13:00:00", {}, "random")
	game().settings.weather_mode = 42  # e.g. a hand-edited settings.cfg
	game().settings_changed.emit()
	assert_true(clock.weather.source is Weather.RandomSource, "non-string setting -> random weather")
