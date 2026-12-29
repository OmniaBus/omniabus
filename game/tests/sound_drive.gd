# Scripted drive for listening to (and measuring) the bus sound: idle -> parking brake off ->
# full throttle through the gears -> overrun -> part load -> brake to a stop -> parking brake ->
# doors open -> kneel -> raise -> doors close (warning) -> reverse (beeper) -> idle.
# Run by tools/sound_drive.sh. Writes into --out=<dir>:
#   telemetry.json  per physics tick: time, phase and the voice inputs
#   stem_engine.wav, stem_road.wav  the engine and road voices rendered offline from the
#                   telemetry (same synthesis code, without Godot's 3D mixer)
# Under Movie Maker (--write-movie) the real mix of the run is recorded as well.
# --camera=chase|driver|roadside picks the listener; --until=<phase> ends the run when it starts.
extends SceneTree

const DT := 1.0 / 120.0
const RATE := 48000
const PHASES := ["idle", "release", "pull", "overrun", "part_load", "brake", "stopped", "doors_open",
	"kneel", "raise", "doors_close", "reverse", "idle_end"]

var _bus: BusVehicle
var _out := ""
var _camera := "chase"
var _until := ""
var _phase := 0
var _phase_t := 0.0
var _t := 0.0
var _engine := PackedFloat32Array()
var _road := PackedFloat32Array()
var _log := []
var _marks := []  # [time, phase name]
var _done := false


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--out="):
			_out = a.substr(6)
		elif a.begins_with("--camera="):
			_camera = a.substr(9)
		elif a.begins_with("--until="):
			_until = a.substr(8)
	change_scene_to_file("res://main.tscn")


func _physics_process(_delta: float) -> bool:
	if _done:
		return true
	if _bus == null:
		var scene := current_scene
		if scene == null:
			return false
		_bus = scene.get_node("Bus")
		_bus.external_control = true
		_bus.parking_brake = true
		if _camera == "roadside":
			var cam := Camera3D.new()
			scene.add_child(cam)
			cam.global_position = _bus.global_position + Vector3(7.0, 1.7, -110.0)
			cam.look_at(cam.global_position + Vector3(-1.0, 0.0, 0.3))
			cam.make_current()
		_marks.append([0.0, PHASES[0]])
		print("--- sound drive (%s) ---" % _camera)
	_t += DT
	_phase_t += DT
	_drive()
	_record()
	return false


func _drive() -> void:
	var v := absf(_bus.get_speed()) * 3.6
	var bus: Node = _bus
	match PHASES[_phase]:
		"idle":  # engine idling in D, parking brake on
			_bus.selector = 1
			_bus.brake = 1.0
			if _phase_t > 5.0:
				_bus.parking_brake = false
				_next()
		"release":  # foot off the brake: "pst"
			if _phase_t > 1.5:
				_bus.brake = 0.0
			if _phase_t > 2.5:
				_next()
		"pull":
			_bus.throttle = 1.0
			if v >= 60.0 or _phase_t > 40.0:
				_next()
		"overrun":
			_bus.throttle = 0.0
			if _phase_t > 5.0:
				_next()
		"part_load":
			_bus.throttle = 0.35
			if _phase_t > 5.0:
				_next()
		"brake":
			_bus.throttle = 0.0
			_bus.brake = 0.55
			if _bus.linear_velocity.length() < 0.05:
				_next()
		"stopped":
			_bus.brake = 1.0
			if _phase_t > 1.0 and not _bus.parking_brake:
				_bus.parking_brake = true
			if _phase_t > 2.5:
				_bus.brake = 0.0
			if _phase_t > 3.5:
				bus.press_switch("doors", true)
				bus.press_switch("doors", false)
				_next()
		"doors_open":
			if _phase_t > 4.0:
				bus.press_switch("kneel", true)
				bus.press_switch("kneel", false)
				_next()
		"kneel":
			if _phase_t > 4.0:
				bus.press_switch("kneel", true)
				bus.press_switch("kneel", false)
				_next()
		"raise":
			if _phase_t > 4.0:
				bus.press_switch("doors", true)
				bus.press_switch("doors", false)
				_next()
		"doors_close":
			if _phase_t > 6.0:
				_bus.brake = 1.0
				bus.request_selector(-1)
				_bus.parking_brake = false
				_next()
		"reverse":
			_bus.brake = 0.0 if _phase_t > 0.5 and _phase_t < 4.0 else 1.0
			_bus.throttle = 0.3 if _phase_t > 0.6 and _phase_t < 3.0 else 0.0
			if _phase_t > 6.0:
				bus.request_selector(1)
				_next()
		"idle_end":
			if _phase_t > 4.0:
				_finish()


