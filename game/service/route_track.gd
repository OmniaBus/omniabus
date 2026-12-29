class_name RouteTrack
extends RefCounted
## Distances along the stitched route (WorldRegion.stitch_variant): where the bus is and where the
## stops lie, on the lane the bus drives in (route points shifted by their lane offset). A local
## measurement on the loaded geometry, not the catalogue's `stop_m`. The route only ever grows at
## its end while tiles stream in, so distances stay valid after another set_route().

const STOP_REACH := 60.0  # m: a stop further than this from the route is not on it
const FIRST_STOP_REACH := 120.0  # m: the first stop may lie before the first loaded route point
const OPEN_END_REACH := 15.0  # m: at an open end, a stop further away belongs to the missing part
const SAME_PASS := 25.0  # m: a stop's nearest points on two passes of a street differ by less
const UNBOUND_COST := 1000.0
const TRACK_BACK := 40.0  # m around the last position searched for the next one
const TRACK_AHEAD := 80.0
const WRONG_WAY := 5.0  # m a route piece leading across the bus's heading counts as further away
const DETOUR := 0.02  # m per metre a stop's place differs from the catalogue's `stop_m`
const SHIFT_COST := 0.001  # m per metre: of equal chains the one whose route starts where the line does
const WRONG_SIDE := 15.0  # m: a pass with the pole on its left counts as this much further away
const SHORT := 150.0  # m (+ share) a place on an open route may fall short of the expected distance
const SHORT_SHARE := 0.15
const BLOCK := 16  # segments
const FIRST_PASS := 10.0  # m: both lanes of the first stop's street are this close: the line starts on the earlier
const LOST := 40.0  # m beside the route: search all of it again

var length := 0.0
var open_end := false  # the route goes on in a tile that is not loaded
var _pts := PackedVector3Array()
var _plan := PackedVector2Array()  # _pts seen from above (x, z)
var _blocks: Array[Rect2] = []  # per BLOCK segments: where a stop may lie to be near one of them
var _cum := PackedFloat32Array()
var _last := -1.0


## `route`: {points: [[x, y, z]], lane_offsets, end} as in TileWorld.tile.routes.
func set_route(route: Dictionary) -> void:
	_pts.clear()
	_plan.clear()
	_blocks.clear()
	_cum.clear()
	length = 0.0
	open_end = str(route.get("end", "end")) == "open"
	var src: Array = route.get("points", [])
	var offs: Array = route.get("lane_offsets", [])
	for i in src.size():
		var p := Vector3(src[i][0], src[i][1], src[i][2])
		if i < offs.size():
			# At a bend along the bisector, further out by the mitre: both sides keep their offset.
			var a: Array = src[maxi(i - 1, 0)]
			var b: Array = src[mini(i + 1, src.size() - 1)]
			var into := Vector3(p.x - a[0], 0.0, p.z - a[2]).normalized()
			var from := Vector3(b[0] - p.x, 0.0, b[2] - p.z).normalized()
			var fwd := (into + from).normalized()
			p += fwd.cross(Vector3.UP) * float(offs[i]) / maxf(fwd.dot(from if into == Vector3.ZERO else into), 0.5)
		if not _pts.is_empty():
			var step := _flat(p).distance_to(_plan[-1])
			if step < 0.01:
				continue
			length += step
		_pts.append(p)
		_plan.append(_flat(p))
		_cum.append(length)
	for i in range(0, _plan.size() - 1, BLOCK):
		var box := Rect2(_plan[i], Vector2.ZERO)
		for k in range(i + 1, mini(i + BLOCK + 1, _plan.size())):
			box = box.expand(_plan[k])
		_blocks.append(box.grow(maxf(FIRST_STOP_REACH, STOP_REACH) + SAME_PASS))


func is_empty() -> bool:
	return _pts.size() < 2


## The nearest route point to `pos` between `from` and `to` metres:
## {m, lateral (m, right of the lane centre positive), distance (horizontal)}. `heading` (the way
## the bus faces, optional) prefers pieces driven that way: the other direction of the same street
## may be nearer.
func project(pos: Vector3, from := 0.0, to := INF, heading := Vector3.ZERO) -> Dictionary:
	var best := {"m": 0.0, "lateral": INF, "distance": INF}
	var least := INF
	var facing := _flat(heading).normalized()
	for i in range(_segment(from), _pts.size() - 1):
		if _cum[i] > to:
			break
		var q := _on_segment(i, pos, from, to)
		var cost: float = q.distance
		if facing != Vector2.ZERO:
			cost += WRONG_WAY * (1.0 - facing.dot((_plan[i + 1] - _plan[i]).normalized()))
		if cost < least:
			least = cost
			best = q
	return best


