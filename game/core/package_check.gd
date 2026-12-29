class_name PackageCheck
## Headless check of a vehicle package for package repositories and the mod index (ADR 0015):
##   godot --headless --path <omniabus>/game -- --check-package <package dir>
## Loads and validates manifest and definition (including game_version), loads the model and
## checks every node the definition binds, loads the Lua scripts in the sandbox and drives them
## through events, switch presses and a few seconds of ticks. Exit code: 0 valid, 1 invalid,
## 2 usage error. Problems go to stderr ("check-package: ERROR: …").

const FLAG := "--check-package"
const EXIT_OK := 0
const EXIT_INVALID := 1
const EXIT_USAGE := 2
## Nodes bus.gd needs in every model (wheels without axles.wheel_nodes).
const REQUIRED_NODES: Array[String] = ["Wheel_FL", "Wheel_FR", "Wheel_RL", "Wheel_RR"]
## Loudest sample x volume of an engine loop: from here the limiter (dsp.h soft_clip) flattens the peaks.
const MAX_LOOP_LEVEL := 2.5
const TICK := 1.0 / 120.0
const GAME_EVENTS := [["route.changed", "38"], ["passenger.stop_request", true],
	["service.doors_open", true], ["service.doors_close", true]]


## The package directory after FLAG in the command line ("" = not a check run, null = FLAG
## without a directory). Arguments after "--" (user args) and before are both accepted.
static func requested_dir(args: PackedStringArray) -> Variant:
	var i := args.find(FLAG)
	if i < 0:
		return ""
	if i + 1 >= args.size() or args[i + 1].begins_with("--"):
		return null
	return args[i + 1]


## Absolute directory: relative paths are taken from the shell's working directory (Godot
## itself has changed into --path).
static func absolute_dir(dir: String) -> String:
	if dir.is_absolute_path():
		return dir
	var pwd := OS.get_environment("PWD")
	return pwd.path_join(dir).simplify_path() if not pwd.is_empty() else dir


## Runs every check: {"code", "id", "version", "errors", "warnings", "log"}.
static func run(dir: String) -> Dictionary:
	var r := { "code": EXIT_OK, "id": "", "version": "", "errors": PackedStringArray(),
			"warnings": PackedStringArray(), "log": PackedStringArray() }
	if dir.is_empty() or not DirAccess.dir_exists_absolute(dir):
		r.errors.append("%s: no such directory" % dir if not dir.is_empty() else "missing package directory")
		r.code = EXIT_USAGE
		return r
	var pkg := BusPackage.new()
	if pkg.load(dir) != OK:
		r.errors.append_array(pkg.get_errors())
		r.code = EXIT_INVALID
		return r
	var m: Dictionary = pkg.get_manifest()
	r.id = m.id
	r.version = m.version
	_check_model(pkg, r)
	_check_scripts(pkg, r)
	_check_sound(pkg, r)
	if not r.errors.is_empty():
		r.code = EXIT_INVALID
	return r


## Prints the result like the CLI does; returns the exit code.
static func report(r: Dictionary) -> int:
	for line in r.log:
		print("check-package: script: ", line)
	for w in r.warnings:
		printerr("check-package: WARNING: ", w)
	for e in r.errors:
		printerr("check-package: ERROR: ", e)
	if r.code == EXIT_OK:
		print("check-package: %s %s: OK" % [r.id, r.version])
	elif r.code == EXIT_USAGE:
		printerr("usage: godot --headless --path <game> -- %s <package dir>" % FLAG)
	return r.code


