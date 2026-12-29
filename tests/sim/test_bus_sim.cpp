// Unit tests for BusSim (src/sim/bus_sim.{h,cpp}): wheels, brakes, drive split,
// lateral forces and determinism, with prescribed or point-mass contacts.

#include <cmath>
#include <cstdio>
#include <string>

#include "sim/bus_sim.h"

#include "check.h"
#include "suites.h"

using namespace omnia::sim;
using namespace omnia::sim::test;

namespace {

constexpr double DT = 1.0 / 120.0;
constexpr double G = 9.81;
constexpr double MASS = 13000.0;
constexpr double FRONT_SHARE = 0.35;

double static_load(int wheel) {
	return 0.5 * (wheel < 2 ? FRONT_SHARE : 1.0 - FRONT_SHARE) * MASS * G;
}

// All four wheels on flat ground with static loads and the same contact velocity.
void flat_contacts(WheelContact c[4], double vx, double vy = 0.0) {
	for (int i = 0; i < 4; ++i) {
		c[i].grounded = true;
		c[i].fz = static_load(i);
		c[i].vx = vx;
		c[i].vy = vy;
	}
}

void run(BusSim &sim, const DriverInput &in, double vx, double seconds) {
	WheelContact c[4];
	flat_contacts(c, vx);
	for (double t = 0.0; t < seconds; t += DT) {
		sim.step(DT, in, c);
	}
}

// Point mass moving straight (vx) with a prescribed lateral slip velocity on
// the front axle (vy_front), like a car being steered.
struct Rig {
	BusSim sim;
	DriverInput input;
	double v = 0.0;
	double vy_front = 0.0;

