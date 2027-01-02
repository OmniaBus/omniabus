class_name AudioMix
## The game's audio buses and their volumes. Master carries the setting `master_volume`; below it
## Engine (engine + drivetrain), Surroundings (tyres, wind, air, doors, reversing beeper, weather) and Signals
## (buzzers, chimes, relay clicks) carry `engine_volume`, `surroundings_volume` and
## `signals_volume`; EngineCab carries engine recordings taken in the cab (no filter: the cab is
## already in them). Engine and Surroundings end in a low-pass filter that muffles the outside
## world while the listener sits in the closed bus (`set_cab`).

const ENGINE := &"Engine"
const ENGINE_CAB := &"EngineCab"
const SURROUNDINGS := &"Surroundings"
const SIGNALS := &"Signals"
## Bus -> volume setting.
const SETTINGS := {&"Master": "master_volume", ENGINE: "engine_volume", ENGINE_CAB: "engine_volume", SURROUNDINGS: "surroundings_volume",
	SIGNALS: "signals_volume"}
const MUFFLED := [ENGINE, SURROUNDINGS]
const OPEN_CUTOFF := 20000.0  # Hz: filter bypassed outside the bus
## Closed cab (doors and windows shut) per bus: [low-pass Hz, dB]. The engine sits ten metres of
## saloon and a bulkhead behind the driver, so it loses more than tyres, air and rain.
const CAB_FILTER := {ENGINE: [480.0, -5.0], SURROUNDINGS: [700.0, -2.0]}

static var _damping := 1.0  # of the engine in this bus (set_cab_damping)
static var _muffle := -1.0
static var _base_db := {}  # bus -> volume from the settings (dB)


## Creates the buses once (idempotent; the project has no bus layout file).
static func ensure() -> void:
	for bus_name in [ENGINE, ENGINE_CAB, SURROUNDINGS, SIGNALS]:
		if AudioServer.get_bus_index(bus_name) >= 0:
			continue
		AudioServer.lock()  # add_bus changes the bus list without it, while the audio thread reads the list
		AudioServer.add_bus()
		AudioServer.unlock()
		var index := AudioServer.bus_count - 1
		AudioServer.set_bus_name(index, bus_name)
		AudioServer.set_bus_send(index, &"Master")
		if bus_name in MUFFLED:
			var lp := AudioEffectLowPassFilter.new()
			lp.cutoff_hz = OPEN_CUTOFF
			lp.resonance = 0.5
			AudioServer.add_bus_effect(index, lp, 0)
			AudioServer.set_bus_effect_enabled(index, 0, false)
	var master := AudioServer.get_bus_index(&"Master")
	var has_limiter := false
	for i in AudioServer.get_bus_effect_count(master):
		has_limiter = has_limiter or AudioServer.get_bus_effect(master, i) is AudioEffectHardLimiter
	if not has_limiter:
		# Several loud sources at once (pass-by at full load + air) must never clip.
		var limiter := AudioEffectHardLimiter.new()
		limiter.ceiling_db = -1.0
		AudioServer.add_bus_effect(master, limiter)
	if _muffle < 0.0:
		set_cab(0.0)


## Bus volumes from the settings (linear 0..1; 0 mutes the bus).
static func apply_volumes(settings: Dictionary) -> void:
	ensure()
	for bus_name in SETTINGS:
		var index := AudioServer.get_bus_index(bus_name)
		var v := clampf(float(settings.get(SETTINGS[bus_name], 1.0)), 0.0, 1.0)
		_base_db[bus_name] = linear_to_db(maxf(v, 0.0001))
		AudioServer.set_bus_mute(index, v <= 0.0)
		AudioServer.set_bus_volume_db(index, _base_db[bus_name] + (_cab_filter(bus_name).y * cab() if bus_name in MUFFLED else 0.0))


## How much the bus body muffles the outside world for the listener: 0 = outside (no filter),
## 1 = in the cab with all doors shut. Changes below 0.01 are ignored (no per-frame churn).
static func set_cab(muffle: float) -> void:
	muffle = clampf(muffle, 0.0, 1.0)
	if absf(muffle - _muffle) < 0.01 and not (muffle == 0.0 and _muffle != 0.0):
		return
	_muffle = muffle
	for bus_name in MUFFLED:
		var index := AudioServer.get_bus_index(bus_name)
		if index < 0:
			continue
		var lp := AudioServer.get_bus_effect(index, 0) as AudioEffectLowPassFilter
		if lp:
			# Log-domain blend: 20 kHz .. the cab cut-off.
			lp.cutoff_hz = exp(lerpf(log(OPEN_CUTOFF), log(_cab_filter(bus_name).x), muffle))
			AudioServer.set_bus_effect_enabled(index, 0, muffle > 0.0)
		AudioServer.set_bus_volume_db(index, float(_base_db.get(bus_name, 0.0)) + _cab_filter(bus_name).y * muffle)


## How much of the engine this bus keeps out of the closed cab: 1 = the default bus, 0 = hardly
## anything (engine beside the driver), 2 = nearly everything.
static func set_cab_damping(damping: float) -> void:
	_damping = clampf(damping, 0.0, 2.0)
	var muffle := cab()
	_muffle = -1.0  # apply the new filter also while somebody sits in the cab
	set_cab(muffle)


## Closed cab of a bus: (low-pass Hz, dB). Damping 0 / 1 / 2 = 1920 / 480 / 120 Hz and 0 / -5 / -10 dB.
static func _cab_filter(bus_name: StringName) -> Vector2:
	var closed := Vector2(CAB_FILTER[bus_name][0], CAB_FILTER[bus_name][1])
	return Vector2(closed.x * pow(4.0, 1.0 - _damping), closed.y * _damping) if bus_name == ENGINE else closed


## Waits until the audio thread is out of its mix (nothing to do nearly always); call it once per frame.
## Workaround for an engine race that crashed about 1 % of the headless drives (Godot 4.7.2,
## docs/engine-audio-race.md): AudioServer frees the bus details of a player one frame after they were
## replaced, and every AudioStreamPlayer3D replaces them in each physics step. An audio thread that is
## descheduled while it copies them then reads freed memory. The driver holds this lock during a mix, so
## a mix that saw the old details is over before the engine frees them at the end of this frame.
static func leave_mix() -> void:
	AudioServer.lock()
	AudioServer.unlock()


## The current muffle amount (tests).
static func cab() -> float:
	return maxf(_muffle, 0.0)

