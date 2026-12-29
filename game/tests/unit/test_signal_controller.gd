extends "res://tests/framework/test_case.gd"
## SignalController (world/objects/signal_controller.gd): derived fixed-time programs, the
## Austrian light sequence, given programs and schedules.

const S := SignalController.State
const EAST := -PI / 2
const WEST := PI / 2
const NORTH := 0.0
const SOUTH := PI


func _junction() -> SignalController:
	# A four-arm junction: two axes, a crossing on each arm.
	return SignalController.from_json({"id": "j", "position": [0, 0, 0], "offset_s": 0, "groups": {
		"n": {"kind": "vehicle", "heading": SOUTH}, "s": {"kind": "vehicle", "heading": NORTH},
		"e": {"kind": "vehicle", "heading": WEST}, "w": {"kind": "vehicle", "heading": EAST},
		"pe": {"kind": "pedestrian", "heading": WEST}, "pn": {"kind": "pedestrian", "heading": SOUTH}}})


func test_derived_program_pairs_opposite_arms() -> void:
	var c := _junction()
	var p: Dictionary = c.programs.day
	# Two stages of 24 s + 2 intergreens of 5 s.
	assert_near(p.cycle_s, 58.0, 1e-6, "cycle")
	assert_eq(c.state("e", 1.0), S.GREEN, "e and w share the first stage (sorted ids: e first)")
	assert_eq(c.state("w", 1.0), S.GREEN)
	assert_eq(c.state("n", 1.0), S.RED)
	assert_eq(c.state("s", 1.0), S.RED)
	assert_eq(c.state("n", 30.0), S.GREEN, "second stage")
	assert_eq(c.state("e", 30.0), S.RED)


func test_pedestrians_cross_while_their_arm_stands() -> void:
	var c := _junction()
	# pn crosses the north/south arm: green while east/west traffic flows.
	assert_eq(c.state("pn", 1.0), S.GREEN)
	assert_eq(c.state("pe", 1.0), S.RED)
	assert_eq(c.state("pe", 30.0), S.GREEN)
	assert_eq(c.state("pn", 30.0), S.RED, "pedestrians have no amber")


func test_austrian_sequence() -> void:
	var c := _junction()
	# Stage 1 (e/w) is green 0..24 s, intergreen 24..29, stage 2 (n/s) 29..53, intergreen 53..58.
	assert_eq(c.state("e", 19.9), S.GREEN)
	assert_eq(c.state("e", 20.1), S.GREEN_FLASH, "the last 4 s of green flash")
	assert_eq(c.state("e", 23.9), S.GREEN_FLASH)
	assert_eq(c.state("e", 24.1), S.AMBER, "amber 3 s")
	assert_eq(c.state("e", 26.9), S.AMBER)
	assert_eq(c.state("e", 27.1), S.RED, "all red")
	assert_eq(c.state("n", 27.9), S.RED)
	assert_eq(c.state("n", 28.1), S.RED_AMBER, "red-amber 1 s before green")
	assert_eq(c.state("n", 29.1), S.GREEN)
	assert_eq(c.state("e", 57.5), S.RED_AMBER, "red-amber before the cycle wraps")
	assert_eq(c.state("e", 58.1), S.GREEN, "next cycle")


func test_flashing_lamps() -> void:
	assert_eq(SignalController.lamps(S.GREEN_FLASH, 20.2), Vector3(0, 0, 1), "on in the first half second")
	assert_eq(SignalController.lamps(S.GREEN_FLASH, 20.7), Vector3(0, 0, 0), "off in the second")
	assert_eq(SignalController.lamps(S.RED_AMBER, 0.0), Vector3(1, 1, 0))
	assert_eq(SignalController.lamps(S.DARK, 0.0), Vector3.ZERO)
	assert_true(SignalController.may_go(S.GREEN_FLASH) and not SignalController.may_go(S.AMBER), "may go")


