#pragma once

#include <godot_cpp/classes/ref.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>

#include "package/bus_package.h"

namespace godot {

// A loaded and validated bus package (docs/formats/bus-package-v0.md). Positions returned to
// GDScript are in the vehicle frame (x right, y up, -z forward), like BusVehicle.
class BusPackage : public RefCounted {
	GDCLASS(BusPackage, RefCounted)

protected:
	static void _bind_methods();

public:
	// Reads <dir>/package.toml and the definition it names. Returns OK or ERR_PARSE_ERROR /
	// ERR_FILE_NOT_FOUND; get_errors() lists every problem.
	Error load(const String &p_dir);
	bool is_loaded() const { return loaded_; }
	PackedStringArray get_errors() const { return errors_; }
	String get_directory() const { return dir_; }

	Dictionary get_manifest() const;
	Dictionary get_body() const;
	Array get_doors() const;
	Array get_lights() const;
	Array get_displays() const;
	Array get_switches() const;
	Array get_instruments() const;
	Array get_sounds() const;
	// [sound] (format 0.3): cylinders, engine_volume, turbo, hum, growl, clatter, roughness,
	// muffling, fan, cab_damping, compressor, drivetrain_volume, whine, tyres, wind, loops
	// ([{file, rpm, load: 0 | 1 | -1 = every, view: "" | "outside" | "inside", volume}]), files ({effect: path}),
	// air_volume, signals_volume (defaults without the table), idle_rpm and governor_rpm (from
	// [engine]) and engine_position /
	// air_position / signals_position (Vector3) only where the package sets them.
	Dictionary get_sound_config() const;
	// Every model node the definition names: [{"key": "axles[0].wheel_nodes[1]", "node": "Wheel_FR"}, …].
	Array get_node_bindings() const;
	// Kneeling parameters ({} without [suspension.kneeling]): side, lowering, lower_time, raise_time.
	Dictionary get_kneeling() const;
	PackedStringArray get_script_paths() const;

	// The game's SemVer version (project setting application/config/version, ADR 0015).
	static String get_game_version();
	// True if `version` satisfies the requirement (Cargo syntax, e.g. ">=0.1, <0.3").
	static bool version_matches(const String &p_requirement, const String &p_version);
	// A SemVer version without build metadata (as package manifests and the mod index require).
	static bool is_version(const String &p_version);
	// A well-formed version requirement.
	static bool is_requirement(const String &p_requirement);
	// True if this game reads packages of format "MAJOR.MINOR" (the bus package format, ADR 0013).
	static bool is_format_supported(const String &p_format_version);
	// <0, 0, >0 by SemVer precedence; malformed versions sort before every valid one.
	static int compare_versions(const String &p_a, const String &p_b);
	// Reads a package file like read_text(); returns {"data": PackedByteArray} or {"error": String}.
	static Dictionary read_file(const String &p_root, const String &p_relative, int64_t p_max_bytes);

	const omnia::package::VehicleDefinition &definition() const { return definition_; }

	// Reads the package file <p_root>/<p_relative> with a size limit. On a real file system the
	// file must be a regular file whose real path (symlinks resolved) stays inside the package.
	static bool read_text(const String &p_root, const String &p_relative, int64_t p_max_bytes, std::string &r_text,
			String &r_error);

private:
	bool loaded_ = false;
	String dir_;
	PackedStringArray errors_;
	omnia::package::Manifest manifest_;
	omnia::package::VehicleDefinition definition_;
};

} // namespace godot
