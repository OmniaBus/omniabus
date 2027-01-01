# Drives the bus along route 0 of the loaded tile with a simple autopilot
# (steers at a point ahead on the lane, speed control with curve braking).
# Headless: checks the whole line is drivable. With "--views=<dir>" on a display it
# instead teleports the bus to a few stops and saves screenshots.
# VIEW_SEQ=<n> saves n consecutive frames per view while the bus creeps forward by
# VIEW_STEP metres (default 0.25) per frame — flicker/aliasing shows up best that way.
# A line start (OMNIABUS_START=line:…) runs the passenger service: the autopilot stops at every stop
# somebody wants, asks the package for the doors and waits for the exchange and the departure time
# (at most SERVE_WAIT); at the end no such stop may be missed. Just after a bend the bus may still be
# too far beside the lane at the pole: it then rolls on to the end of the stop's zone. Not in the zone
# by then, the stop is reported (name, distance, lateral offset), the run goes on and counts as failed.
# ROUTE_SERVE=0: drive through.
# Run via tools/route_drive_test.sh
extends SceneTree

const DT := 1.0 / 120.0
const LOOKAHEAD_MIN := 6.0  # m, look closer at low speed so tight bends are not cut
const LOOKAHEAD_MAX := 14.0
const CRUISE := 35.0 / 3.6  # m/s
const FRONT_AXLE := 3.26  # m ahead of the bus's middle (src/sim/bus_params.h)
const MAX_STEER := 0.8  # rad at full lock
const CORNER_RADIUS := 7.0  # m: the tightest circle the bus's middle can drive (6.3 m at full lock) and some room
const CORNER_MIN := deg_to_rad(20.0)  # a smaller bend between two points is no corner
const CORNER_REACH := 12.0  # m before and after a corner at most
const LATERAL_ACCEL := 1.6  # m/s^2, comfortable curve speed
const TIMEOUT := 40.0 * 60.0  # s simulated
const STUCK_TIME := 60.0  # s at a standstill while it should drive
const SERVE_WAIT := 60.0  # s after the exchange, for a departure time that is still to come
const DOORS_TIME := 15.0  # s: doors that take longer to open or close are a failure
const APPROACH_DECEL := 0.8  # m/s^2 towards a stop
const CREEP := 0.7  # m/s at a stop's pole, until the bus is in the stop's zone

var _bus: BusVehicle
var _pts: PackedVector3Array
var _cum: PackedFloat32Array  # distance along the route at each point
var _idx := 0
var _t := 0.0
var _max_err := 0.0
var _min_up := 1.0
var _min_up_at := 0.0
var _max_speed := 0.0
var _last_report := 0.0
var _views := ""
var _watch := false  # real time on a display, for people to watch
var _views_at: Array = []  # route distances (m) for extra views
var _view_list: Array = []
var _route_end := "end"  # store starts: "open" until the tile ahead joins
var _view_t := 0.0
var _view_frame := 0
var _service: Node  # PassengerService (untyped: its autoloads are unknown while this script compiles); null: no line start, or ROUTE_SERVE=0
var _crowd: Node  # PassengerCrowd beside it
var _most_inside := 0  # people drawn inside at the same time
var _stuck_t := 0.0
var _stop_t := 0.0  # s at the current stop in the current phase
var _closing := false  # the run is over, the doors are still open
var _shut := -1  # stop whose doors were asked to close
var _serve_error := ""
var _missed := PackedInt32Array()  # wanted stops whose zone the bus drove past without getting into it
var _report: RunReport
var _perf := {}  # ROUTE_PERF=1 with --watch: frame times per 5 s window
var _perf_last_us := 0


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a == "--watch":
			_watch = true
		elif a.begins_with("--views="):
			_views = a.substr(8)
		elif a.begins_with("--at="):
			for v in a.substr(5).split(","):
				_views_at.append(float(v))
	change_scene_to_file("res://linz.tscn")


