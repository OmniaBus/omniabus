extends "res://tests/framework/test_case.gd"
## Weather (world/weather.gd): types and sources, seasonal random schedule, transitions, wind,
## lightning, wetness and snow cover.

const T := Weather.Type


## Plays back a list of types, one per slot, from slot index `first` on (clear before and after),
## at a fixed temperature.
class ScriptedSource:
	extends Weather.Source
	var first := 0.0
	var types: Array[int] = []
	var temperature := 10.0

	func type_at(unix_utc: float) -> int:
		var i := int(floorf(unix_utc / Weather.SLOT) - first)
		return types[i] if i >= 0 and i < types.size() else Weather.Type.CLEAR

	func temperature_at(_unix_utc: float) -> float:
		return temperature


func _unix(iso: String) -> float:
	return Time.get_unix_time_from_datetime_string(iso)


## Slot types of a whole month over several years, with the temperature at each slot centre.
func _month_samples(month: int) -> Array:
	var src := Weather.RandomSource.new()
	var out := []
	for year in [2025, 2026, 2027, 2028]:
		var start := Time.get_unix_time_from_datetime_dict({"year": year, "month": month, "day": 1})
		for k in 8 * 28:
			var mid: float = start + (k + 0.5) * Weather.SLOT
			out.append({"type": src.type_at(mid), "temp": src.temperature_at(mid)})
	return out


func _share(samples: Array, types: Array) -> float:
	var n := 0
	for s: Dictionary in samples:
		if types.has(s.type):
			n += 1
	return float(n) / samples.size()


func test_names_labels_and_looks_cover_every_type() -> void:
	assert_eq(Weather.NAMES.size(), T.size())
	assert_eq(Weather.LABELS.size(), T.size())
	assert_eq(Weather.LOOK.size(), T.size())
	for look: Dictionary in Weather.LOOK:
		assert_eq(look.keys(), Weather.LOOK[0].keys(), "same keys in every look")
		for key: String in ["cover", "gloom", "fog", "rain", "snow"]:
			assert_between(look[key], 0.0, 1.0, key)


func test_source_from_setting() -> void:
	assert_eq(Weather.type_from_name("heavy_rain"), T.HEAVY_RAIN)
	assert_eq(Weather.type_from_name(" Storm "), T.STORM, "trimmed, case-insensitive")
	assert_eq(Weather.type_from_name("hail"), -1)
	assert_true(Weather.source_for("random") is Weather.RandomSource)
	assert_true(Weather.source_for("nonsense") is Weather.RandomSource, "unknown -> random")
	var fixed := Weather.source_for("fog") as Weather.FixedSource
	assert_eq(fixed.type, T.FOG)
	assert_eq(fixed.type_at(_unix("2026-01-01T00:00:00")), T.FOG)
	assert_eq(fixed.type_at(_unix("2026-07-01T15:00:00")), T.FOG)


func test_fixed_snow_and_rain_ignore_the_season() -> void:
	var july := _unix("2026-07-15T15:00:00")
	var january := _unix("2026-01-15T05:00:00")
	assert_true(Weather.FixedSource.new(T.SNOW).temperature_at(july) < 0.0, "fixed snow is below freezing in July")
	assert_true(Weather.FixedSource.new(T.RAIN).temperature_at(january) > 1.5, "fixed rain stays rain in January")
	assert_true(Weather.FixedSource.new(T.STORM).temperature_at(january) > 1.5, "storm rain too")


func test_climate_temperature_follows_season_and_day() -> void:
	var jan := 0.0
	var jul := 0.0
	for day in range(1, 29):
		jan += Weather.climate_temperature(_unix("2026-01-%02dT12:00:00" % day), 48.3, 14.3)
		jul += Weather.climate_temperature(_unix("2026-07-%02dT12:00:00" % day), 48.3, 14.3)
	assert_between(jan / 28.0, -6.0, 6.0, "January middays around freezing")
	assert_between(jul / 28.0, 17.0, 30.0, "July middays warm")
	var night := Weather.climate_temperature(_unix("2026-04-10T02:00:00"), 48.3, 14.3)
	var afternoon := Weather.climate_temperature(_unix("2026-04-10T14:00:00"), 48.3, 14.3)
	assert_true(afternoon > night + 5.0, "afternoon warmer than night")
	var south := Weather.climate_temperature(_unix("2026-01-15T12:00:00"), -33.9, 151.2)
	assert_true(south > 15.0, "January is summer in the south (%.1f)" % south)


