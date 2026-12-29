class_name PassengerFlow
extends RefCounted
## Who waits where and who is on board (ADR 0020 §2): counts only, a few hundred integers.
## Everybody is drawn once at the start, seeded per stop by (variant, stop, date + hour): the same
## run on the same evening meets the same people. Stops are indices of the catalogue variant.

const HEADWAY_MIN := 10.0  # assumed until GTFS brings real headways
const PER_MINUTE := 0.28  # passengers per minute at a stop of average weight, hour factor 1
const MAX_WAITING := 40
const CAPACITY := 100
## Demand per hour of the day (0–23), 1 = an average daytime hour.
const HOUR_FACTOR: Array[float] = [0.1, 0.05, 0.05, 0.05, 0.15, 0.5, 1.2, 1.8, 1.4, 1.0, 0.9, 1.0,
	1.2, 1.3, 1.2, 1.3, 1.6, 1.7, 1.3, 0.9, 0.6, 0.5, 0.35, 0.2]

var capacity := CAPACITY
var total := 0  # on board
var _waiting: Array[Array] = []  # per stop: the destination stop of everyone waiting
var _aboard := PackedInt32Array()  # per stop: how many on board get off there


## `stop_ids`: OSM ids in variant order; `weights`: demand weight per stop, or empty = all equal;
## `day`: "2026-12-29" (local).
func _init(relation: int, stop_ids: Array, weights: PackedFloat32Array, day: String, hour: int) -> void:
	var n := stop_ids.size()
	_aboard.resize(n)
	var w := weights.duplicate()
	var sum := 0.0
	for x in w:
		sum += x
	if w.size() != n or sum <= 0.0:
		w.resize(n)
		w.fill(1.0)
		sum = n
	for i in n:
		var people := []
		if i < n - 1:
			var rng := RandomNumberGenerator.new()
			# The index too: a loop line serves its first stop twice.
			rng.seed = hash("%d/%d/%d/%s/%d" % [relation, i, int(stop_ids[i]), day, hour])
			var mean := w[i] * n / sum * PER_MINUTE * HEADWAY_MIN * HOUR_FACTOR[posmod(hour, 24)]
			var tail := 0.0
			for k in range(i + 1, n):
				tail += w[k]
			for p in mini(_poisson(rng, mean), MAX_WAITING):
				people.append(_destination(rng, w, i, tail))
		_waiting.append(people)


func waiting(i: int) -> int:
	return _waiting[i].size()


func alighting(i: int) -> int:
	return _aboard[i]


## Someone waits at stop `i` or wants to get off there.
func demanded(i: int) -> bool:
	return waiting(i) > 0 or alighting(i) > 0


## One passenger gets on at stop `i`; false if nobody waits or the bus is full.
func board(i: int) -> bool:
	if _waiting[i].is_empty() or total >= capacity:
		return false
	_aboard[_waiting[i].pop_front()] += 1
	total += 1
	return true


## One passenger gets off at stop `i`; false if nobody wants to.
func alight(i: int) -> bool:
	if _aboard[i] <= 0:
		return false
	_aboard[i] -= 1
	total -= 1
	return true


## Whoever missed stop `i` gets off at stop `to` instead.
func carry_over(i: int, to: int) -> void:
	if to > i and to < _aboard.size():
		_aboard[to] += _aboard[i]
		_aboard[i] = 0


## Stop `i` turned out to be the last one the bus can serve: everybody gets off, nobody boards.
func terminate(i: int) -> void:
	for k in range(i + 1, _aboard.size()):
		_aboard[i] += _aboard[k]
		_aboard[k] = 0
	_waiting[i].clear()


static func _destination(rng: RandomNumberGenerator, w: PackedFloat32Array, i: int, tail: float) -> int:
	if tail <= 0.0:
		return w.size() - 1
	var r := rng.randf() * tail
	for k in range(i + 1, w.size()):
		r -= w[k]
		if r < 0.0:
			return k
	return w.size() - 1


## Poisson-distributed count (Knuth; the means here are below ~20).
static func _poisson(rng: RandomNumberGenerator, mean: float) -> int:
	var limit := exp(-minf(mean, 100.0))
	var k := 0
	var p := rng.randf()
	while p > limit:
		k += 1
		p *= rng.randf()
	return k
