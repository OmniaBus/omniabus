class_name NeededSet
## Which z14 tiles a session needs (ADR 0019 §4.4). Pure logic.
##   load          = 3×3 around the bus tile ∪ 3×3 around the focus tile (the fly-mode ghost, else
##                   the bus tile); the start waits for it, TileWorld builds it.
##   prefetch      = 5×5 around the focus + a 3-tile-wide heading cone reaching
##                   max(2, ceil(speed × 300 s / tile size)) tiles + the next corridor entries
##                   within 5 km ahead of route_index; sorted by distance from the focus.
##   corridor_rest = the rest of the selected variant (route + 1 ring), ahead first.
## The three lists are disjoint. heading_rad is a compass bearing: 0 = north, π/2 = east.

const Z := 14
const CONE_SECONDS := 300.0
const CORRIDOR_AHEAD_M := 5000.0
const EARTH_CIRCUMFERENCE := 40075016.686
const MAX_CONE := 16  # tiles: bounds the cone at fly-mode speeds


static func compute(bus_tile: Vector2i, focus_tile: Vector2i, heading_rad: float, speed_mps: float,
		corridor: Array[Vector2i], route_index: int) -> Dictionary:
	var taken := {}
	var load: Array[Vector2i] = []
	for t in _sorted(_ring(bus_tile, 1) + _ring(focus_tile, 1), bus_tile):
		_add(load, taken, t)
	var size := tile_size_m(focus_tile.y)
	var candidates: Array[Vector2i] = _ring(focus_tile, 2)
	var speed := clampf(speed_mps, 0.0, MAX_CONE * size / CONE_SECONDS) if is_finite(speed_mps) else 0.0
	var reach := clampi(ceili(speed * CONE_SECONDS / size), 2, MAX_CONE)
	var dir := Vector2(sin(heading_rad), -cos(heading_rad))  # tile y grows southwards
	var side := Vector2(-dir.y, dir.x)
	for k in range(1, reach + 1):
		var c := Vector2(focus_tile) + dir * k
		for s in [-1, 0, 1]:
			var p: Vector2 = c + side * s
			candidates.append(Vector2i(roundi(p.x), roundi(p.y)))
	var ahead := 3 * ceili(CORRIDOR_AHEAD_M / size)
	if not corridor.is_empty():
		var from := clampi(route_index, 0, corridor.size() - 1)
		for i in range(from, mini(corridor.size(), from + 1 + ahead)):
			candidates.append(corridor[i])
	var prefetch: Array[Vector2i] = []
	for t in _sorted(candidates, focus_tile):
		_add(prefetch, taken, t)
	var rest: Array[Vector2i] = []
	if not corridor.is_empty():
		var from := clampi(route_index, 0, corridor.size() - 1)
		for i in range(from, corridor.size()):
			_add(rest, taken, corridor[i])
		for i in range(0, from):
			_add(rest, taken, corridor[i])
	return {"load": load, "prefetch": prefetch, "corridor_rest": rest}


## The first corridor entry equal to `start_tile` (0 if none).
static func start_route_index(corridor: Array[Vector2i], start_tile: Vector2i) -> int:
	var i := corridor.find(start_tile)
	return maxi(i, 0)


## route_index after the bus entered `bus_tile` (ADR 0019 §4.4): the first entry at or after the
## old index equal to it; else the nearest equal entry anywhere (loops); else unchanged.
static func advance_route_index(corridor: Array[Vector2i], route_index: int, bus_tile: Vector2i) -> int:
	for i in range(maxi(route_index, 0), corridor.size()):
		if corridor[i] == bus_tile:
			return i
	var best := -1
	for i in corridor.size():
		if corridor[i] == bus_tile and (best < 0 or absi(i - route_index) < absi(best - route_index)):
			best = i
	return best if best >= 0 else route_index


## Width of a z14 tile in metres at tile row `y` (Web-Mercator).
static func tile_size_m(y: int) -> float:
	var n := PI * (1.0 - 2.0 * (y + 0.5) / float(1 << Z))
	return EARTH_CIRCUMFERENCE * cos(atan(sinh(n))) / float(1 << Z)


## "14/x/y" of a z14 tile.
static func id(t: Vector2i) -> String:
	return "%d/%d/%d" % [Z, t.x, t.y]


## The z14 tile of an id "14/x/y" (Vector2i(-1, -1) if it is none).
static func tile(tile_id: String) -> Vector2i:
	var t := WorldRegion.parse_tile_id(tile_id)
	return Vector2i(t[1], t[2]) if not t.is_empty() and t[0] == Z else Vector2i(-1, -1)


## Ids of a list of tiles.
static func ids(tiles: Array) -> Array[String]:
	var out: Array[String] = []
	for t: Vector2i in tiles:
		out.append(id(t))
	return out


static func _ring(c: Vector2i, r: int) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	for dy in range(-r, r + 1):
		for dx in range(-r, r + 1):
			out.append(c + Vector2i(dx, dy))
	return out


static func _sorted(tiles: Array[Vector2i], from: Vector2i) -> Array[Vector2i]:
	var out := tiles.duplicate()
	out.sort_custom(func(a: Vector2i, b: Vector2i) -> bool:
		var da := (a - from).length_squared()
		var db := (b - from).length_squared()
		return da < db or (da == db and (a.y < b.y or (a.y == b.y and a.x < b.x))))
	return out


static func _add(list: Array[Vector2i], taken: Dictionary, t: Vector2i) -> void:
	var n := 1 << Z
	if t.x < 0 or t.y < 0 or t.x >= n or t.y >= n or taken.has(t):
		return
	taken[t] = true
	list.append(t)