func test_crossing_on_a_straight_road_gets_its_own_stage() -> void:
	var c := SignalController.from_json({"id": "x", "position": [0, 0, 0], "offset_s": 0, "groups": {
		"g1": {"kind": "vehicle", "heading": EAST}, "g2": {"kind": "vehicle", "heading": WEST},
		"p1": {"kind": "pedestrian", "heading": EAST}}})
	assert_near(c.programs.day.cycle_s, 24.0 + 5.0 + 12.0 + 5.0, 1e-6, "vehicle stage + pedestrian stage")
	assert_eq(c.state("g1", 1.0), S.GREEN)
	assert_eq(c.state("p1", 1.0), S.RED)
	assert_eq(c.state("p1", 30.0), S.GREEN, "pedestrians after the intergreen")
	assert_eq(c.state("g1", 30.0), S.RED)
	for t in range(0, 46):
		var cars := SignalController.may_go(c.state("g1", t + 0.5)) or c.state("g1", t + 0.5) == S.AMBER
		assert_false(cars and c.state("p1", t + 0.5) != S.RED, "never cars and pedestrians at %d s" % t)


func test_offset_shifts_the_cycle() -> void:
	var c := SignalController.from_json({"id": "x", "position": [0, 0, 0], "offset_s": 10, "groups": {
		"g1": {"kind": "vehicle", "heading": EAST}}})
	assert_eq(c.state("g1", 0.0), S.GREEN)
	assert_eq(c.state("g1", 14.5), S.AMBER, "green until 14 s of local time (24 - 10)")


func test_given_program_and_night_schedule() -> void:
	var c := SignalController.from_json({"id": "y", "position": [0, 0, 0], "groups": {
		"g1": {"kind": "vehicle", "heading": EAST}, "g2": {"kind": "vehicle", "heading": NORTH}},
		"programs": [{"id": "day", "cycle_s": 90, "offset_s": 0, "phases": [
			{"green": ["g1"], "duration_s": 40}, {"green": [], "duration_s": 5},
			{"green": ["g2"], "duration_s": 40}, {"green": [], "duration_s": 5}]},
			{"id": "night", "flashing_amber": ["g1"]}],
		"schedule": [{"from": "05:00", "program": "day"}, {"from": "23:00", "program": "night"}]})
	var noon := 12 * 3600.0
	assert_eq(c.programs.day.cycle_s, 90.0)
	assert_eq(c.state("g1", noon + 10.0), S.GREEN, "noon is a cycle start (43200 = 480 x 90)")
	assert_eq(c.state("g2", noon + 50.0), S.GREEN)
	assert_eq(c.state("g1", 23.5 * 3600.0), S.AMBER_FLASH, "night: flashing amber")
	assert_eq(c.state("g2", 23.5 * 3600.0), S.DARK, "night: other groups dark")
	assert_eq(c.state("g1", 2 * 3600.0), S.AMBER_FLASH, "after midnight still night")
	assert_eq(c.state("g1", 6 * 3600.0 + 10.0), S.GREEN, "morning: day program")


func test_unknown_group_and_wrapping_green() -> void:
	var c := SignalController.from_json({"id": "z", "position": [0, 0, 0], "groups": {
		"g1": {"kind": "vehicle", "heading": EAST}, "g2": {"kind": "vehicle", "heading": NORTH}},
		"programs": [{"id": "day", "offset_s": 0, "phases": [
			{"green": ["g1"], "duration_s": 10}, {"green": [], "duration_s": 5},
			{"green": ["g2"], "duration_s": 20}, {"green": [], "duration_s": 5},
			{"green": ["g1"], "duration_s": 10}]}]})
	assert_eq(c.state("nope", 0.0), S.DARK)
	# g1 is green 40..50 and 0..10: one span across the cycle end, flashing only at its true end.
	assert_eq(c.state("g1", 47.0), S.GREEN, "no flashing at the cycle wrap")
	assert_eq(c.state("g1", 7.0), S.GREEN_FLASH)


func test_next_change_never_skips_a_change() -> void:
	# Stepping from change to change must see every state the fine-grained scan sees.
	var c := _junction()
	for g in ["e", "n", "pn"]:
		var t := 0.0
		var seen := [c.state(g, 0.0)]
		while true:
			t += c.next_change(g, t)
			if t >= 120.0:
				break
			var s := c.state(g, t + 1e-4)
			if s != seen[-1]:
				seen.append(s)
		var scan := [c.state(g, 0.0)]
		for k in range(1, 12000):
			var s := c.state(g, k * 0.01)
			if s != scan[-1]:
				scan.append(s)
		assert_eq(seen, scan, "group %s: same sequence of states" % g)
	assert_near(c.next_change("e", 1.0), 19.0, 1e-6, "green until the flashing starts at 20 s")
	assert_near(c.next_change("e", 20.2), 0.3, 1e-6, "flashing: next blink")