func test_random_weather_is_deterministic() -> void:
	var a := Weather.RandomSource.new()
	var b := Weather.RandomSource.new()
	var t := _unix("2026-03-01T00:00:00")
	var differs := false
	for k in 200:
		assert_eq(a.type_at(t + k * Weather.SLOT), b.type_at(t + k * Weather.SLOT))
	var c := Weather.RandomSource.new()
	c.seed = 5
	for k in 200:
		differs = differs or a.type_at(t + k * Weather.SLOT) != c.type_at(t + k * Weather.SLOT)
	assert_true(differs, "another seed gives other weather")


func test_snow_only_when_cold() -> void:
	for month in [1, 3, 7, 11]:
		for s: Dictionary in _month_samples(month):
			if s.type == T.SNOW:
				assert_true(s.temp < 1.0, "snow at %.1f deg in month %d" % [s.temp, month])
			if Weather.LOOK[s.type].rain > 0.0:
				assert_true(s.temp >= 1.0, "rain below freezing in month %d" % month)
	assert_eq(_share(_month_samples(7), [T.SNOW]), 0.0, "never snow in July")
	assert_true(_share(_month_samples(1), [T.SNOW]) > 0.03, "January has snow")


func test_seasons_are_plausible() -> void:
	var jan := _month_samples(1)
	var jul := _month_samples(7)
	var precip := [T.DRIZZLE, T.RAIN, T.HEAVY_RAIN, T.SNOW, T.STORM, T.THUNDERSTORM]
	for samples: Array in [jan, jul]:
		assert_between(_share(samples, [T.CLEAR]), 0.05, 0.5, "some clear weather")
		assert_between(_share(samples, [T.CLOUDY, T.OVERCAST]), 0.25, 0.75, "cloudy/overcast most common")
		assert_between(_share(samples, precip), 0.05, 0.35, "precipitation now and then")
	assert_true(_share(jul, [T.CLEAR]) > _share(jan, [T.CLEAR]), "summer is sunnier")
	assert_true(_share(jan, [T.FOG]) > _share(jul, [T.FOG]), "winter is foggier")
	assert_eq(_share(jan, [T.THUNDERSTORM]), 0.0, "no thunderstorms in January")
	assert_true(_share(jul, [T.THUNDERSTORM]) > 0.0, "summer thunderstorms")
	assert_eq(_share(jul, [T.STORM]), 0.0, "storms are a cold-season thing")


func test_fog_only_in_the_morning() -> void:
	var src := Weather.RandomSource.new()
	var t := _unix("2026-10-01T00:00:00")
	var fog := 0
	for k in 8 * 120:
		var mid: float = t + (k + 0.5) * Weather.SLOT
		if src.type_at(mid) == T.FOG:
			fog += 1
			assert_between(Weather.solar_hour(mid, src.lon), 2.0, 10.0, "fog hour")
	assert_true(fog > 0, "some fog in autumn")


func test_weather_changes_gradually() -> void:
	# The schedule walks along clear - cloudy - overcast - precipitation: big jumps are rare.
	var src := Weather.RandomSource.new()
	var t := _unix("2026-04-01T00:00:00")
	var rank := func(type: int) -> int:
		return mini(type, 3) if type != T.FOG else 2  # fog sits beside overcast
	var big := 0
	var changes := 0
	var prev: int = rank.call(src.type_at(t))
	for k in range(1, 8 * 365):
		var r: int = rank.call(src.type_at(t + k * Weather.SLOT))
		if r != prev:
			changes += 1
		if absi(r - prev) >= 3:
			big += 1
		prev = r
	assert_true(changes < 8 * 365 / 2, "weather persists over several slots (%d changes)" % changes)
	assert_true(big < changes / 5, "clear -> rain directly is rare (%d of %d)" % [big, changes])


