#include "tyre.h"

#include <cmath>

namespace omnia::sim {

double magic_formula(double x, double b, double c, double d, double e) {
	const double bx = b * x;
	return d * std::sin(c * std::atan(bx - e * (bx - std::atan(bx))));
}

TyreForces tyre_forces(const TyreParams &p, double fz, double slip_ratio, double slip_angle) {
	TyreForces f;
	if (fz <= 0.0) {
		return f;
	}
	f.fx = fz * magic_formula(slip_ratio, p.bx, p.cx, p.mu, p.ex);
	// Positive slip angle = contact patch moving left, so the force points right.
	f.fy = -fz * magic_formula(slip_angle, p.by, p.cy, p.mu, p.ey);

	const double limit = p.mu * fz;
	const double total = std::hypot(f.fx, f.fy);
	if (total > limit) {
		const double s = limit / total;
		f.fx *= s;
		f.fy *= s;
	}
	return f;
}

} // namespace omnia::sim