func _setup() -> bool:
	var scene := current_scene
	if scene == null or not scene.has_node("TileWorld"):
		return false
	var world := scene.get_node("TileWorld")
	if world.loading:
		return false  # a store start (OMNIABUS_START) loads in the background
	if world.tile.is_empty():
		push_error("tile not loaded")
		quit(2)
		return false
	_bus = scene.get_node("Bus")
	_bus.external_control = true
	_bus.parking_brake = false
	if _watch:
		var banner := Label.new()
		banner.text = "AUTOPILOT – %s" % world.tile.routes[0].get("name", "")
		banner.add_theme_font_size_override("font_size", 22)
		banner.add_theme_color_override("font_outline_color", Color.BLACK)
		banner.add_theme_constant_override("outline_size", 8)
		banner.position = Vector2(320, 20)
		var layer := CanvasLayer.new()
		layer.add_child(banner)
		scene.add_child(layer)
	_bus.selector = 1
	var route: Dictionary = world.tile.routes[0]
	var d := _build_path(route)
	# A store start streams: the route grows when the next tile joins (same start, same distances).
	if world.has_signal("route_changed"):
		world.route_changed.connect(func() -> void:
			if not world.tile.routes.is_empty():
				_route_end = str(world.tile.routes[0].get("end", "end"))
				print("route extended: %.0f m (%s)" % [_build_path(world.tile.routes[0]), _route_end]))
	_route_end = str(route.get("end", "end"))
	print("route %s: %.0f m, %d points" % [route.name, d, _pts.size()])
	if OS.get_environment("ROUTE_SERVE") != "0" and _views.is_empty():
		_service = world.get_node_or_null("Service")
		if _service:
			_service.run_finished.connect(func(r: RunReport) -> void: _report = r)
			_crowd = world.get_node_or_null("PassengerCrowd")
	if not _views.is_empty():
		if _views_at.is_empty():
			var stops_to_view := [3, 6, 8, 11]
			if OS.has_environment("VIEW_STOPS"):
				stops_to_view = Array(OS.get_environment("VIEW_STOPS").split(",")).map(func(x): return int(x))
			for s in stops_to_view:
				_view_list.append(world.tile.stops[route.stops[s]])
		for at in _views_at:
			var i := 0
			while i < _cum.size() - 1 and _cum[i] < at:
				i += 1
			_view_list.append({"name": "at_%dm" % int(at), "position": [_pts[i].x, _pts[i].y, _pts[i].z]})
	return true


## Lane-shifted route points resampled to <= 2 m into _pts/_cum (rebuilt when the route grows).
## Returns the length.
func _build_path(route: Dictionary) -> float:
	_pts = PackedVector3Array()
	_cum = PackedFloat32Array()
	# OSM route points can be 100 m apart on straight roads: resample to <= 2 m so the
	# nearest point is a good measure of the lateral error.
	# Drive in the lane: shift each OSM point by its lane offset (right of the centre line),
	# then resample to <= 2 m so the nearest point is a good measure of the lateral error.
	var src: Array = route.points
	var offs: Array = route.lane_offsets
	var lane := PackedVector3Array()
	for i in src.size():
		var a: Array = src[maxi(i - 1, 0)]
		var b: Array = src[mini(i + 1, src.size() - 1)]
		var fwd := Vector3(b[0] - a[0], 0.0, b[2] - a[2]).normalized()
		lane.append(Vector3(src[i][0], src[i][1], src[i][2]) + fwd.cross(Vector3.UP) * float(offs[i]))
	lane = round_corners(lane)
	var d := 0.0
	for i in lane.size():
		var v := lane[i]
		if i == 0:
			_pts.append(v)
			_cum.append(0.0)
			continue
		var prev := _pts[_pts.size() - 1]
		var seg := Vector2(v.x - prev.x, v.z - prev.z).length()
		var n := maxi(1, ceili(seg / 2.0))
		for k in range(1, n + 1):
			_pts.append(prev.lerp(v, float(k) / n))
			d += seg / n
			_cum.append(d)
	_idx = mini(_idx, _pts.size() - 1)
	return d


