#pragma once
// Vehicle parameters for the driving simulation. All values in SI units (ADR 0007),
// rpm only where noted. The defaults approximate a 12 m two-axle city bus
// (Mercedes-Benz Citaro class) and will later come from the bus definition file.

#include <utility>
#include <vector>

namespace omnia::sim {

struct EngineParams {
	// Full-load torque curve: (rpm, N*m). Approx. 220 kW / 1200 N*m diesel.
	std::vector<std::pair<double, double>> full_load = {
		{ 500.0, 600.0 }, { 1000.0, 1100.0 }, { 1200.0, 1200.0 }, { 1600.0, 1200.0 },
		{ 1800.0, 1130.0 }, { 2000.0, 1030.0 }, { 2200.0, 940.0 }, { 2400.0, 0.0 },
	};
	double idle_rpm = 600.0;
	double governor_rpm = 2300.0; // fuel is cut above this speed
	double inertia = 1.5; // kg*m^2, crankshaft + flywheel + converter pump
	double drag_torque_base = 40.0; // N*m, motoring friction at 0 rpm
	double drag_torque_per_rpm = 0.045; // N*m per rpm
	double idle_gain = 8.0; // N*m per rpm below idle (idle governor)
};

struct ConverterParams {
	// Pump torque = capacity * (w_pump^2 - w_turbine^2), signed.
	// 0.0427 gives a stall speed of ~1600 rpm at 1200 N*m.
	double capacity = 0.0427;
	double stall_torque_ratio = 1.9;
	double coupling_speed_ratio = 0.85; // torque multiplication ends here
	// Lock-up clutch: engages by turbine speed (like a real TCU), not by slip,
	// so it also closes under full throttle.
	int lockup_min_gear = 2;
	double lockup_engage_turbine_rpm = 1100.0;
	double lockup_release_rpm = 850.0;
};

struct GearboxParams {
	// 6-speed torque-converter automatic (ZF EcoLife class).
	std::vector<double> ratios = { 3.36, 1.91, 1.42, 1.00, 0.72, 0.62 };
	double reverse_ratio = 4.0; // also the default of a package without `reverse_ratio`
	double final_drive = 5.74;
	double efficiency = 0.94;
	double output_inertia = 4.0; // kg*m^2 at the wheels (shafts, differential)
	double min_upshift_interval = 1.2; // s
	double min_downshift_interval = 0.4; // s, fast downshifts when braking
	double first_gear_speed = 1.5; // m/s, below this the gearbox drops to 1st
	// Shift points in turbine rpm, interpolated by throttle position (0..1).
	// The full-throttle upshift point must stay reachable with converter slip
	// below the governed engine speed, and every upshift must land above the
	// downshift point of the next gear (largest step: 1st -> 2nd, x0.57).
	double upshift_rpm_low = 1300.0, upshift_rpm_high = 1900.0;
	double downshift_rpm_low = 650.0, downshift_rpm_high = 1000.0;
	double max_speed = 80.0 / 3.6; // m/s, speed limiter (city bus)
	double max_reverse_speed = 6.0; // m/s (~22 km/h), speed limiter in reverse (not configurable)
};

struct TyreParams {
	// Simplified Pacejka "Magic Formula": F = D sin(C atan(Bx - E(Bx - atan(Bx)))).
	double mu = 0.9; // peak friction coefficient, dry asphalt
	double bx = 10.0, cx = 1.9, ex = 0.97; // longitudinal, x = slip ratio
	double by = 8.0, cy = 1.9, ey = 0.97; // lateral, x = slip angle (rad)
	double rolling_resistance = 0.008;
	double low_speed_threshold = 2.0; // m/s, slip denominator floor
};

struct WheelParams {
	double x = 0.0, z = 0.0; // position in vehicle frame (Godot axes: x right, -z forward)
	double radius = 0.478; // 275/70 R22.5
	double inertia = 12.0; // kg*m^2
	double max_brake_torque = 10000.0; // N*m
	double max_parking_brake_torque = 0.0;
	bool steered = false;
	bool driven = false;
};

struct SuspensionParams {
	double mount_height = 0.83; // m above ground at nominal ride height
	double nominal_length = 0.35; // m, mount to wheel centre at nominal ride height
	double natural_frequency = 1.2; // Hz (air suspension)
	double damping_ratio = 0.3;
	double anti_roll_front = 60000.0; // N/m
	double anti_roll_rear = 80000.0; // N/m
};

struct BusParams {
	EngineParams engine;
	ConverterParams converter;
	GearboxParams gearbox;
	TyreParams tyre;
	SuspensionParams suspension;
	// Wheel order: 0 front left, 1 front right, 2 rear left, 3 rear right.
	WheelParams wheels[4];
	double wheelbase = 5.845;
	double front_track = 2.10;
	double max_steer_angle = 0.80; // rad, inner wheel lock (~46 deg)
	double drag_area = 0.7 * 7.4; // Cd * A, m^2
	double air_density = 1.2; // kg/m^3

	BusParams() {
		const double front_z = -3.2625; // front axle, 2.805 m behind the front face of a 12.135 m body
		const double rear_z = front_z + wheelbase;
		wheels[0] = { -1.05, front_z, 0.478, 12.0, 10000.0, 0.0, true, false };
		wheels[1] = { 1.05, front_z, 0.478, 12.0, 10000.0, 0.0, true, false };
		// Rear twin tyres are modelled as one wheel per side.
		wheels[2] = { -0.90, rear_z, 0.478, 25.0, 12500.0, 15000.0, false, true };
		wheels[3] = { 0.90, rear_z, 0.478, 25.0, 12500.0, 15000.0, false, true };
	}
};

} // namespace omnia::sim
