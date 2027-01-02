// Headless tests for the pure C++ driving simulation (no Godot required).
// Build and run: scons tests

#include <chrono>
#include <cmath>
#include <cstdio>
#include <functional>
#include <string>
#include <vector>

#include "sim/bus_sim.h"
#include "sim/tyre.h"

#include "check.h"
#include "suites.h"

using namespace omnia::sim;
using namespace omnia::sim::test;

namespace {

// Straight-line point-mass model: static axle loads, no pitch, flat road.
struct StraightLine {
	double mass = 13000.0;
	double front_share = 0.35;
	double v = 0.0; // m/s
	double x = 0.0; // m
	double t = 0.0; // s
	BusSim sim;
	DriverInput input;

	void step(double dt = 1.0 / 120.0) {
		WheelContact c[4];
		for (int i = 0; i < 4; ++i) {
			const double share = i < 2 ? front_share : 1.0 - front_share;
			c[i].grounded = true;
			c[i].fz = 0.5 * share * mass * 9.81;
			c[i].vx = v;
		}
		sim.step(dt, input, c);
		double force = 0.0;
		for (int i = 0; i < 4; ++i) {
			force += sim.wheel(i).fx;
		}
		const BusParams &p = sim.params();
		force -= 0.5 * p.air_density * p.drag_area * v * std::abs(v);
		v += force / mass * dt;
		x += v * dt;
		t += dt;
	}

	void run_until(const std::function<bool()> &done, double timeout) {
		const double end = t + timeout;
		while (!done() && t < end) {
			step();
		}
	}
};

void test_tyre() {
	std::printf("tyre model\n");
	const TyreParams p;
	check(std::abs(magic_formula(0.0, p.bx, p.cx, p.mu, p.ex)) < 1e-12, "no force at zero slip");
	double peak = 0.0, peak_x = 0.0;
	for (double x = 0.0; x < 1.0; x += 0.001) {
		const double f = magic_formula(x, p.bx, p.cx, p.mu, p.ex);
		if (f > peak) {
			peak = f;
			peak_x = x;
		}
	}
	check(std::abs(peak - p.mu) < 0.01, "peak friction equals mu");
	check(peak_x > 0.05 && peak_x < 0.2, "peak slip ratio between 5 % and 20 %");
	const TyreForces f = tyre_forces(p, 10000.0, 0.5, 0.3);
	check(std::hypot(f.fx, f.fy) <= p.mu * 10000.0 + 1e-6, "combined force inside friction circle");
	check(tyre_forces(p, 10000.0, 0.0, 0.05).fy < 0.0, "positive slip angle gives force to the right");
}

void test_idle() {
	std::printf("idle in neutral\n");
	StraightLine s;
	s.input.selector = Selector::Neutral;
	s.run_until([] { return false; }, 5.0);
	const double rpm = s.sim.powertrain().engine_rpm();
	std::printf("    engine %.0f rpm\n", rpm);
	check(rpm > 550.0 && rpm < 650.0, "engine idles at ~600 rpm");
	check(std::abs(s.v) < 1e-6, "bus does not move in neutral");
}

void test_acceleration_and_top_speed() {
	std::printf("full-throttle acceleration\n");
	StraightLine s;
	s.input.selector = Selector::Drive;
	s.input.throttle = 1.0;
	s.run_until([&] { return s.v >= 50.0 / 3.6; }, 60.0);
	const double t50 = s.t;
	std::printf("    0-50 km/h in %.1f s over %.0f m, gear %d\n", t50, s.x, s.sim.powertrain().gear());
	check(t50 > 8.0 && t50 < 20.0, "0-50 km/h between 8 and 20 s (13 t city bus)");

	int max_gear = 0;
	s.run_until([&] { max_gear = std::max(max_gear, s.sim.powertrain().gear()); return false; }, 60.0);
	const double vmax = s.v * 3.6;
	std::printf("    after 60 s more: %.1f km/h, gear %d, %.0f rpm, lock-up %d\n", vmax,
			s.sim.powertrain().gear(), s.sim.powertrain().engine_rpm(), s.sim.powertrain().lockup());
	check(vmax > 75.0 && vmax < 81.0, "speed limiter holds ~80 km/h");
	check(max_gear >= 5, "gearbox shifts up to at least 5th gear");
	check(s.sim.powertrain().lockup(), "lock-up clutch closed at cruising speed");
}

void test_shift_points() {
	std::printf("shift schedule consistency\n");
	const GearboxParams g;
	const EngineParams e;
	for (size_t i = 0; i + 1 < g.ratios.size(); ++i) {
		const double step = g.ratios[i + 1] / g.ratios[i];
		check(g.upshift_rpm_low * step > g.downshift_rpm_low &&
						g.upshift_rpm_high * step > g.downshift_rpm_high,
				"no hunting after upshift " + std::to_string(i + 1) + "->" + std::to_string(i + 2));
	}
	// With the converter near coupling (speed ratio ~0.85) the turbine must
	// still reach the full-throttle upshift point below the governed speed.
	check(g.upshift_rpm_high < 0.85 * e.governor_rpm, "full-throttle upshift reachable with converter slip");
}

void test_braking() {
	std::printf("full braking from 50 km/h\n");
	StraightLine s;
	s.input.selector = Selector::Drive;
	s.v = 50.0 / 3.6;
	for (int i = 0; i < 4; ++i) {
		// Start with rolling wheels.
		const_cast<WheelState &>(s.sim.wheel(i)).omega = s.v / s.sim.params().wheels[i].radius;
	}
	s.input.brake = 1.0;
	s.run_until([&] { return s.v <= 0.01; }, 20.0);
	std::printf("    stopped after %.1f m in %.1f s\n", s.x, s.t);
	check(s.x > 10.0 && s.x < 25.0, "stopping distance 10-25 m");
	s.run_until([] { return false; }, 5.0);
	check(std::abs(s.v) < 0.05, "stays at standstill with brake held");
}

void test_downshift_when_stopping() {
	std::printf("gear after braking from 70 km/h\n");
	StraightLine s;
	s.input.selector = Selector::Drive;
	s.input.throttle = 1.0;
	s.run_until([&] { return s.v >= 70.0 / 3.6; }, 60.0);
	const int cruise_gear = s.sim.powertrain().gear();
	s.input.throttle = 0.0;
	s.input.brake = 1.0;
	s.run_until([&] { return s.v <= 0.01; }, 20.0);
	s.run_until([] { return false; }, 0.5);
	std::printf("    gear %d at 70 km/h, gear %d after stopping\n", cruise_gear, s.sim.powertrain().gear());
	check(s.sim.powertrain().gear() == 1, "gearbox is in 1st after a full stop");
}

void test_hold_and_creep() {
	std::printf("standstill in drive\n");
	StraightLine s;
	s.input.selector = Selector::Drive;
	s.input.brake = 0.3;
	s.run_until([] { return false; }, 10.0);
	std::printf("    with 30 %% brake: v = %.4f m/s\n", s.v);
	check(std::abs(s.v) < 0.05, "30 % brake holds the bus against converter creep");
	s.input.brake = 0.0;
	s.run_until([] { return false; }, 10.0);
	std::printf("    released for 10 s: %.1f km/h\n", s.v * 3.6);
	check(s.v > 0.5 && s.v < 4.0, "bus creeps slowly when the brake is released");
}

void test_reverse() {
	std::printf("reverse\n");
	StraightLine s;
	s.input.selector = Selector::Reverse;
	s.input.throttle = 0.3;
	s.run_until([] { return false; }, 5.0);
	std::printf("    after 5 s: %.1f km/h, gear %d\n", s.v * 3.6, s.sim.powertrain().gear());
	check(s.sim.powertrain().gear() == -1, "reverse gear engaged");
	check(s.v < -0.5, "bus moves backwards");
}

void test_coasting() {
	std::printf("coasting from 60 km/h\n");
	StraightLine s;
	s.input.selector = Selector::Drive;
	s.input.throttle = 1.0;
	s.run_until([&] { return s.v >= 60.0 / 3.6; }, 60.0);
	s.input.throttle = 0.0;
	const double v0 = s.v;
	s.run_until([] { return false; }, 5.0);
	const double decel = (v0 - s.v) / 5.0;
	std::printf("    deceleration %.2f m/s^2\n", decel);
	check(decel > 0.1 && decel < 1.5, "plausible coasting deceleration");
}

// Runs a suite and returns the number of checks it made.
int run_suite(void (*suite)()) {
	const int before = checks();
	suite();
	return checks() - before;
}

void run_integration_tests() {
	test_tyre();
	test_idle();
	test_acceleration_and_top_speed();
	test_shift_points();
	test_braking();
	test_downshift_when_stopping();
	test_hold_and_creep();
	test_reverse();
	test_coasting();
}

} // namespace