func _next() -> void:
	_phase += 1
	_phase_t = 0.0
	_marks.append([snappedf(_t, 0.001), PHASES[_phase]])
	print("%6.2f s  %s  (%.0f km/h, %.0f rpm, D%d)" % [_t, PHASES[_phase], absf(_bus.get_speed()) * 3.6,
		_bus.get_engine_rpm(), _bus.get_gear()])
	if PHASES[_phase] == _until:
		_finish()


func _record() -> void:
	var s: Node = _bus.get("sound")
	var comp := 1.0 if s and s.compressor_on else 0.0
	var row := [_bus.get_engine_rpm(), _bus.get_engine_load(), 1.0, _bus.get_turbine_rpm(), _bus.get_axle_rpm(),
		_bus.get_drive_torque(), _bus.get_converter_slip(), comp, _bus.get_gear(), _bus.get_engine_pedal()]
	for x in row:
		_engine.append(x)
	for x in [absf(_bus.get_speed()), 0.0, _bus.get_tyre_slip(), 0.0]:
		_road.append(x)
	_log.append([snappedf(_t, 0.0001), _phase] + row.map(func(x): return snappedf(x, 0.0001)) +
		[snappedf(_bus.get_speed(), 0.001), _bus.get_gear(), snappedf(_bus.brake, 0.01),
		snappedf(_bus.get_kneel_position(), 0.001), snappedf(s.air_bar if s else 0.0, 0.001)])


func _finish() -> void:
	_done = true
	if not _out.is_empty():
		DirAccess.make_dir_recursive_absolute(_out)
		var f := FileAccess.open(_out.path_join("telemetry.json"), FileAccess.WRITE)
		f.store_string(JSON.stringify({"dt": DT, "cylinders": _voice_config().cylinders, "phases": _marks, "columns": ["t", "phase", "rpm", "load",
			"running", "turbine_rpm", "axle_rpm", "drive_torque", "converter_slip", "compressor", "engine_gear", "pedal", "speed", "gear",
			"brake", "kneel", "air_bar"], "rows": _log}))
		f.close()
		var block := int(RATE * DT)
		# stem_engine.wav = the model the game runs (OMNIABUS_ENGINE_MODEL); --all-engines adds one
		# stem per model (stem_engine_<model>.wav) for comparisons.
		var stems := {"stem_engine.wav": ["engine", BusSound.engine_model()], "stem_road.wav": ["road", ""]}
		if OS.get_cmdline_user_args().has("--all-engines"):
			for m in ["procedural", "diesel_original", "diesel", "bus_calm", "bus_character"]:
				stems["stem_engine_%s.wav" % m] = ["engine", m]
		for file in stems:
			var cfg := _voice_config()
			cfg.model = stems[file][1]
			var stream := VehicleSoundStream.new()
			stream.configure(stems[file][0], cfg)
			var samples := stream.render_offline(_engine if stems[file][0] == "engine" else _road, block, RATE)
			_write_wav(_out.path_join(file), samples)
		print("sound drive: %.1f s written to %s" % [_t, _out])
	quit(0)


## The same character the game gives the bus (BusSound.setup): the package's [sound] and [engine].
func _voice_config() -> Dictionary:
	var cfg: Dictionary = _bus.package.get_sound_config() if _bus.package else {}
	var sim: Dictionary = _bus.get_sim_params()
	return {"cylinders": cfg.get("cylinders", 6), "idle_rpm": sim.idle_rpm, "max_rpm": sim.governor_rpm,
		"engine_gain": cfg.get("engine_volume", 1.0), "turbo_gain": cfg.get("turbo", 1.0),
		"drivetrain_gain": cfg.get("drivetrain_volume", 1.0), "tyre_gain": cfg.get("tyres", 1.0),
		"wind_gain": cfg.get("wind", 1.0)}


static func _write_wav(path: String, samples: PackedFloat32Array) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	var n := samples.size()
	f.store_buffer("RIFF".to_ascii_buffer())
	f.store_32(36 + n * 2)
	f.store_buffer("WAVEfmt ".to_ascii_buffer())
	f.store_32(16)
	f.store_16(1)  # PCM
	f.store_16(1)  # mono
	f.store_32(RATE)
	f.store_32(RATE * 2)
	f.store_16(2)
	f.store_16(16)
	f.store_buffer("data".to_ascii_buffer())
	f.store_32(n * 2)
	var data := PackedByteArray()
	data.resize(n * 2)
	for i in n:
		data.encode_s16(i * 2, int(clampf(samples[i], -1.0, 1.0) * 32767.0))
	f.store_buffer(data)
	f.close()
