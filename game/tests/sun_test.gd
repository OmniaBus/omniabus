# Unit tests for SunPosition. Run: godot --headless --path game --script res://tests/sun_test.gd
extends SceneTree

const LINZ := Vector2(48.3069, 14.2858)  # lat, lon
var _failures := 0


func _initialize() -> void:
	# Highest sun of the year in Linz is 90 - 48.31 + 23.44 = 65.1°, lowest midday sun 18.3°.
	_check(_max_elevation("2026-06-21") , 65.1, 0.3, "midsummer noon elevation")
	_check(_max_elevation("2026-12-21"), 18.3, 0.3, "midwinter noon elevation")
	# Equinox solar noon: 12:00 UTC - longitude/15 h + equation of time (~ +7.5 min on 20 March).
	var noon := _solar_noon_utc("2026-03-20")
	_check(noon, 12.0 - 14.2858 / 15.0 + 7.5 / 60.0, 0.1, "equinox solar noon (UTC hours)")
	var at_noon := SunPosition.compute(_unix("2026-03-20T00:00:00") + noon * 3600.0, LINZ.x, LINZ.y)
	_check(at_noon.y, 180.0, 1.0, "azimuth at solar noon is south")
	var morning := SunPosition.compute(_unix("2026-06-21T05:00:00"), LINZ.x, LINZ.y)
	_ok(morning.y > 45.0 and morning.y < 110.0, "summer morning sun in the east (az %.0f°)" % morning.y)
	_ok(SunPosition.compute(_unix("2026-12-21T23:00:00"), LINZ.x, LINZ.y).x < -40.0, "midnight sun far below horizon")
	var dir := SunPosition.direction(30.0, 180.0)
	_ok(dir.z > 0.8 and dir.y > 0.49 and absf(dir.x) < 1e-6, "south sun points to +z (Godot south)")
	_check(SunPosition.vienna_utc_offset(_unix("2026-07-01T12:00:00")), 2, 0.0, "CEST in July")
	_check(SunPosition.vienna_utc_offset(_unix("2026-12-02T12:00:00")), 1, 0.0, "CET in December")
	_check(SunPosition.vienna_utc_offset(_unix("2026-03-29T00:59:00")), 1, 0.0, "before DST switch")
	_check(SunPosition.vienna_utc_offset(_unix("2026-03-29T01:00:00")), 2, 0.0, "after DST switch")
	print("SUN TEST ", "PASSED" if _failures == 0 else "FAILED")
	quit(1 if _failures > 0 else 0)


func _unix(iso: String) -> float:
	return Time.get_unix_time_from_datetime_string(iso)


func _max_elevation(date: String) -> float:
	var best := -90.0
	var t0 := _unix(date + "T00:00:00")
	for m in range(0, 1440, 2):
		best = maxf(best, SunPosition.compute(t0 + m * 60.0, LINZ.x, LINZ.y).x)
	return best


func _solar_noon_utc(date: String) -> float:
	var best := -90.0
	var best_m := 0
	var t0 := _unix(date + "T00:00:00")
	for m in range(600, 840):
		var el := SunPosition.compute(t0 + m * 60.0, LINZ.x, LINZ.y).x
		if el > best:
			best = el
			best_m = m
	return best_m / 60.0


func _check(value: float, expected: float, tol: float, what: String) -> void:
	_ok(absf(value - expected) <= tol, "%s: %.2f (expected %.2f ± %.2f)" % [what, value, expected, tol])


func _ok(ok: bool, what: String) -> void:
	print("  [%s] %s" % [" ok " if ok else "FAIL", what])
	if not ok:
		_failures += 1
