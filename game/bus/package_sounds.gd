class_name PackageSounds
extends RefCounted
## The own recordings of a vehicle package (sounds/*.wav, *.ogg; format 0.3): loaded and decoded
## once when the bus is built. The files are untrusted: BusPackage.read_file keeps them inside the
## package, VehicleSoundStream.decode_sound checks format and limits (src/audio/sample_file.h).
## A file that cannot be used costs only its own sound: the game then plays the synthesized one
## (engine loops belong together: one broken loop = the whole engine synthesized).

const MAX_FILE_BYTES := 8 << 20
## All sounds of a package together, decoded to 32-bit floats.
const MAX_DECODED_BYTES := 64 << 20
const MAX_LOOP_SEAM := 1.5  # as sample_file.h
## A loop should not be stretched further than this from its rpm.
const MAX_PITCH := 2.0

## Engine loops for VehicleSoundStream.configure("loops"): heard everywhere / in the cab only.
var outside: Array = []
var inside: Array = []
## Effect name (VehicleSoundStream.effect_names) -> AudioStreamWAV.
var effects := {}
## [[sounds]] name -> AudioStreamWAV.
var warnings := {}
## "where: what" per file that cannot be used, and per loop with an audible seam.
var problems := PackedStringArray()
var seams := PackedStringArray()

var _decoded := 0
var _cache := {}  # [path, loop] -> decode_sound() result


## Loads every recording `package` names (null = the built-in bus: none).
static func load_all(package: BusPackage) -> PackageSounds:
	var out := PackageSounds.new()
	if package == null:
		return out
	var cfg := package.get_sound_config()
	var broken := false
	for i in cfg.loops.size():
		var l: Dictionary = cfg.loops[i]
		var d := out._load(package, l.file, true, "sound.engine.loops[%d]" % i)
		if d.is_empty():
			broken = true
			continue
		var loop := { "samples": d.samples, "rate": d.rate, "rpm": l.rpm, "load": l.load,
				"volume": l.volume * cfg.engine_volume }
		if l.view == "inside":
			out.inside.append(loop)
		else:
			out.outside.append(loop)
	if broken:
		out.outside.clear()
		out.inside.clear()
	for name in cfg.files:
		var loops := VehicleSoundStream.is_loop_effect(name)
		var d := out._load(package, cfg.files[name], loops, "sound.files." + name)
		if not d.is_empty():
			out.effects[name] = VehicleSoundStream.to_wav(d.samples, d.rate, loops)
	var sounds := package.get_sounds()
	for i in sounds.size():
		var s: Dictionary = sounds[i]
		if s.file.is_empty():
			continue
		var d := out._load(package, s.file, s.kind == "buzzer", "sounds[%d].file" % i)
		if not d.is_empty():
			out.warnings[s.name] = VehicleSoundStream.to_wav(d.samples, d.rate, s.kind == "buzzer")
	out._cache.clear()
	return out


func has_engine() -> bool:
	return not outside.is_empty()


## Tells the modder in the game's log what fell back to a synthesized sound.
func log_problems(package_id: String) -> void:
	for p in problems:
		push_warning("Bus package %s: %s; the game plays its synthesized sound instead" % [package_id, p])


## Stretches between idle and governed speed that are further than MAX_PITCH from the next loop:
## [[rpm that should be recorded, "with load" | "without load" | "", view], …]. `loops` =
## BusPackage.get_sound_config().loops.
static func rpm_gaps(loops: Array, idle: float, governor: float) -> Array:
	var out := []
	for view in ["outside", "inside"]:
		var here := loops.filter(func(l): return (l.view == "inside") == (view == "inside"))
		var both_loads := here.any(func(l): return l.load == 0) and here.any(func(l): return l.load == 1)
		for load in [0, 1] if both_loads else [-1]:
			var rpms := []
			for l in here:
				if load < 0 or l.load < 0 or l.load == load:
					rpms.append(float(l.rpm))
			if rpms.is_empty():
				continue
			rpms.sort()
			var wanted := []
			if rpms[0] > idle * MAX_PITCH:
				wanted.append(idle)
			for i in range(1, rpms.size()):
				if rpms[i] > rpms[i - 1] * MAX_PITCH * MAX_PITCH:
					wanted.append(sqrt(rpms[i] * rpms[i - 1]))
			if rpms[-1] < governor / MAX_PITCH:
				wanted.append(governor)
			for rpm in wanted:
				out.append([roundi(rpm / 50.0) * 50, ["without load", "with load", ""][load], view])
	return out


func _load(package: BusPackage, path: String, loop: bool, where: String) -> Dictionary:
	var key := [path, loop]
	if not _cache.has(key):
		_cache[key] = _decode(package, path, loop)
	var d: Dictionary = _cache[key]
	if d.has("error"):
		problems.append("%s: %s: %s" % [where, path, d.error])
		return {}
	if d.seam > MAX_LOOP_SEAM:
		seams.append("%s: %s: the end does not meet the start (step %.1f times the largest inside)" % [where, path, d.seam])
	return d


func _decode(package: BusPackage, path: String, loop: bool) -> Dictionary:
	var file := BusPackage.read_file(package.get_directory(), path, MAX_FILE_BYTES)
	if file.has("error"):
		return { "error": "cannot be read (a regular file inside the package, at most 8 MiB)" }
	var d := VehicleSoundStream.decode_sound(file.data, loop)
	if not d.has("error"):
		_decoded += d.samples.size() * 4
		if _decoded > MAX_DECODED_BYTES:
			return { "error": "all sounds of the package together are too long (64 MiB decoded, about 6 minutes at 48 kHz)" }
	return d
