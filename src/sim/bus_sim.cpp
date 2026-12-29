#include "bus_sim.h"

#include <algorithm>
#include <cmath>

#include "tyre.h"

namespace omnia::sim {

namespace {
constexpr double GRAVITY = 9.81;

double sign(double v) {
	return v > 0.0 ? 1.0 : (v < 0.0 ? -1.0 : 0.0);
}
} // namespace

BusSim::BusSim(const BusParams &p) :
		p_(p), powertrain_(p) {}

double BusSim::wheel_speed() const {
	return 0.5 * (wheels_[2].omega * p_.wheels[2].radius + wheels_[3].omega * p_.wheels[3].radius);
}

void BusSim::step(double dt, const DriverInput &input, const WheelContact contacts[4]) {
	const double throttle = input.door_hold ? 0.0 : input.throttle;
	const double axle_omega = 0.5 * (wheels_[2].omega + wheels_[3].omega);
	const double axle_torque = powertrain_.axle_torque(throttle, axle_omega);
	const double axle_inertia = powertrain_.axle_inertia();
	const double brake = std::max(std::clamp(input.brake, 0.0, 1.0), input.door_hold ? DOOR_HOLD_BRAKE : 0.0);

	for (int i = 0; i < 4; ++i) {
		const WheelParams &w = p_.wheels[i];
		double brake_torque = brake * w.max_brake_torque;
		if (input.parking_brake) {
			brake_torque = std::max(brake_torque, w.max_parking_brake_torque);
		}
		const double drive = w.driven ? 0.5 * axle_torque : 0.0;
		const double inertia = w.driven ? 0.5 * axle_inertia : 0.0;
		integrate_wheel(i, dt, drive, brake_torque, inertia, contacts[i]);
	}

	const double axle_omega_after = 0.5 * (wheels_[2].omega + wheels_[3].omega);
	powertrain_.update(dt, throttle, input.selector, axle_omega_after);
}

void BusSim::integrate_wheel(int i, double dt, double drive_torque, double brake_torque,
		double extra_inertia, const WheelContact &c) {
	const TyreParams &tp = p_.tyre;
	const WheelParams &wp = p_.wheels[i];
	WheelState &ws = wheels_[i];
	const double r = wp.radius;
	const double inertia = wp.inertia + extra_inertia;
	const double fz = c.grounded ? c.fz : 0.0;

	// Slip denominator with a floor, so slip stays finite near standstill.
	const double den = std::max(std::abs(c.vx), tp.low_speed_threshold);
	auto slip_ratio = [&](double omega) { return (omega * r - c.vx) / den; };

	// Rolling resistance acts like a small brake torque.
	const double rolling = tp.rolling_resistance * fz * r;
	const double total_brake = brake_torque + rolling;

	// Secant stiffness of the longitudinal force at the current slip
	// (N per unit slip). Using it in an implicit update keeps the stiff
	// tyre/wheel coupling stable at a fixed 120 Hz step.
	const double k0 = slip_ratio(ws.omega);
	double stiffness = tp.bx * tp.cx * tp.mu * fz;
	if (std::abs(k0) > 1e-4) {
		stiffness = fz * magic_formula(k0, tp.bx, tp.cx, tp.mu, tp.ex) / k0;
	}
	const double a = inertia / dt + r * r * stiffness / den;
	auto solve = [&](double torque) {
		return (inertia / dt * ws.omega + torque + r * stiffness * c.vx / den) / a;
	};

	double omega;
	if (std::abs(ws.omega) > 1e-3) {
		omega = solve(drive_torque - sign(ws.omega) * total_brake);
		if (sign(omega) != sign(ws.omega)) {
			omega = 0.0; // brakes stopped the wheel within this step
		}
	} else {
		// Wheel at rest: it stays locked while the brakes can hold it.
		const double tyre_torque = -r * stiffness * slip_ratio(0.0);
		const double net = drive_torque + tyre_torque;
		if (std::abs(net) <= total_brake) {
			omega = 0.0;
		} else {
			omega = solve(drive_torque - sign(net) * total_brake);
			if (sign(omega) != sign(net)) {
				omega = 0.0;
			}
		}
	}
	ws.omega = omega;
	ws.spin_angle = std::fmod(ws.spin_angle + omega * dt, 2.0 * M_PI);

	if (fz <= 0.0) {
		ws.slip_ratio = ws.slip_angle = ws.fx = ws.fy = 0.0;
		return;
	}

	ws.slip_ratio = slip_ratio(omega);
	ws.slip_angle = std::atan2(c.vy, den);
	TyreForces f = tyre_forces(tp, fz, ws.slip_ratio, ws.slip_angle);

	// Never let a resisting force reverse the contact velocity within one
	// step (the wheel's share of the vehicle mass is approximated by fz / g).
	const double mass_share = fz / GRAVITY;
	if (omega == 0.0 && f.fx * c.vx < 0.0) {
		f.fx = sign(f.fx) * std::min(std::abs(f.fx), mass_share * std::abs(c.vx) / dt);
	}
	f.fy = sign(f.fy) * std::min(std::abs(f.fy), mass_share * std::abs(c.vy) / dt);

	ws.fx = f.fx;
	ws.fy = f.fy;
}

} // namespace omnia::sim