func test_traffic_signals_follow_the_controllers_frame_by_frame() -> void:
	var sig := TrafficSignals.new()
	sig.add_controllers("t", [{"id": "j", "position": [0, 0, 0], "offset_s": 3, "groups": {
		"e": {"kind": "vehicle", "heading": WEST}, "n": {"kind": "vehicle", "heading": SOUTH},
		"pn": {"kind": "pedestrian", "heading": SOUTH}}}], Transform3D())
	var sc: SignalController = sig.controllers["t:j"]
	var changes: Array = []  # lambdas capture locals by value: count in an array
	sig.group_changed.connect(func(k: String, _s: SignalController.State) -> void: changes.append(k))
	for f in range(0, 30 * 130):
		var t := 86390.0 + f / 30.0  # across midnight
		var day := fposmod(t, 86400.0)
		sig.update(day)
		for g in ["e", "n", "pn"]:
			var shown := sig.state_of("t:j." + g)
			# At most one 0.1 s slot late.
			assert_true(shown == sc.state(g, day) or shown == sc.state(g, fposmod(day - 0.1, 86400.0)),
				"%s at %.2f s" % [g, day])
	assert_true(changes.size() > 3 * 4, "groups changed several times")
	sig.free()


func test_traffic_signals_stay_right_when_tiles_join_and_leave() -> void:
	# A tile joining or leaving touches only its own groups (a full pass over ~900 groups cost
	# 10-20 ms in the frame of every join); the others keep their place in the timing wheel.
	# Joined groups show their state at once, unloaded ones drop out, re-added ones don't pile up.
	var sig := TrafficSignals.new()
	var ctrl := func(id: String) -> Dictionary:
		return {"id": id, "position": [0, 0, 0], "offset_s": 3, "groups": {
			"e": {"kind": "vehicle", "heading": WEST}, "n": {"kind": "vehicle", "heading": SOUTH}}}
	sig.add_controllers("a", [ctrl.call("j")], Transform3D())
	var refreshed := {}
	sig.group_changed.connect(func(k: String, _s: SignalController.State) -> void: refreshed[k] = true)
	var day := 1000.0
	sig.update(day)
	assert_true(refreshed.has("a:j.e") and refreshed.has("a:j.n"), "first update computes every group")
	refreshed.clear()
	sig.add_controllers("b", [ctrl.call("k")], Transform3D())
	day += 0.05
	sig.update(day)
	assert_true(refreshed.has("b:k.e") and refreshed.has("b:k.n"), "the joined tile's groups are computed at once")
	assert_eq(sig.state_of("b:k.e"), (sig.controllers["b:k"] as SignalController).state("e", day))
	sig.remove_tile("a")
	sig.add_controllers("a", [ctrl.call("j")], Transform3D())  # the same tile back
	for f in range(0, 30 * 130):
		day += 1.0 / 30.0
		sig.update(day)
		for key: String in ["a:j.e", "b:k.n"]:
			var sc: SignalController = sig.controllers[key.get_slice(".", 0)]
			var g := key.get_slice(".", 1)
			var shown := sig.state_of(key)
			assert_true(shown == sc.state(g, day) or shown == sc.state(g, day - 0.1), "%s at %.2f s" % [key, day])
	var waiting := 0
	for slot: int in sig._slots:
		for key: String in sig._slots[slot]:
			waiting += 1 if key == "a:j.e" else 0
	assert_true(waiting <= 2, "a re-added group does not pile up in the timing wheel (%d entries)" % waiting)
	sig.free()


func test_groups_switching_in_step_are_spread_over_frames() -> void:
	# 200 junctions with the same program: all flash and switch at the same moment. No update after
	# the first may do them all, and none may lag more than SPREAD_S (plus slot and frame).
	var list := _in_step(200)
	for fps: float in [60.0, 24.0]:
		var sig := TrafficSignals.new()
		sig.add_controllers("t", list, Transform3D())
		var per_update := [0]
		sig.group_changed.connect(func(_k: String, _s: SignalController.State) -> void: per_update[0] += 1)
		var sc: SignalController = sig.controllers["t:j0"]
		var day := 1000.0
		sig.update(day)
		assert_eq(per_update[0], 400, "the first update computes everything")
		var most := 0
		var changes := 0
		var late := {}  # group -> s the last junctions have shown an old state
		var worst := 0.0
		for f in int(60.0 * fps):
			day += 1.0 / fps
			per_update[0] = 0
			sig.update(day)
			most = maxi(most, per_update[0])
			changes += per_update[0]
			for g: String in ["e", "n"]:
				var now := sc.state(g, day)
				var behind := false
				for i in [0, 100, 199]:
					behind = behind or sig.state_of("t:j%d.%s" % [i, g]) != now
				late[g] = late.get(g, 0.0) + 1.0 / fps if behind else 0.0
				worst = maxf(worst, late[g])
		assert_true(changes >= 400 * 4, "every group switched several times (%d)" % changes)
		assert_true(most <= maxi(TrafficSignals.MIN_PER_UPDATE, ceili(400.0 / fps / TrafficSignals.SPREAD_S)),
			"%d changes in one update at %d fps" % [most, fps])
		assert_true(worst <= TrafficSignals.SPREAD_S + 0.1 + 2.0 / fps, "%.2f s late at %d fps" % [worst, fps])
		sig.free()


