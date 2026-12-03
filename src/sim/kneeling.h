#pragma once
// Kneeling: the air suspension lowers one side (or the whole bus) at a stop so passengers step
// in more easily. Pure logic: the owner asks for kneeling, steps it with the vehicle speed and
// shortens the springs of the lowered wheels by offset(i) (src/bus_vehicle.cpp).

#include <algorithm>
#include <cmath>

namespace omnia::sim {

struct KneelingParams {
	bool enabled = false; // the vehicle can kneel ([suspension.kneeling] in the package)
	bool left = false, right = true; // lowered sides
	double lowering = 0.0; // m at the lowered wheels
	double lower_time = 1.0, raise_time = 1.0; // s for the full travel
	// Above this speed a request is ignored and a lowered bus rises (walking speed, 5 km/h).
	double max_speed = 5.0 / 3.6;
};

class Kneeling {
public:
	Kneeling() = default;
	explicit Kneeling(const KneelingParams &p) : params_(p) {}

	void step(double dt, bool request, double speed) {
		if (!params_.enabled || dt <= 0.0) {
			return;
		}
		const bool down = request && std::abs(speed) <= params_.max_speed;
		const double time = down ? params_.lower_time : params_.raise_time;
		const double rate = time > 0.0 ? dt / time : 1.0;
		position_ = down ? std::min(1.0, position_ + rate) : std::max(0.0, position_ - rate);
	}

	// 0 = normal ride height, 1 = fully lowered.
	double position() const { return position_; }

	// Spring shortening (m) of wheel i in BusVehicle order (0 FL, 1 FR, 2 RL, 3 RR).
	double offset(int wheel) const {
		const bool left_wheel = wheel % 2 == 0;
		const bool lowered = left_wheel ? params_.left : params_.right;
		return lowered ? params_.lowering * position_ : 0.0;
	}

	const KneelingParams &params() const { return params_; }

private:
	KneelingParams params_;
	double position_ = 0.0;
};

} // namespace omnia::sim
