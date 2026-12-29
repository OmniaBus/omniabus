#pragma once

#include "bus_params.h"

namespace omnia::sim {

enum class Selector { Reverse = -1, Neutral = 0, Drive = 1 };

// Diesel engine + hydrodynamic torque converter with lock-up clutch +
// automatic gearbox + final drive. Works in terms of the combined angular
// velocity of the driven wheels (open differential: their average).
class Powertrain {
public:
	explicit Powertrain(const BusParams &p);

	// Computes the torque delivered to the driven axle (N*m, total for both
	// wheels) for the current state. Call before the wheels are integrated.
	double axle_torque(double throttle, double axle_omega);

	// Advances engine speed and shift logic after the wheels were integrated.
	void update(double dt, double throttle, Selector requested, double axle_omega_after);

	// Extra inertia seen by the driven axle (kg*m^2, total), e.g. the engine
	// when the lock-up clutch is closed.
	double axle_inertia() const;

	double engine_rpm() const;
	int gear() const { return gear_; } // -1 reverse, 0 neutral, 1..n forward
	bool lockup() const { return lockup_; }
	double speed_ratio() const { return speed_ratio_; }
	double engine_torque() const { return engine_torque_; }
	// Fuel 0..1 after the idle and rated-speed governors (0 = overrun, fuel cut): engine load
	// for the sound.
	double fuel() const { return fuel_; }
	// Accelerator after the speed limiter, 0 above the governed speed (the driver's demand).
	double pedal() const { return pedal_; }
	double pump_torque() const { return pump_torque_; } // N*m the converter takes from the engine
	double last_axle_torque() const { return axle_torque_; } // N*m, of the last axle_torque()
	// Gearbox input (turbine) speed, signed rpm, for an axle speed.
	double turbine_rpm(double axle_omega) const;
	// Largest full-load torque of the engine (N*m).
	double peak_torque() const;

private:
	double total_ratio() const; // gearbox * final drive, signed (negative in reverse)
	double full_load_torque(double rpm) const;
	double engine_torque_at(double throttle, double omega) const;
	double fuel_at(double throttle, double omega) const;
	void update_shifting(double dt, double throttle, Selector requested, double axle_omega);

	BusParams p_;
	double engine_omega_;
	int gear_ = 0;
	bool lockup_ = false;
	double since_shift_ = 0.0;
	double speed_ratio_ = 0.0;
	double engine_torque_ = 0.0;
	double pump_torque_ = 0.0;
	double throttle_ = 0.0;
	double fuel_ = 0.0;
	double pedal_ = 0.0;
	double axle_torque_ = 0.0;
};

} // namespace omnia::sim
