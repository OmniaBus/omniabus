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
		for d in ["scripts", "sounds", ""]:
			var dir := PKG.path_join(d)
			if not DirAccess.dir_exists_absolute(dir):
				continue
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


## What Godot plays at `ear`: inverse distance law, then the ceiling max_db.
func _level_at(p: AudioStreamPlayer3D, ear: Vector3) -> float:
	var d := p.global_position.distance_to(ear)
	return minf(linear_to_db(1.0 / (d / p.unit_size + 0.00001)) + p.volume_db, p.max_db)


func test_buzzer_level_at_the_driver() -> void:
	# At the driver's eye only max_db counts: a change of volume_db alone would not be heard there.
	var own := _bus_in_tree()
	await _frames(2)
	var ear := own.to_global(own.driver_eye)
	var buzzer := own.sounds.get_node("Sound_door_warning") as AudioStreamPlayer3D
	assert_near(_level_at(buzzer, ear), WarningSounds.BUZZER_EAR_DB, 0.01, "[[sounds]] buzzer")
	assert_near(buzzer.attenuation_filter_cutoff_hz, 20500.0, 0.1, "no distance filter: it would also dull a level below 0 dB")
	assert_near(_level_at(own.sounds.get_node("Sound_stop_chime"), ear), WarningSounds.CHIME_EAR_DB, 0.01, "chime")
	var far := _level_at(buzzer, ear + Vector3(0.0, 0.0, 10.0))
	var bare := _bus_in_tree(_package("", true))
	await _frames(2)
	ear = bare.to_global(bare.driver_eye)
	var builtin := bare.sound.get_node("DoorWarning") as AudioStreamPlayer3D
	assert_near(_level_at(builtin, ear), WarningSounds.BUZZER_EAR_DB, 0.01, "built-in buzzer: as loud")
	assert_near(_level_at(builtin, ear + Vector3(0.0, 0.0, 10.0)), far, 0.01, "also farther away")
	assert_near(builtin.attenuation_filter_cutoff_hz, buzzer.attenuation_filter_cutoff_hz, 0.1, "same timbre")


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


# --- own recordings (sounds/, format 0.3) -----------------------------------------------------

const RATE := 24000


## Writes a sine of `hz` as sounds/<name> of the package: whole periods, so it loops.
func _record(name: String, hz: float, seconds := 1.0, level := 0.5) -> void:
	DirAccess.make_dir_recursive_absolute(PKG.path_join("sounds"))
	var x := PackedFloat32Array()
	x.resize(int(RATE * seconds))
	for i in x.size():
		x[i] = level * sin(TAU * hz * i / RATE)
	VehicleSoundStream.to_wav(x, RATE, false).save_to_wav(PKG.path_join("sounds").path_join(name))


## Strongest of `candidates` (Hz) in `x`, and its amplitude.
func _strongest(x: PackedFloat32Array, candidates: Array) -> Array:
	var best := [0.0, -1.0]
	for hz in candidates:
		var c := 0.0
		var s := 0.0
		for i in x.size():
			c += x[i] * cos(TAU * hz * i / RATE)
			s += x[i] * sin(TAU * hz * i / RATE)
		var a := 2.0 * sqrt(c * c + s * s) / x.size()
		if a > best[1]:
			best = [hz, a]
	return best


func _loops(entries: Array) -> String:
	return "".join(entries.map(func(e): return '[[sound.engine.loops]]\nfile = "sounds/%s"\n%s\n' % e))


func test_decoded_files() -> void:
	assert_true(VehicleSoundStream.decode_sound(PackedByteArray(), false).has("error"), "empty file")
	var ramp := PackedFloat32Array()
	for i in RATE:
		ramp.append(float(i) / RATE)
	var wav := VehicleSoundStream.to_wav(ramp, RATE, false)
	_package()
	DirAccess.make_dir_recursive_absolute(PKG.path_join("sounds"))
	wav.save_to_wav(PKG.path_join("sounds/ramp.wav"))
	var bytes := FileAccess.get_file_as_bytes(PKG.path_join("sounds/ramp.wav"))
	assert_true(VehicleSoundStream.decode_sound(bytes, true).seam > PackageSounds.MAX_LOOP_SEAM, "a jump at the loop point is measured")
	assert_eq(VehicleSoundStream.decode_sound(bytes, true).samples.size(), RATE - RATE / 20, "and crossfaded")
	assert_eq(VehicleSoundStream.decode_sound(bytes, false).samples.size(), RATE, "a single sound stays as it is")
	assert_near(VehicleSoundStream.decode_sound(bytes, false).peak, 1.0, 0.001, "loudest sample")
	assert_true(VehicleSoundStream.decode_sound(bytes.slice(0, bytes.size() - 1), false).has("error"), "cut-off file")


