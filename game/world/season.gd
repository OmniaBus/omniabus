class_name Season
## Seasonal state from the date (Central European lowland, e.g. Linz).
## All values 0..1: leaves (deciduous foliage present), spring (fresh light green),
## autumn (yellow/orange colouring), dormant (winter grass: dull and brownish).


static func at_day(day_of_year: float) -> Dictionary:
	var d := day_of_year
	var leaves := smoothstep(95.0, 128.0, d) * (1.0 - smoothstep(292.0, 322.0, d))
	var spring := smoothstep(100.0, 125.0, d) * (1.0 - smoothstep(150.0, 180.0, d))
	# Fades out once the leaves are gone, so the curve is continuous over the new year.
	var autumn := smoothstep(262.0, 295.0, d) * (1.0 - smoothstep(322.0, 345.0, d))
	# Winter dormancy wraps around the new year.
	var dormant := maxf(1.0 - smoothstep(60.0, 105.0, d), smoothstep(305.0, 340.0, d))
	return {"leaves": leaves, "spring": spring, "autumn": autumn, "dormant": dormant}


static func day_of_year(unix_time: float) -> float:
	var d := Time.get_datetime_dict_from_unix_time(int(unix_time))
	var jan1 := Time.get_unix_time_from_datetime_dict({"year": d.year, "month": 1, "day": 1})
	return (unix_time - jan1) / 86400.0 + 1.0
