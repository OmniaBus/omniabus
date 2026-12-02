// Unit tests for the tyre model (src/sim/tyre.{h,cpp}).

#include <cmath>
#include <cstdio>
#include <string>

#include "sim/tyre.h"

#include "check.h"
#include "suites.h"

using namespace omnia::sim;
using namespace omnia::sim::test;

namespace {

const TyreParams P;
constexpr double FZ = 20000.0; // N, roughly one rear wheel of a laden bus

double mf_x(double slip_ratio) {
	return magic_formula(slip_ratio, P.bx, P.cx, P.mu, P.ex);
}

double mf_y(double slip_angle) {
	return magic_formula(slip_angle, P.by, P.cy, P.mu, P.ey);
}

void test_magic_formula_odd() {
	std::printf("magic formula symmetry\n");
	bool odd = true;
	for (double x = 0.0; x <= 2.0; x += 0.01) {
		// Tolerance only for libm implementations whose sin/atan are not exactly odd.
		odd = odd && std::abs(mf_x(-x) + mf_x(x)) <= 1e-15 && std::abs(mf_y(-x) + mf_y(x)) <= 1e-15;
	}
	check(odd, "f(-x) = -f(x) for slip 0..2 (both directions)");
}

void test_no_load() {
	std::printf("unloaded tyre\n");
	const TyreForces zero = tyre_forces(P, 0.0, 0.1, 0.1);
	const TyreForces negative = tyre_forces(P, -500.0, 0.1, 0.1);
	check(zero.fx == 0.0 && zero.fy == 0.0, "fz = 0 gives no force");
	check(negative.fx == 0.0 && negative.fy == 0.0, "negative fz gives no force");
}

void test_load_scaling() {
	std::printf("load scaling\n");
	// Pure slip never exceeds mu * fz, so the friction circle is not involved.
	for (double k : { 0.02, 0.1, 0.4 }) {
		const double f1 = tyre_forces(P, FZ, k, 0.0).fx;
		const double f2 = tyre_forces(P, 2.0 * FZ, k, 0.0).fx;
		check_near(f2 / f1, 2.0, 1e-12, "fx doubles with fz at slip ratio " + std::to_string(k));
	}
	const double y1 = tyre_forces(P, FZ, 0.0, 0.05).fy;
	const double y2 = tyre_forces(P, 3.0 * FZ, 0.0, 0.05).fy;
	check_near(y2 / y1, 3.0, 1e-12, "fy scales linearly with fz");
}

void test_signs() {
	std::printf("sign conventions\n");
	check(tyre_forces(P, FZ, 0.05, 0.0).fx > 0.0, "positive slip ratio (driving) gives positive fx");
	check(tyre_forces(P, FZ, -0.05, 0.0).fx < 0.0, "negative slip ratio (braking) gives negative fx");
	check(tyre_forces(P, FZ, 0.0, 0.05).fy < 0.0, "positive slip angle (patch moving left) gives fy to the right");
	check(tyre_forces(P, FZ, 0.0, -0.05).fy > 0.0, "negative slip angle gives fy to the left");
	const TyreForces pure = tyre_forces(P, FZ, 0.0, 0.0);
	check(pure.fx == 0.0 && pure.fy == 0.0, "no slip, no force");
}

void test_friction_circle() {
	std::printf("combined slip\n");
	// Both slips near their peaks: the raw sum lies far outside the circle.
	const double k = 0.12, a = 0.15;
	const double raw_x = FZ * mf_x(k), raw_y = -FZ * mf_y(a);
	check(std::hypot(raw_x, raw_y) > 1.2 * P.mu * FZ, "test case really exceeds the friction circle");
	const TyreForces f = tyre_forces(P, FZ, k, a);
	check_near(std::hypot(f.fx, f.fy), P.mu * FZ, 1e-9 * FZ, "combined force clamped exactly to mu * fz");
	check_near(std::atan2(f.fy, f.fx), std::atan2(raw_y, raw_x), 1e-12, "clamping keeps the force direction");

	// Braking while sliding left: same magnitude rule, direction preserved.
	const TyreForces g = tyre_forces(P, FZ, -0.3, -0.2);
	check_near(std::hypot(g.fx, g.fy), P.mu * FZ, 1e-9 * FZ, "clamped in the opposite quadrant too");
	check(g.fx < 0.0 && g.fy > 0.0, "opposite quadrant keeps signs");
}

void test_below_limit() {
	std::printf("forces below the limit\n");
	const TyreForces x = tyre_forces(P, FZ, 0.3, 0.0);
	check(x.fx == FZ * mf_x(0.3) && x.fy == 0.0, "pure longitudinal slip is unchanged");
	const TyreForces y = tyre_forces(P, FZ, 0.0, 0.3);
	check(y.fy == -FZ * mf_y(0.3) && y.fx == 0.0, "pure lateral slip is unchanged");
	// Small combined slip stays inside the circle and is not scaled.
	const TyreForces c = tyre_forces(P, FZ, 0.01, 0.01);
	check(std::hypot(c.fx, c.fy) < 0.5 * P.mu * FZ, "small combined slip is well inside the circle");
	check(c.fx == FZ * mf_x(0.01) && c.fy == -FZ * mf_y(0.01), "small combined slip is unchanged");
}

} // namespace

void run_tyre_tests() {
	test_magic_formula_odd();
	test_no_load();
	test_load_scaling();
	test_signs();
	test_friction_circle();
	test_below_limit();
}
