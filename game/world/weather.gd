class_name Weather
extends RefCounted
## Local weather: the weather type over time (from a Source: seasonal random, fixed from the
## settings, later an online source), smooth transitions between types, wind with gusts,
## lightning, and what the weather leaves on the ground (wetness, snow cover), which builds up
## and dries or melts over time.
## Pure logic without nodes: the sky clock owns one and turns it into sky, light, fog,
## particles and shader globals. Other systems read it through the clock (group "game_clock"):
##   var weather: Weather = get_tree().get_first_node_in_group("game_clock").weather
##   weather.wind  # current wind incl. gusts, m/s in world space (x east, z south)

## A lightning flash just started (real time). `delay` = seconds until its thunder would be
## heard (distance / speed of sound), `strength` 0..1. Hook for the sound system.
signal thunder(delay: float, strength: float)

enum Type { CLEAR, CLOUDY, OVERCAST, FOG, DRIZZLE, RAIN, HEAVY_RAIN, SNOW, STORM, THUNDERSTORM }

## Names used in settings and OMNIABUS_WEATHER, in Type order.
const NAMES: Array[String] = ["clear", "cloudy", "overcast", "fog", "drizzle", "rain", "heavy_rain",
	"snow", "storm", "thunderstorm"]
const LABELS: Array[String] = ["Klar", "Bewölkt", "Bedeckt", "Nebel", "Nieselregen", "Regen",
	"Starkregen", "Schnee", "Sturm", "Gewitter"]

## How each type looks, in Type order: cloud cover (0..1), gloom (0 = full sun, 1 = dark),
## fog (0..1, 1 = ~200 m visibility), rain and snow intensity (0..1), wind (mean speed at the
## ground, m/s), gusts (gusts reach wind * (1 + gusts)), lightning (flashes per minute).
const LOOK: Array[Dictionary] = [
	{"cover": 0.12, "gloom": 0.0, "fog": 0.0, "rain": 0.0, "snow": 0.0, "wind": 2.0, "gusts": 0.3, "lightning": 0.0},
	{"cover": 0.5, "gloom": 0.15, "fog": 0.0, "rain": 0.0, "snow": 0.0, "wind": 3.5, "gusts": 0.4, "lightning": 0.0},
	{"cover": 0.93, "gloom": 0.6, "fog": 0.05, "rain": 0.0, "snow": 0.0, "wind": 4.0, "gusts": 0.35, "lightning": 0.0},
	{"cover": 0.8, "gloom": 0.55, "fog": 1.0, "rain": 0.0, "snow": 0.0, "wind": 0.8, "gusts": 0.2, "lightning": 0.0},
	{"cover": 0.97, "gloom": 0.65, "fog": 0.15, "rain": 0.3, "snow": 0.0, "wind": 3.0, "gusts": 0.3, "lightning": 0.0},
	{"cover": 1.0, "gloom": 0.75, "fog": 0.25, "rain": 0.65, "snow": 0.0, "wind": 5.0, "gusts": 0.5, "lightning": 0.0},
	{"cover": 1.0, "gloom": 0.85, "fog": 0.4, "rain": 1.0, "snow": 0.0, "wind": 7.0, "gusts": 0.6, "lightning": 0.0},
	{"cover": 1.0, "gloom": 0.7, "fog": 0.35, "rain": 0.0, "snow": 0.8, "wind": 3.5, "gusts": 0.4, "lightning": 0.0},
	{"cover": 1.0, "gloom": 0.82, "fog": 0.35, "rain": 0.85, "snow": 0.0, "wind": 17.0, "gusts": 0.7, "lightning": 0.0},
	{"cover": 1.0, "gloom": 0.9, "fog": 0.35, "rain": 1.0, "snow": 0.0, "wind": 11.0, "gusts": 0.9, "lightning": 4.0},
]

const SLOT := 3.0 * 3600.0  ## s: the weather type is decided per slot
const TRANSITION := 1800.0  ## s of game time to blend from one slot's weather to the next
const SETTLE_HOURS := 72.0  ## history simulated after a jump (wetness, snow cover)
const SETTLE_STEP := 900.0
const FLASH_MIN_GAP := 6.0  ## s (real time) between lightning flashes at the most