func test_transition_blends_smoothly() -> void:
	var src := ScriptedSource.new()
	src.first = 1000.0
	src.types = [T.CLEAR, T.OVERCAST]
	var w := Weather.new(src)
	var boundary := 1001.0 * Weather.SLOT
	var before := w.conditions_at(boundary - 60.0)
	assert_near(before.cover, Weather.LOOK[T.CLEAR].cover, 1e-6, "clear before the slot")
	assert_eq(int(before.type), T.CLEAR)
	var at := w.conditions_at(boundary)
	assert_near(at.cover, Weather.LOOK[T.CLEAR].cover, 1e-6, "no jump at the boundary")
	var mid := w.conditions_at(boundary + Weather.TRANSITION * 0.5)
	assert_between(mid.cover, Weather.LOOK[T.CLEAR].cover + 0.1, Weather.LOOK[T.OVERCAST].cover - 0.1, "halfway")
	var after := w.conditions_at(boundary + Weather.TRANSITION)
	assert_near(after.cover, Weather.LOOK[T.OVERCAST].cover, 1e-6, "overcast after the transition")
	assert_eq(int(after.type), T.OVERCAST)
	var last := 0.0
	for i in 31:
		var c := w.conditions_at(boundary + Weather.TRANSITION * i / 30.0)
		assert_true(c.cover >= last - 1e-6, "cover rises monotonically")
		assert_true(c.cover - last < 0.1 or i == 0, "small steps")
		last = c.cover
	assert_near(at.temperature, 10.0, 1e-6, "temperature from the source")


func test_rain_wets_and_the_ground_dries() -> void:
	var src := ScriptedSource.new()
	var start := _unix("2026-06-10T09:00:00")
	src.first = floorf(start / Weather.SLOT) + 1.0
	src.types = [T.RAIN]
	var w := Weather.new(src)
	var t := src.first * Weather.SLOT - 3600.0
	w.update(t, 0.0, 0.0)
	assert_near(w.wetness, 0.0, 1e-6, "dry before the rain")
	for i in 90:  # 90 min in 1 min steps: rain starts after 60 min
		t += 60.0
		w.update(t, 60.0, 0.0)
	assert_true(w.wetness > 0.9, "wet after half an hour of rain (%.2f)" % w.wetness)
	t = (src.first + 1.0) * Weather.SLOT  # rain over: clear again
	w.settle(t)
	var soaked := w.wetness
	for i in 30:
		t += 600.0
		w.update(t, 600.0, 0.0)
	assert_true(w.wetness < soaked, "drying")
	assert_near(w.wetness, 0.0, 1e-6, "dry after five hours of sun")
	assert_near(w.snow_cover, 0.0, 1e-6, "no snow from rain")


func test_snow_builds_up_and_melts() -> void:
	var src := ScriptedSource.new()
	src.temperature = -3.0
	src.first = 2000.0
	src.types = [T.SNOW, T.SNOW]
	var w := Weather.new(src)
	var t := 2000.0 * Weather.SLOT + Weather.TRANSITION
	w.settle(t)
	var early := w.snow_cover
	assert_between(early, 0.05, 0.5, "starts settling (%.2f)" % early)
	w.settle(t + 2.0 * 3600.0)
	assert_true(w.snow_cover > 0.95, "closed cover after a few hours (%.2f)" % w.snow_cover)
	src.temperature = 6.0
	var t2 := 2002.0 * Weather.SLOT + 3600.0  # clear and mild afterwards
	w.update(t + 2.0 * 3600.0, 0.0, 0.0)
	var t1 := t + 2.0 * 3600.0
	while t1 < t2 and w.snow_cover >= 0.5:  # until half of it has melted
		t1 += 300.0
		w.update(t1, 300.0, 0.0)
	assert_true(w.snow_cover < 0.95, "melting (%.2f)" % w.snow_cover)
	assert_true(w.wetness > 0.3, "melt water keeps the ground wet (%.2f, cover %.3f)" % [w.wetness, w.snow_cover])
	for i in 48:
		t1 += 900.0
		w.update(t1, 900.0, 0.0)
	assert_near(w.snow_cover, 0.0, 1e-6, "gone within another mild half day")


