# Scripted test drive on the test track with the full Jolt vehicle.
# Run headless and fast: tools/drive_test.sh
# With a display it can also save screenshots (user arg: --shots=<dir>).
extends SceneTree

const DT := 1.0 / 120.0

var _bus: BusVehicle
var _t := 0.0
var _phase := 0
var _phase_t := 0.0
var _failures := 0
var _shots := ""
var _marks := {}
var _min_up := 1.0
var _circle_points: Array[Vector3] = []


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shots="):
			_shots = a.substr(8)
	change_scene_to_file("res://main.tscn")


func _physics_process(_delta: float) -> bool:
	if _bus == null:
		var scene := current_scene
		if scene == null:
			return false
		_bus = scene.get_node("Bus")
		_bus.external_control = true
		_bus.parking_brake = false
		print("--- drive test ---")
	_t += DT
	_phase_t += DT
	_min_up = minf(_min_up, _bus.global_transform.basis.y.y)
	var v := _bus.get_speed() * 3.6
	match _phase:
		0:  # settle on the suspension
			_bus.selector = 1
			_bus.brake = 1.0
			if _phase_t > 3.0:
				var y := _bus.global_position.y
				print("settled: body origin y = %.3f m (nominal 0), pitch %.2f°, roll %.2f°" % [
					y, rad_to_deg(_bus.rotation.x), rad_to_deg(_bus.rotation.z)])
				_check(absf(y) < 0.05, "ride height within 5 cm of nominal")
				_check(absf(_bus.rotation.x) < 0.01 and absf(_bus.rotation.z) < 0.01, "bus sits level")
				_shot("01_start")
				_next()
		1:  # full throttle
			_bus.brake = 0.0
			_bus.throttle = 1.0
			if fmod(_phase_t, 4.0) < DT:
				_telemetry()
			if not _marks.has("t50") and v >= 50.0:
				_marks["t50"] = _phase_t
				print("0-50 km/h: %.1f s, gear D%d" % [_phase_t, _bus.get_gear()])
				_shot("02_50kmh")
			if v >= 70.0 or _phase_t > 40.0:
				print("reached %.1f km/h after %.1f s, z = %.0f m, x drift = %.2f m" % [
					v, _phase_t, _bus.global_position.z, _bus.global_position.x])
				_check(_marks.has("t50") and _marks.t50 < 20.0, "0-50 km/h under 20 s")
				_check(absf(_bus.global_position.x) < 1.0, "drives straight (lateral drift < 1 m)")
				_next()
		2:  # full braking
			_bus.throttle = 0.0
			_bus.brake = 1.0
			if _phase_t < DT * 1.5:
				_marks["brake_v"] = v
				_marks["brake_z"] = _bus.global_position.z
			if _bus.linear_velocity.length() < 0.05:
				var dist := absf(_bus.global_position.z - _marks.brake_z)
				print("braking from %.1f km/h: %.1f m, %.1f s, now in gear %d" % [
					_marks.brake_v, dist, _phase_t, _bus.get_gear()])
				_check(dist > 15.0 and dist < 45.0, "stopping distance from 70 km/h plausible")
				_check(_bus.get_gear() == 1, "gearbox back in 1st after stopping")
				_shot("03_stopped")
				_next()
		3:  # turn around on full lock at walking pace
			_bus.brake = 0.0
			_bus.steering = 1.0
			_bus.throttle = 0.0  # converter creep only
			if _phase_t > 3.0:
				# Path of the outer front wheel (front right when turning left).
				var info: Dictionary = _bus.get_wheel_info(1)
				_circle_points.append(_bus.to_global(info.position))
			if absf(_phase_t - 20.0) < DT * 0.5:
				# Driver's view with the wheel debug overlay.
				current_scene.get_node("Camera").mode = 1
				current_scene.get_node("HUD")._debug.visible = true
			if absf(_phase_t - 21.0) < DT * 0.5:
				_shot("05_driver_debug")
				current_scene.get_node("Camera").mode = 0
				current_scene.get_node("HUD")._debug.visible = false
			if _phase_t > 40.0:
				var d := _circle_diameter()
				print("turning circle (outer front wheel path): %.1f m at %.1f km/h" % [d, v])
				_check(d > 17.0 and d < 25.0, "turning circle 17-25 m (real 12 m bus ~21 m)")
				_shot("04_turning")
				_next()
		4:
			print("lowest body up-vector y during the run: %.3f" % _min_up)
			_check(_min_up > 0.9, "bus never tipped")
			print("DRIVE TEST ", "PASSED" if _failures == 0 else "FAILED")
			quit(1 if _failures > 0 else 0)
	return false


func _telemetry() -> void:
	var w2: Dictionary = _bus.get_wheel_info(2)
	var w0: Dictionary = _bus.get_wheel_info(0)
	print("    t=%4.1f v=%5.1f km/h body=%5.1f km/h gear=%d rpm=%4d WÜ=%s | rear: load %.1f kN slip %.3f Fx %.1f kN | front: load %.1f kN slip %.3f Fx %.1f kN" % [
		_phase_t, _bus.get_speed() * 3.6, _bus.linear_velocity.length() * 3.6, _bus.get_gear(),
		roundi(_bus.get_engine_rpm()), _bus.is_lockup_engaged(),
		w2.load / 1000.0, w2.slip_ratio, w2.force_long / 1000.0,
		w0.load / 1000.0, w0.slip_ratio, w0.force_long / 1000.0])


func _next() -> void:
	_phase += 1
	_phase_t = 0.0


func _check(ok: bool, what: String) -> void:
	print("  [%s] %s" % [" ok " if ok else "FAIL", what])
	if not ok:
		_failures += 1


func _circle_diameter() -> float:
	var min_x := INF
	var max_x := -INF
	var min_z := INF
	var max_z := -INF
	for p in _circle_points:
		min_x = minf(min_x, p.x)
		max_x = maxf(max_x, p.x)
		min_z = minf(min_z, p.z)
		max_z = maxf(max_z, p.z)
	return ((max_x - min_x) + (max_z - min_z)) * 0.5


func _shot(name: String) -> void:
	if _shots.is_empty() or DisplayServer.get_name() == "headless":
		return
	var img := root.get_viewport().get_texture().get_image()
	img.save_png("%s/%s.png" % [_shots, name])