## Look of the current moment: LOOK keys blended between slots, plus "temperature" (°C) and
## "type" (the dominant Type).
var conditions := {}
var wetness := 0.0  ## 0 dry .. 1 soaked (puddles from ~0.5)
var snow_cover := 0.0  ## 0 none .. 1 closed snow cover (also on roads)
var ice := 0.0  ## 0 open water .. 1 ponds frozen over (after days of frost)
var wind := Vector3.ZERO  ## current wind including gusts, m/s, world space (x east, z south)
var wind_direction := Vector2(1.0, 0.0)  ## unit vector the wind blows toward (world x, z)
var wind_speed := 0.0  ## mean wind speed, m/s
var gust_speed := 0.0  ## current speed including the gust, m/s
var flash := 0.0  ## current lightning brightness 0..1 (soft pulse)
var lightning_enabled := true

var source: Source
var _gust_time := 0.0
var _until_flash := FLASH_MIN_GAP
var _flash_age := INF
var _flash_strength := 0.0
var _rng := RandomNumberGenerator.new()


func _init(weather_source: Source = null) -> void:
	source = weather_source if weather_source else RandomSource.new()
	_rng.seed = 7


## Where the weather comes from. type_at() is sampled at slot centres (SLOT); Weather blends
## between consecutive slots. An online source (measured conditions) would implement the same
## functions, e.g. from a forecast fetched elsewhere — this class does no I/O.
class Source:
	extends RefCounted
	var lat := 48.3069  # Linz
	var lon := 14.2858
	var seed := 0

	func type_at(_unix_utc: float) -> int:
		return Type.CLEAR

	## Air temperature near the ground, °C.
	func temperature_at(unix_utc: float) -> float:
		return Weather.climate_temperature(unix_utc, lat, lon, seed)

	## Unit vector (world x, z) the wind blows toward: mostly from the west, turning slowly.
	func wind_direction_at(unix_utc: float) -> Vector2:
		var turn := (Weather.smooth_noise(unix_utc / (2.0 * 86400.0), seed + 31) - 0.5) * PI * 1.2
		return Vector2(1.0, 0.0).rotated(turn)


## Random but plausible for season and time of day; deterministic for a given time and seed,
## so jumping in time gives the same weather. A slowly varying "humidity" noise walks along
## clear -> cloudy -> overcast -> precipitation, so neighbouring slots rarely jump far.
class RandomSource:
	extends Source

	func type_at(unix_utc: float) -> int:
		var k := floorf(unix_utc / SLOT)
		var mid := (k + 0.5) * SLOT
		var summer := Weather.summer_factor(mid, lat)
		var hour := Weather.solar_hour(mid, lon)
		var temp := temperature_at(mid)
		# Slow noise (18 h knots) plus a faster one (6 h) and a little per-slot jitter.
		var humid := Weather.smooth_noise(k / 6.0, seed) * 0.72 + Weather.smooth_noise(k / 2.0, seed + 5) * 0.22 \
				+ Weather.hash01(int(k), seed + 1) * 0.06
		var kind := Weather.smooth_noise(k / 1.5, seed + 2)  # flavour of precipitation
		if humid >= 0.7:
			if temp < 1.0:
				return Type.SNOW
			if summer > 0.55 and temp > 14.0 and hour >= 12.0 and hour < 22.0 and kind > 0.55:
				return Type.THUNDERSTORM
			if summer < 0.5 and temp > 2.0 and kind > 0.72 and humid > 0.76:
				return Type.STORM
			if (humid > 0.82 and kind > 0.5) or kind > 0.9:
				return Type.HEAVY_RAIN
			return Type.DRIZZLE if kind < 0.3 else Type.RAIN
		# Calm, humid mornings: fog, mostly in the cold half of the year.
		var fogginess := Weather.smooth_noise(k / 2.0, seed + 3)
		if humid >= 0.3 and hour >= 2.0 and hour < 10.0 and fogginess > lerpf(0.55, 0.85, summer):
			return Type.FOG
		# Greyer winters, sunnier summers.
		var grey := humid + lerpf(0.08, -0.06, summer)
		if grey < 0.36:
			return Type.CLEAR
		return Type.CLOUDY if grey < 0.55 else Type.OVERCAST


