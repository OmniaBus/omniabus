class_name BusSound
extends Node3D
## Sound of the player's bus, synthesized (src/audio/) unless the package brings recordings
## (bus/package_sounds.gd): the diesel engine with
## turbo, compressor and drivetrain and the tyres/wind run as endless VehicleSoundStreams on the
## audio thread; air (brakes, parking brake, air dryer, doors, kneeling), door thumps, relay and
## selector clicks, the reversing beeper and rain/thunder are effects rendered once at start.
## Positions and weights come from the package's [sound] (format 0.3) or follow from the body.
## The listener (the active camera) inside the body muffles Engine and Surroundings
## (core/audio_mix.gd); open doors let more through. `tick()` runs in the bus's physics step and
## allocates nothing.

const EFFECT_RATE := 44100
## Air system (bar): the governor cuts the compressor out at CUT_OUT (the air dryer purges) and in
## again at CUT_IN; the compressor delivers COMPRESSOR_FLOW at idle, more with rpm.
const CUT_OUT := 8.1
const CUT_IN := 7.3
const COMPRESSOR_FLOW := 0.02  # bar/s at idle
const USE_BRAKE := 0.05  # bar per full brake application released
const USE_PARKING := 0.25  # bar to release the spring brakes
const USE_DOOR := 0.03  # bar per door movement
const USE_KNEEL := 0.3  # bar to raise the bus from fully lowered
const BRAKE_RELEASE_FROM := 0.2  # pedal level that makes a release audible
const KNEEL_FLOW := 2.5  # air-flow loop level per (kneel position / s)
const CAB_LOOP_DB := -5.0  # cab recordings: as loud there as the others are through the wall
const DOOR_MUFFLE := 0.55  # open doors take this much of the cab muffling away (all doors fully open)
## Lamp kinds whose switching clicks the indicator relay.
const RELAY_KINDS := ["indicator_left", "indicator_right", "hazard"]

## Character keys of [sound.engine] and [sound.drivetrain], 1 = the default bus.
const ENGINE_TRAITS := ["hum", "growl", "clatter", "roughness", "muffling", "fan", "whine"]

static var _effects := {}

var engine_stream: VehicleSoundStream
var road_stream: VehicleSoundStream
## Air pressure of the brake system (bar); public for tests.
var air_bar := CUT_OUT - 0.2
var compressor_on := false

var _bus: Node3D
var _engine: AudioStreamPlayer3D
var _road: AudioStreamPlayer3D
var _air: AudioStreamPlayer3D  # service brake chambers (under the floor)
var _spring: AudioStreamPlayer3D  # spring (parking) brakes: own player, a pedal release must not cut it
var _dryer: AudioStreamPlayer3D  # air dryer purge at governor cut-out
var _pedal: AudioStreamPlayer3D  # brake valve at the driver's feet
var _gearbox: AudioStreamPlayer3D
var _signals: AudioStreamPlayer3D
var _beeper: AudioStreamPlayer3D
var _kneel: AudioStreamPlayer3D
var _buzzer: AudioStreamPlayer3D  # built-in door warning for packages without [[sounds]]
var _chime: AudioStreamPlayer3D
var _rain: AudioStreamPlayer
var _thunder: Array[AudioStreamPlayer] = []  # one per rumble: level/pitch are per player
# Doors: [name, player, last position, moving direction -1/0/1].
var _doors: Array = []
# Lamps that click the relay: [output name, lit].
var _relays: Array = []
var _warning_output := ""  # lamp output for the built-in buzzer ("" = none)
var _stop_output := ""  # lamp output for the built-in chime
var _warning_on := false
var _stop_on := false
var _brake_peak := 0.0
var _brake_was := 0.0
var _parking := false
var _selector := 0
var _gear := 0
var _kneel_pos := 0.0
var _kneel_level := 0.0
var _weather: Object  # world/weather.gd of the game clock, if any
## Pending thunder: s until each rumble (< 0 = free slot) and its level. Flashes come >= 6 s
## apart, but sound from a far strike can take ~17 s: several may be on their way at once.
var _thunder_in := PackedFloat32Array([-1.0, -1.0, -1.0, -1.0])
var _thunder_db := PackedFloat32Array([0.0, 0.0, 0.0, 0.0])
var _brake_armed := true  # pedal was let go: the next press may hiss (keyboard ramps it up)
var _seeded := false  # _parking/_selector/_gear taken from the bus on the first tick
var _drivetrain_db := 0.0
var _own := {}  # effect name -> recording of the package
var _loops: Array = []  # recorded engine: [[player, VehicleSoundStream, inside], …]
var _muffle := 0.0
var _rng := RandomNumberGenerator.new()