func test_other_sound_formats_are_refused() -> void:
	var hint := "export as WAV"
	var ogg := "OggS".to_ascii_buffer()
	ogg.resize(4000)
	assert_true(VehicleSoundStream.decode_sound(ogg, false).get("error", "").contains(hint), "told by its content")
	# Named in the definition: the package does not load. Renamed to .wav: that sound is synthesized.
	var pkg := BusPackage.new()
	assert_true(pkg.load(_package('[sound.files]\nshift = "sounds/a.ogg"\n')) != OK)
	assert_true("\n".join(pkg.get_errors()).contains(hint), "%s" % [pkg.get_errors()])
	var dir := _package('[sound.files]\nshift = "sounds/a.wav"\n')
	DirAccess.make_dir_recursive_absolute(PKG.path_join("sounds"))
	for name in ["a.wav", "unused.ogg"]:
		var f := FileAccess.open(PKG.path_join("sounds").path_join(name), FileAccess.WRITE)
		f.store_buffer(ogg)
		f.close()
	assert_eq(pkg.load(dir), OK)
	var sounds := PackageSounds.load_all(pkg)
	assert_true(sounds.effects.is_empty() and sounds.problems.size() == 1 and sounds.problems[0].contains(hint), "%s" % [sounds.problems])
	var check := PackageCheck.run(dir)
	assert_eq(check.code, PackageCheck.EXIT_INVALID)
	var errors := "\n".join(check.errors)
	assert_true(errors.contains("a.wav") and errors.contains("sounds/unused.ogg") and errors.count(hint) == 2, errors)


func test_recorded_engine_replaces_the_synthesized_one() -> void:
	var dir := _package(_loops([["low.wav", "rpm = 600"], ["high.wav", "rpm = 1800"]]))
	_record("low.wav", 200.0)
	_record("high.wav", 900.0)
	var bus := _bus_in_tree(dir)
	assert_true(bus.sound.is_playing("EngineLoops"), "the recordings play")
	assert_true(bus.sound.is_playing("Engine"), "turbo and compressor stay")
	assert_true(bus.sound.get_node_or_null("EngineLoopsCab") == null, "no cab recording, no cab player")
	await _frames(3)
	var stream := bus.sound.get_node("EngineLoops").stream as VehicleSoundStream
	assert_eq(stream.get_voice(), "loops")
	# Pitch follows the rpm between, below and above the recordings.
	for c in [[600.0, 200.0], [300.0, 100.0], [1800.0, 900.0], [2400.0, 1200.0]]:
		var params := PackedFloat32Array()
		for i in 120:
			params.append_array([c[0], 0.5, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1, 0.5])
		var x := stream.render_offline(params, 200, RATE)
		assert_eq(_strongest(x.slice(x.size() / 2), [100.0, 200.0, 300.0, 600.0, 900.0, 1200.0])[0], c[1], "%d rpm" % c[0])
	# What is left of the synthesized voice is quiet: no hum below the recording.
	var voice := BusSound.voice_config({}, {})
	var idle := PackedFloat32Array()
	for i in 120:
		idle.append_array([600.0, 0.3, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0, 0.0])
	var level := []
	for recorded in [false, true]:
		voice.recorded = recorded
		var s := VehicleSoundStream.new()
		s.configure("engine", voice)
		var sum := 0.0
		for v in s.render_offline(idle, 200, RATE):
			sum += v * v
		level.append(sqrt(sum / (120 * 200)))
	assert_true(level[1] < 0.02 * level[0], "the synthesized engine is off at idle: %s" % [level])


