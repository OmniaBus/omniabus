class_name TrafficSignals
extends Node
## All traffic-light controllers of the loaded world (world/objects/signal_controller.gd) and
## the heads that show their groups. Runs the fixed-time programs on the game clock's local time,
## lights the heads (MultiMesh custom data, see shaders/signal_lamp.gdshader) and reports every
## change of a group's state — for the driver's view now, for AI traffic later.
## Group keys: "<tile id>:<controller id>.<group id>", e.g. "14/8841/5671:c12.g1".

signal group_changed(group_key: String, state: SignalController.State)

var controllers := {}  # controller key "<tile>:<id>" -> SignalController (position in the scene frame)
var _groups := {}  # group key -> [SignalController, group id]
var _heads := {}  # group key -> [[MultiMesh, instance index], …]
var _states := {}  # group key -> SignalController.State
var _lamps := {}  # group key -> Vector3 lit lamps last written to the heads
const SLOTS_PER_S := 10
const MAX_CATCH_UP := 36000  # slots (1 h): a bigger jump recomputes every group
const NO_SLOT := -2147483648
var _slots := {}  # slot (local time x SLOTS_PER_S, rounded up) -> group keys to recompute then
var _slot_done := NO_SLOT  # last slot processed
var _due := {}  # group key -> the slot it waits in (stale entries in _slots are skipped)
## Most junctions of a town switch and flash in step (derived programs share cycle and offset): in
## Linz 390 of 890 groups come due in one slot, ~13 ms if done in one frame. So due groups wait in
## _queue, worked off over SPREAD_S of clock time (the same delay at any frame rate), at least
## MIN_PER_UPDATE each time.
const SPREAD_S := 0.15
const MIN_PER_UPDATE := 40
var _queue := {}  # group key -> true, in the order they came due (or were added)
var _queue_peak := 0  # its size when groups were last put in
var _day_s := 0.0  # time of the last update
var _own_time := 0.0  # without a game clock (tests, test track): seconds since start
## >= 0: use this local time of day instead of the clock (tests, screenshots).
var fixed_day_s := -1.0


func _ready() -> void:
	add_to_group("traffic_signals")


func _exit_tree() -> void:
	MultiMeshBuffer.flush()  # heads registered since the last update: no MultiMesh stays referenced


## Adds the controllers of a tile; `xf` = tile frame -> scene frame.
func add_controllers(tile_id: String, list: Array, xf: Transform3D) -> void:
	for c: Dictionary in list:
		var sc := SignalController.from_json(c, tile_id + ":")
		sc.position = xf * sc.position
		controllers[sc.id] = sc
		for g: String in sc.groups:
			_groups[sc.id + "." + g] = [sc, g]
			_queue[sc.id + "." + g] = true  # computed by the next updates (a full pass costs ~15 ms)
			_queue_peak = _queue.size()


## Drops the controllers of tile `tile_id` and their groups and heads (the tile was unloaded).
func remove_tile(tile_id: String) -> void:
	var prefix := tile_id + ":"
	for key: String in controllers.keys():
		if key.begins_with(prefix):
			controllers.erase(key)
	for d: Dictionary in [_groups, _heads, _states, _lamps, _due, _queue]:
		for key: String in d.keys():
			if key.begins_with(prefix):
				d.erase(key)
	# Their keys left in the timing wheel are skipped when due (update); no full recompute.


## Whether `group_key` names a group of a loaded controller.
func has_group(group_key: String) -> bool:
	return _groups.has(group_key)


## Lets instance `index` of `mm` (custom data on) show group `group_key`.
func register_head(group_key: String, mm: MultiMesh, index: int) -> void:
	var list: Array = _heads.get_or_add(group_key, [])
	list.append([mm, index])
	if _lamps.has(group_key):
		var l: Vector3 = _lamps[group_key]
		MultiMeshBuffer.set_custom(mm, index, Color(l.x, l.y, l.z, 0.0))


## Current state of a group (DARK if unknown).
func state_of(group_key: String) -> SignalController.State:
	return _states.get(group_key, SignalController.State.DARK)


## Controllers whose junction centre lies within `radius` m of `pos` (scene frame, horizontally).
func controllers_near(pos: Vector3, radius: float) -> Array[SignalController]:
	var out: Array[SignalController] = []
	for c: SignalController in controllers.values():
		if Vector2(c.position.x - pos.x, c.position.z - pos.z).length() <= radius:
			out.append(c)
	return out


## Local time of day in seconds (the game clock's, Austrian local time).
func day_seconds() -> float:
	if fixed_day_s >= 0.0:
		return fixed_day_s
	var clock := get_tree().get_first_node_in_group("game_clock") if is_inside_tree() else null
	if clock and "unix_utc" in clock:
		var local: float = clock.unix_utc + 3600.0 * SunPosition.vienna_utc_offset(clock.unix_utc)
		return fposmod(local, 86400.0)
	return _own_time


func _process(delta: float) -> void:
	_own_time += delta
	update(day_seconds())


## Recomputes the groups whose state can have changed by local time `day_s`: emits
## group_changed and relights heads. Groups wait in 0.1 s slots of a timing wheel for their next
## possible change, so a frame only touches groups that switch (900 groups: ~0.75 ms per frame
## when scanned, ~0.1 ms with the wheel); many due at once are spread over SPREAD_S. A jump back in
## time (midnight, clock set) or far ahead recomputes everything.
func update(day_s: float) -> void:
	# The last slot that has begun: rounded up, a group was refreshed just before its lamps change,
	# found nothing new and came due again right after (every blink cost two refreshes).
	var now := floori(day_s * SLOTS_PER_S)
	if _slot_done == NO_SLOT or now < _slot_done or now - _slot_done > MAX_CATCH_UP:
		_slots.clear()
		_due.clear()
		_queue.clear()
		_slot_done = now
		_day_s = day_s
		for key: String in _groups:
			_refresh(key, day_s, now)
		MultiMeshBuffer.flush()  # the heads that changed, one upload each
		return
	for slot in range(_slot_done + 1, now + 1):
		var due: Array = _slots.get(slot, [])
		_slots.erase(slot)
		for key: String in due:
			if _groups.has(key) and _due.get(key) == slot:  # else unloaded, or due elsewhere (re-added)
				_queue[key] = true
				_queue_peak = _queue.size()
	var quota := maxi(MIN_PER_UPDATE, ceili(_queue_peak * (day_s - _day_s) / SPREAD_S))
	_day_s = day_s
	for key: String in _queue.keys().slice(0, quota):
		_queue.erase(key)
		_refresh(key, day_s, now)
	_slot_done = now
	MultiMeshBuffer.flush()  # the heads that changed, one upload each


func _refresh(key: String, day_s: float, now: int) -> void:
	var entry: Array = _groups[key]
	var sc: SignalController = entry[0]
	var s := sc.state(entry[1], day_s)
	var slot := maxi(ceili((day_s + sc.next_change(entry[1], day_s)) * SLOTS_PER_S), now + 1)
	(_slots.get_or_add(slot, []) as Array).append(key)
	_due[key] = slot
	if _states.get(key, -1) != s:
		_states[key] = s
		group_changed.emit(key, s)
	var l := SignalController.lamps(s, day_s)
	if _lamps.get(key, Vector3(-1, -1, -1)) != l:
		_lamps[key] = l
		for h: Array in _heads.get(key, []):
			MultiMeshBuffer.set_custom(h[0], h[1], Color(l.x, l.y, l.z, 0.0))
