#pragma once

#include <memory>
#include <vector>

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>

#include "bus_package_resource.h"
#include "script/lua_sandbox.h"

namespace godot {

// Runs the sandboxed Lua scripts of one vehicle (src/script/lua_sandbox.h). The owner feeds
// vehicle state as inputs every tick, forwards switch presses as events and applies the
// outputs (lamps, door commands, displays) to the vehicle.
class VehicleScriptHost : public RefCounted {
	GDCLASS(VehicleScriptHost, RefCounted)

protected:
	static void _bind_methods();

public:
	static constexpr int MAX_EVENTS_PER_TICK = 32;

	void set_limits(int64_t p_memory_bytes, int64_t p_instructions_per_tick, double p_time_per_tick_ms,
			double p_time_per_second_ms = 100.0);
	// Declares the outputs the package defines (lamp.*, door.*, display.*, sound.*, kneel) and
	// loads its scripts.
	bool load_package(const Ref<BusPackage> &p_package);
	void declare_output(const String &p_name, const Variant &p_default);
	bool add_script(const String &p_name, const String &p_source);

	void set_input(const String &p_name, const Variant &p_value);
	void send_event(const String &p_name, const Variant &p_value);
	void tick(double p_dt);

	Variant get_output(const String &p_name) const;
	Dictionary get_outputs() const;
	// The script that wrote this output last was disabled: the value is frozen.
	bool is_output_orphaned(const String &p_name) const;
	int get_script_count() const { return static_cast<int>(scripts_.size()); }
	String get_script_name(int p_index) const;
	bool is_script_enabled(int p_index) const;
	String get_script_error(int p_index) const;
	// Script prints and errors since the last call.
	PackedStringArray drain_log();

private:
	omnia::script::ScriptIO io_;
	omnia::script::Limits limits_;
	std::vector<std::unique_ptr<omnia::script::LuaScript>> scripts_;
	omnia::script::VehicleCpuBudget cpu_;
	// Runs fn(script) for every script, charging its wall time to the vehicle budget.
	template <typename F>
	void run_all(F fn);
	int events_this_tick_ = 0;
};

} // namespace godot