func test_ponds_freeze_in_a_cold_spell_and_thaw() -> void:
	var src := ScriptedSource.new()
	src.temperature = -5.0
	var w := Weather.new(src)
	var t := 3000.0 * Weather.SLOT
	w.settle(t)  # 72 h of -5 °C
	assert_near(w.ice, 1.0, 1e-6, "frozen over after three days at -5 °C")
	src.temperature = 0.0
	w.settle(t)
	assert_near(w.ice, 0.0, 1e-6, "no ice without frost")
	src.temperature = -3.0
	var w2 := Weather.new(src)
	w2.update(t, 0.0, 0.0)
	w2.ice = 0.0
	for i in 24:  # 12 h at -3 °C
		w2.update(t + (i + 1) * 1800.0, 1800.0, 0.0)
	assert_between(w2.ice, 0.15, 0.35, "freezing slowly at -3 °C (%.2f)" % w2.ice)
	src.temperature = 5.0
	w2.ice = 1.0
	for i in 48:  # 24 h at 5 °C
		w2.update(t + 86400.0 + (i + 1) * 1800.0, 1800.0, 0.0)
	assert_near(w2.ice, 0.0, 1e-6, "thawed within a day at 5 °C")


## A weather with `types` from slot 3000 on at `temperature`, settled `hours` after their start.
func _scripted(types: Array[int], temperature: float, hours: float) -> Weather:
	var src := ScriptedSource.new()
	src.first = 3000.0
	src.types = types
	src.temperature = temperature
	var w := Weather.new(src)
	w.settle(3000.0 * Weather.SLOT + hours * 3600.0)
	return w


## Steps `w` forward by `seconds` in `step` increments from `t`; returns the new time.
func _run(w: Weather, t: float, seconds: float, step := 60.0) -> float:
	var end := t + seconds
	while t < end:
		t += step
		w.update(t, step, 0.0)
	return t


func test_snow_depth_and_cover() -> void:
	var w := _scripted([T.SNOW, T.SNOW], -4.0, 4.0)
	assert_between(w.snow_depth, 0.05, 0.12, "~2 cm/h of snow (%.3f m)" % w.snow_depth)
	assert_true(w.snow_cover > 0.95, "closed cover")
	assert_near(w.snow_cover, 1.0 - exp(-w.snow_depth / Weather.SNOW_COVER_DEPTH), 1e-3, "cover from depth")
	var wet := _scripted([T.SNOW, T.SNOW], 1.0, 4.0)
	assert_true(wet.snow_depth < 0.6 * w.snow_depth, "wet snow near freezing piles up less")


func test_snow_pack_lasts_in_frost_and_melts_in_thaw() -> void:
	var w := _scripted([T.SNOW, T.SNOW], -5.0, 6.0)
	var depth := w.snow_depth
	var t := _run(w, 3002.0 * Weather.SLOT, 2.0 * 86400.0, 900.0)  # two clear, frosty days
	assert_true(w.snow_depth > 0.6 * depth, "frost keeps the pack (%.3f of %.3f m)" % [w.snow_depth, depth])
	assert_true(w.snow_depth < depth, "settling and a little sun")
	assert_true(w.snow_cover > 0.9, "still white")
	(w.source as ScriptedSource).temperature = 5.0
	_run(w, t, 86400.0, 900.0)
	assert_near(w.snow_cover, 0.0, 1e-6, "a mild day melts it")


func test_sun_melts_a_little_even_in_frost() -> void:
	var src := Weather.FixedSource.new(T.CLEAR)
	var w := Weather.new(src)
	var noon := _unix("2026-02-10T11:00:00")
	var night := _unix("2026-02-10T23:00:00")
	var c := w.conditions_at(noon)
	c.temperature = -2.0
	w.snow_depth = 0.1
	w._accumulate(c, 3600.0, noon)
	var by_day := 0.1 - w.snow_depth
	w.snow_depth = 0.1
	w._accumulate(c, 3600.0, night)
	var by_night := 0.1 - w.snow_depth
	assert_true(by_day > by_night * 2.0, "sun melts (%.4f vs %.4f m/h)" % [by_day, by_night])