## One type all the time (weather chosen in the settings). Rain stays rain and snow stays snow
## whatever the season: the temperature is pushed below or above freezing as needed.
class FixedSource:
	extends Source
	var type := Type.CLEAR

	func _init(fixed_type: int) -> void:
		type = fixed_type

	func type_at(_unix_utc: float) -> int:
		return type

	func temperature_at(unix_utc: float) -> float:
		var t := super(unix_utc)
		if type == Type.SNOW:
			return minf(t, -2.0)
		if LOOK[type].rain > 0.0:
			return maxf(t, 3.0)
		return t


## Type index for a setting/env name, or -1.
static func type_from_name(type_name: String) -> int:
	return NAMES.find(type_name.strip_edges().to_lower())


## Source for a weather setting: "random" or one of NAMES (unknown names: random).
static func source_for(mode: String) -> Source:
	var t := type_from_name(mode)
	return FixedSource.new(t) if t >= 0 else RandomSource.new()


## Deterministic 0..1 value for an integer and a seed.
static func hash01(i: int, seed: int) -> float:
	return float(hash(i * 7919 + seed * 104729 + 13) & 0xFFFFFF) / float(0xFFFFFF)


## Smooth 1D value noise, 0..1, one random knot per unit of x.
static func smooth_noise(x: float, seed: int) -> float:
	var i := floorf(x)
	var f := x - i
	return lerpf(hash01(int(i), seed), hash01(int(i) + 1, seed), f * f * (3.0 - 2.0 * f))


## Local solar hour 0..24 (from the longitude, no time zones).
static func solar_hour(unix_utc: float, lon: float) -> float:
	return fposmod(unix_utc / 3600.0 + lon / 15.0, 24.0)


## 0 in mid-winter, 1 in mid-summer (southern hemisphere shifted by half a year).
static func summer_factor(unix_utc: float, lat: float) -> float:
	var day := Season.day_of_year(unix_utc) + (182.6 if lat < 0.0 else 0.0)
	return 0.5 - 0.5 * cos(TAU * (day - 15.0) / 365.25)


## Simple lowland climate like Linz: annual mean 9.5 °C, -1 °C in January, 20 °C in July,
## ±4 °C between night and afternoon, plus a slowly drifting anomaly of up to ±5 °C.
static func climate_temperature(unix_utc: float, lat: float, lon: float, seed := 0) -> float:
	var annual := -1.0 + 21.0 * summer_factor(unix_utc, lat)
	var diurnal := -4.0 * cos(TAU * (solar_hour(unix_utc, lon) - 3.0) / 24.0)
	var anomaly := (smooth_noise(unix_utc / (2.0 * 86400.0), seed + 77) - 0.5) * 10.0
	return annual + diurnal + anomaly


static func blend(a: Dictionary, b: Dictionary, w: float) -> Dictionary:
	var out := {}
	for key: String in a:
		out[key] = lerpf(a[key], b[key], w)
	return out


## Blended look at a moment: the previous slot's weather fades into this slot's during the
## first TRANSITION seconds of the slot.
func conditions_at(unix_utc: float) -> Dictionary:
	var start := floorf(unix_utc / SLOT) * SLOT
	var prev := source.type_at(start - 0.5 * SLOT)
	var cur := source.type_at(start + 0.5 * SLOT)
	var w := smoothstep(0.0, TRANSITION, unix_utc - start)
	var c := blend(LOOK[prev], LOOK[cur], w)
	c.temperature = source.temperature_at(unix_utc)
	c.type = cur if w >= 0.5 else prev
	return c


## Advances the weather: `dt_game` of game time (wetness, snow), `dt_real` of real time (gusts,
## lightning, which must not speed up with the clock). Big jumps re-settle the ground state.
func update(unix_utc: float, dt_game: float, dt_real: float) -> void:
	if conditions.is_empty() or absf(dt_game) > 3600.0:
		settle(unix_utc)
	else:
		_accumulate(conditions, maxf(dt_game, 0.0))
		conditions = conditions_at(unix_utc)
	_gust_time += dt_real
	_update_wind(unix_utc)
	_update_lightning(dt_real)