## Builds the players for `bus` (game/bus/bus.gd; package may be null = the built-in bus) with the
## package's recordings, if it has any.
func setup(bus: Node3D, recordings: PackageSounds = null) -> void:
	_bus = bus
	_own = recordings.effects if recordings else {}
	_rng.seed = 7
	AudioMix.ensure()
	var package: BusPackage = bus.package
	var cfg: Dictionary = package.get_sound_config() if package else {}
	var size: Vector3 = bus.body_size
	var rear_axle := _rear_axle_z(bus)
	var engine_pos: Vector3 = cfg.get("engine_position", Vector3(0.0, bus.body_bottom + 0.6, size.z * 0.5 - 0.9))
	var air_pos: Vector3 = cfg.get("air_position", Vector3(0.0, 0.4, rear_axle))
	var signals_pos: Vector3 = cfg.get("signals_position", bus.driver_eye + Vector3(0.35, -0.45, -0.45))

	AudioMix.set_cab_damping(cfg.get("cab_damping", 1.0))
	engine_stream = VehicleSoundStream.new()
	var voice := voice_config(cfg, bus.get_sim_params())
	voice.recorded = recordings != null and recordings.has_engine()
	engine_stream.configure("engine", voice)
	_engine = _player("Engine", engine_pos, AudioMix.ENGINE, 14.0, 6.0)
	_engine.stream = engine_stream
	if voice.recorded:
		var outside := _player("EngineLoops", engine_pos, AudioMix.ENGINE, 14.0, 6.0)
		_loops.append([outside, _loop_stream(recordings.outside), false])
		if not recordings.inside.is_empty():
			# Taken at the driver's seat: from there, not from the far end of the bus.
			var cab := _player("EngineLoopsCab", bus.driver_eye, AudioMix.ENGINE_CAB, 14.0, CAB_LOOP_DB)
			_loops.append([cab, _loop_stream(recordings.inside), true])
		for l in _loops:
			l[0].stream = l[1]
	road_stream = VehicleSoundStream.new()
	road_stream.configure("road", { "tyre_gain": cfg.get("tyres", 1.0), "wind_gain": cfg.get("wind", 1.0), "seed": 7 })
	_road = _player("Road", Vector3(0.0, 0.4, 0.0), AudioMix.SURROUNDINGS, 12.0, 6.0)
	_road.stream = road_stream

	var air_db := linear_to_db(maxf(float(cfg.get("air_volume", 1.0)), 0.0001))
	var signals_db := linear_to_db(maxf(float(cfg.get("signals_volume", 1.0)), 0.0001))
	_air = _player("Air", air_pos, AudioMix.SURROUNDINGS, 6.0, air_db)
	_spring = _player("SpringBrake", air_pos, AudioMix.SURROUNDINGS, 6.0, air_db)
	_dryer = _player("AirDryer", air_pos + Vector3(0.6, 0.0, 0.0), AudioMix.SURROUNDINGS, 6.0, air_db)
	_pedal = _player("BrakeValve", bus.driver_eye + Vector3(0.0, -1.1, -0.5), AudioMix.SURROUNDINGS, 2.0, air_db - 8.0)
	_gearbox = _player("Gearbox", engine_pos + Vector3(0.0, 0.0, -1.2), AudioMix.ENGINE, 6.0, -10.0)
	_gearbox.stream = _effect("shift")
	_signals = _player("Signals", signals_pos, AudioMix.SIGNALS, 2.0, signals_db - 4.0)
	# Outside at the rear: muffled in the cab like the rest of the outside world.
	_beeper = _player("ReverseBeeper", Vector3(0.0, 1.0, size.z * 0.5), AudioMix.SURROUNDINGS, 6.0, signals_db - 6.0)
	_beeper.stream = _effect("reverse_beep")
	var kneel_pos := Vector3(size.x * 0.4, 0.3, _front_axle_z(bus))
	_kneel = _player("Kneel", kneel_pos, AudioMix.SURROUNDINGS, 5.0, air_db - 4.0)
	_kneel.stream = _effect("air_flow")

	for d in package.get_doors() if package else []:
		var x := size.x * 0.5 * (1.0 if d.side == "right" else -1.0)
		var p := _player("Door_" + d.name, Vector3(x, 1.2, d.z), AudioMix.SURROUNDINGS, 3.0, air_db)
		_doors.append([d.name, p, 0.0, 0])

	var has_package_sounds := package != null and not package.get_sounds().is_empty()
	for l in package.get_lights() if package else []:
		if l.kind in RELAY_KINDS:
			_relays.append(["lamp." + l.name, false])
		elif not has_package_sounds and l.name == "door_warning":
			_warning_output = "lamp." + l.name
		elif not has_package_sounds and l.name == "stop_request":
			_stop_output = "lamp." + l.name
	if not _warning_output.is_empty():
		# As loud as a [[sounds]] buzzer: at the driver unless the package places its signals.
		_buzzer = _player("DoorWarning", cfg.get("signals_position", bus.driver_eye), AudioMix.SIGNALS,
				WarningSounds.UNIT_SIZE, signals_db + WarningSounds.BUZZER_DB)
		_buzzer.max_db = minf(signals_db + WarningSounds.BUZZER_EAR_DB, 0.0)
		_buzzer.stream = WarningSounds.buzzer_stream()
	if not _stop_output.is_empty():
		_chime = _player("StopChime", bus.driver_eye + Vector3(0.6, 0.6, 2.0), AudioMix.SIGNALS, 4.0, signals_db + WarningSounds.CHIME_DB)
		_chime.stream = WarningSounds.chime_stream()

	_rain = AudioStreamPlayer.new()
	_rain.name = "Rain"
	_rain.bus = AudioMix.SURROUNDINGS
	_rain.stream = effect("rain")
	add_child(_rain)
	for i in 3:
		var t := AudioStreamPlayer.new()
		t.name = "Thunder" if i == 0 else "Thunder%d" % (i + 1)
		t.bus = AudioMix.SURROUNDINGS
		t.stream = effect("thunder")
		add_child(t)
		_thunder.append(t)

	_drivetrain_db = linear_to_db(maxf(float(cfg.get("drivetrain_volume", 1.0)), 0.0001))
	# Every effect now, not on first use inside a physics tick (parking_brake_on takes ~10 ms).
	for name in VehicleSoundStream.effect_names():
		effect(name)
	if bus.has_signal("reversing_changed"):
		bus.reversing_changed.connect(_on_reversing)
	_engine.play()
	for l in _loops:
		l[0].play()
	_mix_loops()
	_road.play()


