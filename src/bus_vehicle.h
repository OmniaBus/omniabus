#pragma once

#include <godot_cpp/classes/physics_direct_body_state3d.hpp>
#include <godot_cpp/classes/physics_ray_query_parameters3d.hpp>
#include <godot_cpp/classes/rigid_body3d.hpp>

#include "bus_package_resource.h"
#include "sim/bus_sim.h"
#include "sim/kneeling.h"

namespace godot {

// A bus as a Jolt rigid body. Suspension is done with one ray per wheel;
// tyre, wheel and powertrain behaviour comes from omnia::sim::BusSim.
// Vehicle frame follows Godot: x right, y up, -z forward.
class BusVehicle : public RigidBody3D {
	GDCLASS(BusVehicle, RigidBody3D)

protected:
	static void _bind_methods();

public:
	BusVehicle();

	void _integrate_forces(PhysicsDirectBodyState3D *p_state) override;

	// Configures simulation, mass and centre of mass from a loaded bus package. Without one the
	// built-in defaults of src/sim/bus_params.h and bus.tscn stay in effect.
	bool apply_package(const Ref<BusPackage> &p_package);

	// Driver controls.
	void set_throttle(double p_value) { input_.throttle = p_value; }
	double get_throttle() const { return input_.throttle; }
	void set_brake(double p_value) { input_.brake = p_value; }
	double get_brake() const { return input_.brake; }
	void set_steering(double p_value) { steering_ = p_value; } // -1 (right) .. 1 (left)
	double get_steering() const { return steering_; }
	void set_parking_brake(bool p_value) { input_.parking_brake = p_value; }
	bool get_parking_brake() const { return input_.parking_brake; }
	// Door interlock (ADR 0020 §1): while true the throttle is cut and all wheels are braked.
	void set_door_hold(bool p_value) { input_.door_hold = p_value; }
	bool get_door_hold() const { return input_.door_hold; }
	void set_selector(int p_value); // -1 R, 0 N, 1 D
	int get_selector() const { return static_cast<int>(input_.selector); }
	// Kneeling request (package [suspension.kneeling]); ignored above walking speed.
	void set_kneel(bool p_value) { kneel_request_ = p_value; }
	bool get_kneel() const { return kneel_request_; }
	double get_kneel_position() const { return kneeling_.position(); } // 0 up .. 1 lowered
	bool can_kneel() const { return kneeling_.params().enabled; }

	// Telemetry.
	double get_speed() const; // m/s, from the driven wheels (speedometer)
	double get_engine_rpm() const;
	int get_gear() const;
	bool is_lockup_engaged() const;
	// Sound telemetry (cheap getters, no allocation; game/bus/bus_sound.gd reads them each tick).
	double get_engine_load() const; // fuel 0 (overrun) .. 1 (full load)
	double get_engine_pedal() const; // accelerator after limiter and governor cut, 0..1
	double get_turbine_rpm() const; // gearbox input, signed
	double get_axle_rpm() const; // driven axle, signed
	double get_drive_torque() const; // |axle torque| relative to full engine torque in 1st, 0..1
	double get_converter_slip() const; // 0 locked or coupled .. 1 stalled under load
	double get_tyre_slip() const; // largest slip of a grounded tyre, 0 .. 1
	int get_wheel_count() const { return 4; }
	Dictionary get_wheel_info(int p_index) const;
	// Selected simulation parameters, for tests that compare package and built-in values.
	Dictionary get_sim_params() const;

private:
	struct WheelRuntime {
		double steer = 0.0; // rad, positive = left
		double length = 0.0; // m, current mount-to-wheel-centre distance
		double compression = 0.0; // m, spring compression
		double spring_rate = 0.0; // N/m
		double damping = 0.0; // N*s/m
		double rest_length = 0.0; // m, free spring length
		double fz = 0.0;
		bool grounded = false;
	};

	void initialise(PhysicsDirectBodyState3D *p_state);
	void update_steering();

	omnia::sim::BusSim sim_;
	omnia::sim::DriverInput input_;
	omnia::sim::Kneeling kneeling_;
	bool kneel_request_ = false;
	double steering_ = 0.0;
	WheelRuntime wheels_[4];
	bool initialised_ = false;
	Ref<PhysicsRayQueryParameters3D> ray_;
};

} // namespace godot
