extends "res://tests/framework/test_case.gd"
## SunPosition: NOAA solar position, Godot direction mapping (ADR 0007), Austrian DST rule.

const LAT := 48.3069  # Linz
const LON := 14.2858


func _unix(iso: String) -> float:
	return Time.get_unix_time_from_datetime_string(iso)


func _max_elevation(date: String) -> float:
	var best := -90.0
	var t0 := _unix(date + "T00:00:00")
	for m in range(0, 1440, 2):
		best = maxf(best, SunPosition.compute(t0 + m * 60.0, LAT, LON).x)
	return best


func test_noon_elevation_at_solstices() -> void:
	# 90° - latitude ± obliquity (23.44°).
	assert_near(_max_elevation("2026-06-21"), 90.0 - LAT + 23.44, 0.3, "midsummer")
	assert_near(_max_elevation("2026-12-21"), 90.0 - LAT - 23.44, 0.3, "midwinter")


func test_azimuth_south_at_solar_noon_and_east_in_the_morning() -> void:
	# Equinox solar noon: 12:00 UTC - lon/15 h + equation of time (~ +7.5 min on 20 March).
	var noon := _unix("2026-03-20T12:00:00") + (-LON / 15.0 + 7.5 / 60.0) * 3600.0
	assert_near(SunPosition.compute(noon, LAT, LON).y, 180.0, 1.0, "azimuth at solar noon")
	assert_between(SunPosition.compute(_unix("2026-06-21T05:00:00"), LAT, LON).y, 45.0, 110.0, "summer morning")
	assert_between(SunPosition.compute(_unix("2026-06-21T17:00:00"), LAT, LON).y, 250.0, 315.0, "summer evening")


func test_sun_below_horizon_at_midnight() -> void:
	assert_true(SunPosition.compute(_unix("2026-12-21T23:00:00"), LAT, LON).x < -40.0)
	assert_true(SunPosition.compute(_unix("2026-06-21T23:00:00"), LAT, LON).x < -10.0)


func test_southern_hemisphere_sun_is_north_at_noon() -> void:
	# Sydney, December: high sun in the north.
	var pos := SunPosition.compute(_unix("2026-12-21T02:00:00"), -33.87, 151.21)
	assert_true(pos.x > 70.0, "elevation %.1f" % pos.x)
	assert_true(pos.y < 30.0 or pos.y > 330.0 or pos.x > 85.0, "azimuth %.1f" % pos.y)


func test_compute_returns_azimuth_in_range() -> void:
	var t0 := _unix("2026-01-01T00:00:00")
	for h in range(0, 24 * 365, 37):
		var p := SunPosition.compute(t0 + h * 3600.0, LAT, LON)
		if p.y < 0.0 or p.y >= 360.0 or p.x < -90.0 or p.x > 90.0:
			fail("out of range at hour %d: %s" % [h, p])
			return
	assert_true(true)


func test_direction_maps_enu_to_godot_axes() -> void:
	# ADR 0007: x = east, y = up, z = -north.
	assert_vec_near(SunPosition.direction(0.0, 0.0), Vector3(0, 0, -1), 1e-6, "north horizon")
	assert_vec_near(SunPosition.direction(0.0, 90.0), Vector3(1, 0, 0), 1e-6, "east horizon")
	assert_vec_near(SunPosition.direction(0.0, 180.0), Vector3(0, 0, 1), 1e-6, "south horizon")
	assert_vec_near(SunPosition.direction(0.0, 270.0), Vector3(-1, 0, 0), 1e-6, "west horizon")
	assert_vec_near(SunPosition.direction(90.0, 123.0), Vector3(0, 1, 0), 1e-6, "zenith")
	assert_near(SunPosition.direction(37.0, 211.0).length(), 1.0, 1e-6, "unit length")


func test_vienna_offset_follows_eu_summer_time() -> void:
	assert_eq(SunPosition.vienna_utc_offset(_unix("2026-07-01T12:00:00")), 2, "July")
	assert_eq(SunPosition.vienna_utc_offset(_unix("2026-12-02T12:00:00")), 1, "December")
	# 2026: 29 March and 25 October, switch at 01:00 UTC.
	assert_eq(SunPosition.vienna_utc_offset(_unix("2026-03-29T00:59:59")), 1, "before spring switch")
	assert_eq(SunPosition.vienna_utc_offset(_unix("2026-03-29T01:00:00")), 2, "after spring switch")
	assert_eq(SunPosition.vienna_utc_offset(_unix("2026-10-25T00:59:59")), 2, "before autumn switch")
	assert_eq(SunPosition.vienna_utc_offset(_unix("2026-10-25T01:00:00")), 1, "after autumn switch")
	# 2027: 28 March, 31 October (the last day of the month is a Sunday).
	assert_eq(SunPosition.vienna_utc_offset(_unix("2027-03-28T01:00:00")), 2, "2027 spring")
	assert_eq(SunPosition.vienna_utc_offset(_unix("2027-10-31T00:30:00")), 2, "2027 autumn before")
	assert_eq(SunPosition.vienna_utc_offset(_unix("2027-10-31T01:00:00")), 1, "2027 autumn after")
