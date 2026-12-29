class_name Weather
extends RefCounted
## Local weather: the weather type over time (from a Source: seasonal random, fixed from the
## settings, later an online source), smooth transitions between types, wind with gusts,
## lightning, and what the weather leaves on the ground (wetness, a snow pack with its depth and
## cover, a fresh layer on the cleared roads), which builds up and dries or melts over time.
## Pure logic without nodes: the sky clock owns one and turns it into sky, light, fog,
## particles and shader globals. Other systems read it through the clock (group "game_clock"):
##   var weather: Weather = get_tree().get_first_node_in_group("game_clock").weather
##   weather.wind  # current wind incl. gusts, m/s in world space (x east, z south)
##   weather.snow_changed.connect(...)  # snow cover / depth / road snow moved noticeably

## A lightning flash just started (real time). `delay` = seconds until its thunder would be
## heard (distance / speed of sound), `strength` 0..1. Hook for the sound system.
signal thunder(delay: float, strength: float)

## The snow on the ground changed noticeably (by SNOW_SIGNAL_STEP, or reached 0 / 1): `cover`
## and `road_snow` 0..1, `depth` in m (see the variables of the same names).
signal snow_changed(cover: float, depth: float, road_snow: float)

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
const SETTLE_HOURS := 72.0  ## history simulated in fine steps after a jump (wetness, recent snow)
const SETTLE_STEP := 900.0
const SNOW_SETTLE_DAYS := 14.0  ## older history in coarse steps: a snow pack can last for weeks
const SNOW_SETTLE_STEP := 3600.0
const SNOW_RATE := 0.025  ## m of fresh snow per hour at snow intensity 1 (cold, dry snow)
const SNOW_COVER_DEPTH := 0.012  ## m: cover = 1 - exp(-depth / this); ~1 cm covers half the ground
const MELT_PER_DEGREE := 0.0015  ## m/h per °C above freezing (degree-hour melt, ~3.5 cm/°C/day)
const MELT_RAIN := 0.004  ## m/h in heavy rain on snow
const MELT_SUN := 0.006  ## m/h with the sun in the zenith under a clear sky
const SNOW_COMPACT := 0.004  ## share of the depth lost per hour by settling
const ROAD_CLEAR_TIME := 600.0  ## s: traffic, ploughs and salt clear a fresh layer on the roads
const ROAD_SNOW_FILL := 1200.0  ## s for heavy snowfall to whiten a road nobody clears
const SNOW_SIGNAL_STEP := 0.01
const FLASH_MIN_GAP := 6.0  ## s (real time) between lightning flashes at the most

## Look of the current moment: LOOK keys blended between slots, plus "temperature" (°C) and
## "type" (the dominant Type).
var conditions := {}
var wetness := 0.0  ## 0 dry .. 1 soaked (puddles from ~0.5)
var snow_depth := 0.0  ## m of snow lying on open ground
var snow_cover := 0.0  ## 0 bare .. 1 closed snow cover on open ground (from snow_depth)
## 0 cleared .. 1 white: fresh snow on the (ploughed, salted, driven) roads. Only builds up in
## heavy snowfall below freezing (saturates at ROAD_CLEAR_TIME / ROAD_SNOW_FILL = 0.5; 1 only via
## OMNIABUS_ROAD_SNOW) and is gone again within ~half an hour after it stops.
var road_snow := 0.0
## 0 dry .. 1 wet roads: rain, plus salt slush and melt water whenever there is snow around.
var road_wetness := 0.0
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
var _signalled := Vector3(-1.0, -1.0, -1.0)  # cover, depth, road snow at the last snow_changed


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
		_accumulate(conditions, maxf(dt_game, 0.0), unix_utc - dt_game)
		conditions = conditions_at(unix_utc)
	_gust_time += dt_real
	_update_wind(unix_utc)
	_update_lightning(dt_real)
	_signal_snow()


## Recomputes the ground state as if the weather had run its course (after a time jump or a
## changed weather setting): the snow pack over SNOW_SETTLE_DAYS in hourly steps, then the last
## SETTLE_HOURS in fine steps (wetness, recent snow, the roads).
func settle(unix_utc: float) -> void:
	wetness = 0.0
	ice = 0.0
	snow_depth = 0.0
	road_snow = 0.0
	var t := unix_utc - SNOW_SETTLE_DAYS * 86400.0
	var fine_from := unix_utc - SETTLE_HOURS * 3600.0
	while t < unix_utc:
		var step := minf(SETTLE_STEP if t >= fine_from else SNOW_SETTLE_STEP, unix_utc - t)
		_accumulate(conditions_at(t), step, t)
		t += step
	conditions = conditions_at(unix_utc)
	_update_wind(unix_utc)
	_signal_snow()


func _signal_snow() -> void:
	var now := Vector3(snow_cover, snow_depth, road_snow)
	var moved := absf(now.x - _signalled.x) > SNOW_SIGNAL_STEP or absf(now.z - _signalled.z) > SNOW_SIGNAL_STEP \
			or absf(now.y - _signalled.y) > 0.002
	for k in [0, 2]:  # reaching bare / closed / cleared exactly is always reported
		if now[k] != _signalled[k] and (now[k] <= 0.0 or now[k] >= 1.0):
			moved = true
	if moved:
		_signalled = now
		snow_changed.emit(snow_cover, snow_depth, road_snow)


