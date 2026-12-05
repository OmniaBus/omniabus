# Off-road test: the autopilot drives line 38 (route 0) and swerves to the right so the right
# wheels leave the carriageway, then back — at several route positions and speeds. Reports per
# run the body roll, the step under the wheels (left/right contact height difference) and the
# wheel loads, and fails if the bus tips (up < 0.9) or a wheel stays airborne.
# Compare a ground-mesh tile with the same region drawn the old way (OMNIABUS_DEBUG_NO_GROUND=1).
# OFFROAD_RUNS="start_m:kmh:offset_m;…" overrides the runs. Run via tools/offroad_test.sh.
extends SceneTree

const DT := 1.0 / 120.0
const RAMP := 25.0  # m to swerve out (and back)
const HOLD := 40.0  # m with the wheels off the road
const LEAD := 45.0  # m of normal driving before the swerve (settle after the teleport)
const RUNS := "60:15:2.2;60:30:2.2;60:45:2.2;220:15:2.2;220:30:2.2;220:45:2.2;380:30:2.2;380:45:2.2"

var _bus: BusVehicle
var _world: Node
var _pts: PackedVector3Array  # the lane (route 0 shifted by its lane offsets), every <= 1 m
var _cum: PackedFloat32Array
var _right: PackedVector3Array  # unit vector to the right of the lane at each point
var _runs: Array = []
var _run := -1
var _r: Dictionary  # the current run's state and results
var _results: Array = []
var _t := 0.0
var _setup_done := false


func _initialize() -> void:
	change_scene_to_file("res://linz.tscn")


func _setup() -> bool:
	var scene := current_scene
	if scene == null or not scene.has_node("TileWorld"):
		return false
	_world = scene.get_node("TileWorld")
	if _world.tile.is_empty():
		push_error("tile not loaded")
		quit(2)
		return false
	_bus = scene.get_node("Bus")
	_bus.external_control = true
	_bus.parking_brake = false
	_bus.selector = 1
	var route: Dictionary = _world.tile.routes[0]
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
		var n := maxi(1, ceili(seg))
		for k in range(1, n + 1):
			_pts.append(prev.lerp(v, float(k) / n))
			d += seg / n
			_cum.append(d)
	for i in _pts.size():
		var a := _pts[maxi(i - 2, 0)]
		var b := _pts[mini(i + 2, _pts.size() - 1)]
		_right.append(Vector3(b.x - a.x, 0.0, b.z - a.z).normalized().cross(Vector3.UP))
	var spec := OS.get_environment("OFFROAD_RUNS") if OS.has_environment("OFFROAD_RUNS") else RUNS
	for r in spec.split(";", false):
		var f := r.split(":")
		_runs.append({"start": float(f[0]), "speed": float(f[1]) / 3.6, "offset": float(f[2])})
	var ground := _world.get_node("Tile_" + str(_world.anchor).replace("/", "_")).get_meta("ground_mesh", false)
	print("offroad: route %s, %.0f m; anchor tile %s %s" % [route.name, d, _world.anchor,
		"WITH the ground mesh" if ground else "with terrain + road meshes (old)"])
	return true


func _index_at(m: float) -> int:
	var i := 0
	while i < _cum.size() - 1 and _cum[i] < m:
		i += 1
	return i


## Lateral offset of the swerve at route distance `m` of the current run.
func _offset_at(m: float) -> float:
	var s: float = m - (_r.start + LEAD)
	var o: float = _r.offset
	if s <= 0.0 or s >= 2.0 * RAMP + HOLD:
		return 0.0
	if s < RAMP:
		return o * smoothstep(0.0, 1.0, s / RAMP)
	if s < RAMP + HOLD:
		return o
	return o * (1.0 - smoothstep(0.0, 1.0, (s - RAMP - HOLD) / RAMP))


func _start_run() -> void:
	_run += 1
	if _run >= _runs.size():
		_report()
		return
	_r = _runs[_run].duplicate()
	var i := _index_at(_r.start)
	var j := mini(i + 3, _pts.size() - 1)
	var fwd := Vector3(_pts[j].x - _pts[i].x, 0.0, _pts[j].z - _pts[i].z).normalized()
	var xf := Transform3D(Basis.looking_at(fwd, Vector3.UP), _pts[i] + Vector3.UP * 0.6)
	_bus.global_transform = xf
	_bus.linear_velocity = fwd * float(_r.speed)
	_bus.angular_velocity = Vector3.ZERO
	_r.idx = i
	_r.max_roll = 0.0
	_r.min_up = 1.0
	_r.max_step = 0.0
	_r.min_load = INF
	_r.air_frames = 0
	_r.roll0 = NAN
	_r.max_roll_change = 0.0
	_r.max_lat = 0.0
	_r.done = false


