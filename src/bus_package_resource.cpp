#include "bus_package_resource.h"

#include <filesystem>

#include <godot_cpp/classes/file_access.hpp>
#include <godot_cpp/classes/project_settings.hpp>
#include <godot_cpp/core/class_db.hpp>

using namespace godot;
using omnia::package::Vec3;

namespace {
constexpr int64_t MAX_TOML_BYTES = 1024 * 1024;

String str(const std::string &s) {
	return String::utf8(s.c_str(), static_cast<int64_t>(s.size()));
}

PackedStringArray strings(const std::vector<std::string> &v) {
	PackedStringArray out;
	for (const std::string &s : v) {
		out.push_back(str(s));
	}
	return out;
}

Vector3 vec(const Vec3 &v) {
	return Vector3(static_cast<real_t>(v.x), static_cast<real_t>(v.y), static_cast<real_t>(v.z));
}
} // namespace

void BusPackage::_bind_methods() {
	ClassDB::bind_method(D_METHOD("load", "dir"), &BusPackage::load);
	ClassDB::bind_method(D_METHOD("is_loaded"), &BusPackage::is_loaded);
	ClassDB::bind_method(D_METHOD("get_errors"), &BusPackage::get_errors);
	ClassDB::bind_method(D_METHOD("get_directory"), &BusPackage::get_directory);
	ClassDB::bind_method(D_METHOD("get_manifest"), &BusPackage::get_manifest);
	ClassDB::bind_method(D_METHOD("get_body"), &BusPackage::get_body);
	ClassDB::bind_method(D_METHOD("get_doors"), &BusPackage::get_doors);
	ClassDB::bind_method(D_METHOD("get_lights"), &BusPackage::get_lights);
	ClassDB::bind_method(D_METHOD("get_displays"), &BusPackage::get_displays);
	ClassDB::bind_method(D_METHOD("get_switches"), &BusPackage::get_switches);
	ClassDB::bind_method(D_METHOD("get_instruments"), &BusPackage::get_instruments);
	ClassDB::bind_method(D_METHOD("get_script_paths"), &BusPackage::get_script_paths);
}

namespace {
// Symlinks, devices and FIFOs must not let a package read (or block on) files outside it. Paths
// inside an exported .pck have no file system path: there is nothing to resolve.
bool inside_package(const String &p_root, const String &p_path, String &r_error) {
	namespace fs = std::filesystem;
	const String root = ProjectSettings::get_singleton()->globalize_path(p_root);
	const String path = ProjectSettings::get_singleton()->globalize_path(p_path);
	if (p_root.begins_with("res://") && !root.is_absolute_path()) {
		return true; // res:// of an exported game: inside the .pck, no file system path
	}
	std::error_code ec;
	const fs::path real_root = fs::canonical(fs::u8path(root.utf8().get_data()), ec);
	if (ec) {
		return true; // not on the file system (e.g. packed)
	}
	const fs::path real = fs::canonical(fs::u8path(path.utf8().get_data()), ec);
	const bool regular = !ec && fs::is_regular_file(real, ec) && !ec;
	const fs::path rel = regular ? real.lexically_relative(real_root) : fs::path();
	if (!regular || rel.empty() || *rel.begin() == "..") {
		r_error = p_path + String(": not a regular file inside the package");
		return false;
	}
	return true;
}
} // namespace

bool BusPackage::read_text(const String &p_root, const String &p_relative, int64_t p_max_bytes, std::string &r_text,
		String &r_error) {
	const String p_path = p_root.path_join(p_relative);
	if (!inside_package(p_root, p_path, r_error)) {
		return false;
	}
	Ref<FileAccess> f = FileAccess::open(p_path, FileAccess::READ);
	if (f.is_null()) {
		r_error = p_path + String(": cannot open");
		return false;
	}
	const int64_t len = static_cast<int64_t>(f->get_length());
	if (len > p_max_bytes) {
		r_error = p_path + String(": larger than ") + String::num_int64(p_max_bytes) + String(" bytes");
		return false;
	}
	const PackedByteArray bytes = f->get_buffer(len);
	r_text.assign(reinterpret_cast<const char *>(bytes.ptr()), static_cast<size_t>(bytes.size()));
	return true;
}

