# Scripted reverse drive on the test track: R is refused without the brake and D while rolling
# backwards; R is accepted at standstill with the brake held and the throttle then drives the bus
# backwards 10 m (then full throttle: top speed in reverse is bounded; the 6 m/s limiter itself is
# covered by tests/sim/test_powertrain.cpp, the default bus is governor-limited to ~5 m/s).
# Run headless: tools/reverse_test.sh
extends SceneTree

const DT := 1.0 / 120.0

var _bus: BusVehicle
var _phase := 0
var _phase_t := 0.0
var _failures := 0
var _start := Vector3.ZERO
var _max_back := 0.0


func _initialize() -> void:
	change_scene_to_file("res://main.tscn")


func _physics_process(_delta: float) -> bool:
	if _bus == null:
		if current_scene == null:
			return false
		_bus = current_scene.get_node("Bus")
		_bus.external_control = true
		_bus.parking_brake = false
		print("--- reverse test ---")
	_phase_t += DT
	match _phase:
		0:  # settle, brake held, ask for R
			_bus.selector = 1
			_bus.brake = 1.0
			if _phase_t > 2.0:
				_bus.brake = 0.0
				_check(not _bus.request_selector(-1), "R refused without the brake held")
				_check(_bus.selector == 1, "selector stays in D after the refusal")
				_bus.brake = 1.0
				_check(_bus.request_selector(-1), "R accepted at standstill with the brake held")
				_next()
		1:
			_bus.brake = 1.0
			if _phase_t > 0.2:
				print("gear after R at standstill: %d" % _bus.get_gear())
				_check(_bus.get_gear() == -1, "R engaged at standstill with brake held")
				_start = _bus.global_position
				_next()
		2:  # throttle backwards until 10 m
			_bus.brake = 0.0
			_bus.throttle = 0.5
			var back := (_bus.global_position - _start).dot(_bus.global_transform.basis.z)
			if int(_phase_t * 10) % 20 == 0 and fmod(_phase_t, 0.1) < DT:
				print("    t=%4.1f back=%5.2f m v=%5.2f m/s gear=%d rpm=%d" % [_phase_t, back, _bus.get_speed(), _bus.get_gear(), roundi(_bus.get_engine_rpm())])
			if back >= 10.0 or _phase_t > 40.0:
				print("reversed %.1f m in %.1f s" % [back, _phase_t])
				_check(back >= 10.0, "bus reversed 10 m")
				_check(_bus.get_speed() < -0.5, "speed is negative while reversing")
				_check(not _bus.request_selector(1), "D refused while still rolling backwards")
				_check(_bus.get_gear() == -1, "gearbox stays in R")
				_next()
		3:  # full throttle: reverse speed levels off (engine governor), never above the 6 m/s limiter
			_bus.throttle = 1.0
			_max_back = maxf(_max_back, -_bus.get_speed())
			if _phase_t > 14.0:
				print("top reverse speed %.2f m/s" % _max_back)
				_check(_max_back > 4.0, "reverse speed reaches the fade zone (> 4 m/s)")
				_check(_max_back < 6.5, "reverse speed levels off below the 6 m/s limit (+margin)")
				_next()
		4:  # stop
			_bus.throttle = 0.0
			_bus.brake = 1.0
			if _phase_t > 20.0:
				_check(false, "bus stops within 20 s")
				quit(1)
			elif _bus.linear_velocity.length() < 0.05:
				_check(_bus.get_gear() == -1, "stays in R after stopping")
				print("REVERSE TEST ", "PASSED" if _failures == 0 else "FAILED")
				quit(1 if _failures > 0 else 0)
	return false


func _next() -> void:
	_phase += 1
	_phase_t = 0.0


func _check(ok: bool, what: String) -> void:
	print("  [%s] %s" % [" ok " if ok else "FAIL", what])
	if not ok:
		_failures += 1