## VehicleSoundStream.configure() values of the engine: the package's [sound] (`cfg` =
## BusPackage.get_sound_config(), {} = defaults) and the rpm range of `sim` (idle_rpm, governor_rpm).
static func voice_config(cfg: Dictionary, sim: Dictionary) -> Dictionary:
	var out := { "cylinders": cfg.get("cylinders", 6), "idle_rpm": sim.get("idle_rpm", 600.0),
		"max_rpm": sim.get("governor_rpm", 2300.0), "engine_gain": cfg.get("engine_volume", 1.0),
		"turbo_gain": cfg.get("turbo", 1.0), "drivetrain_gain": cfg.get("drivetrain_volume", 1.0),
		"compressor_gain": cfg.get("compressor", 1.0), "seed": 1 }
	for key in ENGINE_TRAITS:
		out[key] = cfg.get(key, 1.0)
	return out


static func _loop_stream(loops: Array) -> VehicleSoundStream:
	var stream := VehicleSoundStream.new()
	stream.configure("loops", { "loops": loops })
	return stream


## The package's recording of effect `name`, else the synthesized one.
func _effect(name: String) -> AudioStreamWAV:
	return _own[name] if _own.has(name) else effect(name)


## With recordings from the cab the listener inside hears those, outside the others; in between
## (open doors, camera moving through the wall) both at constant power.
func _mix_loops() -> void:
	if _loops.size() < 2:
		return
	for l in _loops:
		var share := sin(_muffle * PI * 0.5) if l[2] else cos(_muffle * PI * 0.5)
		l[0].volume_db = float(l[0].get_meta("base_db")) + linear_to_db(maxf(share, 0.0001))


