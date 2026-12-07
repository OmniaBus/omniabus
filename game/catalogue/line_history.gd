class_name LineHistory
## The player's history with the lines (ADR 0019 §4.1, §5.2): how often and when a line was
## driven ("schon gefahren (3×, zuletzt 2026-12-04)"), and which lines were drivable when the
## line picker was last opened, so lines that became drivable since then show as "neu".
## Stored in user://profile/driven.cfg: [driven] <line id> = {count, last (unix s)},
## [seen] drivable = PackedStringArray (absent until the picker was opened once).

const PATH := "user://profile/driven.cfg"


static func _load() -> ConfigFile:
	var cfg := ConfigFile.new()
	cfg.load(PATH)  # a missing or broken file is an empty history
	return cfg


static func _save(cfg: ConfigFile) -> void:
	DirAccess.make_dir_recursive_absolute(PATH.get_base_dir())
	if cfg.save(PATH) != OK:
		push_warning("LineHistory: could not write %s" % PATH)


## {count, last (unix s, 0 = never)} for `line_id`.
static func driven(line_id: String) -> Dictionary:
	var v: Variant = _load().get_value("driven", line_id, {})
	if not v is Dictionary:
		return {"count": 0, "last": 0}
	return {"count": maxi(0, int(v.get("count", 0))), "last": maxi(0, int(v.get("last", 0)))}


## Counts one drive of `line_id` (the session reached the last stop or ≥ 50 % of the route, §6).
static func record_drive(line_id: String, when := -1) -> void:
	var cfg := _load()
	var d := driven(line_id)
	cfg.set_value("driven", line_id, {"count": d.count + 1,
		"last": int(Time.get_unix_time_from_system()) if when < 0 else when})
	_save(cfg)


## The lines of `drivable` that were not drivable when the picker was opened the last time
## ({line id: true}), and remembers `drivable` for the next time. `scope` = every line id the
## caller judged (one country): remembered ids outside it stay. The very first call marks
## nothing as new: every line would be.
static func take_new(drivable: Array, scope: Array) -> Dictionary:
	var cfg := _load()
	var fresh := {}
	var first := not cfg.has_section_key("seen", "drivable")
	var seen := {}
	for id in cfg.get_value("seen", "drivable", PackedStringArray()):
		seen[str(id)] = true
	if not first:
		for id in drivable:
			if not seen.has(str(id)):
				fresh[str(id)] = true
	for id in scope:
		seen.erase(str(id))
	for id in drivable:
		seen[str(id)] = true
	var ids := PackedStringArray(seen.keys())
	ids.sort()
	cfg.set_value("seen", "drivable", ids)
	_save(cfg)
	return fresh


## "schon gefahren (3×, zuletzt 2026-12-04)" / "" if never driven.
static func driven_text(line_id: String) -> String:
	var d := driven(line_id)
	if d.count == 0:
		return ""
	var local := int(d.last) + int(Time.get_time_zone_from_system().get("bias", 0)) * 60
	return "schon gefahren (%d×, zuletzt %s)" % [d.count, Time.get_date_string_from_unix_time(local)]
