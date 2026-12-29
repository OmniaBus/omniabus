#include "vehicle_script_host.h"

#include <algorithm>
#include <chrono>

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

using namespace godot;
using omnia::script::Value;

namespace {

std::string utf8(const String &s) {
	const CharString c = s.utf8();
	return std::string(c.get_data(), static_cast<size_t>(c.length()));
}

String str(const std::string &s) {
	return String::utf8(s.c_str(), static_cast<int64_t>(s.size()));
}

bool to_value(const Variant &v, Value &out) {
	switch (v.get_type()) {
		case Variant::NIL:
			out = std::monostate();
			return true;
		case Variant::BOOL:
			out = static_cast<bool>(v);
			return true;
		case Variant::INT:
		case Variant::FLOAT:
			out = static_cast<double>(v);
			return true;
		case Variant::STRING:
		case Variant::STRING_NAME:
			out = utf8(v);
			return true;
		default:
			return false;
	}
}

Variant to_variant(const Value &v) {
	if (const double *d = std::get_if<double>(&v)) {
		return *d;
	}
	if (const bool *b = std::get_if<bool>(&v)) {
		return *b;
	}
	if (const std::string *s = std::get_if<std::string>(&v)) {
		return str(*s);
	}
	return Variant();
}

} // namespace

void VehicleScriptHost::_bind_methods() {
	ClassDB::bind_method(D_METHOD("set_limits", "memory_bytes", "instructions_per_tick", "time_per_tick_ms",
								 "time_per_second_ms"),
			&VehicleScriptHost::set_limits, DEFVAL(100.0));
	ClassDB::bind_method(D_METHOD("load_package", "package"), &VehicleScriptHost::load_package);
	ClassDB::bind_method(D_METHOD("declare_output", "name", "default_value"), &VehicleScriptHost::declare_output);
	ClassDB::bind_method(D_METHOD("add_script", "name", "source"), &VehicleScriptHost::add_script);
	ClassDB::bind_method(D_METHOD("set_input", "name", "value"), &VehicleScriptHost::set_input);
	ClassDB::bind_method(D_METHOD("send_event", "name", "value"), &VehicleScriptHost::send_event);
	ClassDB::bind_method(D_METHOD("tick", "dt"), &VehicleScriptHost::tick);
	ClassDB::bind_method(D_METHOD("get_output", "name"), &VehicleScriptHost::get_output);
	ClassDB::bind_method(D_METHOD("is_output_orphaned", "name"), &VehicleScriptHost::is_output_orphaned);
	ClassDB::bind_method(D_METHOD("get_outputs"), &VehicleScriptHost::get_outputs);
	ClassDB::bind_method(D_METHOD("get_script_count"), &VehicleScriptHost::get_script_count);
	ClassDB::bind_method(D_METHOD("get_script_name", "index"), &VehicleScriptHost::get_script_name);
	ClassDB::bind_method(D_METHOD("is_script_enabled", "index"), &VehicleScriptHost::is_script_enabled);
	ClassDB::bind_method(D_METHOD("get_script_error", "index"), &VehicleScriptHost::get_script_error);
	ClassDB::bind_method(D_METHOD("drain_log"), &VehicleScriptHost::drain_log);
}

void VehicleScriptHost::set_limits(int64_t p_memory_bytes, int64_t p_instructions_per_tick, double p_time_per_tick_ms,
		double p_time_per_second_ms) {
	ERR_FAIL_COND_MSG(!scripts_.empty(), "set_limits() must be called before scripts are added");
	limits_.memory_bytes = static_cast<size_t>(std::clamp<int64_t>(p_memory_bytes, 16 * 1024, 64 * 1024 * 1024));
	limits_.instructions_per_tick = std::clamp<int64_t>(p_instructions_per_tick, 1000, 100000000);
	limits_.time_per_tick_ms = std::clamp(p_time_per_tick_ms, 0.1, 1000.0);
	limits_.time_per_second_ms = std::clamp(p_time_per_second_ms, 0.01, 10000.0);
	cpu_.set_limit(limits_.time_per_second_ms);
}

