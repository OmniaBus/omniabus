class_name WarningSounds
extends Node3D
## Warning sounds of a vehicle package ([[sounds]], format 0.2): output "sound.<name>" (bool).
## A buzzer sounds while its output is true, a chime rings once when it turns true. The tones
## are synthesized unless the package brings its own recording; each plays from its model node or the driver's seat.

const MIX_RATE := 22050
const BUZZER_HZ := 1150.0  # door buzzer: harsh square-ish tone
const CHIME_HZ := [1318.5, 1046.5]  # stop request "ding-dong" (E6, C6)
## Levels (dB) at `UNIT_SIZE` m from the source; closer it gets louder, up to the ceiling below.
const BUZZER_DB := -24.0
const CHIME_DB := -16.0
const UNIT_SIZE := 4.0
## Ceilings: the level at the ear next to the source. Without a node a sound sits right at the driver's
## eye, so in the cab the ceiling alone sets its level and BUZZER_DB/CHIME_DB only count farther away.
## Buzzer: ~20 LU above the idling engine at the driver's seat and ~8 LU above full throttle, measured
## with tools/sound_drive.sh (at 0 dB it was ~25 LU above idle: too loud on a test drive).
const BUZZER_EAR_DB := -5.0
const CHIME_EAR_DB := 0.0

static var _buzzer: AudioStreamWAV
static var _chime: AudioStreamWAV

# name -> {kind, player: AudioStreamPlayer3D, on: bool}
var _sounds := {}


## `bus` provides model + driver_eye; `defs` = BusPackage.get_sounds(); `recordings` = PackageSounds.warnings.
func setup(bus: Node3D, defs: Array, recordings := {}) -> void:
	for d in defs:
		var player := AudioStreamPlayer3D.new()
		player.name = "Sound_" + d.name
		player.stream = recordings.get(d.name)
		if player.stream == null:
			player.stream = buzzer_stream() if d.kind == "buzzer" else chime_stream()
		player.unit_size = UNIT_SIZE
		player.volume_db = BUZZER_DB if d.kind == "buzzer" else CHIME_DB
		player.max_db = BUZZER_EAR_DB if d.kind == "buzzer" else CHIME_EAR_DB
		if d.kind == "buzzer":
			# Godot's distance filter works on any level below 0 dB: at the driver's ear it would dull the tone.
			player.attenuation_filter_cutoff_hz = 20500.0  # off, as in BusSound._player()
		player.bus = AudioMix.SIGNALS
		var node: Node3D = bus.model.find_child(d.node) as Node3D if not d.node.is_empty() and bus.model else null
		if not d.node.is_empty() and node == null:
			push_warning("Bus package: sound %s: model has no node %s" % [d.name, d.node])
		player.position = bus.to_local(node.global_position) if node and bus.is_inside_tree() else bus.driver_eye
		add_child(player)
		_sounds[d.name] = { "kind": d.kind, "player": player, "on": false, "output": "sound." + d.name }


## Follows the outputs of the scripts (VehicleScriptHost).
func update(scripts: VehicleScriptHost) -> void:
	for sound_name in _sounds:
		var s: Dictionary = _sounds[sound_name]
		var on := bool(scripts.get_output(s.output))
		if on == s.on:
			continue
		s.on = on
		if s.kind == "buzzer":
			if on:
				s.player.play()
			else:
				s.player.stop()
		elif on:
			s.player.play()  # chime: rings out by itself


## Whether the sound `sound_name` is playing (tests).
func is_playing(sound_name: String) -> bool:
	return _sounds.has(sound_name) and _sounds[sound_name].player.playing


## Seamless loop of a buzzer tone (odd harmonics, slightly rounded).
static func buzzer_stream() -> AudioStreamWAV:
	if _buzzer:
		return _buzzer
	var periods := 115  # whole periods: the loop has no click (0.1 s)
	var frames := int(round(periods * MIX_RATE / BUZZER_HZ))
	var data := PackedByteArray()
	data.resize(frames * 2)
	for i in frames:
		var x := TAU * periods * i / frames
		var v := sin(x) + sin(3.0 * x) / 3.0 + sin(5.0 * x) / 5.0
		data.encode_s16(i * 2, int(clampf(v * 0.45, -1.0, 1.0) * 32767.0))
	_buzzer = _wav(data, frames, true)
	return _buzzer


## Two decaying bell tones.
static func chime_stream() -> AudioStreamWAV:
	if _chime:
		return _chime
	var frames := int(1.4 * MIX_RATE)
	var data := PackedByteArray()
	data.resize(frames * 2)
	for i in frames:
		var t := float(i) / MIX_RATE
		var v := 0.0
		for k in CHIME_HZ.size():
			var start := 0.45 * k
			if t >= start:
				var u := t - start
				v += sin(TAU * CHIME_HZ[k] * u) * exp(-3.5 * u) * minf(u * 200.0, 1.0)
		data.encode_s16(i * 2, int(clampf(v * 0.5, -1.0, 1.0) * 32767.0))
	_chime = _wav(data, frames, false)
	return _chime


static func _wav(data: PackedByteArray, frames: int, loop: bool) -> AudioStreamWAV:
	var w := AudioStreamWAV.new()
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = MIX_RATE
	w.stereo = false
	w.data = data
	if loop:
		w.loop_mode = AudioStreamWAV.LOOP_FORWARD
		w.loop_begin = 0
		w.loop_end = frames
	return w