## `line` with its corners rounded. OSM joins two streets in one point; following that, the bus starts to
## turn in the middle of the junction and swings over the far kerb. A driver turns in before it: around
## each corner the line becomes a curve of about CORNER_RADIUS, touching both legs.
static func round_corners(line: PackedVector3Array) -> PackedVector3Array:
	var out := line.duplicate()
	var i := 1
	while i < out.size() - 1:
		var c := out[i]
		var turn := _bend(out[i - 1], c, out[i + 1])
		if turn < CORNER_MIN:
			i += 1
			continue
		var reach := minf(CORNER_RADIUS * tan(minf(turn, 3.0) / 2.0), CORNER_REACH)
		var before := i - 1
		var a := c
		var left := reach
		while before >= 0:  # back along the line by `reach`
			var leg := a.distance_to(out[before])
			if leg > left:
				a = a.lerp(out[before], left / leg)
				break
			left -= leg
			a = out[before]
			before -= 1
		var after := i + 1
		var b := c
		left = reach
		while after < out.size():
			var leg := b.distance_to(out[after])
			if leg > left:
				b = b.lerp(out[after], left / leg)
				break
			left -= leg
			b = out[after]
			after += 1
		var curve := PackedVector3Array()
		var n := maxi(4, ceili(2.0 * reach))
		for k in n + 1:
			var t := float(k) / n
			curve.append(a.lerp(c, t).lerp(c.lerp(b, t), t))
		out = out.slice(0, before + 1) + curve + out.slice(after)
		i = before + 1 + curve.size()
	return out


## Angle (rad, 0 = straight on) between a-b and b-c seen from above.
static func _bend(a: Vector3, b: Vector3, c: Vector3) -> float:
	var u := Vector2(b.x - a.x, b.z - a.z)
	var v := Vector2(c.x - b.x, c.z - b.z)
	return 0.0 if u.length() < 0.01 or v.length() < 0.01 else absf(u.angle_to(v))


## ROUTE_PERF=1 (with --watch, real time on a display): every 5 s the mean and worst frame
## interval, frames over 50 ms, GPU and physics time and the streaming state.
func _process(_delta: float) -> bool:
	if not _watch or not OS.has_environment("ROUTE_PERF") or _bus == null:
		return false
	var now := Time.get_ticks_usec()
	if _perf_last_us == 0:
		RenderingServer.viewport_set_measure_render_time(root.get_viewport_rid(), true)
		_perf_last_us = now
		_perf = {"start": now, "n": 0, "sum": 0.0, "max": 0.0, "slow": 0, "gpu": 0.0, "phys": 0.0}
		return false
	var ms := (now - _perf_last_us) / 1000.0
	_perf_last_us = now
	_perf.n += 1
	_perf.sum += ms
	_perf.max = maxf(_perf.max, ms)
	_perf.slow += 1 if ms > 50.0 else 0
	_perf.gpu += RenderingServer.viewport_get_measured_render_time_gpu(root.get_viewport_rid())
	_perf.phys += Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0
	if now - int(_perf.start) >= 5000000:
		var st: Dictionary = current_scene.get_node("TileWorld").stream_status()
		print("perf %5.0f m  %4.1f km/h  %5.1f fps  frame mean %5.1f max %6.1f ms  >50 ms %3d  gpu %5.1f  phys %5.1f  %s" % [
			_cum[_idx], _bus.linear_velocity.length() * 3.6, _perf.n / ((now - int(_perf.start)) / 1e6),
			_perf.sum / _perf.n, _perf.max, _perf.slow, _perf.gpu / _perf.n, _perf.phys / _perf.n,
			"downloading %d" % st.tiles if st.downloading else ""])
		_perf = {"start": now, "n": 0, "sum": 0.0, "max": 0.0, "slow": 0, "gpu": 0.0, "phys": 0.0}
	return false


