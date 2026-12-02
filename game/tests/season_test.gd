# Season curve sanity. Run: godot --headless --path game --script res://tests/season_test.gd
extends SceneTree
var _f := 0
func _initialize() -> void:
	var jan := Season.at_day(15)
	var may := Season.at_day(130)
	var jul := Season.at_day(196)
	var octo := Season.at_day(290)
	var dec := Season.at_day(340)
	_ok(jan.leaves < 0.01 and jan.dormant > 0.99, "January: bare trees, dormant grass")
	_ok(may.leaves > 0.95 and may.spring > 0.9, "May: full fresh foliage")
	_ok(jul.leaves > 0.99 and jul.spring < 0.01 and jul.autumn < 0.01, "July: summer green")
	_ok(octo.autumn > 0.9 and octo.leaves > 0.9, "mid October: coloured leaves still on")
	_ok(dec.leaves < 0.01 and dec.dormant > 0.99, "December: bare, dormant")
	_ok(absf(Season.day_of_year(Time.get_unix_time_from_datetime_string("2026-02-01T12:00:00")) - 32.5) < 0.01, "day of year")
	print("SEASON TEST ", "PASSED" if _f == 0 else "FAILED")
	quit(_f)
func _ok(c: bool, w: String) -> void:
	print("  [%s] %s" % [" ok " if c else "FAIL", w])
	if not c: _f += 1