func test_cab_recordings_are_heard_inside_only() -> void:
	var dir := _package(_loops([["out.wav", "rpm = 600"], ["in.wav", 'rpm = 600\nview = "inside"']]))
	_record("out.wav", 200.0)
	_record("in.wav", 300.0)
	var bus := _bus_in_tree(dir)
	var outside := bus.sound.get_node("EngineLoops") as AudioStreamPlayer3D
	var cab := bus.sound.get_node("EngineLoopsCab") as AudioStreamPlayer3D
	assert_eq([outside.bus, cab.bus], [AudioMix.ENGINE, AudioMix.ENGINE_CAB], "the cab recording skips the cab filter")
	assert_eq(AudioServer.get_bus_effect_count(AudioServer.get_bus_index(AudioMix.ENGINE_CAB)), 0)
	assert_true(cab.volume_db < -60.0 and outside.volume_db > 0.0, "outside: %f, %f" % [cab.volume_db, outside.volume_db])
	bus.sound._muffle = 1.0
	bus.sound._mix_loops()
	assert_true(cab.volume_db > -10.0 and outside.volume_db < -60.0, "in the cab: %f, %f" % [cab.volume_db, outside.volume_db])


func test_own_effects_and_warning_sounds() -> void:
	var dir := _package('[sound.files]\nparking_brake_off = "sounds/hiss.wav"\nreverse_beep = "sounds/beep.wav"\n')
	var vehicle := FileAccess.get_file_as_string(PKG.path_join("vehicle.toml"))
	var with_file := vehicle.replace('name = "door_warning"\nkind = "buzzer"', 'name = "door_warning"\nkind = "buzzer"\nfile = "sounds/beep.wav"')
	assert_true(with_file != vehicle, "anchor")
	var f := FileAccess.open(PKG.path_join("vehicle.toml"), FileAccess.WRITE)
	f.store_string(with_file)
	f.close()
	_record("hiss.wav", 500.0, 0.2)
	_record("beep.wav", 1000.0, 0.5)
	var bus := _bus_in_tree(dir)
	var beeper := bus.sound.get_node("ReverseBeeper") as AudioStreamPlayer3D
	assert_eq([beeper.stream.mix_rate, beeper.stream.loop_mode], [RATE, AudioStreamWAV.LOOP_FORWARD], "own beeper, loops")
	var buzzer := bus.sounds.get_node("Sound_door_warning") as AudioStreamPlayer3D
	assert_eq([buzzer.stream.mix_rate, buzzer.stream.loop_mode], [RATE, AudioStreamWAV.LOOP_FORWARD], "own door warning, loops")
	await _frames(2)
	bus.parking_brake = false
	await _frames(2)
	assert_eq(bus.sound.last_effect("SpringBrake"), "parking_brake_off")
	assert_eq(bus.sound.get_node("SpringBrake").stream.mix_rate, RATE, "own hiss")
	bus.parking_brake = true
	await _frames(2)
	assert_eq(bus.sound.get_node("SpringBrake").stream.mix_rate, BusSound.EFFECT_RATE, "the other one stays synthesized")


func test_broken_files_cost_only_their_own_sound() -> void:
	var dir := _package(_loops([["low.wav", "rpm = 600"], ["gone.wav", "rpm = 1800"]])
			+ '[sound.files]\nselector = "sounds/text.wav"\nshift = "sounds/ok.wav"\n')
	_record("low.wav", 200.0)
	_record("ok.wav", 300.0, 0.2)
	var f := FileAccess.open(PKG.path_join("sounds/text.wav"), FileAccess.WRITE)
	f.store_string("not a sound at all")
	f.close()
	expect_error("gone.wav")
	expect_error("text.wav")
	var bus := _bus_in_tree(dir)
	assert_true(bus.package != null, "the bus still loads")
	assert_true(bus.sound.get_node_or_null("EngineLoops") == null, "one broken loop: the synthesized engine")
	assert_eq(bus.sound._effect("selector"), BusSound.effect("selector"), "synthesized instead of the broken file")
	assert_eq(bus.sound.get_node("Gearbox").stream.mix_rate, RATE, "the good file plays")
	var check := PackageCheck.run(dir)
	assert_eq(check.code, PackageCheck.EXIT_INVALID, "--check-package is strict")
	var errors := "\n".join(check.errors)
	assert_true(errors.contains("sound.engine.loops[1]") and errors.contains("sound.files.selector"), errors)


