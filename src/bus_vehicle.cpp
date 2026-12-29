#include "bus_vehicle.h"

#include <algorithm>
#include <cmath>

#include <godot_cpp/classes/physics_direct_space_state3d.hpp>
#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using omnia::sim::Selector;
using omnia::sim::WheelContact;

namespace {
constexpr double GRAVITY = 9.81;
constexpr double RAY_MARGIN = 0.15; // m, extra ray length below full extension
}

void BusVehicle::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_throttle", "value"), &BusVehicle::set_throttle);
	ClassDB::bind_method(D_METHOD("get_throttle"), &BusVehicle::get_throttle);
	ClassDB::bind_method(D_METHOD("set_brake", "value"), &BusVehicle::set_brake);
	ClassDB::bind_method(D_METHOD("get_brake"), &BusVehicle::get_brake);
	ClassDB::bind_method(D_METHOD("set_steering", "value"), &BusVehicle::set_steering);
	ClassDB::bind_method(D_METHOD("get_steering"), &BusVehicle::get_steering);
	ClassDB::bind_method(D_METHOD("set_parking_brake", "value"), &BusVehicle::set_parking_brake);
	ClassDB::bind_method(D_METHOD("get_parking_brake"), &BusVehicle::get_parking_brake);
	ClassDB::bind_method(D_METHOD("set_door_hold", "value"), &BusVehicle::set_door_hold);
	ClassDB::bind_method(D_METHOD("get_door_hold"), &BusVehicle::get_door_hold);
	ClassDB::bind_method(D_METHOD("set_selector", "value"), &BusVehicle::set_selector);
	ClassDB::bind_method(D_METHOD("get_selector"), &BusVehicle::get_selector);
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "throttle", PROPERTY_HINT_RANGE, "0,1,0.01", PROPERTY_USAGE_NONE), "set_throttle", "get_throttle");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "brake", PROPERTY_HINT_RANGE, "0,1,0.01", PROPERTY_USAGE_NONE), "set_brake", "get_brake");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "steering", PROPERTY_HINT_RANGE, "-1,1,0.01", PROPERTY_USAGE_NONE), "set_steering", "get_steering");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "door_hold", PROPERTY_HINT_NONE, "", PROPERTY_USAGE_NONE), "set_door_hold", "get_door_hold");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "parking_brake", PROPERTY_HINT_NONE, "", PROPERTY_USAGE_NONE), "set_parking_brake", "get_parking_brake");
	ClassDB::bind_method(D_METHOD("set_kneel", "value"), &BusVehicle::set_kneel);
	ClassDB::bind_method(D_METHOD("get_kneel"), &BusVehicle::get_kneel);
	ClassDB::bind_method(D_METHOD("get_kneel_position"), &BusVehicle::get_kneel_position);
	ClassDB::bind_method(D_METHOD("can_kneel"), &BusVehicle::can_kneel);
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "kneel", PROPERTY_HINT_NONE, "", PROPERTY_USAGE_NONE), "set_kneel", "get_kneel");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "selector", PROPERTY_HINT_RANGE, "-1,1,1", PROPERTY_USAGE_NONE), "set_selector", "get_selector");

	ClassDB::bind_method(D_METHOD("get_speed"), &BusVehicle::get_speed);
	ClassDB::bind_method(D_METHOD("get_engine_rpm"), &BusVehicle::get_engine_rpm);
	ClassDB::bind_method(D_METHOD("get_gear"), &BusVehicle::get_gear);
	ClassDB::bind_method(D_METHOD("is_lockup_engaged"), &BusVehicle::is_lockup_engaged);
	ClassDB::bind_method(D_METHOD("get_engine_load"), &BusVehicle::get_engine_load);
	ClassDB::bind_method(D_METHOD("get_engine_pedal"), &BusVehicle::get_engine_pedal);
	ClassDB::bind_method(D_METHOD("get_turbine_rpm"), &BusVehicle::get_turbine_rpm);
	ClassDB::bind_method(D_METHOD("get_axle_rpm"), &BusVehicle::get_axle_rpm);
	ClassDB::bind_method(D_METHOD("get_drive_torque"), &BusVehicle::get_drive_torque);
	ClassDB::bind_method(D_METHOD("get_converter_slip"), &BusVehicle::get_converter_slip);
	ClassDB::bind_method(D_METHOD("get_tyre_slip"), &BusVehicle::get_tyre_slip);
	ClassDB::bind_method(D_METHOD("get_wheel_count"), &BusVehicle::get_wheel_count);
	ClassDB::bind_method(D_METHOD("get_wheel_info", "index"), &BusVehicle::get_wheel_info);
	ClassDB::bind_method(D_METHOD("get_sim_params"), &BusVehicle::get_sim_params);
	ClassDB::bind_method(D_METHOD("apply_package", "package"), &BusVehicle::apply_package);
}