## Where the bus stands before the first track() (a loop line starts and ends at the same place).
func start_at(m: float) -> void:
	_last = m


## Follows the bus: like project(), but near the last position, so a street the route uses twice
## (or both directions of it) never makes the distance jump. Far off the route it searches anew.
func track(pos: Vector3, heading := Vector3.ZERO) -> Dictionary:
	var q := {"distance": INF}
	if _last >= 0.0:
		q = project(pos, _last - TRACK_BACK, _last + TRACK_AHEAD, heading)
	if q.distance > LOST:
		var anywhere := project(pos, 0.0, INF, heading)
		if _last < 0.0 or anywhere.distance < LOST:
			q = anywhere
	if q.distance <= LOST or _last < 0.0:
		_last = q.get("m", 0.0)
	return q


## Position, driving direction and right-hand side at `m` metres (clamped to the route).
func at(m: float) -> Dictionary:
	if is_empty():
		return {"position": Vector3.ZERO, "forward": Vector3.FORWARD, "right": Vector3.RIGHT}
	var i := _segment(m)
	var t := clampf((m - _cum[i]) / (_cum[i + 1] - _cum[i]), 0.0, 1.0)
	var fwd := _pts[i + 1] - _pts[i]
	fwd.y = 0.0
	fwd = fwd.normalized()
	return {"position": _pts[i].lerp(_pts[i + 1], t), "forward": fwd, "right": fwd.cross(Vector3.UP)}


## Distances (from `from` m on) of the route points where the direction changes by more than `least` rad.
func kinks(from: float, least: float) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	for i in range(maxi(_segment(from), 1), _plan.size() - 1):
		if absf((_plan[i] - _plan[i - 1]).angle_to(_plan[i + 1] - _plan[i])) > least:
			out.append(_cum[i])
	return out


## Distances of the stops along the route, in stop order; NAN for a stop that is not (yet) on the
## loaded route. `positions`, one per stop: Vector3; null = its tile is not loaded; false = its tile
## is loaded and lacks it. A street driven twice offers one candidate per pass; the combination with
## the smallest total distance that keeps the order wins, the earlier pass on a tie. `expected`: the
## catalogue's `stop_m` (or empty), which tells the passes apart. `poles`: where people wait, if
## known (Vector3 or null per stop): they wait on the right of the travel direction. `after`: only
## places beyond it (−1 = from the first stop on). `shift`: `stop_m` minus the distance on this route
## (which may start later than the line), known from a stop bound before; NAN = each place of the first
## stop near the route offers one, the one that fits the other stops best wins.
##
## While the route is open its missing part may hold the right pass: nothing binds after a stop
## whose tile is not loaded, nor far short of its expected distance.
##
## Cost (headless, desktop CPU): 275 points × 12 stops 1.5 ms, 1500 × 30 17 ms, 3000 × 30 31 ms. Call it only
## for the stops still ahead, as the route grows; `after` leaves out what is behind.
func project_stops(positions: Array, expected := PackedInt32Array(), poles := [], after := -1.0,
		shift := NAN) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(positions.size())
	out.fill(NAN)
	if is_empty():
		return out
	var cands: Array = []  # per stop: [Vector2(m, cost)]
	var shifts: Array = [] if is_nan(shift) else [shift]
	for k in positions.size():
		if positions[k] == null and open_end:
			break
		var places: Array[Vector2] = []
		if positions[k] is Vector3:
			places = _candidates(positions[k], after, k == 0 and after < 0.0)
		for c in places.size():
			if k < poles.size() and poles[k] is Vector3:
				var lane := at(places[c].x)
				if (poles[k] - lane.position).dot(lane.right) < 0.0:
					places[c].y += WRONG_SIDE
		cands.append(places)
		if shifts.is_empty() and k < expected.size():
			shifts = places.map(func(place: Vector2) -> float: return expected[k] - place.x)
	if shifts.is_empty():
		shifts = [0.0]
	var best: Array = []
	for s: float in shifts:
		var found := _chain(cands, expected, after, s)
		found[0] += absf(s) * SHIFT_COST
		if best.is_empty() or found[0] < best[0]:
			best = found
	for bound: Vector2 in best[2]:
		out[int(bound.x)] = bound.y
	return out