func _physics_process(_delta: float) -> bool:
	if _bus == null and not _setup():
		return false
	if not _views.is_empty():
		_do_views()
		return false
	_t += DT
	var pos := _bus.global_position
	# Advance along the route to the closest point (search a window ahead).
	var best := _idx
	var best_d := INF
	for i in range(_idx, mini(_idx + 40, _pts.size())):
		var dd := Vector2(_pts[i].x - pos.x, _pts[i].z - pos.z).length()
		if dd < best_d:
			best_d = dd
			best = i
	_idx = best
	_max_err = maxf(_max_err, best_d)
	if _bus.global_transform.basis.y.y < _min_up:
		_min_up = _bus.global_transform.basis.y.y
		_min_up_at = _cum[_idx]
	var speed := _bus.linear_velocity.length()
	_max_speed = maxf(_max_speed, speed)

	if not _serve_error.is_empty():
		_finish(false, _serve_error)
		return false
	if _t > TIMEOUT:  # before _serve: an exchange that never ends holds the bus there
		_finish(false, "aborted: not at the end after %.0f s, at %.0f m, at stop %d" % [_t, _cum[_idx], _service.at_stop if _service else -1])
		return false
	if _crowd:
		_most_inside = maxi(_most_inside, _crowd.inside_shown())
	if _service and _serve(speed):
		return false
	var remaining := _cum[_cum.size() - 1] - _cum[_idx]
	var to_stop := _distance_to_wanted_stop()  # the last stop may be nearer to the end than that
	if remaining < 15.0 and not to_stop < 100.0:
		_bus.throttle = 0.0
		_bus.brake = 1.0
		if speed < 0.1 and _route_end != "open":  # an open end waits for the next tile to stream in
			_finish(_route_end == "end", "reached the end of the line" if _route_end == "end"
				else "route data inconsistent ahead")
		return false
	if best_d > 25.0 or _min_up < 0.7 or pos.y < -100.0:
		_finish(false, "aborted: err %.1f m, up %.2f, y %.1f, t %.0f s" % [best_d, _min_up, pos.y, _t])
		return false

	if to_stop <= 0.5 and _service.at_stop < 0 and _service.stops._front > _service.stops.zone_of(_service.next_stop).y:
		_miss(_service.next_stop, to_stop)
		return false

	_stuck_t = _stuck_t + DT if speed < 0.1 else 0.0
	if _stuck_t > STUCK_TIME:
		_finish(false, "stuck at %.0f m, at %s: something is in the way (ROUTE_TRACE shows what)" % [_cum[_idx], pos.snapped(Vector3.ONE * 0.1)])
		return false

	# The front wheels point at the target LOOKAHEAD metres ahead of the bus's middle: so the front end
	# follows the lane through a tight bend (the door stands right just after it), the rear cuts in.
	var lookahead := clampf(5.0 + 0.9 * speed, LOOKAHEAD_MIN, LOOKAHEAD_MAX)
	var target_d := _cum[_idx] + lookahead
	var j := _idx
	while j < _pts.size() - 1 and _cum[j] < target_d:
		j += 1
	var local := _bus.to_local(_pts[j])
	var forward_dist := -local.z - FRONT_AXLE
	var alpha := atan2(-local.x, maxf(forward_dist, 0.1))  # positive = target to the left
	_bus.steering = clampf(alpha / MAX_STEER, -1.0, 1.0)

	# Target speed: cruise, slower in curves ahead, stop at the end.
	var v_target := CRUISE
	var k := _idx
	while k < _pts.size() - 2 and _cum[k] < _cum[_idx] + 40.0:
		var a2 := Vector2(_pts[k + 1].x - _pts[k].x, _pts[k + 1].z - _pts[k].z)
		var b2 := Vector2(_pts[k + 2].x - _pts[k + 1].x, _pts[k + 2].z - _pts[k + 1].z)
		var seg := (a2.length() + b2.length()) * 0.5
		if seg > 0.5:
			var turn := absf(a2.angle_to(b2))
			if turn > 0.01:
				var radius := seg / turn
				v_target = minf(v_target, sqrt(LATERAL_ACCEL * radius))
		k += 1
	v_target = minf(v_target, sqrt(2.0 * 1.0 * maxf(remaining - 15.0, 0.0)) + 1.0)
	v_target = maxf(v_target, 3.0)
	if to_stop < 200.0:
		v_target = minf(v_target, maxf(sqrt(2.0 * APPROACH_DECEL * maxf(to_stop, 0.0)), CREEP))
	var e := v_target - speed
	_bus.throttle = clampf(e * 0.5, 0.0, 1.0)
	_bus.brake = clampf(-e * 0.4, 0.0, 1.0)

	if OS.has_environment("ROUTE_TRACE"):
		if not _bus.contact_monitor:
			_bus.contact_monitor = true
			_bus.max_contacts_reported = 8
		var tr := OS.get_environment("ROUTE_TRACE").split(",")
		if _cum[_idx] >= float(tr[0]) and _cum[_idx] <= float(tr[1]) and fmod(_t, 0.25) < DT:
			var eul := _bus.global_transform.basis.get_euler()
			var w := []
			for wi in 4:
				var info: Dictionary = _bus.get_wheel_info(wi)
				w.append("%s%.0f" % ["" if info.grounded else "AIR:", info.load / 1000.0])
			print("    %5.0f m  %4.1f km/h  pitch %5.1f  roll %5.1f  err %.2f  steer %.2f  wheels kN %s" % [
				_cum[_idx], speed * 3.6, rad_to_deg(eul.x), rad_to_deg(eul.z), best_d, _bus.steering, w])
			var st := PhysicsServer3D.body_get_direct_state(_bus.get_rid())
			for ci in st.get_contact_count():
				var lp := st.get_contact_local_position(ci)
				var bl := _bus.to_local(lp)
				var cobj := st.get_contact_collider_object(ci) as CollisionObject3D
				if cobj == null:  # a body without a node: placed objects (ObjectLayer), structures
					print("      contact on a server body at %s  (bus frame %s)" % [lp.snapped(Vector3.ONE * 0.01), bl.snapped(Vector3.ONE * 0.01)])
					continue
				var shape_idx := st.get_contact_collider_shape(ci)
				var owner_id := cobj.shape_find_owner(shape_idx)
				var col := cobj.shape_owner_get_owner(owner_id) as CollisionShape3D
				if col and not has_meta("dumped"):
					set_meta("dumped", true)
					var faces: PackedVector3Array = (col.shape as ConcavePolygonShape3D).get_faces()
					for fi in range(0, faces.size(), 3):
						var a := col.global_transform * faces[fi]
						var b := col.global_transform * faces[fi + 1]
						var c := col.global_transform * faces[fi + 2]
						var ctr := (a + b + c) / 3.0
						if Vector2(ctr.x - lp.x, ctr.z - lp.z).length() < 3.0 and ctr.y > lp.y - 0.6:
							print("        face %s %s %s" % [a.snapped(Vector3.ONE * 0.01), b.snapped(Vector3.ONE * 0.01), c.snapped(Vector3.ONE * 0.01)])
				print("      contact on %s at world %s  (bus frame %s)  normal %s" % [col.name if col else "?",
					lp.snapped(Vector3.ONE * 0.01), bl.snapped(Vector3.ONE * 0.01),
					st.get_contact_local_normal(ci).snapped(Vector3.ONE * 0.01)])
	if _t - _last_report >= (1.0 if OS.has_environment("ROUTE_DEBUG") and _t > 25.0 else 30.0):
		_last_report = _t
		print("  t=%4.0f s  %5.0f / %5.0f m  %4.1f km/h  D%d  err %.1f m  y %.1f  idx %d  steer %.2f  vt %.1f  alpha %.2f" % [
			_t, _cum[_idx], _cum[_cum.size() - 1], speed * 3.6, _bus.get_gear(), best_d, pos.y,
			_idx, _bus.steering, v_target * 3.6, alpha])
	return false