int main() {
	const auto start = std::chrono::steady_clock::now();
	const struct {
		const char *name;
		void (*run)();
	} suites[] = {
		{ "integration", run_integration_tests },
		{ "tyre", run_tyre_tests },
		{ "powertrain", run_powertrain_tests },
		{ "bus sim", run_bus_sim_tests },
		{ "lua sandbox", run_lua_sandbox_tests },
		{ "bus package", run_bus_package_tests },
		{ "terrain", run_terrain_tests },
		{ "water", run_water_tests },
		{ "structures", run_structures_tests },
		{ "rail", run_rail_tests },
		{ "ground", run_ground_tests },
		{ "audio", run_audio_tests },
		{ "recordings", run_recording_tests },
		{ "launcher", run_launcher_tests },
	};
	std::vector<std::pair<const char *, int>> counts;
	for (const auto &s : suites) {
		std::printf("=== %s ===\n", s.name);
		counts.emplace_back(s.name, run_suite(s.run));
	}
	const double ms = std::chrono::duration<double, std::milli>(
			std::chrono::steady_clock::now() - start).count();

	std::printf("\n");
	for (const auto &c : counts) {
		std::printf("  %-12s %3d checks\n", c.first, c.second);
	}
	const int n = failures();
	if (n == 0) {
		std::printf("ALL TESTS PASSED (%d checks, %.0f ms)\n", checks(), ms);
	} else {
		std::printf("TESTS FAILED (%d of %d checks, %.0f ms)\n", n, checks(), ms);
	}
	return n == 0 ? 0 : 1;
}
