extends "res://tests/framework/test_case.gd"
## Bus sound (bus/bus_sound.gd, core/audio_mix.gd, VehicleSoundStream): which events play which
## effect, the air system, the reversing beeper, the built-in warning sounds of packages without
## [[sounds]], cab muffling for a listener inside, [sound] of format 0.3 and the volume settings.
## The synthesis itself is measured in tests/sim/test_audio.cpp.

const BUS_SCENE := preload("res://bus/bus.tscn")
const DEFAULT_DIR := "res://vehicles/default"
const PKG := "user://test-sound-bus"


func after_each() -> void:
	super.after_each()
	if DirAccess.dir_exists_absolute(PKG):
		for d in ["scripts", ""]:
			var dir := PKG.path_join(d)
			for f in DirAccess.get_files_at(dir):
				DirAccess.remove_absolute(dir.path_join(f))
			DirAccess.remove_absolute(dir)
	AudioMix.set_cab(0.0)


func _bus_in_tree(dir := ProjectSettings.globalize_path(DEFAULT_DIR)) -> BusVehicle:
	set_env("OMNIABUS_BUS", dir)
	var root := Node3D.new()
	var ground := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	shape.shape = WorldBoundaryShape3D.new()
	ground.add_child(shape)
	root.add_child(ground)
	var bus := BUS_SCENE.instantiate() as BusVehicle
	bus.external_control = true
	root.add_child(bus)
	add_to_tree(root)
	return bus


## A copy of the default package in PKG with `extra` in its definition. `silent` = as written for
## format 0.1: without [[sounds]]. `script` replaces its door script. Returns the absolute path.
func _package(extra := "", silent := false, script := "") -> String:
	DirAccess.make_dir_recursive_absolute(PKG.path_join("scripts"))
	var manifest := FileAccess.get_file_as_string(DEFAULT_DIR.path_join("package.toml"))
	var versioned := manifest.replace('format_version = "0.2"', 'format_version = "%s"' % ("0.1" if silent else "0.3"))
	assert_true(versioned != manifest, "the default package still says format 0.2")
	var vehicle := FileAccess.get_file_as_string(DEFAULT_DIR.path_join("vehicle.toml"))
	var lua := script if not script.is_empty() else FileAccess.get_file_as_string(DEFAULT_DIR.path_join("scripts/doors.lua"))
	if silent:
		for sound in [["door_warning", "buzzer"], ["stop_chime", "chime"]]:
			var entry := '[[sounds]]\nname = "%s"\nkind = "%s"\n' % sound
			assert_true(vehicle.contains(entry), "the default package has the sound " + sound[0])
			vehicle = vehicle.replace(entry, "")
			lua = lua.replace('vehicle.set("sound.%s", on)' % sound[0], "")
	const ANCHOR := "# Lua scripts, each in its own sandbox"
	assert_true(vehicle.contains(ANCHOR), "anchor for the extra definition")
	vehicle = vehicle.replace(ANCHOR, extra + "\n" + ANCHOR)
	for f in [["package.toml", versioned], ["vehicle.toml", vehicle], ["scripts/doors.lua", lua]]:
		var file := FileAccess.open(PKG.path_join(f[0]), FileAccess.WRITE)
		file.store_string(f[1])
		file.close()
	return ProjectSettings.globalize_path(PKG)


func _frames(n: int) -> void:
	for i in n:
		await tree.physics_frame


func test_effects_are_rendered_once() -> void:
	for name in VehicleSoundStream.effect_names():
		var wav := BusSound.effect(name)
		assert_true(wav != null and wav.data.size() > 100, "effect %s renders" % name)
	assert_true(BusSound.effect("air_flow") == BusSound.effect("air_flow"), "cached")
	assert_eq(BusSound.effect("rain").loop_mode, AudioStreamWAV.LOOP_FORWARD, "rain loops")
	assert_eq(BusSound.effect("door_closed").loop_mode, AudioStreamWAV.LOOP_DISABLED, "door thump does not")
	assert_true(VehicleSoundStream.render_effect("nope", 1, 44100) == null, "unknown effect")


func test_bus_runs_engine_and_road() -> void:
	var bus := _bus_in_tree()
	assert_true(bus.sound != null, "every bus gets sound, also without [sound]")
	assert_eq(bus.sound.engine_stream.get_voice(), "engine")
	assert_eq(bus.sound.road_stream.get_voice(), "road")
	await _frames(2)
	assert_true(bus.sound.is_playing("Engine") and bus.sound.is_playing("Road"), "voices play")
	var engine: AudioStreamPlayer3D = bus.sound.get_node("Engine")
	assert_eq(engine.bus, AudioMix.ENGINE, "engine on the Engine bus")
	assert_true(engine.position.z > 4.0, "rear engine by default")
	assert_eq((bus.sound.get_node("Road") as AudioStreamPlayer3D).bus, AudioMix.SURROUNDINGS)