BusVehicle::BusVehicle() {
	ray_.instantiate();
}

bool BusVehicle::apply_package(const Ref<BusPackage> &p_package) {
	ERR_FAIL_COND_V_MSG(p_package.is_null() || !p_package->is_loaded(), false, "apply_package: package not loaded");
	const omnia::package::VehicleDefinition &d = p_package->definition();
	sim_ = omnia::sim::BusSim(d.sim);
	kneeling_ = omnia::sim::Kneeling(d.kneeling);
	set_mass(d.body.mass);
	const omnia::package::Vec3 &com = d.body.center_of_mass;
	set_center_of_mass_mode(CENTER_OF_MASS_MODE_CUSTOM);
	set_center_of_mass(Vector3(com.x, com.y, com.z));
	if (d.body.has_inertia) {
		set_inertia(Vector3(d.body.inertia.x, d.body.inertia.y, d.body.inertia.z));
	}
	initialised_ = false; // spring rates follow mass and centre of mass
	return true;
}

Dictionary BusVehicle::get_sim_params() const {
	const omnia::sim::BusParams &p = sim_.params();
	Dictionary d;
	d["wheelbase"] = p.wheelbase;
	d["front_track"] = p.front_track;
	d["max_steer_angle"] = p.max_steer_angle;
	d["drag_area"] = p.drag_area;
	d["idle_rpm"] = p.engine.idle_rpm;
	d["governor_rpm"] = p.engine.governor_rpm;
	d["gear_count"] = static_cast<int64_t>(p.gearbox.ratios.size());
	d["final_drive"] = p.gearbox.final_drive;
	d["max_speed"] = p.gearbox.max_speed;
	d["tyre_mu"] = p.tyre.mu;
	d["mount_height"] = p.suspension.mount_height;
	d["natural_frequency"] = p.suspension.natural_frequency;
	d["rear_parking_brake_torque"] = p.wheels[2].max_parking_brake_torque;
	return d;
}

void BusVehicle::set_selector(int p_value) {
	input_.selector = static_cast<Selector>(std::clamp(p_value, -1, 1));
}

double BusVehicle::get_speed() const {
	return sim_.wheel_speed();
}

double BusVehicle::get_engine_rpm() const {
	return sim_.powertrain().engine_rpm();
}

int BusVehicle::get_gear() const {
	return sim_.powertrain().gear();
}

bool BusVehicle::is_lockup_engaged() const {
	return sim_.powertrain().lockup();
}

double BusVehicle::get_engine_load() const {
	return sim_.powertrain().fuel();
}

double BusVehicle::get_engine_pedal() const {
	return sim_.powertrain().pedal();
}

namespace {
double axle_omega(const omnia::sim::BusSim &sim) {
	return 0.5 * (sim.wheel(2).omega + sim.wheel(3).omega);
}
} // namespace

double BusVehicle::get_turbine_rpm() const {
	return sim_.powertrain().turbine_rpm(axle_omega(sim_));
}

double BusVehicle::get_axle_rpm() const {
	return axle_omega(sim_) * 60.0 / (2.0 * M_PI);
}

double BusVehicle::get_drive_torque() const {
	const omnia::sim::BusParams &p = sim_.params();
	const double first = p.gearbox.ratios.empty() ? 1.0 : p.gearbox.ratios[0];
	const double max = sim_.powertrain().peak_torque() * first * p.gearbox.final_drive;
	return max > 0.0 ? std::clamp(std::abs(sim_.powertrain().last_axle_torque()) / max, 0.0, 1.0) : 0.0;
}

