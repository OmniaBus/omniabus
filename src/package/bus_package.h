#pragma once
// Bus package loader (format 0.1, docs/formats/bus-package-v0.md, ADR 0013): parses and
// validates the manifest (package.toml) and the vehicle definition (vehicle.toml) and turns the
// definition into simulation parameters. Pure C++ without Godot includes (tests/sim/).

#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include "sim/bus_params.h"
#include "sim/kneeling.h"

namespace omnia::package {

constexpr int FORMAT_MAJOR = 0;
constexpr int FORMAT_MINOR = 3; // 0.2 = 0.1 + [[sounds]]; 0.3 = 0.2 + [sound]

struct Vec3 {
	double x = 0.0, y = 0.0, z = 0.0;
};

// All positions in package files use the vehicle frame of BusVehicle and of the bus model
// (docs/formats/bus-package-v0.md, "Model node names"): +X right, +Y up, -Z forward, metres; origin on the ground below
// the middle of the body at nominal ride height. No conversion is needed.

struct Manifest {
	int format_major = 0, format_minor = 0;
	std::string id, name, version, type, kind, license, description;
	std::vector<std::string> authors;
	std::vector<std::pair<std::string, std::string>> dependencies; // id, version requirement
	std::string definition; // relative path
	std::string model; // relative path, empty = placeholder body
	std::string repository, homepage; // https URLs (optional)
	std::string game_version; // requirement on the game version, e.g. ">=0.3" (optional)
};

struct Body {
	double mass = 0.0;
	Vec3 center_of_mass; // vehicle frame
	bool has_inertia = false;
	Vec3 inertia; // kg*m^2 about the centre of mass (principal axes)
	double length = 0.0, width = 0.0, height = 0.0, ground_clearance = 0.0;
	double friction = 0.0;
	double drag_coefficient = 0.0, frontal_area = 0.0;
};

struct Axle {
	std::string name;
	double z = 0.0, track = 0.0; // z: -forward
	bool twin_tyres = false;
	std::vector<std::string> wheel_nodes; // left, right
};

struct Door {
	std::string name, side, mechanism;
	double z = 0.0, width = 0.0, height = 0.0, open_time = 0.0, close_time = 0.0;
	std::vector<std::string> nodes;
	std::vector<double> open_angles; // rad per node (swing doors), empty = from the model
};

struct Light {
	std::string name, kind;
	std::vector<std::string> nodes;
};

struct Display {
	std::string name, kind, node, text;
};

struct Switch {
	std::string name, kind, key, node;
};

// Warning sounds (format 0.2): output "sound.<name>" (bool). A buzzer sounds while the output is
// true, a chime rings once when it turns true.
struct Sound {
	std::string name, kind, node;
	std::string file; // own recording (format 0.3), "" = the synthesized tone
};

// An engine recording at a fixed rpm ([[sound.engine.loops]]).
struct SoundLoop {
	std::string file;
	double rpm = 0.0;
	int load = -1; // 0 without, 1 with full load, -1 = for every load
	std::string view; // "outside", "inside" (taken in the cab) or "" = both
	double volume = 1.0;
};

// Vehicle sound character (format 0.3, optional [sound]): the game synthesizes engine, drivetrain,
// road, air and signal sounds; these keys place and weight them. Without [sound] every value
// keeps its default (positions then follow from the body).
struct SoundConfig {
	bool present = false;
	bool has_engine_position = false, has_air_position = false, has_signals_position = false;
	Vec3 engine_position, air_position, signals_position; // vehicle frame
	int cylinders = 6;
	double engine_volume = 1.0, turbo = 1.0, drivetrain_volume = 1.0;
	// Character of the engine: 1 = the default bus, 0 = none (omnia::audio::EngineTraits).
	double hum = 1.0, growl = 1.0, clatter = 1.0, roughness = 1.0, muffling = 1.0, fan = 1.0, whine = 1.0;
	double cab_damping = 1.0; // how much of the engine the closed cab keeps out
	double compressor = 1.0; // air compressor
	std::vector<SoundLoop> loops; // recordings instead of the synthesized engine
	std::vector<std::pair<std::string, std::string>> files; // effect name -> recording ([sound.files])
	double tyres = 1.0, wind = 1.0, air_volume = 1.0, signals_volume = 1.0;
};

struct Instrument {
	std::string name, node, source, axis;
	double input_min = 0.0, input_max = 1.0, angle_min = 0.0, angle_max = 0.0;
};

struct VehicleDefinition {
	Body body;
	omnia::sim::BusParams sim; // vehicle frame, ready for BusSim
	std::string steering_wheel_node;
	double steering_wheel_ratio = 0.0; // steering wheel angle / road wheel angle
	bool has_kneeling = false; // [suspension.kneeling] present: output "kneel"
	omnia::sim::KneelingParams kneeling; // enabled = has_kneeling
	std::vector<Axle> axles;
	std::vector<Door> doors;
	std::vector<Light> lights;
	std::vector<Display> displays;
	std::vector<Switch> switches;
	std::vector<Sound> sounds;
	SoundConfig sound;
	std::vector<Instrument> instruments;
	int script_api = 0;
	std::vector<std::string> scripts; // relative paths
};

// Both return false and append human-readable messages ("vehicle.toml:12: axles[1].track: …")
// to `errors` if the file is invalid. Unknown keys are errors (typos must not pass silently).
bool parse_manifest(std::string_view text, const std::string &source, Manifest &out, std::vector<std::string> &errors);
// format_minor: the manifest's format version (keys added by later minors are refused before).
bool parse_vehicle(std::string_view text, const std::string &source, VehicleDefinition &out, std::vector<std::string> &errors,
		int format_minor = FORMAT_MINOR);

// A package-relative path: forward slashes, no "..", not absolute, no backslashes or colons.
bool is_safe_relative_path(std::string_view path);

} // namespace omnia::package