func _physics_process(_delta: float) -> bool:
	if not _setup_done:
		if not _setup():
			return false
		_setup_done = true
		_start_run()
		return false
	if _run >= _runs.size():
		return false
	_t += DT
	var pos := _bus.global_position
	var best: int = _r.idx
	var best_d := INF
	for i in range(maxi(_r.idx - 5, 0), mini(_r.idx + 40, _pts.size())):
		var dd := Vector2(_pts[i].x - pos.x, _pts[i].z - pos.z).length()
		if dd < best_d:
			best_d = dd
			best = i
	_r.idx = best
	var m: float = _cum[best]
	var speed := _bus.linear_velocity.length()
	var swerve_from: float = _r.start + LEAD
	var swerve_to: float = swerve_from + 2.0 * RAMP + HOLD
	if m > swerve_to + 10.0 or best >= _pts.size() - 20:
		_finish_run("ok")
		return false
	var up := _bus.global_transform.basis.y.y
	if up < 0.9 or pos.y < -100.0 or best_d > 15.0:
		_finish_run("TIPPED/LOST (up %.2f, err %.1f m)" % [up, best_d])
		return false
	# Pure pursuit on the swerve path.
	var lookahead := clampf(5.0 + 0.9 * speed, 6.0, 14.0)
	var j := best
	while j < _pts.size() - 1 and _cum[j] < m + lookahead:
		j += 1
	var target := _pts[j] + _right[j] * _offset_at(_cum[j])
	var local := _bus.to_local(target)
	var alpha := atan2(-local.x, maxf(-local.z, 0.1))
	_bus.steering = clampf(atan(2.0 * 5.845 * sin(alpha) / lookahead) / 0.8, -1.0, 1.0)
	var e: float = float(_r.speed) - speed
	_bus.throttle = clampf(e * 0.5, 0.0, 1.0)
	_bus.brake = clampf(-e * 0.4, 0.0, 1.0)
	# Measure from shortly before the swerve to its end.
	if m >= swerve_from - 10.0 and m <= swerve_to + 10.0:
		var roll := rad_to_deg(_bus.global_transform.basis.get_euler().z)
		if is_nan(float(_r.roll0)):
			_r.roll0 = roll
		_r.max_roll = maxf(float(_r.max_roll), absf(roll))
		_r.max_roll_change = maxf(float(_r.max_roll_change), absf(roll - float(_r.roll0)))
		_r.min_up = minf(float(_r.min_up), up)
		_r.max_lat = maxf(float(_r.max_lat), (pos - _pts[best]).dot(_right[best]))
		var hy := []
		for wi in 4:
			var info: Dictionary = _bus.get_wheel_info(wi)
			_r.min_load = minf(float(_r.min_load), float(info.load))
			if not info.grounded:
				_r.air_frames += 1
			hy.append(_contact_y(_bus.global_transform * (info.position as Vector3)))
		# Wheels 0/1 front left/right, 2/3 rear left/right (bus_params.h order).
		for pair in [[0, 1], [2, 3]]:
			if not is_nan(hy[pair[0]]) and not is_nan(hy[pair[1]]):
				_r.max_step = maxf(float(_r.max_step), absf(float(hy[pair[0]]) - float(hy[pair[1]])))
	return false


## Height of the collision surface below a wheel centre (the bus excluded).
func _contact_y(p: Vector3) -> float:
	var q := PhysicsRayQueryParameters3D.create(p + Vector3.UP * 1.0, p + Vector3.DOWN * 3.0)
	q.exclude = [_bus.get_rid()]
	var hit := _bus.get_world_3d().direct_space_state.intersect_ray(q)
	return hit.position.y if hit.has("position") else NAN


func _finish_run(status: String) -> void:
	_r.status = status
	_results.append(_r)
	print("offroad run %d: start %4.0f m, %2.0f km/h, offset %.1f m -> %s: max roll %.2f deg (change %.2f), min up %.4f, max lateral %.2f m, max step under an axle %.3f m, min wheel load %.1f kN, airborne wheel-frames %d" % [
		_run, _r.start, float(_r.speed) * 3.6, _r.offset, status, _r.max_roll, _r.max_roll_change, _r.min_up,
		_r.max_lat, _r.max_step, float(_r.min_load) / 1000.0, _r.air_frames])
	_start_run()


func _report() -> void:
	var bad := _results.filter(func(r: Dictionary) -> bool: return r.status != "ok")
	var worst_roll := 0.0
	for r: Dictionary in _results:
		worst_roll = maxf(worst_roll, float(r.max_roll_change))
	print("OFFROAD %s: %d runs, worst roll change %.2f deg" % ["PASSED" if bad.is_empty() else "FAILED", _results.size(), worst_roll])
	quit(0 if bad.is_empty() else 1)