func test_roads_are_cleared() -> void:
	var w := _scripted([T.SNOW, T.SNOW], -4.0, 3.0)
	assert_between(w.road_snow, 0.3, 0.8, "heavy snowfall whitens the roads for a while (%.2f)" % w.road_snow)
	assert_true(w.road_wetness >= w.road_snow, "slushy")
	var t := _run(w, 3002.0 * Weather.SLOT + Weather.TRANSITION, 1800.0)
	assert_true(w.road_snow < 0.05, "cleared within half an hour after the snow (%.3f)" % w.road_snow)
	assert_true(w.snow_cover > 0.9, "the ground stays white")
	assert_true(w.road_wetness > 0.7, "salt slush keeps the roads wet (%.2f)" % w.road_wetness)
	(w.source as ScriptedSource).temperature = -14.0
	_run(w, t, 600.0)
	assert_true(w.road_wetness < 0.1, "salt stops working in hard frost: dry roads")
	var thaw := _scripted([T.SNOW], 1.2, 2.0)
	assert_near(thaw.road_snow, 0.0, 0.02, "no layer on salted roads just above freezing")


func test_snow_builds_up_frame_by_frame() -> void:
	# Live play steps by one frame (1/60 s at 1x, 10 s at 600x): tiny increments must add up.
	for dt: float in [1.0 / 60.0, 10.0]:
		var w := Weather.new(ScriptedSource.new())
		var c := {"rain": 0.0, "snow": 0.8, "temperature": -4.0, "gloom": 0.7, "fog": 0.0}
		var t := 0.0
		while t < 3600.0:
			w._accumulate(c, dt)
			t += dt
		assert_between(w.snow_depth, 0.015, 0.025, "~2 cm after an hour at dt %.3f s (%.4f m)" % [dt, w.snow_depth])
		assert_between(w.road_snow, 0.3, 0.5, "road layer at dt %.3f s (%.3f)" % [dt, w.road_snow])


func test_melting_specks_do_not_soak_the_ground() -> void:
	var w := Weather.new(ScriptedSource.new())
	w.snow_depth = 0.001
	w._accumulate({"rain": 0.0, "snow": 0.0, "temperature": 3.0, "gloom": 0.7, "fog": 0.0}, 60.0)
	assert_true(w.wetness < 0.2, "a few specks melting leave the ground almost dry (%.2f)" % w.wetness)


func test_slow_thaw_keeps_the_ground_wet() -> void:
	for temp: float in [1.0, 3.0]:
		var w := Weather.new(ScriptedSource.new())
		w.snow_depth = 0.04
		var c := {"rain": 0.0, "snow": 0.0, "temperature": temp, "gloom": 0.3, "fog": 0.0}
		for i in 8 * 6:  # 8 h in 10 min steps
			w._accumulate(c, 600.0)
		assert_true(w.snow_depth > 0.0 and w.snow_depth < 0.04, "thawing at %.0f deg" % temp)
		assert_true(w.wetness > 0.5, "melt water keeps it wet at %.0f deg (%.2f)" % [temp, w.wetness])


func test_light_snow_leaves_the_roads_black() -> void:
	var src := ScriptedSource.new()
	src.temperature = -4.0
	var w := Weather.new(src)
	var c := {"rain": 0.0, "snow": 0.25, "temperature": -4.0, "gloom": 0.7, "fog": 0.0}
	for i in 24:
		w._accumulate(c, 300.0)
	assert_eq(w.road_snow, 0.0, "light snow melts on the salted roads")
	assert_true(w.snow_depth > 0.0, "but settles on the ground")