Error BusPackage::load(const String &p_dir) {
	loaded_ = false;
	errors_.clear();
	manifest_ = {};
	definition_ = {};
	dir_ = p_dir;
	std::vector<std::string> errors;

	std::string text;
	String err;
	if (!read_text(p_dir, "package.toml", MAX_TOML_BYTES, text, err)) {
		errors_.push_back(err);
		return ERR_FILE_NOT_FOUND;
	}
	if (!omnia::package::parse_manifest(text, "package.toml", manifest_, errors)) {
		errors_ = strings(errors);
		return ERR_PARSE_ERROR;
	}
	if (!read_text(p_dir, str(manifest_.definition), MAX_TOML_BYTES, text, err)) {
		errors_.push_back(err);
		return ERR_FILE_NOT_FOUND;
	}
	if (!omnia::package::parse_vehicle(text, manifest_.definition, definition_, errors)) {
		errors_ = strings(errors);
		return ERR_PARSE_ERROR;
	}
	for (const std::string &script : definition_.scripts) {
		if (!FileAccess::file_exists(p_dir.path_join(str(script)))) {
			errors_.push_back(str(manifest_.definition) + ": scripts.files: " + str(script) + " not found");
		}
	}
	if (!manifest_.model.empty() && !FileAccess::file_exists(p_dir.path_join(str(manifest_.model)))) {
		errors_.push_back("package.toml: model: " + str(manifest_.model) + " not found");
	}
	if (!errors_.is_empty()) {
		return ERR_FILE_NOT_FOUND;
	}
	loaded_ = true;
	return OK;
}

Dictionary BusPackage::get_manifest() const {
	Dictionary d;
	const omnia::package::Manifest &m = manifest_;
	d["format_version"] = String::num_int64(m.format_major) + "." + String::num_int64(m.format_minor);
	d["id"] = str(m.id);
	d["name"] = str(m.name);
	d["version"] = str(m.version);
	d["type"] = str(m.type);
	d["kind"] = str(m.kind);
	d["license"] = str(m.license);
	d["authors"] = strings(m.authors);
	d["description"] = str(m.description);
	d["definition"] = str(m.definition);
	d["model"] = str(m.model);
	d["repository"] = str(m.repository);
	d["homepage"] = str(m.homepage);
	d["game_version"] = str(m.game_version);
	Dictionary deps;
	for (const auto &[id, req] : m.dependencies) {
		deps[str(id)] = str(req);
	}
	d["dependencies"] = deps;
	return d;
}

Dictionary BusPackage::get_body() const {
	Dictionary d;
	const omnia::package::Body &b = definition_.body;
	d["mass"] = b.mass;
	d["center_of_mass"] = vec(b.center_of_mass);
	d["inertia"] = b.has_inertia ? vec(b.inertia) : Vector3();
	d["size"] = Vector3(static_cast<real_t>(b.width), static_cast<real_t>(b.height), static_cast<real_t>(b.length));
	d["ground_clearance"] = b.ground_clearance;
	d["friction"] = b.friction;
	return d;
}

Array BusPackage::get_doors() const {
	Array out;
	for (const omnia::package::Door &door : definition_.doors) {
		Dictionary d;
		d["name"] = str(door.name);
		d["side"] = str(door.side);
		d["mechanism"] = str(door.mechanism);
		d["z"] = door.z;
		d["width"] = door.width;
		d["height"] = door.height;
		d["open_time"] = door.open_time;
		d["close_time"] = door.close_time;
		d["nodes"] = strings(door.nodes);
		PackedFloat64Array angles;
		for (double a : door.open_angles) {
			angles.push_back(a);
		}
		d["open_angles"] = angles;
		out.push_back(d);
	}
	return out;
}

Array BusPackage::get_lights() const {
	Array out;
	for (const omnia::package::Light &l : definition_.lights) {
		Dictionary d;
		d["name"] = str(l.name);
		d["kind"] = str(l.kind);
		d["nodes"] = strings(l.nodes);
		out.push_back(d);
	}
	return out;
}

Array BusPackage::get_displays() const {
	Array out;
	for (const omnia::package::Display &x : definition_.displays) {
		Dictionary d;
		d["name"] = str(x.name);
		d["kind"] = str(x.kind);
		d["node"] = str(x.node);
		d["text"] = str(x.text);
		out.push_back(d);
	}
	return out;
}

Array BusPackage::get_switches() const {
	Array out;
	for (const omnia::package::Switch &x : definition_.switches) {
		Dictionary d;
		d["name"] = str(x.name);
		d["kind"] = str(x.kind);
		d["key"] = str(x.key);
		d["node"] = str(x.node);
		out.push_back(d);
	}
	return out;
}

Array BusPackage::get_instruments() const {
	Array out;
	for (const omnia::package::Instrument &x : definition_.instruments) {
		Dictionary d;
		d["name"] = str(x.name);
		d["node"] = str(x.node);
		d["source"] = str(x.source);
		d["axis"] = str(x.axis);
		d["input_range"] = Vector2(static_cast<real_t>(x.input_min), static_cast<real_t>(x.input_max));
		d["angle_range"] = Vector2(static_cast<real_t>(x.angle_min), static_cast<real_t>(x.angle_max));
		out.push_back(d);
	}
	return out;
}

PackedStringArray BusPackage::get_script_paths() const {
	PackedStringArray out;
	for (const std::string &s : definition_.scripts) {
		out.push_back(dir_.path_join(str(s)));
	}
	return out;
}
