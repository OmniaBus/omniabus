#pragma once
// Sandboxed Lua runtime for vehicle scripts (ADR 0003, bus package format ADR 0013).
// Pure C++ without Godot includes so it stays unit-testable (tests/sim/test_lua_sandbox.cpp).
//
// Every script gets its own lua_State with
//   - a restricted environment: a vetted subset of base, string, table, math and utf8
//     (no io, os, package/require, debug, coroutine, load/dofile, bytecode),
//   - a memory limit enforced by a custom allocator,
//   - a CPU budget per tick: an instruction-count hook plus a CPU time safety net,
//   - error isolation: an error escaping a callback disables only that script.
// The script API (api version 0) is documented in docs/formats/bus-package-v0.md.

#include <cstddef>
#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <string>
#include <string_view>
#include <variant>
#include <vector>

#include "cpu_clock.h"

struct lua_State;
struct lua_Debug;

namespace omnia::script {

constexpr int API_VERSION = 0;

// Escapes control characters (except tab) as \\xNN for the game log.
std::string printable(std::string s);

// A signal value exchanged with scripts: nil, number, boolean or string.
using Value = std::variant<std::monostate, double, bool, std::string>;

struct Limits {
	std::size_t memory_bytes = 512 * 1024; // per script, all Lua allocations
	// Per script and entry point: load, each tick (timers + on_tick together), each event.
	std::int64_t instructions_per_tick = 20000;
	// Loading (chunk + on_init) runs once and may build tables: at least this many instructions.
	std::int64_t instructions_per_load = 200000;
	// CPU time safety net per script and tick for work the instruction count does not see (one VM
	// instruction can compare or copy a long string). The thread's own time (cpu_clock.h): while
	// the machine lets it wait, a script cannot run up time.
	double time_per_tick_ms = 50.0;
	// Sustained CPU time per script (callbacks incl. garbage collection), decaying average over
	// about one second of game time: stops scripts that stay just under the per-tick net.
	double time_per_second_ms = 100.0;
	std::size_t max_source_bytes = 256 * 1024;
	std::size_t max_string_bytes = 256; // string outputs and names
	int max_timers = 32;
	int max_log_lines_per_second = 20; // token bucket, burst of the same size
	std::size_t max_log_line_bytes = 200;
};

class LuaScript;

// Signals shared by all scripts of one vehicle. The host writes inputs (vehicle state) and
// declares the outputs scripts may set (lamps, door commands, displays …) with their type.
class ScriptIO {
public:
	using Map = std::map<std::string, Value, std::less<>>;

	void set_input(std::string_view name, Value value);
	const Value *input(std::string_view name) const;
	// Declares an output; its default value fixes the type (number, boolean or string).
	void declare_output(std::string_view name, Value default_value);
	const Value *output(std::string_view name) const;
	const Map &outputs() const { return outputs_; }
	Map &mutable_outputs() { return outputs_; }

	// Who wrote an output last. Orphaned = that script is disabled or gone, so the value is
	// frozen and the host should not follow it any more (doors). No allocation: called from Lua
	// C functions.
	void written(std::string_view name, const LuaScript *by);
	void release(const LuaScript *by);
	bool orphaned(std::string_view name) const;

	void log(std::string line);
	// Returns and clears the collected log lines (script prints and errors).
	std::vector<std::string> drain_log();

private:
	Map inputs_;
	Map outputs_;
	struct Writer {
		const LuaScript *script = nullptr;
		bool orphaned = false;
	};
	std::map<std::string, Writer, std::less<>> writers_; // one per declared output
	std::vector<std::string> log_;
};

// Sustained CPU time of all scripts of one vehicle: a decaying sum over about one second per
// script. Over the limit, the heaviest script is the one to disable.
class VehicleCpuBudget {
public:
	explicit VehicleCpuBudget(double limit_ms_per_second = 100.0) : limit_(limit_ms_per_second) {}
	void set_limit(double limit_ms_per_second) { limit_ = limit_ms_per_second; }
	void decay(double dt);
	void add(std::size_t script, double ms);
	void remove(std::size_t script); // forget a disabled script
	double total() const;
	// Index of the heaviest script while the total exceeds the limit, else -1.
	int victim() const;

private:
	double limit_;
	std::vector<double> recent_;
};

class LuaScript {
public:
	LuaScript(std::string name, ScriptIO *io, const Limits &limits = Limits(),
			const CpuClock &clock = CpuClock::thread());
	~LuaScript();
	LuaScript(const LuaScript &) = delete;
	LuaScript &operator=(const LuaScript &) = delete;

