class_name DriveProgress
extends RefCounted
## Whether a line session counts as "driven" for LineHistory (ADR 0019 §6: the player reached the
## last stop or drove at least half of the route). Measured by the stops of the chosen direction
## the bus came close to: half of them, or the last one. The first stop never counts (the bus
## starts there), so a loop line whose last stop is its first needs half of the others. Stops
## are keyed by OSM id (catalogue).

const REACH_M := 30.0  # the bus within this distance (horizontal) of a stop = reached

var _keys := {}  # OSM id -> true: the variant's stops
var _last := 0
var _reached := {}
var done := false


## `stop_ids`: the variant's stop OSM ids in route order (0 = unknown, ignored).
func _init(stop_ids: Array) -> void:
	var first := int(stop_ids[0]) if not stop_ids.is_empty() else 0
	for id in stop_ids:
		if int(id) != 0 and int(id) != first:
			_keys[int(id)] = true
	_last = int(stop_ids.back()) if not stop_ids.is_empty() else 0
	if _last == first:
		_last = 0  # a loop: reaching the start again is not "the last stop"


## Marks the stops near `bus` reached. `stops`: OSM id -> stop dict with `position` [x, y, z] in
## the same frame as `bus`. Returns true once, when the drive first counts as driven.
func update(bus: Vector3, stops: Dictionary) -> bool:
	if done or _keys.is_empty():
		return false
	for id: int in stops:
		if not _keys.has(id) or _reached.has(id):
			continue
		var p: Array = stops[id].position
		if Vector2(p[0] - bus.x, p[2] - bus.z).length() <= REACH_M:
			_reached[id] = true
	if _reached.size() * 2 >= _keys.size() or (_last != 0 and _reached.has(_last)):
		done = true
		return true
	return false


func reached_count() -> int:
	return _reached.size()