func test_winter_start_after_recent_snow_is_white() -> void:
	# Snow a few days ago (two slots), clear frost since: starting the game today shows it.
	var w := _scripted([T.SNOW, T.SNOW, T.CLEAR], -6.0, 5.0 * 24.0)
	assert_true(w.snow_cover > 0.9, "covered at the start (%.2f)" % w.snow_cover)
	assert_eq(w.road_snow, 0.0, "roads long cleared")
	var old := _scripted([T.SNOW, T.SNOW, T.CLEAR], -6.0, 20.0 * 24.0)
	assert_eq(old.snow_cover, 0.0, "snow older than the settled history is not invented")


func test_snow_changed_signal() -> void:
	var src := ScriptedSource.new()
	src.first = 3000.0
	src.types = [T.SNOW, T.SNOW]
	src.temperature = -4.0
	var w := Weather.new(src)
	var seen: Array = []
	w.snow_changed.connect(func(cover: float, depth: float, road: float) -> void: seen.append([cover, depth, road]))
	var t := 3000.0 * Weather.SLOT
	w.update(t, 0.0, 0.0)
	var first := seen.size()
	_run(w, t, 3600.0)
	assert_true(seen.size() > first + 3, "reports while snow builds up (%d)" % seen.size())
	var last: Array = seen[-1]
	assert_near(last[0], w.snow_cover, Weather.SNOW_SIGNAL_STEP + 1e-6, "latest cover")
	var n := seen.size()
	w.update(t + 3660.0, 0.0, 0.0)
	assert_eq(seen.size(), n, "no change, no signal")


func test_settle_after_a_jump() -> void:
	var w := Weather.new(Weather.FixedSource.new(T.SNOW))
	w.update(_unix("2026-07-15T12:00:00"), 0.0, 0.0)
	assert_true(w.snow_cover > 0.99, "fixed snow: covered right away")
	var rain := Weather.new(Weather.FixedSource.new(T.HEAVY_RAIN))
	rain.update(_unix("2026-07-15T12:00:00"), 0.0, 0.0)
	assert_true(rain.wetness > 0.99, "fixed heavy rain: soaked right away")
	rain.source = Weather.FixedSource.new(T.CLEAR)
	rain.update(_unix("2026-07-15T12:00:00") + 7200.0, 7200.0, 0.0)  # > 1 h: settles
	assert_near(rain.wetness, 0.0, 1e-6, "jump into a dry history")


func test_wind_follows_the_weather() -> void:
	var speeds := {}
	for type: int in [T.FOG, T.CLEAR, T.RAIN, T.STORM]:
		var w := Weather.new(Weather.FixedSource.new(type))
		var t := _unix("2026-10-10T12:00:00")
		w.update(t, 0.0, 0.0)
		var top := 0.0
		for i in 600:  # 60 s of real time
			w.update(t, 0.0, 0.1)
			assert_between(w.gust_speed, w.wind_speed - 1e-4, w.wind_speed * (1.0 + Weather.LOOK[type].gusts) + 1e-4, "gust range")
			assert_near(w.wind.length(), w.gust_speed, 1e-3, "wind vector = gust speed")
			assert_near(w.wind.y, 0.0, 1e-6, "horizontal")
			top = maxf(top, w.gust_speed)
		assert_near(w.wind_direction.length(), 1.0, 1e-4, "unit direction")
		assert_true(top > w.wind_speed * 1.05, "gusts happen")
		speeds[type] = w.wind_speed
	assert_true(speeds[T.FOG] < speeds[T.CLEAR], "fog is calm")
	assert_true(speeds[T.CLEAR] < speeds[T.RAIN], "rain is windier")
	assert_true(speeds[T.RAIN] * 2.0 < speeds[T.STORM], "storm is much windier")
	assert_true(speeds[T.STORM] > 13.0, "storm wind > 13 m/s")


func test_wind_direction_turns_slowly() -> void:
	var src := Weather.RandomSource.new()
	var t := _unix("2026-05-01T00:00:00")
	var west := 0
	for h in 24 * 60:
		var a := src.wind_direction_at(t + h * 3600.0)
		var b := src.wind_direction_at(t + (h + 1) * 3600.0)
		assert_true(a.angle_to(b) < deg_to_rad(10.0), "less than 10 deg per hour")
		if a.x > 0.0:
			west += 1
	assert_true(west > 24 * 60 * 0.7, "mostly westerly (blowing east)")