## The cheapest chain of places in stop order for one `shift`: [cost, m of the last bound stop,
## [Vector2(stop, m)]].
func _chain(cands: Array, expected: PackedInt32Array, after: float, shift: float) -> Array:
	var chains: Array = [[0.0, after, []]]
	for k in cands.size():
		var next: Array = []
		for c: Array in chains:
			next.append([c[0] + UNBOUND_COST, c[1], c[2]])
		var short := 0
		for cand: Vector2 in cands[k]:
			var cost := cand.y
			if k < expected.size():
				var want := expected[k] - shift
				if open_end and cand.x < want * (1.0 - SHORT_SHARE) - SHORT:
					short += 1
					continue
				cost += absf(cand.x - want) * DETOUR
			var best: Array = []
			for c: Array in chains:
				if c[1] < cand.x and (best.is_empty() or c[0] < best[0]):
					best = c
			if not best.is_empty():
				next.append([best[0] + cost, cand.x, best[2] + [Vector2(k, cand.x)]])
		if short > 0 and short == cands[k].size():
			# Still to come, and so is everything after it.
			for c: Array in chains:
				c[0] += UNBOUND_COST * (cands.size() - k)
			break
		# Of two chains the one that costs more and ends later can never win.
		next.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0] if a[0] != b[0] else a[1] < b[1])
		chains = []
		var least := INF
		for c: Array in next:
			if c[1] < least:
				chains.append(c)
				least = c[1]
	return chains[0]


## Local minima of the distance to the route: [Vector2(m, distance)], one per pass of the street.
func _candidates(pos: Vector3, after: float, first: bool) -> Array[Vector2]:
	var p := _flat(pos)
	var near := PackedVector2Array()
	var least := INF
	var in_reach := false
	var from := _segment(after)
	for i in range(from, _pts.size() - 1):  # hot: thousands of segments per stop
		if near.is_empty() or i % BLOCK == 0:
			in_reach = _blocks[i / BLOCK].has_point(p)
		if not in_reach:
			near.append(Vector2(_cum[i], INF))
			continue
		var a := _plan[i]
		var d := _plan[i + 1] - a
		var seg := _cum[i + 1] - _cum[i]
		var t := clampf((p - a).dot(d) / (seg * seg), clampf((after - _cum[i]) / seg, 0.0, 1.0), 1.0)
		var dist := p.distance_to(a + d * t)
		least = minf(least, dist)
		near.append(Vector2(_cum[i] + t * seg, dist))
	var out: Array[Vector2] = []
	if least > (FIRST_STOP_REACH if first else STOP_REACH):
		return out
	for i in near.size():
		var d := near[i].y
		if is_inf(d) or d > least + SAME_PASS:
			continue
		# Where the route turns back on one point, the pieces before and after are two passes.
		if i > 0 and near[i - 1].y <= d and not _turns_back(from + i):
			continue
		if i + 1 < near.size() and near[i + 1].y < d and not _turns_back(from + i + 1):
			continue
		if after >= 0.0 and near[i].x <= after + 0.01:  # behind: only clamped to `after`
			continue
		if open_end and near[i].x > length - 0.5 and d > OPEN_END_REACH:
			continue
		out.append(near[i])
	if first:  # one answer, whatever the other stops say: the bus is placed by it before they are known
		for c in out:
			if c.y <= least + FIRST_PASS:
				return [c]
	return out


## Whether the route reverses at point `i`.
func _turns_back(i: int) -> bool:
	return (_plan[i] - _plan[i - 1]).dot(_plan[i + 1] - _plan[i]) < 0.0


func _on_segment(i: int, pos: Vector3, from: float, to: float) -> Dictionary:
	var a := _plan[i]
	var d := _plan[i + 1] - a
	var seg := _cum[i + 1] - _cum[i]
	var rel := _flat(pos) - a
	var t := clampf(rel.dot(d) / d.length_squared(), clampf((from - _cum[i]) / seg, 0.0, 1.0), clampf((to - _cum[i]) / seg, 0.0, 1.0))
	var off := rel - d * t
	# x east, z south: the right-hand side of (dx, dz) is (−dz, dx).
	return {"m": _cum[i] + t * seg, "lateral": off.dot(Vector2(-d.y, d.x)) / seg, "distance": off.length()}


## Index of the segment that holds `m`.
func _segment(m: float) -> int:
	return clampi(_cum.bsearch(m, false) - 1, 0, maxi(_pts.size() - 2, 0))


static func _flat(p: Vector3) -> Vector2:
	return Vector2(p.x, p.z)