## Metres until the front door is at the pole of the next stop somebody wants (INF: none known).
func _distance_to_wanted_stop() -> float:
	if _service == null or _service.finished or _service.flow == null:
		return INF
	var i: int = _service.next_stop
	if i >= _service.stop_count() or i in _missed or not (_service.flow.demanded(i) or _service.stops.is_last(i)):
		return INF
	var d: float = _service.stops.distance_to_next()
	return INF if is_nan(d) else d


## At a stop: holds the bus, opens the doors, waits, closes them. False while driving.
func _serve(speed: float) -> bool:
	var i: int = _service.at_stop if _service.at_stop >= 0 else _service.next_stop
	var d: float = _distance_to_wanted_stop()
	var over: bool = _service.finished and _any_door_open()  # the last stop: close up and drive on
	if _shut == i and not _any_door_open():  # served: off to the next one
		_stop_t = 0.0
		return false
	if not over and _service.at_stop < 0 and not (d < 0.5 and _service.stops.in_zone(i)):
		return false
	_bus.throttle = 0.0
	_bus.brake = 1.0
	if speed > 0.1:
		return true
	_stop_t += DT
	if over and not _closing:
		_closing = true
		_stop_t = 0.0
	if _shut == i or over:
		if fmod(_stop_t - DT, 3.0) < DT:
			_bus.request_doors(false)
		if _stop_t > DOORS_TIME:
			_serve_error = "stop %d: the doors do not close" % i
		return true
	if _service.at_stop < 0:
		if fmod(_stop_t - DT, 3.0) < DT:
			_bus.request_doors(true)
		if _stop_t > DOORS_TIME:
			_serve_error = "stop %d (%s): not served, doors open: %s" % [i, _service.stop_name(i), _any_door_open()]
		return true
	if not _service.exchange_finished():
		_stop_t = 0.0  # SERVE_WAIT counts from here
	else:
		var early: float = _service.timetable.scheduled(i) - _service.now
		if not early > 0.0 or _stop_t > SERVE_WAIT:
			print("  stop %2d %-24s at %5.0f m (pole %+.1f m)  boarded %d  aboard %d  %s" % [i, _service.stop_name(i), _cum[_idx],
				_service.track.project(_service._world.to_local(_bus.global_transform * Vector3(0.0, 0.0, _service._front_z))).m \
				- (_service.stops.pole_m[i] if not is_nan(_service.stops.pole_m[i]) else _service.stops.stop_m[i]),
				_service._exchange.boarded, _service.aboard(), Timetable.deviation_text(_service.deviation())])
			_shut = i
			_stop_t = 0.0
	return true


