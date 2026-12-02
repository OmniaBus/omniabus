extends "res://tests/framework/test_case.gd"
## Season: day of year -> leaves / spring / autumn / dormant (0..1).

const KEYS := ["leaves", "spring", "autumn", "dormant"]


func test_characteristic_days() -> void:
	var jan := Season.at_day(15)
	assert_true(jan.leaves < 0.01 and jan.dormant > 0.99, "January bare and dormant")
	var may := Season.at_day(130)
	assert_true(may.leaves > 0.95 and may.spring > 0.9, "May fresh foliage")
	var jul := Season.at_day(196)
	assert_true(jul.leaves > 0.99 and jul.spring < 0.01 and jul.autumn < 0.01 and jul.dormant < 0.01, "July summer green")
	var octo := Season.at_day(290)
	assert_true(octo.autumn > 0.9 and octo.leaves > 0.9, "mid October coloured leaves still on")
	var dec := Season.at_day(340)
	assert_true(dec.leaves < 0.01 and dec.dormant > 0.99, "December bare and dormant")


func test_all_values_in_unit_range_all_year() -> void:
	for d in range(1, 367):
		var s := Season.at_day(d)
		for key: String in KEYS:
			if s[key] < 0.0 or s[key] > 1.0:
				fail("%s = %f on day %d" % [key, s[key], d])
				return
	assert_true(true)


func test_curves_are_smooth() -> void:
	# No jumps of more than 10 % per day (the shaders blend daily).
	var prev := Season.at_day(1)
	for d in range(2, 367):
		var s := Season.at_day(d)
		for key: String in KEYS:
			if absf(s[key] - prev[key]) > 0.1:
				fail("%s jumps on day %d" % [key, d])
				return
		prev = s
	assert_true(true)


func test_year_wraps_without_visible_jump() -> void:
	var end := Season.at_day(366)
	var start := Season.at_day(1)
	for key: String in KEYS:
		assert_near(end[key], start[key], 0.01, key)


func test_autumn_colour_stays_until_the_leaves_are_gone() -> void:
	for d in range(295, 323):
		var s := Season.at_day(d)
		assert_true(s.autumn >= s.leaves - 0.01, "autumn colour fades before the leaves on day %d" % d)
	assert_true(Season.at_day(350).autumn < 0.01, "autumn is over in December")


func test_leaves_grow_in_spring_and_fall_in_autumn() -> void:
	for d in range(95, 128):
		assert_true(Season.at_day(d + 1).leaves >= Season.at_day(d).leaves, "spring day %d" % d)
	for d in range(292, 322):
		assert_true(Season.at_day(d + 1).leaves <= Season.at_day(d).leaves, "autumn day %d" % d)


func test_day_of_year() -> void:
	var u := func(iso: String) -> float: return Time.get_unix_time_from_datetime_string(iso)
	assert_near(Season.day_of_year(u.call("2026-01-01T00:00:00")), 1.0, 1e-6, "1 January")
	assert_near(Season.day_of_year(u.call("2026-02-01T12:00:00")), 32.5, 1e-6, "1 February noon")
	assert_near(Season.day_of_year(u.call("2026-12-31T00:00:00")), 365.0, 1e-6, "31 December")
	assert_near(Season.day_of_year(u.call("2028-12-31T00:00:00")), 366.0, 1e-6, "leap year")