## Effect `name` (VehicleSoundStream.render_effect), rendered once per run and shared.
static func effect(name: String) -> AudioStreamWAV:
	if not _effects.has(name):
		_effects[name] = VehicleSoundStream.render_effect(name, 1, EFFECT_RATE)
	return _effects[name]


## Follows the bus: called from its physics step after the scripts ran.
func tick(delta: float) -> void:
	var bus := _bus
	if not _seeded:
		# The bus sets its start selector and parking brake after setup(): no hiss or click at spawn.
		_seeded = true
		_parking = bus.parking_brake
		_selector = bus.selector
		_gear = bus.get_gear()
	var rpm: float = bus.get_engine_rpm()
	var speed := absf(bus.get_speed())
	_update_air(delta, rpm)
	engine_stream.set_engine(rpm, bus.get_engine_load(), 1.0, bus.get_turbine_rpm(), bus.get_axle_rpm(),
			bus.get_drive_torque(), bus.get_converter_slip(), 1.0 if compressor_on else 0.0,
			bus.get_gear(), bus.get_engine_pedal())
	for l in _loops:
		l[1].set_engine(rpm, bus.get_engine_load(), 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, bus.get_gear(), bus.get_engine_pedal())
	var wet := 0.0
	var wind := 0.0
	if _weather:
		wet = _weather.road_wetness
		wind = _weather.gust_speed * 0.5  # roughly: half the gust meets the bus head-on
	road_stream.set_road(speed, wet, bus.get_tyre_slip(), wind)
	_brakes(bus.brake, speed)
	if bus.parking_brake != _parking:
		_parking = bus.parking_brake
		_play(_spring, "parking_brake_on" if _parking else "parking_brake_off")
		if not _parking:
			air_bar -= USE_PARKING
	if bus.selector != _selector:
		_selector = bus.selector
		_play(_signals, "selector")
	var gear: int = bus.get_gear()
	if gear != _gear:
		if gear > 0 and _gear > 0:
			_gearbox.volume_db = -14.0 + 8.0 * bus.get_engine_load() + _drivetrain_db
			_gearbox.play()
		_gear = gear
	_doors_tick()
	_kneel_tick(delta)
	_lamps_tick()
	_weather_tick(delta)


func _process(delta: float) -> void:
	# Cab muffling for the listener: inside the body, less with open doors; eased over ~0.1 s.
	var camera := get_viewport().get_camera_3d() if is_inside_tree() else null
	var target := 0.0
	if camera and _bus:
		var local: Vector3 = _bus.to_local(camera.global_position)
		var half: Vector3 = _bus.body_size * 0.5
		var inside: bool = absf(local.x) < half.x and absf(local.z) < half.z and local.y > _bus.body_bottom \
				and local.y < _bus.body_bottom + _bus.body_size.y
		if inside:
			var open := 0.0
			for d in _doors:
				open = maxf(open, d[2])
			target = 1.0 - DOOR_MUFFLE * open
	_muffle = move_toward(_muffle, target, delta * 10.0)
	AudioMix.set_cab(_muffle)
	_mix_loops()


