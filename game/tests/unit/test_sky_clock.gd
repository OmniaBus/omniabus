extends "res://tests/framework/test_case.gd"
## SkyClock (world/sky_clock.gd): game time, local time text, night level, sun light, weather.

const SKY_CLOCK := preload("res://world/sky_clock.gd")

var _saved := {}


func before_each() -> void:
	_saved = game().settings.duplicate()
	set_env("OMNIABUS_TIME", "")
	set_env("OMNIABUS_CLOUDS", "")


func after_each() -> void:
	game().settings = _saved


## A minimal world: sun, environment with the sky shader material, the clock; optionally a
## world node with a tile origin. The clock starts at `local_time` (fixed time setting).
func _clock(local_time: String, origin := {}) -> Node:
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


func test_weather_is_fixed_per_day() -> void:
	var clock := _clock("2026-05-10T09:00:00")
	var sky: ShaderMaterial = clock._sky
	var cover: float = sky.get_shader_parameter("cloud_coverage")
	assert_between(cover, 0.15, 0.6, "random cover range")
	clock.unix_utc += 6 * 3600.0
	clock.refresh()
	assert_eq(sky.get_shader_parameter("cloud_coverage"), cover, "same day, same cover")
	var other := _clock("2026-05-10T18:00:00")
	assert_eq(other._sky.get_shader_parameter("cloud_coverage"), cover, "deterministic per date")


func test_cloud_override() -> void:
	set_env("OMNIABUS_CLOUDS", "0.9")
	assert_near(_clock("2026-05-10T09:00:00")._sky.get_shader_parameter("cloud_coverage"), 0.9, 1e-6, "override")
	set_env("OMNIABUS_CLOUDS", "7")
	assert_near(_clock("2026-05-11T09:00:00")._sky.get_shader_parameter("cloud_coverage"), 1.0, 1e-6, "clamped")