## A wanted stop that cannot be served: reported, and the run goes on (it fails at the end).
func _miss(i: int, d: float) -> void:
	_missed.append(i)
	print("  stop %2d %-24s at %5.0f m: NOT SERVED, the bus did not get into its zone (%+.1f m along the road, %+.2f m beside the lane, at most %.1f)" % [
		i, _service.stop_name(i), _cum[_idx], -d, _service.stops._lateral, StopService.MAX_LATERAL])


func _any_door_open() -> bool:
	return _service._doors.any(func(door: Dictionary) -> bool: return _bus.door_position(door.name) > 0.01)


## The run must be complete, every stop somebody wanted served (the start too, although leaving it is no missed
## stop), people on board from the start if any waited there, and with nobody left on board, neither counted nor drawn.
func _check_report() -> bool:
	if _report == null:
		print("service: the run did not end")
		return false
	print("service: %s" % _report.summary())
	var start: Dictionary = _report.stops[_service.stops.start_stop]
	if _report.stops.any(func(s: Dictionary) -> bool: return s.demanded and s.state != StopService.State.SERVED) \
			or (start.demanded and start.boarded == 0):
		print("service: not every stop was served, or nobody got in at the start (boarded %d)" % start.boarded)
		return false
	if _crowd == null or _most_inside == 0 or _crowd.inside_shown() > 0:
		print("passengers: %s" % ("not drawn" if _crowd == null else "at most %d drawn inside, %d at the end" % [_most_inside, _crowd.inside_shown()]))
		return false
	print("passengers: at most %d drawn inside" % _most_inside)
	return _report.complete and _report.count(StopService.State.MISSED) == 0 \
		and _report.count(StopService.State.UNAVAILABLE) == 0 and _report.doors_outside == 0 and _service.aboard() == 0