func test_offline_rendering_survives_broken_input() -> void:
	for voice in [["engine", 10], ["road", 4]]:
		var stream := VehicleSoundStream.new()
		stream.configure(voice[0], {})
		var params := PackedFloat32Array()
		params.resize(voice[1] * 20)
		params.fill(NAN)
		params[voice[1]] = INF
		var out := stream.render_offline(params, 400, 48000)
		assert_eq(out.size(), 8000)
		assert_true(Array(out).all(func(x: float) -> bool: return is_finite(x)), "%s: NaN and INF count as 0" % voice[0])


func test_no_sound_with_env_off() -> void:
	set_env("OMNIABUS_SOUND", "0")
	var bus := _bus_in_tree()
	assert_true(bus.sound == null, "OMNIABUS_SOUND=0")


func test_brakes_and_parking_brake() -> void:
	var bus := _bus_in_tree()
	await _frames(2)
	bus.parking_brake = false
	await _frames(1)
	assert_eq(bus.sound.last_effect("SpringBrake"), "parking_brake_off")
	bus.brake = 1.0
	await _frames(3)
	assert_eq(bus.sound.last_effect("BrakeValve"), "brake_apply", "pressing the pedal")
	var air: float = bus.sound.air_bar
	bus.brake = 0.0
	await _frames(1)
	assert_eq(bus.sound.last_effect("Air"), "brake_release", "letting go after a full application")
	assert_true(bus.sound.air_bar < air, "releasing costs air")
	bus.brake = 0.1
	await _frames(2)
	bus.sound._play(bus.sound.get_node("Air"), "door_opened")  # marker
	bus.brake = 0.0
	await _frames(1)
	assert_eq(bus.sound.last_effect("Air"), "door_opened", "a light touch does not hiss")
	bus.parking_brake = true
	await _frames(1)
	assert_eq(bus.sound.last_effect("SpringBrake"), "parking_brake_on")
	bus.brake = 1.0
	await _frames(3)
	bus.brake = 0.0
	await _frames(1)
	assert_true(bus.sound.is_playing("SpringBrake") and bus.sound.last_effect("Air") == "brake_release",
			"a pedal release right after does not cut the spring-brake vent")


func test_compressor_and_air_dryer() -> void:
	var bus := _bus_in_tree()
	await _frames(2)
	bus.sound.air_bar = BusSound.CUT_IN - 0.01
	await _frames(1)
	assert_true(bus.sound.compressor_on, "compressor cuts in below CUT_IN")
	bus.sound.air_bar = BusSound.CUT_OUT - 0.0001
	await _frames(3)
	assert_false(bus.sound.compressor_on, "and out at CUT_OUT")
	assert_eq(bus.sound.last_effect("AirDryer"), "air_purge", "the air dryer purges")


func test_default_bus_warns_before_its_doors_close() -> void:
	var bus := _bus_in_tree()
	await _frames(30)
	assert_true(bus.sound.get_node_or_null("DoorWarning") == null, "its own [[sounds]]: no built-in ones on top")
	bus.press_switch("doors")
	await _frames(400)
	assert_false(bus.sounds.is_playing("door_warning"), "quiet while the doors stand open")
	bus.press_switch("doors")
	await _frames(3)
	assert_true(bus.sounds.is_playing("door_warning"), "beeps before closing")
	await _frames(200)
	assert_false(bus.sounds.is_playing("door_warning"), "and stops once they move")


func test_doors_and_builtin_warning_sounds() -> void:
	var bus := _bus_in_tree(_package("", true))
	await _frames(30)
	var s: Node = bus.sound
	assert_true(s.get_node_or_null("DoorWarning") != null and s.get_node_or_null("StopChime") != null,
			"a package without [[sounds]]: built-in buzzer and chime from its lamps")
	bus.press_switch("stop_request")
	await _frames(2)
	assert_true(s.is_playing("StopChime"), "stop request chimes")
	bus.press_switch("doors")
	await _frames(2)
	assert_eq(s.last_effect("Door_front"), "door_open", "door valve opens")
	await _frames(400)
	assert_eq(s.last_effect("Door_middle"), "door_opened", "leaves reach their stops")
	bus.press_switch("doors")
	await _frames(3)
	assert_true(s.is_playing("DoorWarning"), "warning while the lamp blinks")
	await _frames(200)
	assert_eq(s.last_effect("Door_rear"), "door_close", "closing")
	await _frames(400)
	assert_eq(s.last_effect("Door_rear"), "door_closed", "thump when shut")
	assert_false(s.is_playing("DoorWarning"), "warning over")