static func _check_model(pkg: BusPackage, r: Dictionary) -> void:
	if pkg.get_manifest().model.is_empty():
		r.warnings.append("no model: the game shows the built-in Linz city bus model")
		return
	var loaded := PackageModel.load_model(pkg)
	if loaded.has("error"):
		r.errors.append("package.toml: model: " + loaded.error)
		return
	var scene: Node3D = loaded.scene
	var names := {}  # node name -> node
	_collect_names(scene, names)
	var wheels_bound := false
	for b in pkg.get_node_bindings():
		if b.key.begins_with("axles["):
			wheels_bound = true
		var where := "%s: %s" % [pkg.get_manifest().definition, b.key]
		if not names.has(b.node):
			r.errors.append("%s: no node \"%s\" in the model" % [where, b.node])
		elif (b.key.begins_with("displays[") or b.key.begins_with("lights[")) and not names[b.node] is MeshInstance3D:
			r.errors.append("%s: node \"%s\" must be a mesh (the game draws on it)" % [where, b.node])
	for lamp in ["Light_Head_L", "Light_Head_R", "Light_Tail_L", "Light_Tail_R"]:
		if not names.get(lamp) is MeshInstance3D:
			r.warnings.append("model: no mesh %s: the game's head/tail lights have no lens there" % lamp)
	if not wheels_bound:
		for n in REQUIRED_NODES:
			if not names.has(n):
				r.errors.append("model: no node \"%s\" (needed without axles.wheel_nodes)" % n)
	var doors: Array = pkg.get_doors()
	for i in doors.size():
		if doors[i].nodes.is_empty() and not names.has("Door%d_Front" % (i + 1)):
			r.warnings.append("doors[%d] (%s): no nodes and no Door%d_Front in the model: the door is not animated"
					% [i, doors[i].name, i + 1])
	if not names.has("DriverEye"):
		r.warnings.append("model: no DriverEye node: the driver's view uses the default eye point")
	scene.free()


static func _collect_names(node: Node, out: Dictionary) -> void:
	out[String(node.name)] = node
	for child in node.get_children():
		_collect_names(child, out)


static func _check_scripts(pkg: BusPackage, r: Dictionary) -> void:
	var host := VehicleScriptHost.new()
	if not host.load_package(pkg):
		# A script that cannot be read is skipped by the game: the package must not pass.
		var loaded := []
		for i in host.get_script_count():
			loaded.append(host.get_script_name(i))
		for full in pkg.get_script_paths():
			var path: String = full.trim_prefix(pkg.get_directory().path_join(""))
			if not loaded.has(path):
				r.errors.append("%s: cannot be read (regular file inside the package, at most 256 KiB)" % path)
	if host.get_script_count() == 0:
		r.log.append_array(host.drain_log())
		return
	# Inputs as the bus sets them, at a standstill and then driving.
	for speed in [0.0, 0.0, 8.0, 0.0]:
		_inputs(host, pkg, speed)
		for event in GAME_EVENTS:
			host.send_event(event[0], event[1])
		for s in pkg.get_switches():
			host.send_event("switch." + s.name, true)
			_ticks(host, pkg, speed, 12)
			host.send_event("switch." + s.name, false)
			_ticks(host, pkg, speed, 12)
		_ticks(host, pkg, speed, 240)
	r.log.append_array(host.drain_log())
	for i in host.get_script_count():
		if not host.is_script_enabled(i):
			r.errors.append("%s: %s" % [host.get_script_name(i), host.get_script_error(i)])