bool VehicleScriptHost::load_package(const Ref<BusPackage> &p_package) {
	ERR_FAIL_COND_V(p_package.is_null() || !p_package->is_loaded(), false);
	const omnia::package::VehicleDefinition &d = p_package->definition();
	for (const omnia::package::Light &l : d.lights) {
		io_.declare_output("lamp." + l.name, 0.0);
	}
	for (const omnia::package::Door &door : d.doors) {
		io_.declare_output("door." + door.name, false);
	}
	if (d.has_kneeling) {
		io_.declare_output("kneel", false);
	}
	for (const omnia::package::Display &x : d.displays) {
		io_.declare_output("display." + x.name, x.text);
	}
	for (const omnia::package::Sound &x : d.sounds) {
		io_.declare_output("sound." + x.name, false);
	}
	// The per-tick instruction budget is shared by all scripts of a vehicle. The wall-clock nets
	// stay per script: divided, OS preemption alone could disable a healthy script.
	omnia::script::Limits shared = limits_;
	if (d.scripts.size() > 1) {
		const int64_t n = static_cast<int64_t>(d.scripts.size());
		shared.instructions_per_tick = std::max<int64_t>(1000, limits_.instructions_per_tick / n);
	}
	bool ok = true;
	for (const std::string &file : d.scripts) {
		std::string source;
		String err;
		if (!BusPackage::read_text(p_package->get_directory(), str(file),
					static_cast<int64_t>(limits_.max_source_bytes), source, err)) {
			UtilityFunctions::push_warning("Vehicle script: ", err);
			ok = false;
			continue;
		}
		auto script = std::make_unique<omnia::script::LuaScript>(file, &io_, shared);
		ok = script->load(source) && ok;
		scripts_.push_back(std::move(script));
	}
	return ok;
}

void VehicleScriptHost::declare_output(const String &p_name, const Variant &p_default) {
	Value v;
	ERR_FAIL_COND_MSG(!to_value(p_default, v) || std::holds_alternative<std::monostate>(v),
			"declare_output: default must be a number, bool or String");
	io_.declare_output(utf8(p_name), std::move(v));
}

bool VehicleScriptHost::add_script(const String &p_name, const String &p_source) {
	auto script = std::make_unique<omnia::script::LuaScript>(utf8(p_name), &io_, limits_);
	const bool ok = script->load(utf8(p_source));
	scripts_.push_back(std::move(script));
	return ok;
}

void VehicleScriptHost::set_input(const String &p_name, const Variant &p_value) {
	Value v;
	ERR_FAIL_COND_MSG(!to_value(p_value, v), "set_input: value must be nil, number, bool or String");
	io_.set_input(utf8(p_name), std::move(v));
}

void VehicleScriptHost::send_event(const String &p_name, const Variant &p_value) {
	Value v;
	ERR_FAIL_COND_MSG(!to_value(p_value, v), "send_event: value must be nil, number, bool or String");
	if (++events_this_tick_ > MAX_EVENTS_PER_TICK) {
		return; // each event gets a full CPU budget per script, so their number is limited
	}
	const std::string name = utf8(p_name);
	run_all([&](omnia::script::LuaScript &s) { s.event(name, v); });
}

void VehicleScriptHost::tick(double p_dt) {
	events_this_tick_ = 0;
	cpu_.decay(p_dt);
	run_all([&](omnia::script::LuaScript &s) { s.tick(p_dt); });
}

template <typename F>
void VehicleScriptHost::run_all(F fn) {
	for (size_t i = 0; i < scripts_.size(); ++i) {
		const auto start = std::chrono::steady_clock::now();
		fn(*scripts_[i]);
		if (scripts_[i]->enabled()) {
			cpu_.add(i, std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count());
		} else {
			cpu_.remove(i); // a dead script's history must not get a healthy one disabled
		}
	}
	// The sustained limit holds for the vehicle as a whole: disable the heaviest scripts.
	for (int v = cpu_.victim(); v >= 0; v = cpu_.victim()) {
		scripts_[v]->disable("vehicle CPU limit exceeded (" + std::to_string(limits_.time_per_second_ms) +
				" ms per second for all scripts together)");
		cpu_.remove(static_cast<size_t>(v));
	}
}

Variant VehicleScriptHost::get_output(const String &p_name) const {
	const Value *v = io_.output(utf8(p_name));
	return v ? to_variant(*v) : Variant();
}

bool VehicleScriptHost::is_output_orphaned(const String &p_name) const {
	return io_.orphaned(utf8(p_name));
}

Dictionary VehicleScriptHost::get_outputs() const {
	Dictionary d;
	for (const auto &[name, v] : io_.outputs()) {
		d[str(name)] = to_variant(v);
	}
	return d;
}

String VehicleScriptHost::get_script_name(int p_index) const {
	ERR_FAIL_INDEX_V(p_index, get_script_count(), String());
	return str(scripts_[p_index]->name());
}

bool VehicleScriptHost::is_script_enabled(int p_index) const {
	ERR_FAIL_INDEX_V(p_index, get_script_count(), false);
	return scripts_[p_index]->enabled();
}

String VehicleScriptHost::get_script_error(int p_index) const {
	ERR_FAIL_INDEX_V(p_index, get_script_count(), String());
	return str(scripts_[p_index]->error());
}

PackedStringArray VehicleScriptHost::drain_log() {
	PackedStringArray out;
	for (const std::string &line : io_.drain_log()) {
		out.push_back(str(line));
	}
	return out;
}