double BusVehicle::get_converter_slip() const {
	const omnia::sim::Powertrain &pt = sim_.powertrain();
	if (pt.gear() == 0 || pt.lockup()) {
		return 0.0;
	}
	const double peak = pt.peak_torque();
	const double load = peak > 0.0 ? std::clamp(std::abs(pt.pump_torque()) / peak, 0.0, 1.0) : 0.0;
	return (1.0 - std::clamp(pt.speed_ratio(), 0.0, 1.0)) * load;
}

double BusVehicle::get_tyre_slip() const {
	double m = 0.0;
	for (int i = 0; i < 4; ++i) {
		if (!wheels_[i].grounded) {
			continue;
		}
		const omnia::sim::WheelState &ws = sim_.wheel(i);
		// Slip ratio 1 = locked/spinning; a slip angle of ~0.25 rad (14 deg) is far past the peak.
		m = std::max({ m, std::abs(ws.slip_ratio), std::abs(ws.slip_angle) / 0.25 });
	}
	return std::clamp(m, 0.0, 1.0);
}

Dictionary BusVehicle::get_wheel_info(int p_index) const {
	Dictionary d;
	ERR_FAIL_INDEX_V(p_index, 4, d);
	const omnia::sim::WheelParams &wp = sim_.params().wheels[p_index];
	const omnia::sim::WheelState &ws = sim_.wheel(p_index);
	const WheelRuntime &w = wheels_[p_index];
	const double mount_y = sim_.params().suspension.mount_height;
	d["position"] = Vector3(wp.x, mount_y - w.length, wp.z); // wheel centre, vehicle frame
	d["radius"] = wp.radius;
	d["steer"] = w.steer;
	d["spin"] = ws.spin_angle;
	d["grounded"] = w.grounded;
	d["load"] = w.fz;
	d["compression"] = w.compression;
	d["slip_ratio"] = ws.slip_ratio;
	d["slip_angle"] = ws.slip_angle;
	d["force_long"] = ws.fx;
	d["force_lat"] = ws.fy;
	return d;
}

void BusVehicle::initialise(PhysicsDirectBodyState3D *p_state) {
	const omnia::sim::BusParams &p = sim_.params();
	const omnia::sim::SuspensionParams &s = p.suspension;

	// Static axle loads from the centre of mass position.
	const double mass = get_mass();
	const double com_z = p_state->get_center_of_mass_local().z;
	const double front_z = p.wheels[0].z;
	const double rear_z = p.wheels[2].z;
	const double front_share = std::clamp((rear_z - com_z) / (rear_z - front_z), 0.1, 0.9);
	const double omega_n = 2.0 * M_PI * s.natural_frequency;

	for (int i = 0; i < 4; ++i) {
		const double share = i < 2 ? front_share : 1.0 - front_share;
		const double sprung = 0.5 * share * mass;
		WheelRuntime &w = wheels_[i];
		w.spring_rate = sprung * omega_n * omega_n;
		w.damping = 2.0 * s.damping_ratio * std::sqrt(w.spring_rate * sprung);
		// Free length chosen so the static load gives the nominal ride height.
		w.rest_length = s.nominal_length + sprung * GRAVITY / w.spring_rate;
		w.length = s.nominal_length;
	}

	TypedArray<RID> exclude;
	exclude.push_back(get_rid());
	ray_->set_exclude(exclude);
	initialised_ = true;
}

void BusVehicle::update_steering() {
	const omnia::sim::BusParams &p = sim_.params();
	const double inner = std::clamp(steering_, -1.0, 1.0) * p.max_steer_angle;
	if (std::abs(inner) < 1e-6) {
		wheels_[0].steer = wheels_[1].steer = 0.0;
		return;
	}
	// Ackermann: cot(outer) - cot(inner) = track / wheelbase.
	const double outer = std::atan(1.0 / (1.0 / std::tan(std::abs(inner)) + p.front_track / p.wheelbase));
	const double sgn = inner > 0.0 ? 1.0 : -1.0;
	// Steering left (positive): the left wheel is the inner wheel.
	wheels_[0].steer = inner > 0.0 ? inner : sgn * outer;
	wheels_[1].steer = inner > 0.0 ? sgn * outer : inner;
}