func test_lightning_in_thunderstorms_only() -> void:
	var t := _unix("2026-07-20T17:00:00")
	var storm := Weather.new(Weather.FixedSource.new(T.THUNDERSTORM))
	var thunders := []
	storm.thunder.connect(func(delay: float, strength: float): thunders.append([delay, strength]))
	storm.update(t, 0.0, 0.0)
	var last_start := -INF
	var gaps := []
	var prev_flash := 0.0
	var max_step := 0.0
	var count := thunders.size()
	for i in 60 * 120:  # 2 min at 60 fps
		storm.update(t, 0.0, 1.0 / 60.0)
		assert_between(storm.flash, 0.0, 1.0, "flash level")
		max_step = maxf(max_step, absf(storm.flash - prev_flash))
		prev_flash = storm.flash
		if thunders.size() > count:
			count = thunders.size()
			var now := i / 60.0
			if last_start > -INF:
				gaps.append(now - last_start)
			last_start = now
	assert_true(thunders.size() >= 3, "several flashes in two minutes (%d)" % thunders.size())
	for g: float in gaps:
		assert_true(g >= Weather.FLASH_MIN_GAP - 0.02, "no strobe: gap %.2f s" % g)
	assert_true(max_step < 0.35, "soft ramp (max step %.2f per frame)" % max_step)
	for th: Array in thunders:
		assert_between(th[0], 1.0, 20.0, "thunder delay from the distance")
		assert_between(th[1], 0.0, 1.0, "strength")

	var calm := Weather.new(Weather.FixedSource.new(T.HEAVY_RAIN))
	calm.update(t, 0.0, 0.0)
	var off := Weather.new(Weather.FixedSource.new(T.THUNDERSTORM))
	off.lightning_enabled = false
	var off_thunders := [0]
	off.thunder.connect(func(_d: float, _s: float): off_thunders[0] += 1)
	off.update(t, 0.0, 0.0)
	for i in 60 * 60:
		calm.update(t, 0.0, 1.0 / 60.0)
		off.update(t, 0.0, 1.0 / 60.0)
		assert_eq(calm.flash, 0.0, "no lightning in plain rain")
		assert_eq(off.flash, 0.0, "lightning switched off")
	assert_true(off_thunders[0] > 0, "flashes off: thunder still rolls")


func test_flash_envelope_is_a_single_soft_pulse() -> void:
	assert_eq(Weather.flash_envelope(-0.1), 0.0)
	assert_near(Weather.flash_envelope(0.0), 0.0, 1e-6, "starts dark")
	assert_near(Weather.flash_envelope(0.1), 1.0, 1e-6, "peak")
	assert_true(Weather.flash_envelope(0.5) < 0.2, "fades quickly")
	assert_eq(Weather.flash_envelope(1.3), 0.0, "over")
	var prev := 1.0
	for i in range(11, 120):
		var v := Weather.flash_envelope(i / 100.0)
		assert_true(v <= prev + 1e-6, "no second flicker after the peak")
		prev = v


func test_storm_restart_waits_before_the_first_flash() -> void:
	var t := _unix("2026-07-20T17:00:00")
	var w := Weather.new(Weather.FixedSource.new(T.THUNDERSTORM))
	var flashes := [0]
	w.thunder.connect(func(_d: float, _s: float): flashes[0] += 1)
	w.update(t, 0.0, 0.0)
	for i in 60 * 60:  # a minute of storm: the countdown is used up
		w.update(t, 0.0, 1.0 / 60.0)
	w.source = Weather.FixedSource.new(T.CLEAR)
	w.update(t, 0.0, 1.0 / 60.0)
	w.source = Weather.FixedSource.new(T.THUNDERSTORM)
	var before: int = flashes[0]
	for i in int(Weather.FLASH_MIN_GAP * 60.0) - 2:
		w.update(t, 0.0, 1.0 / 60.0)
	assert_eq(flashes[0], before, "no flash right after the storm comes back")
