// Tests for the bus package loader (src/package/bus_package.{h,cpp}). The default package
// (game/vehicles/default) must reproduce the built-in parameters of src/sim/bus_params.h.

#include <cmath>
#include <cstdio>
#include <fstream>
#include <sstream>
#include <string>
#include <vector>

#include "package/bus_package.h"
#include "package/semver.h"
#include "sim/bus_sim.h"
#include "sim/kneeling.h"

#include "check.h"
#include "suites.h"

using namespace omnia::package;
using namespace omnia::sim;
using namespace omnia::sim::test;

namespace {

const char *const DEFAULT_DIR = "game/vehicles/default/";

std::string read_file(const std::string &path) {
	std::ifstream f(path, std::ios::binary);
	std::ostringstream s;
	s << f.rdbuf();
	return s.str();
}

// Decimal positions in the file vs. values computed in C++ may differ in the last bit.
constexpr double TOL = 1e-12;

void same(double a, double b, const std::string &what, int &mismatches) {
	if (std::abs(a - b) > TOL * std::max(1.0, std::abs(b))) {
		++mismatches;
		std::printf("         %s: %.17g vs built-in %.17g\n", what.c_str(), a, b);
	}
}

int compare_params(const BusParams &a, const BusParams &b) {
	int m = 0;
	same(static_cast<double>(a.engine.full_load.size()), static_cast<double>(b.engine.full_load.size()), "full_load points", m);
	for (std::size_t i = 0; i < std::min(a.engine.full_load.size(), b.engine.full_load.size()); ++i) {
		same(a.engine.full_load[i].first, b.engine.full_load[i].first, "full_load rpm", m);
		same(a.engine.full_load[i].second, b.engine.full_load[i].second, "full_load torque", m);
	}
	same(a.engine.idle_rpm, b.engine.idle_rpm, "idle_rpm", m);
	same(a.engine.governor_rpm, b.engine.governor_rpm, "governor_rpm", m);
	same(a.engine.inertia, b.engine.inertia, "engine inertia", m);
	same(a.engine.drag_torque_base, b.engine.drag_torque_base, "drag_torque_base", m);
	same(a.engine.drag_torque_per_rpm, b.engine.drag_torque_per_rpm, "drag_torque_per_rpm", m);
	same(a.engine.idle_gain, b.engine.idle_gain, "idle_gain", m);
	same(a.converter.capacity, b.converter.capacity, "capacity", m);
	same(a.converter.stall_torque_ratio, b.converter.stall_torque_ratio, "stall_torque_ratio", m);
	same(a.converter.coupling_speed_ratio, b.converter.coupling_speed_ratio, "coupling_speed_ratio", m);
	same(a.converter.lockup_min_gear, b.converter.lockup_min_gear, "lockup_min_gear", m);
	same(a.converter.lockup_engage_turbine_rpm, b.converter.lockup_engage_turbine_rpm, "lockup_engage", m);
	same(a.converter.lockup_release_rpm, b.converter.lockup_release_rpm, "lockup_release", m);
	same(static_cast<double>(a.gearbox.ratios.size()), static_cast<double>(b.gearbox.ratios.size()), "gear count", m);
	for (std::size_t i = 0; i < std::min(a.gearbox.ratios.size(), b.gearbox.ratios.size()); ++i) {
		same(a.gearbox.ratios[i], b.gearbox.ratios[i], "ratio " + std::to_string(i + 1), m);
	}
	same(a.gearbox.reverse_ratio, b.gearbox.reverse_ratio, "reverse_ratio", m);
	same(a.gearbox.final_drive, b.gearbox.final_drive, "final_drive", m);
	same(a.gearbox.efficiency, b.gearbox.efficiency, "efficiency", m);
	same(a.gearbox.output_inertia, b.gearbox.output_inertia, "output_inertia", m);
	same(a.gearbox.min_upshift_interval, b.gearbox.min_upshift_interval, "min_upshift_interval", m);
	same(a.gearbox.min_downshift_interval, b.gearbox.min_downshift_interval, "min_downshift_interval", m);
	same(a.gearbox.first_gear_speed, b.gearbox.first_gear_speed, "first_gear_speed", m);
	same(a.gearbox.upshift_rpm_low, b.gearbox.upshift_rpm_low, "upshift_rpm_low", m);
	same(a.gearbox.upshift_rpm_high, b.gearbox.upshift_rpm_high, "upshift_rpm_high", m);
	same(a.gearbox.downshift_rpm_low, b.gearbox.downshift_rpm_low, "downshift_rpm_low", m);
	same(a.gearbox.downshift_rpm_high, b.gearbox.downshift_rpm_high, "downshift_rpm_high", m);
	same(a.gearbox.max_speed, b.gearbox.max_speed, "max_speed", m);
	same(a.tyre.mu, b.tyre.mu, "mu", m);
	same(a.tyre.bx, b.tyre.bx, "bx", m);
	same(a.tyre.cx, b.tyre.cx, "cx", m);
	same(a.tyre.ex, b.tyre.ex, "ex", m);
	same(a.tyre.by, b.tyre.by, "by", m);
	same(a.tyre.cy, b.tyre.cy, "cy", m);
	same(a.tyre.ey, b.tyre.ey, "ey", m);
	same(a.tyre.rolling_resistance, b.tyre.rolling_resistance, "rolling_resistance", m);
	same(a.tyre.low_speed_threshold, b.tyre.low_speed_threshold, "low_speed_threshold", m);
	same(a.suspension.mount_height, b.suspension.mount_height, "mount_height", m);
	same(a.suspension.nominal_length, b.suspension.nominal_length, "nominal_length", m);
	same(a.suspension.natural_frequency, b.suspension.natural_frequency, "natural_frequency", m);
	same(a.suspension.damping_ratio, b.suspension.damping_ratio, "damping_ratio", m);
	same(a.suspension.anti_roll_front, b.suspension.anti_roll_front, "anti_roll_front", m);
	same(a.suspension.anti_roll_rear, b.suspension.anti_roll_rear, "anti_roll_rear", m);
	for (int i = 0; i < 4; ++i) {
		const std::string w = "wheel " + std::to_string(i) + " ";
		same(a.wheels[i].x, b.wheels[i].x, w + "x", m);
		same(a.wheels[i].z, b.wheels[i].z, w + "z", m);
		same(a.wheels[i].radius, b.wheels[i].radius, w + "radius", m);
		same(a.wheels[i].inertia, b.wheels[i].inertia, w + "inertia", m);
		same(a.wheels[i].max_brake_torque, b.wheels[i].max_brake_torque, w + "brake", m);
		same(a.wheels[i].max_parking_brake_torque, b.wheels[i].max_parking_brake_torque, w + "parking brake", m);
		same(a.wheels[i].steered, b.wheels[i].steered, w + "steered", m);
		same(a.wheels[i].driven, b.wheels[i].driven, w + "driven", m);
	}
	same(a.wheelbase, b.wheelbase, "wheelbase", m);
	same(a.front_track, b.front_track, "front_track", m);
	same(a.max_steer_angle, b.max_steer_angle, "max_steer_angle", m);
	same(a.drag_area, b.drag_area, "drag_area", m);
	same(a.air_density, b.air_density, "air_density", m);
	return m;
}

bool load_default(VehicleDefinition &d, std::vector<std::string> &errors) {
	return parse_vehicle(read_file(std::string(DEFAULT_DIR) + "vehicle.toml"), "vehicle.toml", d, errors);
}

void test_default_manifest() {
	std::printf("default package manifest\n");
	Manifest m;
	std::vector<std::string> errors;
	const bool ok = parse_manifest(read_file(std::string(DEFAULT_DIR) + "package.toml"), "package.toml", m, errors);
	check(ok, "parses without errors" + (errors.empty() ? std::string() : ": " + errors[0]));
	check(m.format_major == 0 && m.format_minor == 2 && m.id == "omniabus.default-bus" && m.type == "vehicle" && m.kind == "bus" &&
					m.definition == "vehicle.toml" && m.model.empty() && m.license == "CC0-1.0",
			"fields");
}

void test_default_matches_builtin() {
	std::printf("default package = built-in parameters\n");
	VehicleDefinition d;
	std::vector<std::string> errors;
	const bool ok = load_default(d, errors);
	for (const std::string &e : errors) {
		std::printf("         %s\n", e.c_str());
	}
	check(ok, "vehicle.toml parses without errors");
	check(compare_params(d.sim, BusParams()) == 0, "every simulation parameter equals the built-in default");
	check(d.body.mass == 13000.0, "body mass");
	const Vec3 com = d.body.center_of_mass;
	check(com.x == 0.0 && com.y == 1.1 && com.z == 0.54, "centre of mass in the vehicle frame (bus.tscn)");
	check(!d.body.has_inertia, "inertia from the collision box, as before");
	check(d.doors.size() == 3 && d.lights.size() == 3 && d.switches.size() == 2 && d.displays.size() == 1,
			"doors, lights, switches, displays");
	check(d.scripts.size() == 1 && d.scripts[0] == "scripts/doors.lua", "scripts");
}

// Same straight-line point-mass drive as the integration tests, with any parameter set.
std::vector<double> drive_trace(const BusParams &p) {
	BusSim sim(p);
	DriverInput input;
	input.selector = Selector::Drive;
	double v = 0.0;
	std::vector<double> trace;
	const double mass = 13000.0, dt = 1.0 / 120.0;
	for (int step = 0; step < 120 * 40; ++step) {
		input.throttle = step < 120 * 25 ? 1.0 : 0.0;
		input.brake = step < 120 * 25 ? 0.0 : 0.6;
		WheelContact c[4];
		for (int i = 0; i < 4; ++i) {
			c[i].grounded = true;
			c[i].fz = 0.5 * (i < 2 ? 0.35 : 0.65) * mass * 9.81;
			c[i].vx = v;
		}
		sim.step(dt, input, c);
		double fx = 0.0;
		for (int i = 0; i < 4; ++i) {
			fx += sim.wheel(i).fx;
		}
		fx -= 0.5 * p.air_density * p.drag_area * v * std::abs(v);
		v += fx / mass * dt;
		if (step % 120 == 0) {
			trace.push_back(v);
		}
	}
	return trace;
}

void test_default_drives_the_same() {
	std::printf("default package drives like the built-in bus\n");
	VehicleDefinition d;
	std::vector<std::string> errors;
	load_default(d, errors);
	const std::vector<double> a = drive_trace(d.sim);
	const std::vector<double> b = drive_trace(BusParams());
	double max_diff = 0.0, top = 0.0;
	for (std::size_t i = 0; i < a.size(); ++i) {
		max_diff = std::max(max_diff, std::abs(a[i] - b[i]));
		top = std::max(top, b[i]);
	}
	std::printf("    40 s drive, top speed %.1f km/h, max difference %.3g m/s\n", top * 3.6, max_diff);
	check(top > 15.0 && max_diff < 1e-9, "identical speed trace");
}

// Parses the default definition with one textual replacement and returns the errors.
std::vector<std::string> errors_with(const std::string &from, const std::string &to) {
	std::string text = read_file(std::string(DEFAULT_DIR) + "vehicle.toml");
	const std::size_t at = text.find(from);
	if (at == std::string::npos) {
		return { "TEST BUG: '" + from + "' not found" };
	}
	text.replace(at, from.size(), to);
	VehicleDefinition d;
	std::vector<std::string> errors;
	parse_vehicle(text, "vehicle.toml", d, errors);
	return errors;
}

bool has_error(const std::vector<std::string> &errors, const std::string &fragment) {
	for (const std::string &e : errors) {
		if (e.find(fragment) != std::string::npos) {
			return true;
		}
	}
	std::printf("         expected an error containing '%s', got:\n", fragment.c_str());
	for (const std::string &e : errors) {
		std::printf("           %s\n", e.c_str());
	}
	return false;
}

void test_validation() {
	std::printf("definition validation\n");
	check(has_error(errors_with("mass = 13000.0", "mas = 13000.0"), "vehicle.toml:13: body.mas: unknown key"),
			"typos are unknown keys, with line number");
	check(has_error(errors_with("mass = 13000.0", "# no mass"), "body.mass: missing"), "required keys");
	check(has_error(errors_with("track = 1.80", "track = -1.80"), "axles[1].track: must be > 0"), "ranges");
	check(has_error(errors_with("mass = 13000.0", "mass = \"heavy\""), "body.mass: must be a number"), "types");
	check(has_error(errors_with("steered = true", "steered = 1"), "must be true or false"), "booleans are strict");
	check(has_error(errors_with("lockup_min_gear = 2", "lockup_min_gear = 2.5"), "must be an integer"), "integers");
	check(has_error(errors_with("[1200.0, 1200.0], [1600.0", "[1200.0, 1200.0], [1100.0"), "rpm must increase"),
			"torque curve order");
	check(has_error(errors_with("tyre = \"default\"\ntwin_tyres", "tyre = \"winter\"\ntwin_tyres"), "one tyre model"),
			"one tyre model in format 0.1");
	check(has_error(errors_with("name = \"middle\"", "name = \"front\""), "\"front\" is used twice"), "unique names");
	check(has_error(errors_with("close_time = 3.0\n\n[[doors]]\nname = \"middle\"",
							  "close_time = 3.0\nnodes = [\"Door1_Front\", \"Door1_Rear\"]\nopen_angles = [1.5]\n\n"
							  "[[doors]]\nname = \"middle\""),
				  "one angle per entry of nodes"),
			"door angles match the leaf nodes");
	{
		VehicleDefinition k;
		std::vector<std::string> e;
		std::string text = read_file(std::string(DEFAULT_DIR) + "vehicle.toml");
		text.replace(text.find("damping_ratio = 0.3"), 19,
				"damping_ratio = 0.3\n[suspension.kneeling]\nside = \"right\"\nlowering = 0.07\nlower_time = 2.0\nraise_time = 3.0");
		check(parse_vehicle(text, "vehicle.toml", k, e) && k.has_kneeling, "kneeling section enables the kneel output");
		check(k.kneeling.enabled && k.kneeling.right && !k.kneeling.left && k.kneeling.lowering == 0.07 &&
						k.kneeling.lower_time == 2.0 && k.kneeling.raise_time == 3.0,
				"kneeling parameters are kept for the suspension");
		std::string deep = text;
		deep.replace(deep.find("lowering = 0.07"), 15, "lowering = 0.15");
		deep.replace(deep.find("nominal_length = 0.35"), 21, "nominal_length = 0.1");
		VehicleDefinition kd;
		std::vector<std::string> ke;
		check(!parse_vehicle(deep, "vehicle.toml", kd, ke) && has_error(ke, "must be less than suspension.nominal_length"),
				"kneeling must leave spring travel");
	}
	{
		const std::string sounds = "[scripts]";
		const std::string with_sounds =
				"[[sounds]]\nname = \"door_buzzer\"\nkind = \"buzzer\"\n[[sounds]]\nname = \"node_chime\"\nkind = \"chime\"\n"
				"node = \"Cab\"\n[scripts]";
		std::string text = read_file(std::string(DEFAULT_DIR) + "vehicle.toml");
		text.replace(text.find(sounds), sounds.size(), with_sounds);
		VehicleDefinition d2;
		std::vector<std::string> e2;
		// Behind whatever sounds the default bus has itself.
		VehicleDefinition own;
		std::vector<std::string> own_errors;
		parse_vehicle(read_file(std::string(DEFAULT_DIR) + "vehicle.toml"), "vehicle.toml", own, own_errors, 2);
		const std::size_t n = own.sounds.size();
		check(parse_vehicle(text, "vehicle.toml", d2, e2, 2) && d2.sounds.size() == n + 2 && d2.sounds[n].kind == "buzzer" &&
						d2.sounds[n + 1].node == "Cab",
				"format 0.2: [[sounds]] with name, kind, node");
		VehicleDefinition d1;
		std::vector<std::string> e1;
		check(!parse_vehicle(text, "vehicle.toml", d1, e1, 1) && has_error(e1, "needs format_version \"0.2\""),
				"format 0.1 refuses [[sounds]]");
		check(has_error(errors_with("[scripts]", "[[sounds]]\nname = \"b\"\nkind = \"siren\"\n[scripts]"), "must be one of"),
				"sound kinds");
	}
	{
		const std::string anchor = "[scripts]";
		const std::string with_sound =
				"[sound.engine]\nposition = [0.0, 0.9, 5.4]\ncylinders = 8\nvolume = 1.5\nturbo = 0.5\n"
				"hum = 0.5\ngrowl = 1.6\nclatter = 0.65\nroughness = 2.0\nmuffling = 1.5\nfan = 0.0\ncab_damping = 0.6\n"
				"[sound.drivetrain]\nvolume = 0.0\nwhine = 3.0\n[sound.road]\ntyres = 2.0\nwind = 0.5\n"
				"[sound.air]\nvolume = 0.8\n[sound.signals]\nposition = [-0.6, 1.4, -5.0]\n[scripts]";
		std::string text = read_file(std::string(DEFAULT_DIR) + "vehicle.toml");
		VehicleDefinition plain;
		std::vector<std::string> pe;
		check(parse_vehicle(text, "vehicle.toml", plain, pe, 3) && !plain.sound.present && plain.sound.cylinders == 6 &&
						plain.sound.engine_volume == 1.0,
				"format 0.3: [sound] is optional, defaults without it");
		text.replace(text.find(anchor), anchor.size(), with_sound);
		VehicleDefinition d3;
		std::vector<std::string> e3;
		const SoundConfig &s = d3.sound;
		check(parse_vehicle(text, "vehicle.toml", d3, e3, 3) && s.present && s.has_engine_position &&
						s.engine_position.z == 5.4 && s.cylinders == 8 && s.engine_volume == 1.5 && s.turbo == 0.5 &&
						s.drivetrain_volume == 0.0 && s.tyres == 2.0 && s.wind == 0.5 && !s.has_air_position &&
						s.air_volume == 0.8 && s.has_signals_position && s.signals_volume == 1.0,
				"format 0.3: [sound] subtables read");
		check(s.hum == 0.5 && s.growl == 1.6 && s.clatter == 0.65 && s.roughness == 2.0 && s.muffling == 1.5 && s.fan == 0.0 &&
						s.cab_damping == 0.6 && s.whine == 3.0 && plain.sound.hum == 1.0 && plain.sound.cab_damping == 1.0,
				"[sound] character keys read, 1 without them");
		check(has_error(errors_with("[scripts]", "[sound.engine]\nmuffling = 3.5\n[scripts]"), "muffling") &&
						has_error(errors_with("[scripts]", "[sound.engine]\ncab_damping = -1.0\n[scripts]"), "cab_damping"),
				"[sound] character ranges");
		// Own recordings.
		const std::string loop = "[[sound.engine.loops]]\nfile = \"sounds/a.wav\"\nrpm = 600\n";
		std::string own = read_file(std::string(DEFAULT_DIR) + "vehicle.toml");
		own.replace(own.find(anchor), anchor.size(),
				"[sound.engine]\ncompressor = 0.0\n" + loop +
						"[[sound.engine.loops]]\nfile = \"sounds/in/b.wav\"\nrpm = 1400.5\nload = 1.0\nview = \"inside\"\nvolume = 0.5\n"
						"[sound.files]\ndoor_open = \"sounds/d.wav\"\n[[sounds]]\nname = \"own\"\nkind = \"chime\"\nfile = \"sounds/c.wav\"\n[scripts]");
		VehicleDefinition o;
		std::vector<std::string> oe;
		const bool own_ok = parse_vehicle(own, "vehicle.toml", o, oe, 3);
		check(own_ok && o.sound.compressor == 0.0 && o.sound.loops.size() == 2 && o.sound.loops[0].load == -1 &&
						o.sound.loops[0].view.empty() && o.sound.loops[0].volume == 1.0 && o.sound.loops[1].file == "sounds/in/b.wav" &&
						o.sound.loops[1].rpm == 1400.5 && o.sound.loops[1].load == 1 && o.sound.loops[1].view == "inside" &&
						o.sound.files.size() == 1 && o.sound.files[0].first == "door_open" && o.sounds.back().file == "sounds/c.wav",
				"recordings: loops, files, warning sound: " + (oe.empty() ? std::string() : oe[0]));
		const auto refuses = [&](const std::string &toml, const char *why) {
			check(has_error(errors_with("[scripts]", toml + "[scripts]"), why), std::string("recordings refused: ") + why);
		};
		check(errors_with("[scripts]", "[sound.files]\nshift = \"sounds/IDLE.WAV\"\n[scripts]").empty(), "recordings: capital .WAV accepted");
		refuses("[sound.files]\nshift = \"../a.wav\"\n", "sounds/ folder");
		refuses("[sound.files]\nshift = \"sounds/../../a.wav\"\n", "sounds/ folder");
		refuses("[sound.files]\nshift = \"scripts/a.wav\"\n", "sounds/ folder");
		refuses("[sound.files]\nshift = \"sounds/a.mp3\"\n", "export as WAV");
		refuses("[sound.files]\nshift = \"sounds/a.ogg\"\n", "export as WAV");
		refuses("[sound.files]\nhorn = \"sounds/a.wav\"\n", "horn");
		refuses(loop + "load = 0.5\n", "must be 0.0 (no load) or 1.0");
		refuses(loop + "load = nan\n", "load");
		refuses(loop + "view = \"roof\"\n", "must be one of");
		refuses(loop + loop, "another loop has the same rpm");
		refuses(loop + loop + "view = \"outside\"\n", "another loop has the same rpm");
		refuses(loop + "view = \"inside\"\n", "for the outside too");
		refuses("[[sound.engine.loops]]\nfile = \"sounds/a.wav\"\n", "rpm: missing");
		std::string many;
		for (int i = 0; i < 25; ++i) {
			many += "[[sound.engine.loops]]\nfile = \"sounds/a.wav\"\nrpm = " + std::to_string(600 + i) + "\n";
		}
		refuses(many, "loops");
		VehicleDefinition d2;
		std::vector<std::string> e2;
		check(!parse_vehicle(text, "vehicle.toml", d2, e2, 2) && has_error(e2, "needs format_version \"0.3\""),
				"format 0.2 refuses [sound]");
		check(has_error(errors_with("[scripts]", "[sound.engine]\ncylinders = 20\n[scripts]"), "between 1 and 16"),
				"[sound.engine] cylinders range");
		check(has_error(errors_with("[scripts]", "[sound.engine]\nvolume = 9.0\n[scripts]"), "volume"),
				"[sound] volume range");
		check(has_error(errors_with("[scripts]", "[sound.horn]\nvolume = 1.0\n[scripts]"), "horn"),
				"[sound] unknown subtable is an error");
		check(has_error(errors_with("[scripts]", "[sound.road]\nsqueal = 1.0\n[scripts]"), "squeal"),
				"[sound.road] unknown key is an error");
	}
	check(has_error(errors_with("name = \"middle\"", "name = \"Middle Door\""), "a-z, 0-9 or _"), "signal names");
	check(has_error(errors_with("files = [\"scripts/doors.lua\"]", "files = [\"../../evil.lua\"]"), "relative path inside"),
			"script paths stay inside the package");
	check(has_error(errors_with("[[axles]]\nname = \"rear\"",
							  "[[axles]]\nname = \"mid\"\nz = 0.0\ntrack = 1.8\nwheel_radius = 0.478\nwheel_inertia = 25.0\n"
							  "steered = false\ndriven = true\nbrake_torque = 1.0\nparking_brake_torque = 0.0\n"
							  "anti_roll = 1.0\ntyre = \"default\"\n[[axles]]\nname = \"rear\""),
				  "exactly two axles"),
			"two axles in format 0.1");
	check(has_error(errors_with("z = -3.2625", "z = 9.0"), "front to rear"), "axle order");
	check(has_error(errors_with("[body]", "[body]\n\"x\\n::error forged\" = 1"), "\\x0a::error forged: unknown key"),
			"control characters in keys are escaped in messages");
	{
		std::string dotted = "[body]\nx";
		for (int i = 0; i < 150000; ++i) {
			dotted += ".a";
		}
		check(has_error(errors_with("[body]", dotted + " = 1\n[body]"), "nested deeper than 32"),
				"deeply dotted keys are refused before parsing (no stack overflow)");
		std::string header = "[x";
		for (int i = 0; i < 150000; ++i) {
			header += ".a";
		}
		check(has_error(errors_with("[body]", header + "]\n[body]"), "nested deeper than 32"), "deep table headers too");
		check(errors_with("[body]", "[body]").empty(), "normal files pass the depth check");
		const char *const headers[] = { "[\n", "[#x\n", "[=\n", "[[\n", "[ \t\n" };
		bool all = true;
		for (const char *h : headers) {
			all = has_error(errors_with("[body]", std::string(h) + "[body]"), "table header without a key") && all;
		}
		check(all, "table headers without a key are refused before toml++ (it asserts)");
		{
			// toml++ asserts when a bracket closes the wrong kind; the pre-check refuses it first.
			const char *const mismatched[] = { "x = [}\n", "x = [1,}\n", "x = [[}]]\n", "x = {a = [}]}\n" };
			bool refused = true;
			for (const char *m : mismatched) {
				refused = has_error(errors_with("[body]", std::string(m) + "[body]"), "mismatched brackets") && refused;
			}
			check(refused, "mismatched brackets are refused before toml++ (it asserts)");
		}
		{
			const char *const dates[] = { "x = 1979-05-27t:\n", "x = 1979-05-27 2\n", "x = 1979-05-27\n", "x = 07:32:00\n" };
			bool refused = true;
			for (const char *d : dates) {
				refused = has_error(errors_with("[body]", std::string(d) + "[body]"), "dates and times are not supported") && refused;
			}
			check(refused, "bare dates and times are refused before toml++ (its date parser asserts)");
			check(errors_with("[body]", "[body]\n# 2026-12-03 07:30 note\n").size() == 0 ||
							!has_error(errors_with("[body]", "[body]\n# 2026-12-03 07:30 note\n"), "dates"),
					"dates in comments and strings are fine");
		}
		{
			// toml++ skips a leading byte order mark: the pre-check must too.
			VehicleDefinition bom;
			std::vector<std::string> bom_errors;
			parse_vehicle("\xEF\xBB\xBF[\n" + read_file(std::string(DEFAULT_DIR) + "vehicle.toml"), "vehicle.toml", bom, bom_errors);
			check(has_error(bom_errors, "table header without a key"), "a byte order mark does not hide a header without a key");
		}
		all = true;
		// A wrong idea of where a multi-line string ends must not hide a deep key from the check.
		std::string deep = "x";
		for (int i = 0; i < 100000; ++i) {
			deep += ".a";
		}
		const char *const prefixes[] = { "note = \"\"\"a\\\"\"\"\"\n", "note = \"\"\"a\"\"\"\"\n",
			"note = \"\"\"a\"\"\"\"\"\n", "note = '''a''''\n", "note = '''a'''''\n" };
		for (const char *prefix : prefixes) {
			const bool caught = has_error(errors_with("[body]", "[body]\n" + std::string(prefix) + deep + " = 1"), "nested deeper");
			if (!caught) {
				std::printf("         not caught after: %s", prefix);
			}
			all = caught && all;
		}
		check(all, "multi-line strings with escapes and extra closing quotes cannot hide deep keys");
		std::string inline_deep = "x = ";
		for (int i = 0; i < 20; ++i) {
			inline_deep += "{ a = ";
		}
		check(has_error(errors_with("[body]", "[body]\n" + inline_deep + "1"), "nested deeper than 16"),
				"deep inline tables are refused");
	}
	check(has_error(errors_with("key = \"O\"", "key = \"\\n::error::x\""), "must be a key name"), "switch keys are key names");
	check(!is_safe_relative_path("scripts/a\nb.lua"), "paths with control characters are unsafe");
	check(has_error(errors_with("driven = true", "driven = false"), "at least one axle must be driven"), "a driven axle");
	check(has_error(errors_with("steered = true", "steered = false"), "steers the front axle only"), "front axle steers");
	check(has_error(errors_with("[tyres.default]", "[tyres.summer]"), "no [tyres.default]"), "tyre reference exists");
	check(has_error(errors_with("[body]", "[body]\nfriction_note = \"\""), "unknown key") &&
					has_error(errors_with("text = \"\"", "text = \"\"\nnode = \"\""), "displays[0].node: must not be empty"),
			"empty optional strings are errors (except texts)");
	check(has_error(errors_with("upshift_rpm = [1300.0, 1900.0]", "upshift_rpm = [600.0, 900.0]"), "above downshift_rpm"),
			"upshift points above downshift points");
	check(has_error(errors_with("[scripts]", "[[instruments]]\nname = \"speedometer\"\nnode = \"\"\nsource = \"speed\"\n"
											  "input_range = [0.0, 30.0]\nangle_range = [0.0, 4.0]\n[scripts]"),
				  "instruments[0].node: must not be empty"),
			"instrument nodes must not be empty");
	check(has_error(errors_with("[body]", "[body\n"), "vehicle.toml:12:"), "TOML syntax errors with line number");
	check(errors_with("[scripts]", "[electrics]\nvoltage = 24.0\nbattery_capacity = 806400.0\n[scripts]").empty(),
			"reserved sections validate");
	check(has_error(errors_with("[scripts]", "[electrics]\nvoltag = 24.0\n[scripts]"), "electrics.voltag: unknown key"),
			"reserved sections are strict too");
}

void test_manifest_validation() {
	std::printf("manifest validation\n");
	const std::string base = read_file(std::string(DEFAULT_DIR) + "package.toml");
	auto errors_for = [&](const std::string &from, const std::string &to) {
		std::string text = base;
		const std::size_t at = text.find(from);
		if (at != std::string::npos) {
			text.replace(at, from.size(), to);
		}
		Manifest m;
		std::vector<std::string> errors;
		parse_manifest(text, "package.toml", m, errors);
		return errors;
	};
	check(has_error(errors_for("format_version = \"0.2\"", "format_version = \"1.0\""), "not supported"),
			"other major format versions are refused");
	check(has_error(errors_for("format_version = \"0.2\"", "format_version = \"0.9\""), "not supported"),
			"newer minor versions are refused");
	check(has_error(errors_for("format_version = \"0.2\"", "format_version = \"zero\""), "MAJOR.MINOR"), "version syntax");
	check(has_error(errors_for("id = \"omniabus.default-bus\"", "id = \"Default Bus\""), "publisher.name"), "package ids");
	check(has_error(errors_for("version = \"0.2.0\"", "version = \"latest\""), "semantic version"), "semantic versions");
	check(has_error(errors_for("kind = \"bus\"", "# no kind"), "kind: missing") &&
					has_error(errors_for("kind = \"bus\"", "kind = \"tram\""), "must be one of"),
			"kind is required (format 0.1: bus)");
	check(has_error(errors_for("repository = \"https://github.com/OmniaBus/omniabus\"", "repository = \"git@github.com:x/y\""),
				  "repository: must be an https:// URL"),
			"repository URLs");
	check(has_error(errors_for("definition = \"vehicle.toml\"", "definition = \"/etc/passwd.toml\""), "relative path"),
			"absolute paths");
	check(has_error(errors_for("id = \"omniabus.default-bus\"", "id = \"\""), "id: must not be empty") &&
					has_error(errors_for("definition = \"vehicle.toml\"", "definition = \"\""), "definition: must not be empty"),
			"required strings must not be empty");
	check(has_error(errors_for("[dependencies]", "[dependencies]\n\"Bad Id\" = \"1.0\""), "not a valid package id"),
			"dependency ids");
	check(errors_for("[dependencies]", "[dependencies]\n\"someone.sound-pack\" = \">=1.2\"").empty(), "dependencies");
	check(has_error(errors_for("[dependencies]", "[dependencies]\n\"someone.sound-pack\" = \"\""), "must not be empty"),
			"dependency requirements must not be empty");
	check(has_error(errors_for("[dependencies]", "[dependencies]\n\"someone.sound-pack\" = \"newest\""),
				  "not a version requirement"),
			"dependency requirements are checked");
	check(has_error(errors_for("game_version = \">=0.1\"", "game_version = \">= zero\""), "game_version: is not a version"),
			"game_version requirements are checked");
	check(errors_for("format_version = \"0.2\"", "format_version = \"0.1\"").empty(), "format 0.1 is still supported");
	check(has_error(errors_for("version = \"0.2.0\"", "version = \"0.1.0+build.5\""), "semantic version"),
			"no +build metadata in package versions (mod index, ADR 0015)");
}

void test_semver() {
	std::printf("versions and requirements\n");
	struct Case {
		const char *req, *version;
		bool match;
	};
	const Case cases[] = {
		{ ">=0.1", "0.1.0", true }, { ">=0.1", "0.0.9", false }, { ">=0.3", "0.1.0", false },
		{ "^1.4", "1.9.0", true }, { "^1.4", "2.0.0", false }, { "1.4", "1.4.0", true }, { "1.4", "1.3.9", false },
		{ "^0.2.3", "0.2.9", true }, { "^0.2.3", "0.3.0", false }, { "^0.0.3", "0.0.4", false }, { "^0", "0.9.9", true },
		{ "^0.0", "0.0.9", true }, { "^0.0", "0.1.0", false },
		{ "~1.4.2", "1.4.9", true }, { "~1.4.2", "1.5.0", false }, { "~1", "1.9.0", true },
		{ "=2.0.0", "2.0.0", true }, { "=2.0.0", "2.0.1", false }, { "=2.0", "2.0.7", true },
		{ "<=1.2", "1.2.9", true }, { "<=1.2", "1.3.0", false }, { ">1.2", "1.2.9", false }, { ">1.2", "1.3.0", true },
		{ ">1.2.3", "1.2.4", true }, { "<2", "1.99.0", true }, { "<2", "2.0.0", false },
		{ ">=1.2, <2", "1.5.0", true }, { ">=1.2, <2", "2.0.0", false }, { " >= 1.2 ,< 2 ", "1.2.0", true },
		{ "*", "7.0.0", true }, { "1.*", "1.7.0", true }, { "1.*", "2.0.0", false }, { "1.2.x", "1.2.5", true },
		// Pre-releases only match a requirement naming one of the same MAJOR.MINOR.PATCH.
		{ ">=0.1", "0.2.0-beta.1", false }, { ">=0.2.0-alpha", "0.2.0-beta.1", true },
		{ ">=0.2.0-alpha", "0.3.0-beta.1", false }, { ">=0.2.0-alpha", "0.3.0", true }, { "*", "1.0.0-rc.1", false },
		// Pre-release precedence (SemVer 2.0 example order).
		{ "<1.0.0-alpha.1", "1.0.0-alpha", true }, { "<1.0.0-alpha.beta", "1.0.0-alpha.1", true },
		{ "<1.0.0-beta.11", "1.0.0-beta.2", true }, { "<1.0.0-rc.1", "1.0.0-beta.11", true },
		{ ">1.0.0-rc.1", "1.0.0", true }, { ">=1.0.0-next", "1.0.0-next", true },
	};
	bool ok = true;
	for (const Case &c : cases) {
		if (version_matches(c.req, c.version) != c.match) {
			std::printf("         \"%s\" vs %s: expected %s\n", c.req, c.version, c.match ? "match" : "no match");
			ok = false;
		}
	}
	check(ok, "Cargo requirement semantics (partial versions, caret, tilde, pre-releases)");
	const char *bad_req[] = { "", "newest", ">=", ">=1.2.3.4", "1.*.3", "*.1", ">=01.2", "1.2-beta", ">=1.2,", "=>1.2", "^^1" };
	ok = true;
	for (const char *r : bad_req) {
		VersionRequirement req;
		std::string why;
		if (parse_requirement(r, req, why)) {
			std::printf("         accepted requirement '%s'\n", r);
			ok = false;
		}
	}
	check(ok, "malformed requirements are refused");
	const char *bad_ver[] = { "1.2", "1.2.3.4", "01.2.3", "1.2.3-", "1.2.3-01", "1.2.*", "1.2.3+", "v1.2.3", "1.2.3 " };
	ok = true;
	for (const char *v : bad_ver) {
		Version x;
		if (parse_version(v, x)) {
			std::printf("         accepted version '%s'\n", v);
			ok = false;
		}
	}
	Version b;
	check(ok && parse_version("1.2.3-rc.1+build.7", b) && b.pre.size() == 2 && !parse_version("1.2.3+b", b, false),
			"malformed versions are refused; build metadata only where allowed");
}

void test_kneeling() {
	std::printf("kneeling\n");
	KneelingParams p;
	p.enabled = true;
	p.left = false;
	p.right = true;
	p.lowering = 0.08;
	p.lower_time = 2.0;
	p.raise_time = 4.0;
	Kneeling k(p);
	const double dt = 1.0 / 120.0;
	for (int i = 0; i < 120; ++i) {
		k.step(dt, true, 0.0);
	}
	check_near(k.position(), 0.5, 1e-9, "lowers over lower_time");
	check_near(k.offset(1), 0.04, 1e-9, "front right spring shortened");
	check_near(k.offset(3), 0.04, 1e-9, "rear right spring shortened");
	check(k.offset(0) == 0.0 && k.offset(2) == 0.0, "left side stays up");
	for (int i = 0; i < 240; ++i) {
		k.step(dt, true, 0.0);
	}
	check_near(k.position(), 1.0, 1e-12, "fully lowered, clamped");
	for (int i = 0; i < 120; ++i) {
		k.step(dt, false, 0.0);
	}
	check_near(k.position(), 0.75, 1e-9, "rises over raise_time");
	k.step(dt, true, 2.0);
	check(k.position() < 0.75, "above walking speed a lowered bus rises");
	Kneeling up(p);
	for (int i = 0; i < 120; ++i) {
		up.step(dt, true, 1.5);
	}
	check(up.position() == 0.0, "no kneeling above walking speed (5 km/h)");
	for (int i = 0; i < 120; ++i) {
		up.step(dt, true, -1.0);
	}
	check(up.position() > 0.0, "kneels at walking speed, also reversing");
	KneelingParams both = p;
	both.left = true;
	Kneeling kb(both);
	kb.step(10.0, true, 0.0);
	check(kb.offset(0) == 0.08 && kb.offset(3) == 0.08, "side both lowers all wheels");
	Kneeling none;
	none.step(1.0, true, 0.0);
	check(none.position() == 0.0, "no kneeling without [suspension.kneeling]");
}

void test_safe_paths() {
	std::printf("package-relative paths\n");
	const char *good[] = { "vehicle.toml", "scripts/doors.lua", "a/b/c.lua", "..x/y.lua" };
	const char *bad[] = { "", "/etc/passwd", "../x.lua", "a/../b.lua", "a/./b", "C:\\x", "c:x", "a\\b", "a//b", "a/" };
	bool ok = true;
	for (const char *p : good) {
		ok = ok && is_safe_relative_path(p);
	}
	for (const char *p : bad) {
		if (is_safe_relative_path(p)) {
			std::printf("         accepted '%s'\n", p);
			ok = false;
		}
	}
	check(ok, "relative paths inside the package only");
}

} // namespace

void run_bus_package_tests() {
	test_default_manifest();
	test_default_matches_builtin();
	test_default_drives_the_same();
	test_validation();
	test_manifest_validation();
	test_safe_paths();
	test_semver();
	test_kneeling();
}