func test_reverse_beeper_and_selector_click() -> void:
	var bus := _bus_in_tree()
	await _frames(30)
	bus.brake = 1.0
	assert_true(bus.request_selector(-1), "R at a standstill with the brake held")
	await _frames(3)
	assert_eq(bus.sound.last_effect("Signals"), "selector", "selector button clicks")
	assert_true(bus.sound.is_playing("ReverseBeeper"), "beeper in R")
	assert_true(bus.request_selector(1))
	await _frames(3)
	assert_false(bus.sound.is_playing("ReverseBeeper"), "quiet again in D")


func test_listener_in_the_cab_muffles_the_outside() -> void:
	var bus := _bus_in_tree()
	var camera := Camera3D.new()
	bus.add_child(camera)
	camera.position = bus.driver_eye
	camera.make_current()
	await _frames(30)
	await tree.process_frame
	assert_near(AudioMix.cab(), 1.0, 0.02, "closed cab")
	var engine_bus := AudioServer.get_bus_index(AudioMix.ENGINE)
	var lp := AudioServer.get_bus_effect(engine_bus, 0) as AudioEffectLowPassFilter
	assert_true(AudioServer.is_bus_effect_enabled(engine_bus, 0) and lp.cutoff_hz < 1000.0, "low-pass on")
	bus.press_switch("doors")
	await _frames(400)
	assert_between(AudioMix.cab(), 0.4, 0.5, "open doors let the outside in")
	camera.position = Vector3(0.0, 2.0, -25.0)
	await _frames(30)
	assert_near(AudioMix.cab(), 0.0, 1e-6, "outside the bus: no muffling")
	assert_false(AudioServer.is_bus_effect_enabled(engine_bus, 0), "filter bypassed")


func test_sound_table_of_format_0_3() -> void:
	_package("[sound.engine]\nposition = [0.5, 1.0, 5.0]\ncylinders = 4\n[sound.air]\nposition = [0.0, 0.3, 1.0]\n")
	var pkg := BusPackage.new()
	assert_eq(pkg.load(ProjectSettings.globalize_path(PKG)), OK, "format 0.3 package loads: %s" % [pkg.get_errors()])
	var cfg := pkg.get_sound_config()
	assert_eq(cfg.cylinders, 4)
	assert_false(cfg.has("signals_position"), "only set positions are returned")
	var bus := _bus_in_tree(ProjectSettings.globalize_path(PKG))
	assert_vec_near(bus.sound.get_node("Engine").position, Vector3(0.5, 1.0, 5.0), 1e-5, "engine position")
	assert_vec_near(bus.sound.get_node("Air").position, Vector3(0.0, 0.3, 1.0), 1e-5, "air position")
	var check := PackageCheck.run(ProjectSettings.globalize_path(PKG))
	assert_eq(check.code, PackageCheck.EXIT_OK, "--check-package accepts [sound]: %s" % [check.errors])
	assert_false(" ".join(check.warnings).contains("sound"), "no sound warnings: %s" % [check.warnings])


func test_character_keys_reach_the_voice_and_the_cab() -> void:
	var defaults := BusSound.voice_config({}, {})
	for key in BusSound.ENGINE_TRAITS:
		assert_eq(defaults[key], 1.0, key + " defaults to 1")
	var bus := _bus_in_tree(_package("[sound.engine]\nhum = 0.5\ngrowl = 1.6\nroughness = 2.0\nmuffling = 1.5\ncab_damping = 2.0\n" +
			"[sound.drivetrain]\nwhine = 3.0\n"))
	var voice := BusSound.voice_config(bus.package.get_sound_config(), bus.get_sim_params())
	assert_eq([voice.hum, voice.growl, voice.clatter, voice.roughness, voice.muffling, voice.whine], [0.5, 1.6, 1.0, 2.0, 1.5, 3.0])
	var engine_lp := AudioServer.get_bus_effect(AudioServer.get_bus_index(AudioMix.ENGINE), 0) as AudioEffectLowPassFilter
	var road_lp := AudioServer.get_bus_effect(AudioServer.get_bus_index(AudioMix.SURROUNDINGS), 0) as AudioEffectLowPassFilter
	AudioMix.set_cab(1.0)
	assert_near(engine_lp.cutoff_hz, 120.0, 1.0, "cab_damping 2")
	assert_near(road_lp.cutoff_hz, 700.0, 1.0, "tyres and rain keep their filter")
	AudioMix.set_cab_damping(1.0)
	assert_near(engine_lp.cutoff_hz, 480.0, 1.0, "applies at once, also with somebody in the cab")
	assert_near(AudioMix.cab(), 1.0, 1e-6)
	bus.get_parent().queue_free()
	await tree.process_frame
	var next := _bus_in_tree()
	assert_eq(next.package.get_sound_config().cab_damping, 1.0)
	AudioMix.set_cab(1.0)
	assert_near(engine_lp.cutoff_hz, 480.0, 1.0, "the next bus does not inherit it")