func _finish(ok: bool, msg: String) -> void:
	print(msg)
	print("physics process time (last frame): %.2f ms" % (Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0))
	print("time %.0f s (%.1f min), max lateral error %.1f m, max speed %.1f km/h, min up %.3f at %.0f m" % [
		_t, _t / 60.0, _max_err, _max_speed * 3.6, _min_up, _min_up_at])
	if not _missed.is_empty():
		print("service: %d stop(s) not reached: %s" % [_missed.size(), ", ".join(Array(_missed).map(func(i: int) -> String: return _service.stop_name(i)))])
	var pass_ := ok and _missed.is_empty() and _max_err < 6.0 and _min_up > 0.9
	if _service:
		pass_ = _check_report() and pass_
	print("ROUTE DRIVE TEST ", "PASSED" if pass_ else "FAILED")
	if _watch:
		# Leave the window open a moment so watchers see the arrival.
		await create_timer(15.0).timeout
	quit(0 if pass_ else 1)


func _do_views() -> void:
	if _view_list.is_empty():
		quit(0)
		return
	var stop: Dictionary = _view_list[0]
	if _view_t == 0.0:
		var p := Vector3(stop.position[0], stop.position[1] + 0.5, stop.position[2])
		# Face along the route at that stop.
		var best := 0
		var best_d := INF
		for i in _pts.size():
			var dd := _pts[i].distance_to(p)
			if dd < best_d:
				best_d = dd
				best = i
		var ahead := _pts[mini(best + 4, _pts.size() - 1)]
		var heading := atan2(-(ahead.x - _pts[best].x), -(ahead.z - _pts[best].z))
		_bus.global_transform = Transform3D(Basis(Vector3.UP, heading), _pts[best] + Vector3.UP * 0.4)
		_bus.linear_velocity = Vector3.ZERO
		_bus.angular_velocity = Vector3.ZERO
		_bus.brake = 1.0
	_view_t += DT
	if _view_t > 3.0:
		var seq := int(OS.get_environment("VIEW_SEQ")) if OS.has_environment("VIEW_SEQ") else 0
		var img := root.get_viewport().get_texture().get_image()
		var file := "%s/%s" % [_views, String(stop.name).replace(" ", "_").replace("ß", "ss").replace("ä", "ae").replace("ü", "ue").replace("ö", "oe")]
		file += "_%02d.png" % _view_frame if seq > 0 else ".png"
		img.save_png(file)
		print("view ", file)
		_view_frame += 1
		if _view_frame < seq:
			# Next frame of the sequence: creep forward, keep the scene otherwise frozen.
			var step := float(OS.get_environment("VIEW_STEP")) if OS.has_environment("VIEW_STEP") else 0.25
			_bus.global_position += -_bus.global_basis.z * step
			_bus.linear_velocity = Vector3.ZERO
			_bus.angular_velocity = Vector3.ZERO
			# The chase camera would lag behind the creep; move it along exactly.
			current_scene.get_node("Camera").snap()
			_view_t = 3.0 - 2.0 * DT
			return
		_view_frame = 0
		_view_list.pop_front()
		_view_t = 0.0