## `unix_utc`: start of the step (for the sun), NAN = no sun melt.
func _accumulate(c: Dictionary, dt: float, unix_utc := NAN) -> void:
	var rain: float = c.rain
	var snow: float = c.snow
	var temp: float = c.temperature
	var hours := dt / 3600.0
	# Snow piles up on cold ground: ~2 cm/h in steady snowfall (a closed cover after about an
	# hour), less near freezing where wet flakes melt into the ground.
	if snow > 0.01 and temp < 1.5:
		snow_depth += hours * SNOW_RATE * snow * clampf((1.5 - temp) / 2.5, 0.3, 1.0)
	# Melting: degree-hours above freezing, rain on snow, and the sun (a little even below 0 °C);
	# a pack of 10 cm lasts ~1 day at 3 °C, a few hours in mild rain, weeks in frost.
	var melt := MELT_PER_DEGREE * maxf(temp, 0.0) + MELT_RAIN * rain
	if snow_depth > 0.0 and not is_nan(unix_utc):
		var sun := SunPosition.compute(unix_utc, source.lat, source.lon).x
		melt += MELT_SUN * maxf(sin(deg_to_rad(sun)), 0.0) * (1.0 - c.gloom) * smoothstep(-8.0, 0.0, temp)
	var thaw_depth := snow_depth if temp > 0.5 and melt > 0.0 else 0.0  # snow that is melting, m
	snow_depth = maxf(snow_depth - hours * (melt + SNOW_COMPACT * snow_depth), 0.0)
	if snow_depth < 0.0005 and snow <= 0.01 and melt > 0.0:
		snow_depth = 0.0  # the last specks melt away (never while it snows: frames add ~1e-7 m)
	snow_cover = 1.0 - exp(-snow_depth / SNOW_COVER_DEPTH)
	if snow_cover > 0.999:
		snow_cover = 1.0
	# Roads are ploughed, salted and driven on: only heavy snowfall in frost lays a white layer,
	# which relaxes back to cleared with ROAD_CLEAR_TIME (exact exponential: big steps stay stable).
	var fill := smoothstep(0.3, 0.9, snow) * (1.0 - smoothstep(-2.0, 1.0, temp))
	var target := fill * ROAD_CLEAR_TIME / ROAD_SNOW_FILL
	road_snow = clampf(target + (road_snow - target) * exp(-dt / ROAD_CLEAR_TIME), 0.0, 1.0)
	if road_snow < 0.002 and target <= 0.0:
		road_snow = 0.0  # cleared (only while clearing: a frame's build-up is smaller than this)
	# Wet within minutes of rain; melting snow keeps the ground damp; otherwise it dries in
	# one to two hours, slower under grey skies, in fog and in the cold.
	if rain > 0.02:
		wetness = move_toward(wetness, 1.0, dt * rain / 300.0)
	else:
		var rate: float = (0.3 + 0.7 * (1.0 - c.gloom)) * clampf(1.0 + temp / 20.0, 0.3, 2.0) * (1.0 - 0.8 * c.fog)
		wetness = move_toward(wetness, 0.0, dt * rate / 5400.0)
	# Melt water keeps the ground wet for as long as a real snow pack thaws, however slowly (then
	# it dries); a few melting specks hardly wet it.
	wetness = maxf(wetness, 0.6 * smoothstep(0.0, 0.005, thaw_depth))
	# Salt keeps the roads wet with slush and melt water while there is snow around (down to
	# about -8 °C, where salt stops working and the roads dry out white-grey).
	var slush := maxf(snow_cover, smoothstep(0.05, 0.4, snow)) * smoothstep(-10.0, -6.0, temp)
	road_wetness = maxf(maxf(wetness, slush * 0.85), road_snow)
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
	if rate < 0.05:
		# A storm that (re)starts waits at least the minimum gap before its first flash.
		_until_flash = maxf(_until_flash, FLASH_MIN_GAP)
		return
	_until_flash -= dt_real
	if _until_flash > 0.0:
		return
	_flash_age = 0.0
	var strength := _rng.randf_range(0.4, 1.0)
	var distance := _rng.randf_range(600.0, 6000.0)
	strength *= clampf(2000.0 / distance, 0.5, 1.0)  # far strikes are dimmer
	# Switched off (photosensitivity): strikes still happen and thunder rolls, nothing flashes.
	_flash_strength = strength if lightning_enabled else 0.0
	# Exponential gaps for a random feel, never closer than FLASH_MIN_GAP.
	_until_flash = FLASH_MIN_GAP + -log(1.0 - _rng.randf() * 0.999) * 60.0 / rate
	thunder.emit(distance / 343.0, strength)


## Name of the current dominant type (for the HUD/debugging).
func type_name() -> String:
	return NAMES[int(conditions.get("type", Type.CLEAR))]
