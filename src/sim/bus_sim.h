#pragma once

#include "bus_params.h"
#include "powertrain.h"

namespace omnia::sim {

// Service brake share the door interlock applies: with the default bus
// it holds 13 t on a ~22 % grade (18 t: ~16 %) and stops the rolling bus with ~2 m/s^2.
constexpr double DOOR_HOLD_BRAKE = 0.3;

struct DriverInput {
	double throttle = 0.0; // 0..1
	double brake = 0.0; // 0..1
	bool parking_brake = false;
	bool door_hold = false; // door interlock: throttle cut, all wheels braked (DOOR_HOLD_BRAKE)
	Selector selector = Selector::Neutral;
};

// Contact state of one wheel, expressed in the tyre frame.
struct WheelContact {
	bool grounded = false;
	double fz = 0.0; // N, normal load
	double vx = 0.0; // m/s, contact point velocity along the wheel heading
	double vy = 0.0; // m/s, contact point velocity to the left of the heading
};

struct WheelState {
	double omega = 0.0; // rad/s, positive = rolling forward
	double spin_angle = 0.0; // rad, for visuals
	double slip_ratio = 0.0;
	double slip_angle = 0.0; // rad
	double fx = 0.0; // N, along the heading
	double fy = 0.0; // N, to the left of the heading
};

// Wheel rotation, brakes and powertrain of a bus. The rigid body itself
// (position, orientation, suspension) is integrated by the physics engine;
// this class turns wheel contacts into tyre forces.
class BusSim {
public:
	explicit BusSim(const BusParams &p = BusParams());

	void step(double dt, const DriverInput &input, const WheelContact contacts[4]);

	const BusParams &params() const { return p_; }
	const WheelState &wheel(int i) const { return wheels_[i]; }
	const Powertrain &powertrain() const { return powertrain_; }
	// Speed derived from the driven wheels, like a real speedometer (m/s, signed).
	double wheel_speed() const;

private:
	void integrate_wheel(int i, double dt, double drive_torque, double brake_torque,
			double extra_inertia, const WheelContact &c);

	BusParams p_;
	Powertrain powertrain_;
	WheelState wheels_[4];
};

} // namespace omnia::sim
