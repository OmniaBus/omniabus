class_name SunPosition
## Solar position (NOAA algorithm, accurate to ~0.1° for 1900–2100).
## Angles in degrees: elevation above the horizon, azimuth clockwise from north.


## `unix_utc`: seconds since 1970-01-01 UTC. Returns Vector2(elevation, azimuth).
static func compute(unix_utc: float, lat_deg: float, lon_deg: float) -> Vector2:
	var jd := unix_utc / 86400.0 + 2440587.5
	var t := (jd - 2451545.0) / 36525.0  # Julian centuries since J2000

	var l0 := fposmod(280.46646 + t * (36000.76983 + t * 0.0003032), 360.0)
	var m := 357.52911 + t * (35999.05029 - 0.0001537 * t)
	var e := 0.016708634 - t * (0.000042037 + 0.0000001267 * t)
	var mr := deg_to_rad(m)
	var c := sin(mr) * (1.914602 - t * (0.004817 + 0.000014 * t)) \
		+ sin(2.0 * mr) * (0.019993 - 0.000101 * t) + sin(3.0 * mr) * 0.000289
	var true_long := l0 + c
	var omega := 125.04 - 1934.136 * t
	var app_long := true_long - 0.00569 - 0.00478 * sin(deg_to_rad(omega))
	var eps0 := 23.0 + (26.0 + (21.448 - t * (46.815 + t * (0.00059 - t * 0.001813))) / 60.0) / 60.0
	var eps := eps0 + 0.00256 * cos(deg_to_rad(omega))
	var decl := asin(sin(deg_to_rad(eps)) * sin(deg_to_rad(app_long)))

	var y := pow(tan(deg_to_rad(eps) / 2.0), 2)
	var l0r := deg_to_rad(l0)
	var eq_time := 4.0 * rad_to_deg(y * sin(2.0 * l0r) - 2.0 * e * sin(mr)
		+ 4.0 * e * y * sin(mr) * cos(2.0 * l0r) - 0.5 * y * y * sin(4.0 * l0r)
		- 1.25 * e * e * sin(2.0 * mr))  # minutes

	var minutes_utc := fposmod(unix_utc, 86400.0) / 60.0
	var true_solar := fposmod(minutes_utc + eq_time + 4.0 * lon_deg, 1440.0)
	var hour_angle := deg_to_rad(true_solar / 4.0 - 180.0)

	var lat := deg_to_rad(lat_deg)
	var cos_zen := clampf(sin(lat) * sin(decl) + cos(lat) * cos(decl) * cos(hour_angle), -1.0, 1.0)
	var zenith := acos(cos_zen)
	var elevation := 90.0 - rad_to_deg(zenith)
	var az := rad_to_deg(atan2(sin(hour_angle), cos(hour_angle) * sin(lat) - tan(decl) * cos(lat))) + 180.0
	return Vector2(elevation, fposmod(az, 360.0))


## Direction *towards* the sun in Godot coordinates (x = east, y = up, z = -north).
static func direction(elevation_deg: float, azimuth_deg: float) -> Vector3:
	var el := deg_to_rad(elevation_deg)
	var az := deg_to_rad(azimuth_deg)
	return Vector3(sin(az) * cos(el), sin(el), -cos(az) * cos(el))


## Offset of Austrian local time (CET/CEST) from UTC in hours for a UTC timestamp.
## EU rule: summer time from the last Sunday of March to the last Sunday of October, 01:00 UTC.
static func vienna_utc_offset(unix_utc: float) -> int:
	var d := Time.get_datetime_dict_from_unix_time(int(unix_utc))
	var year: int = d.year
	var start := _last_sunday_utc(year, 3) + 3600
	var end := _last_sunday_utc(year, 10) + 3600
	return 2 if unix_utc >= start and unix_utc < end else 1


static func _last_sunday_utc(year: int, month: int) -> int:
	var last_day := Time.get_unix_time_from_datetime_dict({"year": year, "month": month + 1, "day": 1}) - 86400
	var wd: int = Time.get_datetime_dict_from_unix_time(int(last_day)).weekday  # 0 = Sunday
	return int(last_day) - wd * 86400