func _exit_tree() -> void:
	AudioMix.set_cab(0.0)


## Brake pedal: a short "pst" when it is let go after a real application (louder at a standstill,
## where nothing masks it), a faint inflow hiss at the valve when it is pressed.
func _brakes(brake: float, speed: float) -> void:
	if brake <= 0.05:
		_brake_armed = true
	elif brake > 0.2 and _brake_armed:
		_brake_armed = false
		_play(_pedal, "brake_apply")
	_brake_peak = maxf(_brake_peak, brake)
	if brake < 0.05 and _brake_was >= 0.05:
		if _brake_peak >= BRAKE_RELEASE_FROM:
			var level := (0.4 + 0.6 * _brake_peak) * (1.0 if speed < 1.0 else 0.6)
			_play(_air, "brake_release", linear_to_db(level))
			air_bar -= USE_BRAKE * _brake_peak
		_brake_peak = 0.0
	_brake_was = brake


func _update_air(delta: float, rpm: float) -> void:
	if compressor_on:
		air_bar += delta * COMPRESSOR_FLOW * clampf(rpm / 600.0, 0.0, 4.0)
		if air_bar >= CUT_OUT:
			air_bar = CUT_OUT
			compressor_on = false
			_play(_dryer, "air_purge")
	elif air_bar < CUT_IN:
		compressor_on = true


func _doors_tick() -> void:
	for d in _doors:
		var pos: float = _bus.door_position(d[0])
		var dir := 0 if is_equal_approx(pos, d[2]) else (1 if pos > d[2] else -1)
		if dir != 0 and dir != d[3]:
			_play(d[1], "door_open" if dir > 0 else "door_close")
			air_bar -= USE_DOOR
		if dir == 0 and d[3] != 0:
			if pos >= 1.0:
				_play(d[1], "door_opened")
			elif pos <= 0.0:
				_play(d[1], "door_closed")
		d[3] = dir
		d[2] = pos


## Kneeling: air flows while the body moves (venting down is louder than filling up).
func _kneel_tick(delta: float) -> void:
	var pos: float = _bus.get_kneel_position()
	var rate := (pos - _kneel_pos) / maxf(delta, 1e-4)
	if rate < 0.0:
		air_bar += USE_KNEEL * rate * delta  # raising takes air
	_kneel_pos = pos
	var target := clampf(absf(rate) * KNEEL_FLOW * (1.0 if rate > 0.0 else 0.6), 0.0, 1.0)
	_kneel_level = move_toward(_kneel_level, target, delta * 6.0)
	if _kneel_level > 0.01:
		_kneel.volume_db = float(_kneel.get_meta("base_db", 0.0)) + linear_to_db(_kneel_level)
		if not _kneel.playing:
			_kneel.play(_rng.randf() * 0.8)
	elif _kneel.playing:
		_kneel.stop()


func _lamps_tick() -> void:
	var scripts: VehicleScriptHost = _bus.scripts
	if scripts == null:
		return
	for r in _relays:
		var lit := _lit(scripts.get_output(r[0]))
		if lit != r[1]:
			r[1] = lit
			_play(_signals, "relay_on" if lit else "relay_off")
	if _buzzer:
		var on := _lit(scripts.get_output(_warning_output))
		if on != _warning_on:
			_warning_on = on
			if on:
				_buzzer.play()
			else:
				_buzzer.stop()
	if _chime:
		var on := _lit(scripts.get_output(_stop_output))
		if on and not _stop_on:
			_chime.play()
		_stop_on = on