## [sound] (format 0.3): positions should lie on the bus (warning), and the engine voice with the
## package's character must render finite and unclipped from idle to full load at the governor.
static func _check_sound(pkg: BusPackage, r: Dictionary) -> void:
	var cfg := pkg.get_sound_config()
	var body: Dictionary = pkg.get_body()
	var half: Vector3 = body.size * 0.5 + Vector3.ONE
	for key in ["engine_position", "air_position", "signals_position"]:
		if cfg.has(key):
			var p: Vector3 = cfg[key]
			if absf(p.x) > half.x or absf(p.z) > half.z or p.y < -1.0 or p.y > body.ground_clearance + body.size.y + 1.0:
				r.warnings.append("vehicle.toml: sound.%s: %s is more than 1 m off the body" % [key.trim_suffix("_position") , p])
	# Stricter than the game, which replaces a broken recording by its own sound.
	var recordings := PackageSounds.load_all(pkg)
	for p in recordings.problems:
		r.errors.append("vehicle.toml: " + p)
	for f in PackageSounds.foreign_files(pkg):
		r.errors.append("%s: %s" % [f, PackageArchive.ONLY_WAV])
	for s in recordings.seams:
		r.warnings.append("vehicle.toml: %s: the game crossfades it, cut the loop at a matching point" % s)
	for g in PackageSounds.rpm_gaps(cfg.loops, cfg.idle_rpm, cfg.governor_rpm):
		r.warnings.append("vehicle.toml: sound.engine.loops: record the engine at about %d rpm too%s%s: the next loop is stretched more than %d times there"
				% [g[0], " " + g[1] if g[1] else "", " in the cab" if g[2] == "inside" else "", int(PackageSounds.MAX_PITCH)])
	for view in [[recordings.outside, ""], [recordings.inside, " in the cab"]]:
		for l in view[0]:
			# Before the voice's limiter, whose output never shows how far it is driven.
			var level := 0.0
			for x: float in l.samples:
				level = maxf(level, absf(x))
			if level * l.volume > MAX_LOOP_LEVEL:
				r.warnings.append("vehicle.toml: sound.engine.loops: the loop at %d rpm%s clips: lower its volume or engine.volume (%.2f)"
						% [l.rpm, view[1], cfg.engine_volume])
	# With recorded loops only turbo, compressor and drivetrain are left of the synthesized voice.
	var voice := BusSound.voice_config(cfg, cfg)
	voice.recorded = recordings.has_engine()
	var stream := VehicleSoundStream.new()
	stream.configure("engine", voice)
	var params := PackedFloat32Array()
	for state in [[cfg.idle_rpm, 0.3], [cfg.governor_rpm, 1.0], [cfg.governor_rpm, 0.0]]:
		for i in 60:  # 0.5 s per state at 120 Hz
			params.append_array([state[0], state[1], 1.0, state[0], state[0] / 6.0, state[1], 0.0, 1.0, 1, state[1]])
	var out := stream.render_offline(params, 200, 24000)
	var peak := 0.0
	for x in out:
		if not is_finite(x):
			r.errors.append("sound: the engine voice renders non-finite samples")
			return
		peak = maxf(peak, absf(x))
	if peak >= 0.999:
		r.warnings.append("sound: the engine clips at full load: lower " + ("engine.turbo, engine.compressor, drivetrain.volume or whine"
				if voice.recorded else "engine.volume (%.2f), clatter, growl, hum, drivetrain.volume or whine" % cfg.engine_volume))


static func _inputs(host: VehicleScriptHost, pkg: BusPackage, speed: float) -> void:
	host.set_input("speed", speed)
	host.set_input("engine_rpm", 700.0 if speed == 0.0 else 1400.0)
	host.set_input("gear", 0 if speed == 0.0 else 3)
	host.set_input("selector", 1)
	host.set_input("throttle", 0.0 if speed == 0.0 else 0.4)
	host.set_input("brake", 1.0 if speed == 0.0 else 0.0)
	host.set_input("steering", 0.0)
	host.set_input("parking_brake", speed == 0.0)
	host.set_input("kneel.position", 0.0)
	host.set_input("route.line", "38")
	host.set_input("route.destination", "Jäger im Tal")
	host.set_input("route.next_stop", "Biegung" if speed != 0.0 else "Rudolfstraße")
	host.set_input("route.next_stop_index", 1 if speed != 0.0 else 0)
	host.set_input("route.at_stop", speed == 0.0)
	for d in pkg.get_doors():
		host.set_input("door.%s.position" % d.name, 1.0 if bool(host.get_output("door." + d.name)) else 0.0)


static func _ticks(host: VehicleScriptHost, pkg: BusPackage, speed: float, n: int) -> void:
	for i in n:
		_inputs(host, pkg, speed)
		host.tick(TICK)
