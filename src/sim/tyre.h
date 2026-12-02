#pragma once

#include "bus_params.h"

namespace omnia::sim {

// Pure-slip Magic Formula, normalised (returns F / Fz).
double magic_formula(double x, double b, double c, double d, double e);

struct TyreForces {
	double fx = 0.0; // N, along the wheel heading
	double fy = 0.0; // N, to the left of the wheel heading
};

// Combined tyre forces for a given normal load, slip ratio and slip angle.
// Combined slip is handled by scaling into the friction circle.
TyreForces tyre_forces(const TyreParams &p, double fz, double slip_ratio, double slip_angle);

} // namespace omnia::sim
