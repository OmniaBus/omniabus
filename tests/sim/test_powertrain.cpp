// Unit tests for the powertrain (src/sim/powertrain.{h,cpp}), driven directly
// with prescribed axle speeds instead of a vehicle model.

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <string>

#include "sim/powertrain.h"

#include "check.h"
#include "suites.h"

using namespace omnia::sim;
using namespace omnia::sim::test;

namespace {

constexpr double DT = 1.0 / 120.0;
constexpr double RPM = 2.0 * M_PI / 60.0; // rad/s per rpm
const BusParams P;
const double R = P.wheels[2].radius; // driven wheel radius

// Overall ratio (gearbox * final drive) of a forward gear, 1-based.
double gear_ratio(int gear) {
	return P.gearbox.ratios[gear - 1] * P.gearbox.final_drive;
}

// Axle speed that gives the turbine the requested rpm in a forward gear.
double axle_omega_for_turbine(double rpm, int gear) {
	return rpm * RPM / gear_ratio(gear);
}

// One simulation step in the order BusSim uses: torque first, then update.
void step(Powertrain &pt, double throttle, Selector sel, double axle_omega) {
	pt.axle_torque(throttle, axle_omega);
	pt.update(DT, throttle, sel, axle_omega);
}

// Engages Drive and holds the turbine above the light-throttle upshift point
// until 2nd gear is selected. Returns the time from engaging 1st to the upshift.
double shift_into_second(Powertrain &pt) {
	pt.update(DT, 0.0, Selector::Drive, 0.0);
	const double omega = axle_omega_for_turbine(P.gearbox.upshift_rpm_low + 100.0, 1);
	double t = 0.0;
	while (pt.gear() == 1 && t < 5.0) {
		step(pt, 0.0, Selector::Drive, omega);
		t += DT;
	}
	return t;
}

void test_initial_state() {
	std::printf("initial state\n");
	Powertrain pt(P);
	check(pt.gear() == 0 && !pt.lockup(), "starts in neutral, lock-up open");
	check_near(pt.engine_rpm(), P.engine.idle_rpm, 1e-9, "starts at idle speed");
	check(pt.axle_torque(1.0, 0.0) == 0.0, "no axle torque in neutral at standstill");
	check(pt.axle_torque(1.0, 10.0) == 0.0, "no axle torque in neutral while rolling");
	check_near(pt.axle_inertia(), P.gearbox.output_inertia, 1e-12, "only gearbox output inertia in neutral");
}

void test_converter_stall() {
	std::printf("converter at standstill\n");
	const ConverterParams &c = P.converter;
	const double we = P.engine.idle_rpm * RPM;
	// update() before any axle_torque() leaves the engine exactly at idle.
	Powertrain d(P);
	d.update(DT, 0.0, Selector::Drive, 0.0);
	check(d.gear() == 1, "Drive engages 1st gear");
	const double td = d.axle_torque(0.0, 0.0);
	const double pump = c.capacity * we * we;
	const double expect_d = pump * c.stall_torque_ratio * gear_ratio(1) * P.gearbox.efficiency;
	check(d.speed_ratio() == 0.0, "speed ratio 0 at standstill");
	check_near(td, expect_d, 1e-12 * expect_d, "creep torque = pump torque * stall ratio * gear ratio * efficiency");
	check(td > 1.5 * pump * gear_ratio(1) * P.gearbox.efficiency, "converter multiplies torque at stall");

	Powertrain r(P);
	r.update(DT, 0.0, Selector::Reverse, 0.0);
	check(r.gear() == -1, "Reverse engages reverse gear");
	const double tr = r.axle_torque(0.0, 0.0);
	const double expect_r = -pump * c.stall_torque_ratio * P.gearbox.reverse_ratio * P.gearbox.final_drive *
			P.gearbox.efficiency;
	check(tr < 0.0, "reverse gives negative axle torque");
	check_near(tr, expect_r, 1e-12 * std::abs(expect_r), "reverse creep torque from converter formula");
}

void test_direction_changes() {
	std::printf("selector direction changes\n");
	Powertrain pt(P);
	pt.update(DT, 0.0, Selector::Reverse, 0.0);
	pt.update(DT, 0.0, Selector::Drive, -1.5 / R);
	check(pt.gear() == -1, "Drive ignored while rolling backwards at 1.5 m/s");
	pt.update(DT, 0.0, Selector::Drive, -0.5 / R);
	check(pt.gear() == 1, "Drive accepted while rolling backwards at 0.5 m/s");
	pt.update(DT, 0.0, Selector::Reverse, 1.5 / R);
	check(pt.gear() == 1, "Reverse ignored while rolling forward at 1.5 m/s");
	pt.update(DT, 0.0, Selector::Reverse, 0.5 / R);
	check(pt.gear() == -1, "Reverse accepted while rolling forward at 0.5 m/s");
	pt.update(DT, 0.0, Selector::Neutral, -5.0 / R);
	check(pt.gear() == 0, "Neutral is always accepted");
}

void test_reverse() {
	std::printf("reverse gear\n");
	// Rolling backwards at 0.5 m/s in R: torque points backwards and follows the
	// reverse ratio of the parameters (a package may set its own).
	auto torque_with = [](double reverse_ratio, double throttle, double speed = 0.5) {
		BusParams p;
		p.gearbox.reverse_ratio = reverse_ratio;
		Powertrain pt(p);
		pt.update(DT, 0.0, Selector::Reverse, 0.0);
		return pt.axle_torque(throttle, -speed / R);
	};
	const double t4 = torque_with(4.0, 1.0);
	const double t6 = torque_with(6.0, 1.0);
	check(t4 < 0.0 && t6 < 0.0, "throttle in R gives negative (backward) axle torque");
	check(std::abs(t6) > std::abs(t4), "a higher reverse ratio gives more axle torque");
	check_near(torque_with(6.0, 1.0, 0.0) / torque_with(4.0, 1.0, 0.0), 6.0 / 4.0, 1e-9,
			"at standstill the backward torque is proportional to the reverse ratio");
	Powertrain open(P), shut(P);
	open.update(DT, 0.0, Selector::Reverse, 0.0);
	shut.update(DT, 0.0, Selector::Reverse, 0.0);
	for (int i = 0; i < 240; ++i) {
		step(open, 1.0, Selector::Reverse, 0.0);
		step(shut, 0.0, Selector::Reverse, 0.0);
	}
	check(open.engine_rpm() > shut.engine_rpm() + 100.0 && open.axle_torque(1.0, 0.0) < shut.axle_torque(0.0, 0.0),
			"throttle in R raises engine speed and the backward torque");
	check_near(P.gearbox.reverse_ratio, 4.0, 0.0, "built-in default reverse ratio is 4.0");

	// Lock-up never closes in reverse (gear -1 < lockup_min_gear); the engine is driven by the converter.
	Powertrain pt(P);
	pt.update(DT, 0.0, Selector::Reverse, 0.0);
	for (int i = 0; i < 600; ++i) {
		step(pt, 1.0, Selector::Reverse, -3.0 / R);
	}
	check(pt.gear() == -1 && !pt.lockup(), "stays in R with the lock-up open");

	// Reverse speed limiter (lower than the forward one).
	const double vr = P.gearbox.max_reverse_speed;
	check(vr < P.gearbox.max_speed, "reverse limit below the forward limit");
	Powertrain lim(P);
	lim.update(DT, 0.0, Selector::Reverse, 0.0);
	lim.axle_torque(1.0, -(vr - 1.0) / R);
	const double faded = lim.engine_torque();
	lim.axle_torque(0.5, 0.0);
	check_near(faded, lim.engine_torque(), 1e-9, "throttle halved 1 m/s below the reverse limit");
	lim.axle_torque(0.0, 0.0);
	const double closed = lim.engine_torque();
	lim.axle_torque(1.0, -vr / R);
	check_near(lim.engine_torque(), closed, 1e-9, "full throttle at the reverse limit acts like closed throttle");
	// Forward gear is not affected by the reverse limit.
	Powertrain fwd(P);
	fwd.update(DT, 0.0, Selector::Drive, 0.0);
	fwd.axle_torque(1.0, vr / R);
	fwd.axle_torque(0.0, vr / R);
	const double fwd_closed = fwd.engine_torque();
	fwd.axle_torque(1.0, vr / R);
	check(fwd.engine_torque() > fwd_closed + 1.0, "forward throttle still works at the reverse limit speed");
}

void test_governor() {
	std::printf("rated speed governor\n");
	Powertrain pt(P);
	double max_rpm = 0.0;
	for (double t = 0.0; t < 5.0; t += DT) {
		step(pt, 1.0, Selector::Neutral, 0.0);
		max_rpm = std::max(max_rpm, pt.engine_rpm());
	}
	std::printf("    free revving: max %.0f rpm, final %.0f rpm\n", max_rpm, pt.engine_rpm());
	// Fuel is cut above governor_rpm; one 120 Hz step near 2300 rpm adds
	// at most ~25 rpm (470 N*m / 1.5 kg*m^2), so 50 rpm overshoot is ample.
	check(max_rpm < P.engine.governor_rpm + 50.0, "free-revving engine stays at the governed speed");
	check_near(pt.engine_rpm(), P.engine.governor_rpm, 50.0, "engine settles at the governed speed");
}

void test_speed_limiter() {
	std::printf("speed limiter\n");
	const double vmax = P.gearbox.max_speed;
	Powertrain pt(P);
	pt.update(DT, 0.0, Selector::Drive, 0.0);
	// The limiter fades the throttle over the last 2 m/s: 1 m/s below the
	// limit, full throttle must act like half throttle.
	pt.axle_torque(1.0, (vmax - 1.0) / R);
	const double faded = pt.engine_torque();
	pt.axle_torque(0.5, 0.0);
	check_near(faded, pt.engine_torque(), 1e-9, "throttle halved 1 m/s below the limit");
	pt.axle_torque(0.0, 0.0);
	const double closed = pt.engine_torque();
	check(pt.axle_torque(1.0, vmax / R) <= 0.0, "no drive torque at the limit (converter)");
	check_near(pt.engine_torque(), closed, 1e-9, "full throttle at the limit acts like closed throttle");
	check(pt.axle_torque(1.0, (vmax + 2.0) / R) <= 0.0, "no drive torque above the limit");
}

void test_upshift_interval() {
	std::printf("upshift timing\n");
	Powertrain pt(P);
	const double t = shift_into_second(pt);
	std::printf("    upshift after %.3f s\n", t);
	check(pt.gear() == 2, "upshifts to 2nd above the upshift point");
	check(t >= P.gearbox.min_upshift_interval - 1e-9 && t <= P.gearbox.min_upshift_interval + 2.0 * DT,
			"upshift waits for min_upshift_interval");
	check(!pt.lockup(), "lock-up open right after the shift");
}

void test_first_gear_drop() {
	std::printf("drop to 1st near standstill\n");
	const double v_first = P.gearbox.first_gear_speed;
	Powertrain a(P);
	shift_into_second(a);
	// Right after an upshift a regular downshift is blocked by min_downshift_interval.
	step(a, 0.0, Selector::Drive, (v_first + 0.5) / R);
	check(a.gear() == 2, "stays in 2nd above first_gear_speed right after a shift");
	Powertrain b(P);
	shift_into_second(b);
	step(b, 0.0, Selector::Drive, (v_first - 0.5) / R);
	check(b.gear() == 1, "drops to 1st immediately below first_gear_speed");
}

void test_lockup() {
	std::printf("lock-up clutch\n");
	const ConverterParams &c = P.converter;
	// 1st gear: never locks, even far above the engage speed.
	Powertrain first(P);
	first.update(DT, 1.0, Selector::Drive, 0.0);
	for (double t = 0.0; t < 3.0; t += DT) {
		step(first, 1.0, Selector::Drive, axle_omega_for_turbine(c.lockup_engage_turbine_rpm + 400.0, 1));
	}
	check(first.gear() == 1 && !first.lockup(), "no lock-up in 1st gear");

	Powertrain pt(P);
	shift_into_second(pt);
	const double unlocked_inertia = pt.axle_inertia();
	// Below the engage speed (and above the full-throttle downshift point).
	for (double t = 0.0; t < 2.0; t += DT) {
		step(pt, 1.0, Selector::Drive, axle_omega_for_turbine(c.lockup_engage_turbine_rpm - 50.0, 2));
	}
	check(pt.gear() == 2 && !pt.lockup(), "no lock-up below lockup_engage_turbine_rpm");
	const double engage_rpm = c.lockup_engage_turbine_rpm + 100.0;
	step(pt, 1.0, Selector::Drive, axle_omega_for_turbine(engage_rpm, 2));
	check(pt.gear() == 2 && pt.lockup(), "lock-up closes in 2nd above lockup_engage_turbine_rpm");
	check_near(pt.engine_rpm(), engage_rpm, 1e-6, "engine snaps to turbine speed on engagement");
	step(pt, 1.0, Selector::Drive, axle_omega_for_turbine(engage_rpm + 50.0, 2));
	check_near(pt.engine_rpm(), engage_rpm + 50.0, 1e-6, "locked engine follows turbine speed");
	check(pt.speed_ratio() == 1.0, "speed ratio 1 when locked");

	const double expect = P.gearbox.output_inertia + P.engine.inertia * gear_ratio(2) * gear_ratio(2);
	check_near(pt.axle_inertia(), expect, 1e-9, "locked axle inertia includes engine * ratio^2");
	check(pt.axle_inertia() > 10.0 * unlocked_inertia, "lock-up raises axle inertia");

	// Locked: drive torque is engine torque through the gearbox, no multiplication.
	const double tq = pt.axle_torque(1.0, axle_omega_for_turbine(engage_rpm + 50.0, 2));
	check_near(tq, pt.engine_torque() * gear_ratio(2) * P.gearbox.efficiency, 1e-9,
			"locked axle torque = engine torque * ratio * efficiency");
	check(pt.axle_torque(1.0, P.gearbox.max_speed / R) < 0.0, "speed limiter leaves only engine drag when locked");

	// Engine below the release speed opens the clutch again (the turbine
	// speed is still above the closed-throttle downshift point).
	Powertrain rel = pt;
	step(rel, 0.0, Selector::Drive, axle_omega_for_turbine(c.lockup_release_rpm - 50.0, 2));
	check(!rel.lockup(), "lock-up opens below lockup_release_rpm");
}

void test_determinism() {
	std::printf("determinism\n");
	Powertrain a(P), b(P);
	int mismatches = 0;
	int max_gear = 0;
	for (int i = 0; i < 1200; ++i) {
		const double t = i * DT;
		const double throttle = 0.5 + 0.5 * std::sin(1.3 * t);
		const double omega = 45.0 * std::pow(std::sin(M_PI * t / 10.0), 2);
		const double ta = a.axle_torque(throttle, omega);
		const double tb = b.axle_torque(throttle, omega);
		a.update(DT, throttle, Selector::Drive, omega);
		b.update(DT, throttle, Selector::Drive, omega);
		if (ta != tb || a.engine_rpm() != b.engine_rpm() || a.gear() != b.gear() || a.lockup() != b.lockup()) {
			++mismatches;
		}
		max_gear = std::max(max_gear, a.gear());
	}
	check(max_gear >= 3, "scripted sequence shifts through several gears");
	check(mismatches == 0, "two instances give bit-identical torque, rpm, gear and lock-up");
}

} // namespace