void BusVehicle::_integrate_forces(PhysicsDirectBodyState3D *p_state) {
	if (!initialised_) {
		initialise(p_state);
	}
	const omnia::sim::BusParams &p = sim_.params();
	const omnia::sim::SuspensionParams &s = p.suspension;
	const double dt = p_state->get_step();
	const Transform3D xf = p_state->get_transform();
	const Basis &basis = xf.basis;
	const Vector3 up = basis.get_column(1).normalized();
	PhysicsDirectSpaceState3D *space = p_state->get_space_state();

	update_steering();
	kneeling_.step(dt, kneel_request_, get_speed());

	WheelContact contacts[4];
	Vector3 contact_points[4];
	Vector3 forward_dirs[4];
	Vector3 left_dirs[4];

	// Pass 1: suspension geometry.
	for (int i = 0; i < 4; ++i) {
		const omnia::sim::WheelParams &wp = p.wheels[i];
		WheelRuntime &w = wheels_[i];
		const Vector3 mount = xf.xform(Vector3(wp.x, s.mount_height, wp.z));
		const double max_length = w.rest_length + wp.radius + RAY_MARGIN;
		ray_->set_from(mount);
		ray_->set_to(mount - up * max_length);
		const Dictionary hit = space->intersect_ray(ray_);

		// Kneeling lets air out of the springs: a shorter free length lowers the body there by
		// the same amount (equal compression on both sides, so the anti-roll bar does not resist).
		const double rest = std::max(w.rest_length - kneeling_.offset(i), 0.01);
		w.grounded = false;
		w.compression = 0.0;
		w.length = rest;
		if (hit.is_empty()) {
			continue;
		}
		const Vector3 hit_pos = hit["position"];
		const double dist = mount.distance_to(hit_pos);
		const double length = dist - wp.radius;
		if (length >= rest) {
			continue;
		}
		w.grounded = true;
		w.length = std::max(length, 0.0);
		w.compression = rest - w.length;
		contact_points[i] = hit_pos;

		const Vector3 normal = Vector3(hit["normal"]).normalized();
		const Vector3 heading_local(-std::sin(w.steer), 0.0, -std::cos(w.steer));
		Vector3 forward = basis.xform(heading_local);
		forward = (forward - normal * forward.dot(normal)).normalized();
		forward_dirs[i] = forward;
		left_dirs[i] = normal.cross(forward).normalized();
	}

	// Pass 2: spring, damper and anti-roll forces -> normal loads.
	for (int i = 0; i < 4; ++i) {
		WheelRuntime &w = wheels_[i];
		w.fz = 0.0;
		if (!w.grounded) {
			continue;
		}
		const Vector3 rel = contact_points[i] - xf.origin;
		const Vector3 v = p_state->get_velocity_at_local_position(rel);
		const double compression_rate = -v.dot(up);
		const int other = i ^ 1; // wheel on the same axle
		const double anti_roll = i < 2 ? s.anti_roll_front : s.anti_roll_rear;
		const double roll = wheels_[other].grounded ? (w.compression - wheels_[other].compression) : w.compression;
		const double force = w.spring_rate * w.compression + w.damping * compression_rate + anti_roll * roll;
		w.fz = std::max(force, 0.0);
		p_state->apply_force(up * w.fz, rel);

		WheelContact &c = contacts[i];
		c.grounded = true;
		c.fz = w.fz;
		c.vx = v.dot(forward_dirs[i]);
		c.vy = v.dot(left_dirs[i]);
	}

	// Tyres, wheels and powertrain.
	sim_.step(dt, input_, contacts);

	for (int i = 0; i < 4; ++i) {
		if (!wheels_[i].grounded) {
			continue;
		}
		const omnia::sim::WheelState &ws = sim_.wheel(i);
		const Vector3 force = forward_dirs[i] * ws.fx + left_dirs[i] * ws.fy;
		p_state->apply_force(force, contact_points[i] - xf.origin);
	}

	// Aerodynamic drag.
	const Vector3 v = p_state->get_linear_velocity();
	const double speed = v.length();
	if (speed > 0.1) {
		p_state->apply_central_force(-v / speed * (0.5 * p.air_density * p.drag_area * speed * speed));
	}
}
