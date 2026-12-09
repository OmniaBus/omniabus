# Drives the bus along route 0 of the loaded tile with a simple autopilot
# (pure-pursuit steering, speed control with curve braking).
# Headless: checks the whole line is drivable. With "--views=<dir>" on a display it
# instead teleports the bus to a few stops and saves screenshots.
# VIEW_SEQ=<n> saves n consecutive frames per view while the bus creeps forward by
# VIEW_STEP metres (default 0.25) per frame — flicker/aliasing shows up best that way.
# Run via tools/route_drive_test.sh
extends SceneTree

const DT := 1.0 / 120.0
const LOOKAHEAD_MIN := 6.0  # m, look closer at low speed so tight bends are not cut
const LOOKAHEAD_MAX := 14.0
const CRUISE := 35.0 / 3.6  # m/s
const LATERAL_ACCEL := 1.6  # m/s^2, comfortable curve speed
const TIMEOUT := 20.0 * 60.0  # s simulated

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

	var remaining := _cum[_cum.size() - 1] - _cum[_idx]
	if remaining < 15.0:
		_bus.throttle = 0.0
		_bus.brake = 1.0
		if speed < 0.1 and _route_end != "open":  # an open end waits for the next tile to stream in
			_finish(_route_end == "end", "reached the end of the line" if _route_end == "end"
				else "route data inconsistent ahead")
		return false
	if _t > TIMEOUT or best_d > 25.0 or _min_up < 0.7 or pos.y < -100.0:
		_finish(false, "aborted: err %.1f m, up %.2f, y %.1f, t %.0f s" % [best_d, _min_up, pos.y, _t])
		return false

	# Pure pursuit on the target point LOOKAHEAD metres ahead.
	var lookahead := clampf(5.0 + 0.9 * speed, LOOKAHEAD_MIN, LOOKAHEAD_MAX)
	var target_d := _cum[_idx] + lookahead
	var j := _idx
	while j < _pts.size() - 1 and _cum[j] < target_d:
		j += 1
	var local := _bus.to_local(_pts[j])
	var forward_dist := -local.z
	var alpha := atan2(-local.x, maxf(forward_dist, 0.1))  # positive = target to the left
	var wheelbase := 5.845
	var steer_angle := atan(2.0 * wheelbase * sin(alpha) / lookahead)
	_bus.steering = clampf(steer_angle / 0.8, -1.0, 1.0)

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


func _finish(ok: bool, msg: String) -> void:
	print(msg)
	print("physics process time (last frame): %.2f ms" % (Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0))
	print("time %.0f s (%.1f min), max lateral error %.1f m, max speed %.1f km/h, min up %.3f at %.0f m" % [
		_t, _t / 60.0, _max_err, _max_speed * 3.6, _min_up, _min_up_at])
	var pass_ := ok and _max_err < 6.0 and _min_up > 0.9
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