// Sound telemetry: fuel after the governors, pump and axle torque of the last step, turbine speed.
void test_sound_accessors() {
	std::printf("sound telemetry\n");
	Powertrain d(P);
	d.update(DT, 0.0, Selector::Drive, 0.0);
	const double t = d.axle_torque(0.0, 0.0);
	check_near(d.last_axle_torque(), t, 1e-12, "last_axle_torque = the returned torque");
	check(d.pump_torque() > 0.0, "the converter loads the idling engine at a standstill");
	check_near(d.fuel(), 0.0, 1e-12, "no throttle at idle speed: no extra fuel");
	d.axle_torque(0.6, 0.0);
	check_near(d.fuel(), 0.6, 1e-12, "fuel = throttle below the governed speed");
	check_near(d.pedal(), 0.6, 1e-12, "pedal = throttle below the governed speed");
	check_near(d.turbine_rpm(10.0), 10.0 * gear_ratio(1) / RPM, 1e-9, "turbine rpm in 1st");
	double peak = 0.0;
	for (const auto &pt : P.engine.full_load) {
		peak = std::max(peak, pt.second);
	}
	check_near(d.peak_torque(), peak, 1e-12, "peak torque from the full-load curve");
	Powertrain n(P);
	n.update(DT, 0.0, Selector::Neutral, 0.0);
	n.axle_torque(1.0, 0.0);
	check(n.last_axle_torque() == 0.0 && n.fuel() == 1.0, "neutral: full fuel, no axle torque");
}

void run_powertrain_tests() {
	test_sound_accessors();
	test_initial_state();
	test_converter_stall();
	test_direction_changes();
	test_reverse();
	test_governor();
	test_speed_limiter();
	test_upshift_interval();
	test_first_gear_drop();
	test_lockup();
	test_determinism();
}