func test_volume_settings_drive_the_buses() -> void:
	AudioMix.set_cab(0.0)
	AudioMix.apply_volumes({"master_volume": 0.8, "engine_volume": 0.5, "surroundings_volume": 0.0, "signals_volume": 1.0})
	assert_near(AudioServer.get_bus_volume_db(AudioServer.get_bus_index(&"Master")), linear_to_db(0.8), 0.01)
	assert_near(AudioServer.get_bus_volume_db(AudioServer.get_bus_index(AudioMix.ENGINE)), linear_to_db(0.5), 0.01)
	assert_true(AudioServer.is_bus_mute(AudioServer.get_bus_index(AudioMix.SURROUNDINGS)), "0 mutes")
	assert_false(AudioServer.is_bus_mute(AudioServer.get_bus_index(AudioMix.SIGNALS)))
	AudioMix.apply_volumes(game().settings)


func test_spawn_is_quiet() -> void:
	var bus := _bus_in_tree()
	await _frames(5)
	assert_eq(bus.sound.last_effect("SpringBrake"), "", "no parking brake hiss for the start state")
	assert_eq(bus.sound.last_effect("Signals"), "", "no selector click for the start state")


func test_ramped_brake_pedal_hisses_once() -> void:
	var bus := _bus_in_tree()
	await _frames(5)
	for i in 60:  # keyboard speed: 2.5 pedal travel per second
		bus.brake = minf(1.0, i * 2.5 / 120.0)
		await _frames(1)
	assert_eq(bus.sound.last_effect("BrakeValve"), "brake_apply", "a ramped press hisses")
	var player: AudioStreamPlayer3D = bus.sound.get_node("BrakeValve")
	player.set_meta("effect", "")
	bus.brake = 0.6
	await _frames(2)
	bus.brake = 1.0
	await _frames(2)
	assert_eq(bus.sound.last_effect("BrakeValve"), "", "pumping without letting go does not hiss again")


func test_rain_and_thunder_from_the_weather() -> void:
	var weather_script := GDScript.new()
	weather_script.source_code = "extends RefCounted\nsignal thunder(delay: float, strength: float)\n" + \
			"var conditions := {\"rain\": 0.8}\nvar road_wetness := 1.0\nvar gust_speed := 4.0\n"
	weather_script.reload()
	var clock_script := GDScript.new()
	clock_script.source_code = "extends Node\nvar weather: RefCounted\nvar sun_elevation := 30.0\n"
	clock_script.reload()
	var clock: Node = clock_script.new()
	clock.weather = weather_script.new()
	clock.add_to_group("game_clock")
	add_to_tree(clock)
	var bus := _bus_in_tree()
	await _frames(3)
	assert_true(bus.sound.is_playing("Rain"), "rain loop plays")
	clock.weather.thunder.emit(0.1, 1.0)
	clock.weather.thunder.emit(0.3, 0.5)
	assert_eq(bus.sound.thunder_pending(), 2, "two rumbles on their way, none dropped")
	await _frames(60)
	assert_true(bus.sound.is_playing("Thunder") and bus.sound.is_playing("Thunder2"), "both rumbles play, each on its own player")
	assert_eq(bus.sound.thunder_pending(), 0)
	clock.weather.conditions = {"rain": 0.0}
	await _frames(2)
	assert_false(bus.sound.is_playing("Rain"), "dry again")


func test_indicator_relay_and_shift_volume() -> void:
	_package("[[lights]]\nname = \"blinker\"\nkind = \"indicator_left\"\n\n[[switches]]\nname = \"blink\"\nkind = \"toggle\"\n\n" +
			"[sound.drivetrain]\nvolume = 0.5\n", false,
			"function on_event(name, value)\n\tif name == 'switch.blink' then vehicle.set('lamp.blinker', value and 1 or 0) end\nend\n")
	var bus := _bus_in_tree(ProjectSettings.globalize_path(PKG))
	assert_true(bus.package != null, "test package loads")
	await _frames(3)
	bus.press_switch("blink")
	await _frames(2)
	assert_eq(bus.sound.last_effect("Signals"), "relay_on", "relay ticks when the indicator lamp lights")
	bus.press_switch("blink")
	await _frames(2)
	assert_eq(bus.sound.last_effect("Signals"), "relay_off", "and tocks when it goes out")
	assert_near(bus.sound._drivetrain_db, linear_to_db(0.5), 0.01, "[sound.drivetrain] volume reaches the shift thump")


func test_check_package_warns_about_a_far_sound_position() -> void:
	_package("[sound.air]\nposition = [0.0, 0.3, 30.0]\n")
	var check := PackageCheck.run(ProjectSettings.globalize_path(PKG))
	assert_eq(check.code, PackageCheck.EXIT_OK, "a warning only")
	assert_true(" ".join(check.warnings).contains("sound.air"), "warns: %s" % [check.warnings])