func _in_step(count: int) -> Array:
	return range(count).map(func(i: int) -> Dictionary: return {"id": "j%d" % i, "position": [0, 0, 0], "offset_s": 0,
		"groups": {"e": {"kind": "vehicle", "heading": WEST}, "n": {"kind": "vehicle", "heading": SOUTH}}})


func test_blinking_in_step_is_spread_and_refreshed_once() -> void:
	# group_changed says nothing about blinks: count lamp changes and refreshes (a new due slot).
	var sig := TrafficSignals.new()
	sig.add_controllers("t", _in_step(200), Transform3D())
	var day := 1000.0
	sig.update(day)
	var most := 0
	var lamp_changes := 0
	var refreshes := 0
	for f in int(60.0 * 24.0):  # one cycle and a bit: every group flashes
		var lamps := sig._lamps.duplicate()
		var due := sig._due.duplicate()
		day += 1.0 / 24.0
		sig.update(day)
		var n := 0
		for key: String in lamps:
			n += 1 if sig._lamps[key] != lamps[key] else 0
			refreshes += 1 if sig._due[key] != due[key] else 0
		most = maxi(most, n)
		lamp_changes += n
	assert_true(lamp_changes >= 400 * 8, "the lamps blinked (%d changes)" % lamp_changes)
	assert_true(most <= ceili(400.0 / 24.0 / TrafficSignals.SPREAD_S), "%d lamp changes in one update" % most)
	assert_true(refreshes < lamp_changes * 1.3, "%d refreshes for %d lamp changes" % [refreshes, lamp_changes])
	sig.free()


func test_a_tile_leaves_and_returns_while_its_groups_are_queued() -> void:
	var sig := TrafficSignals.new()
	sig.update(1000.0)  # empty world: the first update is over
	sig.add_controllers("b", _in_step(100), Transform3D())
	var day := 1000.01
	sig.update(day)
	assert_true(sig._queue.size() > 100, "a big tile is not computed in one update (%d queued)" % sig._queue.size())
	sig.remove_tile("b")
	assert_true(sig._queue.is_empty(), "an unloaded tile leaves nothing queued")
	day += 0.01
	sig.update(day)
	sig.add_controllers("b", _in_step(100), Transform3D())
	for f in ceili((TrafficSignals.SPREAD_S + 0.05) * 60.0):
		day += 1.0 / 60.0
		sig.update(day)
	assert_true(sig._queue.is_empty(), "worked off")
	for key: String in ["b:j0.e", "b:j99.n"]:
		var sc: SignalController = sig.controllers[key.get_slice(".", 0)]
		assert_eq(sig.state_of(key), sc.state(key.get_slice(".", 1), day), key)
	sig.free()


func test_next_change_is_bounded_for_groups_that_never_change() -> void:
	var c := SignalController.from_json({"id": "x", "position": [0, 0, 0], "groups": {
		"g1": {"kind": "vehicle", "heading": 0.0}, "g2": {"kind": "vehicle", "heading": 0.3}},
		"programs": [{"id": "day", "offset_s": 0, "phases": [{"green": ["g1"], "duration_s": 30}]}]})
	assert_eq(c.state("g1", 5.0), S.GREEN, "green all the time")
	assert_eq(c.state("g2", 5.0), S.RED, "never green")
	assert_near(c.next_change("g1", 5.0), SignalController.MAX_WAIT_S, 1e-6, "bounded instead of INF")
	assert_near(c.next_change("g2", 5.0), SignalController.MAX_WAIT_S, 1e-6, "bounded instead of INF")
