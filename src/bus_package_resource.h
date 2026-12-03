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
	PackedStringArray get_script_paths() const;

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