## Recomputes wetness and snow cover as if the weather had run its course over the last
## SETTLE_HOURS (after a time jump or a changed weather setting).
func settle(unix_utc: float) -> void:
	wetness = 0.0
	snow_cover = 0.0
	ice = 0.0
	var t := unix_utc - SETTLE_HOURS * 3600.0
	while t < unix_utc:
		var step := minf(SETTLE_STEP, unix_utc - t)
		_accumulate(conditions_at(t), step)
		t += step
	conditions = conditions_at(unix_utc)
	_update_wind(unix_utc)


func _accumulate(c: Dictionary, dt: float) -> void:
	var rain: float = c.rain
	var temp: float = c.temperature
	# Snow builds up on cold ground (~1.5 h to a closed cover in steady snow); above freezing
	# it melts (a closed cover lasts ~2 days at 1.5 °C, ~9 h at 6 °C), faster in rain.
	if c.snow > 0.01 and temp < 1.5:
		snow_cover += dt * c.snow / 5400.0
	if temp > 0.5:
		snow_cover -= dt * ((temp - 0.5) / 172800.0 + rain / 14400.0)
	snow_cover = clampf(snow_cover, 0.0, 1.0)
	# Wet within minutes of rain; melting snow keeps the ground damp; otherwise it dries in
	# one to two hours, slower under grey skies, in fog and in the cold.
	if rain > 0.02:
		wetness = move_toward(wetness, 1.0, dt * rain / 300.0)
	else:
		var rate: float = (0.3 + 0.7 * (1.0 - c.gloom)) * clampf(1.0 + temp / 20.0, 0.3, 2.0) * (1.0 - 0.8 * c.fog)
		wetness = move_toward(wetness, 0.0, dt * rate / 5400.0)
	if temp > 0.5:
		wetness = maxf(wetness, minf(snow_cover * 2.0, 0.6))
	# Ponds freeze over in about a day at -5 °C (two at -3 °C) and thaw in about a day at 3 °C.
	if temp < -1.0:
		ice += dt * (-1.0 - temp) / 345600.0
	elif temp > 1.0:
		ice -= dt * (temp - 1.0) / 172800.0
	ice = clampf(ice, 0.0, 1.0)


func _update_wind(unix_utc: float) -> void:
	wind_direction = source.wind_direction_at(unix_utc)
	wind_speed = conditions.wind
	# Occasional gusts (a few seconds each) instead of a constant wobble.
	var g := smooth_noise(_gust_time / 3.0, source.seed + 57)
	gust_speed = wind_speed * (1.0 + conditions.gusts * smoothstep(0.45, 0.95, g))
	wind = Vector3(wind_direction.x, 0.0, wind_direction.y) * gust_speed


## Soft single pulse (no flicker): ~0.1 s rise, ~0.2 s decay, gone after ~1.2 s.
static func flash_envelope(age: float) -> float:
	if age < 0.0 or age > 1.2:
		return 0.0
	if age < 0.1:
		return smoothstep(0.0, 0.1, age)
	return exp(-(age - 0.1) / 0.2)


func _update_lightning(dt_real: float) -> void:
	_flash_age += dt_real
	flash = _flash_strength * flash_envelope(_flash_age)
	var rate: float = conditions.lightning
	if not lightning_enabled or rate < 0.05:
		# A storm that (re)starts waits at least the minimum gap before its first flash.
		_until_flash = maxf(_until_flash, FLASH_MIN_GAP)
		return
	_until_flash -= dt_real
	if _until_flash > 0.0:
		return
	_flash_age = 0.0
	_flash_strength = _rng.randf_range(0.4, 1.0)
	var distance := _rng.randf_range(600.0, 6000.0)
	_flash_strength *= clampf(2000.0 / distance, 0.5, 1.0)  # far strikes are dimmer
	# Exponential gaps for a random feel, never closer than FLASH_MIN_GAP.
	_until_flash = FLASH_MIN_GAP + -log(1.0 - _rng.randf() * 0.999) * 60.0 / rate
	thunder.emit(distance / 343.0, _flash_strength)


## Name of the current dominant type (for the HUD/debugging).
func type_name() -> String:
	return NAMES[int(conditions.get("type", Type.CLEAR))]