func test_check_package_measures_the_loops_not_the_synthesized_engine() -> void:
	# A synthesized engine this rough clips, but with recordings it is never heard.
	var loud := "[sound.engine]\nvolume = %s\nclatter = 3.0\ngrowl = 3.0\nhum = 3.0\n"
	var clips := func(extra: String, level: float) -> String:
		var dir := _package(extra)
		_record("low.wav", 200.0, 1.0, level)
		return " ".join(Array(PackageCheck.run(dir).warnings).filter(func(w): return w.contains("clips")))
	var loops := _loops([["low.wav", "rpm = 1200"]])
	assert_true(clips.call(loud % "4.0", 0.1).contains("the engine clips"), "synthesized")
	assert_eq(clips.call(loud % "1.0" + loops, 0.1), "", "quiet recording")
	assert_true(clips.call(loud % "4.0" + loops, 0.9).contains("the loop at 1200 rpm clips"), "loud recording")
	assert_true(clips.call(loops + _loops([["low.wav", 'rpm = 1200\nview = "inside"\nvolume = 4.0']]), 0.9).contains("1200 rpm in the cab clips"), "cab recording")


func test_too_much_sound_is_refused_before_decoding() -> void:
	var entries := []
	for i in 24:
		entries.append(["long.wav", "rpm = %d" % (600 + i)])
	var dir := _package(_loops(entries) + '[sound.files]\nshift = "sounds/ok.wav"\n')
	_record("long.wav", 200.0, 20.0)
	_record("ok.wav", 300.0, 0.2)
	var bytes := FileAccess.get_file_as_bytes(PKG.path_join("sounds/long.wav"))
	assert_eq(VehicleSoundStream.sound_frames(bytes, true), RATE * 20)
	assert_eq(VehicleSoundStream.sound_frames(bytes, false), 0, "too long for a single sound")
	var pkg := BusPackage.new()
	assert_eq(pkg.load(dir), OK)
	var few := PackageSounds.load_all(pkg)
	assert_true(few.has_engine() and few.problems.is_empty(), "46 MB fit: %s" % [few.problems])
	var full := PackageSounds.new()
	full._decoded = PackageSounds.MAX_DECODED_BYTES - RATE * 20 * 4 + 1
	assert_true(full._load(pkg, "sounds/long.wav", true, "x").is_empty() and full.problems[0].contains("too long"), "one byte too much")
	assert_true(not full._cache.values()[0].has("samples"), "refused from the header")
	assert_true(not full._load(pkg, "sounds/ok.wav", false, "y").is_empty(), "a sound that fits still plays")


func test_check_package_names_the_missing_rpm() -> void:
	var dir := _package(_loops([["low.wav", "rpm = 600"]]))
	_record("low.wav", 200.0)
	var check := PackageCheck.run(dir)
	assert_eq(check.code, PackageCheck.EXIT_OK, "a warning only: %s" % [check.errors])
	assert_true(" ".join(check.warnings).contains("record the engine at about 2300 rpm"), "%s" % [check.warnings])
	var loop := func(rpm, load := -1, view := ""): return { "rpm": rpm, "load": load, "view": view }
	assert_eq(PackageSounds.rpm_gaps([loop.call(600.0), loop.call(1500.0)], 600.0, 2300.0), [], "enough")
	assert_eq(PackageSounds.rpm_gaps([loop.call(1300.0)], 600.0, 2300.0), [[600, "", "outside"]], "idle missing")
	assert_eq(PackageSounds.rpm_gaps([loop.call(500.0), loop.call(2200.0)], 600.0, 2300.0), [[1050, "", "outside"]], "middle missing")
	assert_eq(PackageSounds.rpm_gaps([loop.call(600.0, 0), loop.call(1500.0, 0), loop.call(1500.0, 1), loop.call(1000.0, -1, "inside")],
			600.0, 2300.0), [[600, "with load", "outside"], [2300, "", "inside"]], "per load and view")
	assert_eq(PackageSounds.rpm_gaps([loop.call(600.0), loop.call(1200.0, 1), loop.call(2000.0, 1)], 600.0, 2300.0),
			[[2300, "without load", "outside"]], "a loop for every load beside loops with load")