func _weather_tick(delta: float) -> void:
	if _weather == null:
		var clock := get_tree().get_first_node_in_group("game_clock") if is_inside_tree() else null
		var w: Variant = clock.get("weather") if clock else null
		if w is Object:
			_weather = w
			if _weather.has_signal("thunder"):
				_weather.thunder.connect(_on_thunder)
		else:
			return
	var rain := float(_weather.conditions.get("rain", 0.0)) if _weather.conditions is Dictionary else 0.0
	if rain > 0.02:
		_rain.volume_db = linear_to_db(rain) - 6.0
		if not _rain.playing:
			_rain.play(_rng.randf() * 1.5)
	elif _rain.playing:
		_rain.stop()
	for i in _thunder_in.size():
		if _thunder_in[i] >= 0.0:
			_thunder_in[i] -= delta
			if _thunder_in[i] < 0.0:
				var player := _thunder[0]  # a free one, else the one that has played longest
				for t in _thunder:
					if not t.playing:
						player = t
						break
					if t.get_playback_position() > player.get_playback_position():
						player = t
				player.volume_db = _thunder_db[i]
				player.pitch_scale = _rng.randf_range(0.8, 1.15)
				player.play()


func _on_thunder(delay: float, strength: float) -> void:
	var slot := 0
	for i in _thunder_in.size():  # a free slot, else the one due soonest is replaced
		if _thunder_in[i] < 0.0 or _thunder_in[i] < _thunder_in[slot]:
			slot = i
			if _thunder_in[i] < 0.0:
				break
	_thunder_in[slot] = clampf(delay, 0.0, 30.0)
	_thunder_db[slot] = linear_to_db(clampf(strength, 0.05, 1.0)) - 2.0


## Pending rumbles (tests).
func thunder_pending() -> int:
	var n := 0
	for t in _thunder_in:
		n += 1 if t >= 0.0 else 0
	return n


func _on_reversing(active: bool) -> void:
	if active:
		_beeper.play()
	else:
		_beeper.stop()


## Whether the player `name` is playing (tests): Engine, Road, Air, SpringBrake, AirDryer, BrakeValve, Gearbox, Signals,
## ReverseBeeper, Kneel, DoorWarning, StopChime, Rain, Thunder, Door_<name>.
func is_playing(player_name: String) -> bool:
	var p := get_node_or_null(player_name)
	return p != null and p.playing


## The effect the player `name` played last ("" = none; tests).
func last_effect(player_name: String) -> String:
	var p := get_node_or_null(player_name)
	return str(p.get_meta("effect", "")) if p else ""


func _play(player: AudioStreamPlayer3D, name: String, volume_db := 0.0) -> void:
	player.stream = _effect(name)
	player.volume_db = float(player.get_meta("base_db", 0.0)) + volume_db
	player.set_meta("effect", name)
	player.play()


func _player(node_name: String, pos: Vector3, bus_name: StringName, unit_size: float, volume_db: float) -> AudioStreamPlayer3D:
	var p := AudioStreamPlayer3D.new()
	p.name = node_name
	p.position = pos
	p.bus = bus_name
	p.unit_size = unit_size
	p.volume_db = volume_db
	p.set_meta("base_db", volume_db)
	p.max_db = 0.0  # no boost close to a source (a door thump next to the driver peaked at -1.7 dBFS)
	p.max_distance = 500.0
	p.attenuation_model = AudioStreamPlayer3D.ATTENUATION_INVERSE_DISTANCE
	p.attenuation_filter_cutoff_hz = 20500.0  # no distance filter: the cab filter does the muffling
	p.doppler_tracking = AudioStreamPlayer3D.DOPPLER_TRACKING_DISABLED  # untested by ear: off
	add_child(p)
	return p


static func _lit(value: Variant) -> bool:
	return (value is float or value is int) and value > 0.5


static func _rear_axle_z(bus: Node3D) -> float:
	return (bus.get_wheel_info(2).position.z + bus.get_wheel_info(3).position.z) * 0.5


static func _front_axle_z(bus: Node3D) -> float:
	return (bus.get_wheel_info(0).position.z + bus.get_wheel_info(1).position.z) * 0.5
