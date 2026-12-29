#include "powertrain.h"

#include <algorithm>
#include <cmath>

namespace omnia::sim {

namespace {
constexpr double RPM_TO_RAD = 2.0 * M_PI / 60.0;
}

Powertrain::Powertrain(const BusParams &p) :
		p_(p), engine_omega_(p.engine.idle_rpm * RPM_TO_RAD) {}

double Powertrain::engine_rpm() const {
	return engine_omega_ / RPM_TO_RAD;
}

double Powertrain::total_ratio() const {
	const GearboxParams &g = p_.gearbox;
	if (gear_ > 0) {
		return g.ratios[gear_ - 1] * g.final_drive;
	}
	if (gear_ < 0) {
		return -g.reverse_ratio * g.final_drive;
	}
	return 0.0;
}

double Powertrain::full_load_torque(double rpm) const {
	const auto &curve = p_.engine.full_load;
	if (rpm <= curve.front().first) {
		return curve.front().second;
	}
	for (size_t i = 1; i < curve.size(); ++i) {
		if (rpm <= curve[i].first) {
			const auto &a = curve[i - 1];
			const auto &b = curve[i];
			const double t = (rpm - a.first) / (b.first - a.first);
			return a.second + t * (b.second - a.second);
		}
	}
	return 0.0;
}

double Powertrain::fuel_at(double throttle, double omega) const {
	const EngineParams &e = p_.engine;
	const double rpm = omega / RPM_TO_RAD;
	const double full = full_load_torque(rpm);

	// Idle governor: adds fuel below idle speed.
	double fuel = throttle;
	if (rpm < e.idle_rpm && full > 0.0) {
		fuel = std::max(fuel, std::min(1.0, (e.idle_rpm - rpm) * e.idle_gain / full));
	}
	// Rated speed governor: cuts fuel above the governed speed.
	if (rpm > e.governor_rpm) {
		fuel = 0.0;
	}
	return fuel;
}

double Powertrain::turbine_rpm(double axle_omega) const {
	return axle_omega * total_ratio() / RPM_TO_RAD;
}

double Powertrain::peak_torque() const {
	double m = 0.0;
	for (const auto &pt : p_.engine.full_load) {
		m = std::max(m, pt.second);
	}
	return m;
}

double Powertrain::engine_torque_at(double throttle, double omega) const {
	const EngineParams &e = p_.engine;
	const double rpm = omega / RPM_TO_RAD;
	const double full = full_load_torque(rpm);
	const double fuel = fuel_at(throttle, omega);
	const double drag = e.drag_torque_base + e.drag_torque_per_rpm * std::max(rpm, 0.0);
	return fuel * full - (1.0 - fuel) * drag;
}

double Powertrain::axle_torque(double throttle, double axle_omega) {
	const GearboxParams &g = p_.gearbox;
	const ConverterParams &c = p_.converter;

	// Speed limiter: fade the throttle out over the last 2 m/s (lower limit in reverse).
	const double speed = std::abs(axle_omega) * p_.wheels[2].radius;
	const double limit = gear_ < 0 ? std::min(g.max_speed, g.max_reverse_speed) : g.max_speed;
	throttle_ = std::clamp(throttle, 0.0, 1.0) *
			std::clamp((limit - speed) / 2.0, 0.0, 1.0);

	const double ratio = total_ratio();
	engine_torque_ = engine_torque_at(throttle_, engine_omega_);
	fuel_ = fuel_at(throttle_, engine_omega_);
	pedal_ = engine_omega_ / RPM_TO_RAD > p_.engine.governor_rpm ? 0.0 : throttle_;

	if (gear_ == 0) {
		pump_torque_ = 0.0;
		speed_ratio_ = 0.0;
		axle_torque_ = 0.0;
		return 0.0;
	}

	if (lockup_) {
		pump_torque_ = engine_torque_;
		speed_ratio_ = 1.0;
		axle_torque_ = engine_torque_ * ratio * g.efficiency;
		return axle_torque_;
	}

	const double we = engine_omega_;
	const double wt = axle_omega * ratio; // turbine speed
	pump_torque_ = c.capacity * (we * std::abs(we) - wt * std::abs(wt));
	speed_ratio_ = we > 1.0 ? wt / we : 0.0;

	double torque_ratio = 1.0;
	if (pump_torque_ > 0.0 && speed_ratio_ < c.coupling_speed_ratio) {
		const double sr = std::max(speed_ratio_, 0.0);
		torque_ratio = c.stall_torque_ratio -
				(c.stall_torque_ratio - 1.0) * sr / c.coupling_speed_ratio;
	}
	axle_torque_ = pump_torque_ * torque_ratio * ratio * g.efficiency;
	return axle_torque_;
}

double Powertrain::axle_inertia() const {
	double inertia = p_.gearbox.output_inertia;
	if (lockup_) {
		const double r = total_ratio();
		inertia += p_.engine.inertia * r * r;
	}
	return inertia;
}

void Powertrain::update(double dt, double throttle, Selector requested, double axle_omega_after) {
	const double ratio = total_ratio();
	if (lockup_) {
		engine_omega_ = axle_omega_after * ratio;
	} else {
		engine_omega_ += dt * (engine_torque_ - pump_torque_) / p_.engine.inertia;
		engine_omega_ = std::max(engine_omega_, 0.0);
	}
	update_shifting(dt, throttle, requested, axle_omega_after);
}

void Powertrain::update_shifting(double dt, double throttle, Selector requested, double axle_omega) {
	const GearboxParams &g = p_.gearbox;
	const ConverterParams &c = p_.converter;
	since_shift_ += dt;
	const double speed = axle_omega * p_.wheels[2].radius; // signed, m/s

	// Selector buttons (D / N / R). Direction changes only near standstill.
	if (requested == Selector::Neutral) {
		gear_ = 0;
	} else if (requested == Selector::Drive && gear_ <= 0 && speed > -1.0) {
		gear_ = 1;
		since_shift_ = 0.0;
	} else if (requested == Selector::Reverse && gear_ >= 0 && speed < 1.0) {
		gear_ = -1;
		since_shift_ = 0.0;
	}

	if (gear_ > 1 && std::abs(speed) < g.first_gear_speed) {
		// Coming to a stop: be ready to pull away in 1st.
		gear_ = 1;
		since_shift_ = 0.0;
		lockup_ = false;
	} else if (gear_ > 0) {
		const double t = std::clamp(throttle, 0.0, 1.0);
		const double up = g.upshift_rpm_low + t * (g.upshift_rpm_high - g.upshift_rpm_low);
		const double down = g.downshift_rpm_low + t * (g.downshift_rpm_high - g.downshift_rpm_low);
		const double turbine_rpm = axle_omega * g.ratios[gear_ - 1] * g.final_drive / RPM_TO_RAD;
		if (turbine_rpm > up && gear_ < static_cast<int>(g.ratios.size()) &&
				since_shift_ > g.min_upshift_interval) {
			++gear_;
			since_shift_ = 0.0;
			lockup_ = false;
		} else if (turbine_rpm < down && gear_ > 1 && since_shift_ > g.min_downshift_interval) {
			--gear_;
			since_shift_ = 0.0;
			lockup_ = false;
		}
	}

	// Lock-up clutch.
	if (lockup_) {
		if (gear_ < c.lockup_min_gear || engine_rpm() < c.lockup_release_rpm) {
			lockup_ = false;
		}
	} else if (gear_ >= c.lockup_min_gear && since_shift_ > 0.5) {
		const double turbine_rpm = axle_omega * total_ratio() / RPM_TO_RAD;
		if (turbine_rpm > c.lockup_engage_turbine_rpm) {
			lockup_ = true;
			engine_omega_ = axle_omega * total_ratio();
		}
	}
}

} // namespace omnia::sim