	// Compiles and runs the chunk (text only, never bytecode), then calls on_init().
	// Returns false (and disables the script) on any error.
	bool load(std::string_view source);
	// Advances timers (on_timer) and calls on_tick(dt).
	void tick(double dt);
	// Delivers an event, e.g. a switch press: on_event(name, value).
	void event(std::string_view name, const Value &value);
	// Disables the script from outside (e.g. the vehicle's CPU budget); logged once.
	void disable(std::string reason) {
		if (enabled_) {
			fail(std::move(reason));
		}
	}

	const std::string &name() const { return name_; }
	bool enabled() const { return enabled_; }
	const std::string &error() const { return error_; }
	std::size_t memory_used() const { return memory_used_; }
	double time() const { return time_; }

	// Internal, used by the C callbacks in lua_sandbox.cpp.
	struct Timer {
		std::string name;
		double remaining = 0.0;
		double interval = 0.0; // > 0: repeating
		std::uint64_t id = 0; // new on every start, so stale expiries can be recognised
		bool expired = false; // one-shot timer waiting for its on_timer call
	};
	std::uint64_t next_timer_id() { return ++timer_ids_; }
	static void *allocate(void *ud, void *ptr, std::size_t osize, std::size_t nsize);
	static void count_hook(lua_State *L, lua_Debug *ar);
	ScriptIO *io() const { return io_; }
	const Limits &limits() const { return limits_; }
	std::vector<Timer> &timers() { return timers_; }
	bool take_log_token(); // false = line dropped (counted, reported later)
	// Charges extra work done inside library functions to the instruction budget.
	void charge(std::int64_t instructions);
	// After charging work that has not been done yet: true (and the budget error is sticky) if
	// the budget is gone, so the C function can refuse before doing it.
	bool out_of_budget() {
		if (instructions_left_ <= 0) {
			budget_exceeded_ = true;
		}
		return budget_exceeded_;
	}

private:
	enum class Callback { Init, Tick, Event, Timer };
	struct Call {
		LuaScript *self = nullptr;
		Callback callback = Callback::Init;
		double dt = 0.0;
		std::string_view name;
		const Value *value = nullptr;
		std::string_view source;
	};

	static int protected_setup(lua_State *L);
	static const char *read_source(lua_State *L, void *data, std::size_t *size);
	bool out_of_time() const { return tick_watch_.over(limits_.time_per_tick_ms); }
	static int protected_load(lua_State *L);
	static int protected_call(lua_State *L);
	bool run(Call &call, int (*fn)(lua_State *));
	void begin_budget(bool loading = false);
	void fail(std::string message);

	std::string name_;
	ScriptIO *io_;
	Limits limits_;
	lua_State *L_ = nullptr;
	bool enabled_ = false;
	std::string error_;
	std::size_t memory_used_ = 0;
	double time_ = 0.0;
	std::vector<Timer> timers_;
	std::uint64_t timer_ids_ = 0;
	void refill_log_tokens(double dt);
	double log_tokens_ = 20.0;
	std::uint64_t log_suppressed_ = 0;
	// CPU budget of the current tick.
	std::int64_t instructions_left_ = 0;
	const CpuClock *clock_;
	CpuStopwatch tick_watch_;
	int hook_count_ = 0;
	double recent_ms_ = 0.0; // decaying sum of callback CPU time
	bool budget_exceeded_ = false;
	bool loading_ = false;
};

} // namespace omnia::script