	void step() {
		WheelContact c[4];
		flat_contacts(c, v);
		c[0].vy = c[1].vy = vy_front;
		sim.step(DT, input, c);
		double force = 0.0;
		for (int i = 0; i < 4; ++i) {
			force += sim.wheel(i).fx;
		}
		const BusParams &p = sim.params();
		force -= 0.5 * p.air_density * p.drag_area * v * std::abs(v);
		v += force / MASS * DT;
	}
};

void test_airborne() {
	std::printf("airborne wheels\n");
	BusSim sim;
	DriverInput in;
	in.selector = Selector::Drive;
	in.throttle = 1.0;
	WheelContact c[4];
	flat_contacts(c, 5.0, 1.0);
	for (auto &w : c) {
		w.grounded = false; // fz is set but must be ignored
	}
	bool zero = true;
	for (int n = 0; n < 120; ++n) {
		sim.step(DT, in, c);
		for (int i = 0; i < 4; ++i) {
			const WheelState &w = sim.wheel(i);
			zero = zero && w.fx == 0.0 && w.fy == 0.0 && w.slip_ratio == 0.0 && w.slip_angle == 0.0;
		}
	}
	check(zero, "ungrounded wheels produce no tyre forces");
	check(sim.wheel(2).omega > 0.0 && sim.wheel(0).omega == 0.0, "driven wheels spin up in the air, front wheels do not");
}

void test_brake_hold() {
	std::printf("service brake at standstill\n");
	BusSim sim;
	DriverInput in;
	in.selector = Selector::Drive; // converter creep pushes the rear wheels
	in.brake = 1.0;
	run(sim, in, 0.0, 2.0);
	bool still = true;
	for (int i = 0; i < 4; ++i) {
		still = still && sim.wheel(i).omega == 0.0 && sim.wheel(i).fx == 0.0;
	}
	check(still, "full brake keeps all wheels at omega 0 against idle creep");
}

void test_parking_brake() {
	std::printf("parking brake\n");
	const BusParams p;
	check(p.wheels[0].max_parking_brake_torque == 0.0 && p.wheels[2].max_parking_brake_torque > 0.0,
			"parking brake configured on the rear axle only");

	// Bus pushed at 2 cm/s in neutral: front wheels roll, rear wheels stay
	// locked (tyre torque at slip 0.01 is ~3.4 kN*m, far below 15 kN*m).
	const double push = 0.02;
	DriverInput in;
	in.parking_brake = true;
	BusSim held;
	run(held, in, push, 1.0);
	check(held.wheel(2).omega == 0.0 && held.wheel(3).omega == 0.0, "rear wheels held when pushed");
	check(held.wheel(0).omega > 0.5 * push / p.wheels[0].radius && held.wheel(1).omega > 0.5 * push / p.wheels[1].radius,
			"front wheels roll freely when pushed");
	check(held.wheel(2).fx < 0.0, "locked rear tyre resists the push");

	in.parking_brake = false;
	BusSim free;
	run(free, in, push, 1.0);
	check(free.wheel(2).omega > 0.5 * push / p.wheels[2].radius, "without parking brake the rear wheels roll");

	// Idle creep in Drive (~2.9 kN*m per rear wheel) cannot turn the held wheels.
	in.parking_brake = true;
	in.selector = Selector::Drive;
	BusSim creep;
	run(creep, in, 0.0, 3.0);
	check(creep.wheel(2).omega == 0.0 && creep.wheel(3).omega == 0.0, "parking brake holds against idle creep");
}

void test_door_hold() {
	std::printf("door interlock\n");
	Rig held, open_road;
	for (Rig *r : { &held, &open_road }) {
		r->input.selector = Selector::Drive;
		r->input.throttle = 1.0;
	}
	held.input.door_hold = true;
	for (double t = 0.0; t < 5.0; t += DT) {
		held.step();
		open_road.step();
	}
	std::printf("    full throttle 5 s: held %.2f m/s, free %.2f m/s\n", held.v, open_road.v);
	check(std::abs(held.v) < 0.01, "full throttle does not move the held bus");
	check(open_road.v > 3.0, "the same drive without the hold moves");
	check(held.sim.powertrain().engine_rpm() < 1.2 * held.sim.params().engine.idle_rpm, "the hold cuts the throttle");

	// Pushed down a slope at 2 cm/s the wheels stay locked, front and rear.
	DriverInput in;
	in.door_hold = true;
	BusSim pushed;
	run(pushed, in, 0.02, 1.0);
	check(pushed.wheel(0).omega == 0.0 && pushed.wheel(2).omega == 0.0, "the hold brakes all wheels");

	// A door opened while rolling: a firm stop, not an emergency stop.
	open_road.input.door_hold = true;
	const double before = open_road.v;
	for (double t = 0.0; t < 1.0; t += DT) {
		open_road.step();
	}
	check(before - open_road.v > 1.0 && before - open_road.v < 4.0, "rolling with an open door brakes at 1..4 m/s^2");
	open_road.input.door_hold = false;
	for (double t = 0.0; t < 3.0; t += DT) {
		open_road.step();
	}
	check(open_road.v > before, "released, the bus drives on");
}

void test_drive_split() {
	std::printf("rear-wheel drive\n");
	Rig r;
	r.input.selector = Selector::Drive;
	r.input.throttle = 1.0;
	for (double t = 0.0; t < 8.0; t += DT) {
		r.step();
	}
	const double rolling = r.sim.params().tyre.rolling_resistance * static_load(0);
	const WheelState &fl = r.sim.wheel(0), &fr = r.sim.wheel(1), &rl = r.sim.wheel(2), &rr = r.sim.wheel(3);
	std::printf("    %.1f km/h: front fx %.0f / %.0f N, rear fx %.0f / %.0f N\n", r.v * 3.6, fl.fx, fr.fx,
			rl.fx, rr.fx);
	// Front tyres only carry rolling resistance plus the small force that
	// accelerates the wheel itself (12 kg*m^2 * a / r^2, < 100 N here).
	check(fl.fx < 0.0 && fl.fx > -2.0 * rolling && fr.fx < 0.0 && fr.fx > -2.0 * rolling,
			"undriven front wheels only show rolling resistance under throttle");
	check(rl.fx > 20.0 * rolling && rr.fx > 20.0 * rolling, "rear wheels deliver the drive force");
	check(rl.fx == rr.fx, "drive torque split evenly between the rear wheels");

	const BusParams &p = r.sim.params();
	const double rear_avg = 0.5 * (rl.omega * p.wheels[2].radius + rr.omega * p.wheels[3].radius);
	check_near(r.sim.wheel_speed(), rear_avg, 1e-12, "wheel_speed() = average rear omega * radius");
	check(std::abs(r.sim.wheel_speed() - r.v) < 0.1 * r.v, "wheel_speed() close to vehicle speed under traction");
}

void test_lateral() {
	std::printf("lateral force\n");
	for (double vy : { 0.3, -0.3 }) {
		BusSim sim;
		WheelContact c[4];
		flat_contacts(c, 5.0, vy);
		sim.step(DT, DriverInput(), c);
		bool opposes = true, bounded = true;
		for (int i = 0; i < 4; ++i) {
			const double fy = sim.wheel(i).fy;
			opposes = opposes && fy * vy < 0.0;
			bounded = bounded && std::abs(fy) <= c[i].fz / G * std::abs(vy) / DT * (1.0 + 1e-12);
		}
		const std::string dir = vy > 0.0 ? "left" : "right";
		check(opposes, "lateral force opposes sliding to the " + dir);
		check(bounded, "lateral force cannot reverse sliding to the " + dir + " in one step");
	}

	// Coarse step: the unclamped tyre force would overshoot, so the clamp
	// must hold it exactly at the force that stops the slide.
	const double dt = 0.1, vy = 0.01;
	BusSim sim;
	WheelContact c[4];
	flat_contacts(c, 0.0, vy);
	sim.step(dt, DriverInput(), c);
	const double bound = c[2].fz / G * vy / dt;
	check_near(sim.wheel(2).fy, -bound, 1e-9 * bound, "clamp at a coarse step stops the slide exactly");

	// Integrated sideways slide (no forward speed) settles without changing sign.
	BusSim slide;
	double v_side = 0.5, min_v = v_side;
	for (double t = 0.0; t < 2.0; t += DT) {
		flat_contacts(c, 0.0, v_side);
		slide.step(DT, DriverInput(), c);
		double fy = 0.0;
		for (int i = 0; i < 4; ++i) {
			fy += slide.wheel(i).fy;
		}
		v_side += fy / MASS * DT;
		min_v = std::min(min_v, v_side);
	}
	std::printf("    sideways slide: %.2e m/s after 2 s, minimum %.2e m/s\n", v_side, min_v);
	check(min_v >= -1e-12, "sideways slide never reverses direction");
	check(v_side < 0.01, "sideways slide comes to rest");
}

void test_determinism() {
	std::printf("determinism\n");
	Rig a, b;
	int mismatches = 0;
	for (int n = 0; n < 1200; ++n) {
		const double t = n * DT;
		for (Rig *r : { &a, &b }) {
			r->input.selector = t < 0.5 ? Selector::Neutral : Selector::Drive;
			r->input.throttle = t < 7.0 ? 0.6 + 0.4 * std::sin(2.0 * t) : 0.0;
			r->input.brake = t < 7.0 ? 0.0 : 0.7;
			r->input.parking_brake = t > 9.5;
			r->vy_front = 0.3 * std::sin(0.8 * t);
			r->step();
		}
		bool same = a.v == b.v && a.sim.wheel_speed() == b.sim.wheel_speed() &&
				a.sim.powertrain().engine_rpm() == b.sim.powertrain().engine_rpm() &&
				a.sim.powertrain().gear() == b.sim.powertrain().gear() &&
				a.sim.powertrain().lockup() == b.sim.powertrain().lockup();
		for (int i = 0; i < 4; ++i) {
			const WheelState &wa = a.sim.wheel(i), &wb = b.sim.wheel(i);
			same = same && wa.omega == wb.omega && wa.spin_angle == wb.spin_angle &&
					wa.slip_ratio == wb.slip_ratio && wa.slip_angle == wb.slip_angle && wa.fx == wb.fx &&
					wa.fy == wb.fy;
		}
		if (!same) {
			++mismatches;
		}
	}
	std::printf("    after 10 s: %.1f km/h\n", a.v * 3.6);
	check(mismatches == 0, "two sims with the same 10 s input stay bit-identical");
}

} // namespace

void run_bus_sim_tests() {
	test_airborne();
	test_brake_hold();
	test_parking_brake();
	test_door_hold();
	test_drive_split();
	test_lateral();
	test_determinism();
}
