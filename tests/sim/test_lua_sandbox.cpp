// Tests for the vehicle script sandbox (src/script/lua_sandbox.{h,cpp}): API, limits and
// escapes. A sandbox escape is a security bug (ADR 0003) — every hole found gets a test here.

#include <chrono>
#include <cstdio>
#include <fstream>
#include <sstream>
#include <memory>
#include <string>
#include <thread>

#include "script/cpu_clock.h"
#include "script/lua_sandbox.h"

#include "check.h"
#include "suites.h"

using namespace omnia::script;
using omnia::sim::test::check;

namespace {

struct Fixture {
	ScriptIO io;
	std::unique_ptr<LuaScript> script;

	explicit Fixture(const Limits &limits = Limits(), const CpuClock &clock = CpuClock::thread()) {
		io.declare_output("lamp.a", 0.0);
		io.declare_output("flag", false);
		io.declare_output("text", std::string());
		script = std::make_unique<LuaScript>("test.lua", &io, limits, clock);
	}
	bool load(const std::string &src) { return script->load(src); }
	double lamp() const { return std::get<double>(*io.output("lamp.a")); }
	std::string text() const { return std::get<std::string>(*io.output("text")); }
	bool error_contains(const std::string &s) const { return script->error().find(s) != std::string::npos; }
};

double ms_since(std::chrono::steady_clock::time_point t) {
	return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t).count();
}

void test_callbacks_and_outputs() {
	std::printf("callbacks, outputs, inputs\n");
	Fixture f;
	f.io.set_input("speed", 12.5);
	const bool ok = f.load(R"(
		local ticks = 0
		function on_init() vehicle.set("lamp.a", 0.25) end
		function on_tick(dt)
			ticks = ticks + 1
			vehicle.set("text", string.format("%d %.1f %.3f", ticks, vehicle.get("speed"), dt))
		end
		function on_event(name, value)
			if name == "button" and value then vehicle.set("flag", true) end
		end
	)");
	check(ok && f.script->enabled(), "script loads");
	check(f.lamp() == 0.25, "on_init sets an output");
	f.script->tick(0.5);
	f.script->tick(0.5);
	check(f.text() == "2 12.5 0.500", "on_tick reads inputs and dt: '" + f.text() + "'");
	f.script->event("button", true);
	check(std::get<bool>(*f.io.output("flag")), "on_event receives name and value");
	check(f.script->time() == 1.0, "script time advances with ticks");
}

void test_timers_and_print() {
	std::printf("timers, print\n");
	Fixture f;
	f.load(R"(
		local beeps = 0
		function on_init()
			timer.start("once", 1.0)
			timer.start("beep", 0.25, true)
		end
		function on_timer(name)
			if name == "once" then vehicle.set("text", "fired at " .. omnia.time()) end
			if name == "beep" then
				beeps = beeps + 1
				vehicle.set("lamp.a", beeps)
				if beeps == 6 then timer.stop("beep") end
			end
		end
		function on_tick() print("api", omnia.api, timer.active("beep")) end
	)");
	for (int i = 0; i < 20; ++i) {
		f.script->tick(0.125);
	}
	check(f.text() == "fired at 1.0", "one-shot timer fires once: '" + f.text() + "'");
	check(f.lamp() == 6.0, "repeating timer fires until stopped");
	const auto log = f.io.drain_log();
	check(!log.empty() && log[0] == "[test.lua] api\t0\ttrue", "print goes to the log with the script name");
	check(log.size() == 20, "one line per tick");
}

void test_timer_stopped_in_same_tick() {
	std::printf("timer stopped by an earlier timer of the same tick\n");
	Fixture f;
	f.load(R"(
		local log = {}
		function on_init() timer.start("close", 1.0) timer.start("blink", 0.25, true) timer.start("late", 1.0) end
		function on_timer(name)
			log[#log + 1] = name
			if name == "close" then timer.stop("blink") timer.start("late", 5.0) end
			vehicle.set("text", table.concat(log, ","))
		end
	)");
	for (int i = 0; i < 8; ++i) {
		f.script->tick(0.125);
	}
	check(f.text() == "blink,blink,blink,close", "stopped/restarted timers do not fire: '" + f.text() + "'");
}

void test_forbidden_globals() {
	std::printf("forbidden globals\n");
	Fixture f;
	f.load(R"(
		local names = { "io", "os", "require", "package", "debug", "load", "loadfile", "dofile",
			"collectgarbage", "coroutine", "warn", "loadstring", "module", "setfenv", "getfenv" }
		local present = {}
		for _, n in ipairs(names) do if _G[n] ~= nil then present[#present + 1] = n end end
		for _, n in ipairs({ "dump", "gsub", "gmatch", "match" }) do
			if string[n] ~= nil then present[#present + 1] = "string." .. n end
		end
		if ("x").dump ~= nil then present[#present + 1] = "method dump" end
		vehicle.set("text", table.concat(present, ","))
	)");
	check(f.script->enabled() && f.text().empty(), "no io/os/require/debug/load/dump/patterns: '" + f.text() + "'");
}

void test_bytecode_rejected() {
	std::printf("bytecode\n");
	Fixture f;
	const std::string chunk = std::string("\x1bLua\x54\x00", 6) + "garbage";
	check(!f.load(chunk) && f.error_contains("binary"), "precompiled chunks are refused: " + f.script->error());
}

void test_infinite_loops() {
	std::printf("CPU budget\n");
	{
		Fixture f;
		f.load("function on_tick() while true do end end");
		const auto t0 = std::chrono::steady_clock::now();
		f.script->tick(0.01);
		check(!f.script->enabled() && f.error_contains("CPU budget"), "endless loop in on_tick disables the script");
		check(ms_since(t0) < 50.0, "and returns quickly");
	}
	{
		Fixture f;
		const auto t0 = std::chrono::steady_clock::now();
		check(!f.load("while true do end"), "endless loop in the chunk fails the load");
		check(ms_since(t0) < 50.0, "and returns quickly");
	}
	{
		Fixture f;
		f.load(R"(
			function on_tick()
				while true do pcall(function() while true do end end) end
			end
		)");
		const auto t0 = std::chrono::steady_clock::now();
		f.script->tick(0.01);
		check(!f.script->enabled() && f.error_contains("CPU budget"), "pcall cannot swallow the budget error");
		check(ms_since(t0) < 50.0, "and returns quickly");
	}
	{
		Fixture f;
		f.load(R"(
			function on_tick()
				local ok = true
				while ok do ok = pcall(error, "x") or true end
			end
		)");
		f.script->tick(0.01);
		check(!f.script->enabled(), "error/pcall ping-pong is stopped too");
	}
	{
		// Long-string comparisons are one VM instruction each: the time limit catches them.
		Limits limits;
		limits.time_per_tick_ms = 5.0;
		Fixture f(limits);
		f.load(R"(
			local a = string.rep("a", 120000)
			local b = string.rep("a", 119999) .. "b"
			function on_tick() local n = 0 while true do if a == b then n = n + 1 end end end
		)");
		const auto t0 = std::chrono::steady_clock::now();
		f.script->tick(0.01);
		check(!f.script->enabled(), "expensive single instructions hit the time limit");
		check(ms_since(t0) < 50.0, "within the time budget plus one hook interval");
	}
	{
		Fixture f;
		f.load("local n = 0 function on_tick() for i = 1, 4000 do n = n + i end end");
		for (int i = 0; i < 100; ++i) {
			f.script->tick(0.01);
		}
		check(f.script->enabled(), "a normal workload stays within the budget every tick");
	}
}

// Findings of the adversarial review: CPU work the instruction hook does not see.
void test_hidden_cpu_work() {
	std::printf("hidden CPU work (C sort, garbage collector, compiler)\n");
	{
		Fixture f;
		f.load(R"(
			local s = string.rep("a", 200000)
			local t = {} for i = 1, 4000 do t[i] = s end
			function on_tick() table.sort(t) end
		)");
		const auto t0 = std::chrono::steady_clock::now();
		f.script->tick(0.01);
		check(!f.script->enabled() && f.error_contains("CPU budget"), "sorting long strings is charged: " + f.script->error());
		check(ms_since(t0) < 20.0, "and stopped before sorting");
	}
	{
		// Sparse table: raw length 2^61, the pre-scan of table.sort must not run before charging.
		Fixture f;
		f.load(R"(
			local t = {}
			for _, k in ipairs({ 1, 2, 4, 5, 8, 9 }) do t[k] = k end
			for k = 1, 58 do t[8 * 2^k] = k t[8 * 2^k + 1] = k end
			function on_tick() table.sort(t) end
		)");
		const auto t0 = std::chrono::steady_clock::now();
		f.script->tick(0.01);
		check(!f.script->enabled() && ms_since(t0) < 50.0, "sorting a sparse table with a huge border stops at once: " + f.script->error());
	}
	{
		// Ephemeron chain: the collector's atomic phase is quadratic in the chain length.
		Fixture f;
		f.load(R"(
			local e = setmetatable({}, { __mode = "k" })
			local keys = {}
			for i = 1, 3000 do keys[i] = {} end
			for i = 3000, 2, -1 do local j = math.random(i) keys[i], keys[j] = keys[j], keys[i] end
			for i = 1, 2999 do e[keys[i]] = keys[i + 1] end
			root = keys[1]
			local g
			function on_tick() for i = 1, 3000 do g = {} end E = e end
		)");
		const auto t0 = std::chrono::steady_clock::now();
		int ticks = 0;
		while (f.script->enabled() && ticks < 600) {
			f.script->tick(1.0 / 120.0);
			++ticks;
		}
		std::printf("    disabled after %d ticks, %.0f ms\n", ticks, ms_since(t0));
		check(!f.script->enabled() && f.error_contains("CPU"), "sustained garbage-collector load is stopped: " + f.script->error());
	}
	{
		std::string src = "local a = 1 local x = a";
		for (int i = 0; i < 40000; ++i) {
			src += " and a";
		}
		Fixture f;
		const auto t0 = std::chrono::steady_clock::now();
		check(!f.load(src) && f.error_contains("CPU budget"), "quadratic compilation is stopped: " + f.script->error());
		check(ms_since(t0) < 150.0, "within the time net");
	}
	{
		Fixture a, b;
		a.load("vehicle.set('text', string.format('%d', math.random(0)))");
		b.load("vehicle.set('text', string.format('%d', math.random(0)))");
		check(a.text() != b.text(), "generators are reseeded by the host (no time/address seed)");
	}
	{
		Fixture f;
		f.load("error(string.rep('x', 200000))");
		check(f.script->error().size() < 400, "error messages are truncated");
	}
}

void test_memory_limit() {
	std::printf("memory limit\n");
	Limits limits;
	limits.memory_bytes = 256 * 1024;
	{
		Fixture f(limits);
		f.load(R"(function on_tick() local s = "x" while true do s = s .. s end end)");
		f.script->tick(0.01);
		check(!f.script->enabled() && f.error_contains("memory"), "string doubling bomb: " + f.script->error());
		check(f.script->memory_used() == 0, "state freed after disabling");
	}
	{
		Fixture f(limits);
		f.load(R"(function on_tick() local t = {} local i = 0 while true do i = i + 1 t[i] = {} end end)");
		f.script->tick(0.01);
		check(!f.script->enabled(), "table bomb is stopped (memory or CPU): " + f.script->error());
	}
	{
		Fixture f(limits);
		f.load(R"(
			local peak = 0
			function on_tick()
				pcall(function() local s = "x" while true do s = s .. s end end)
				vehicle.set("lamp.a", 1)
			end
		)");
		f.script->tick(0.01);
		check(f.script->enabled() && f.lamp() == 1.0, "a caught memory error leaves the script running");
		check(f.script->memory_used() <= limits.memory_bytes, "memory stays within the limit");
	}
	{
		Fixture f(limits);
		check(!f.load("local s = string.rep('x', 1000000)") && f.error_contains("too large"),
				"string.rep beyond the memory limit is refused");
	}
	{
		Limits tiny;
		tiny.memory_bytes = 4 * 1024;
		Fixture f(tiny);
		check(!f.load("x = 1") && !f.script->enabled(), "a too small limit fails cleanly: " + f.script->error());
	}
}

void test_c_function_guards() {
	std::printf("library guards\n");
	const auto t0 = std::chrono::steady_clock::now();
	Limits generous; // one load runs all probes, each needs its share of the budget
	generous.instructions_per_tick = 200000;
	Fixture f(generous);
	f.load(R"(
		local r = {}
		local function try(name, fn) local ok, err = pcall(fn) r[#r + 1] = name .. "=" .. (ok and "ok" or "err") end
		try("rep_empty", function() assert(string.rep("", 2^53) == "") end)
		try("rep_sep_empty", function() assert(string.rep("", 2^53, "") == "") end)
		try("move_huge", function() table.move({}, 1, 2^40, 2) end)
		try("move_small", function() local t = table.move({1, 2, 3}, 1, 3, 2) assert(t[4] == 3) end)
		try("insert_len", function() table.insert(setmetatable({}, { __len = function() return 2^53 end }), 1, 0) end)
		try("remove_index", function() table.remove(setmetatable({}, { __index = function() return 1 end })) end)
		try("concat_ok", function() assert(table.concat({ "a", "b" }, "-") == "a-b") end)
		try("sort_ok", function() local t = { 3, 1, 2 } table.sort(t) assert(t[1] == 1) end)
		try("find_pattern", function() string.find(string.rep("a", 50), ".-.-.-.-b") end)
		try("find_plain", function() assert(string.find("hello world", "o w", 1, true) == 5) end)
		try("find_literal", function() assert(("abc"):find("bc") == 2) end)
		try("find_huge", function() string.find(string.rep("a", 100000), string.rep("a", 50000) .. "b", 1, true) end)
		try("format_p", function() string.format("%p", {}) end)
		try("format_tbl", function() assert(not string.format("%s", {}):find("0x", 1, true)) end)
		try("seed_none", function() math.randomseed() end)
		try("seed_value", function() math.randomseed(42) assert(math.random(1, 10)) end)
		try("gc", function() setmetatable({}, { __gc = function() end }) end)
		try("mt_ok", function() assert(getmetatable(setmetatable({}, { __index = {} }))) end)
		vehicle.set("text", table.concat(r, " "))
	)");
	const std::string expected =
			"rep_empty=ok rep_sep_empty=ok move_huge=err move_small=ok insert_len=err remove_index=err concat_ok=ok "
			"sort_ok=ok find_pattern=err find_plain=ok find_literal=ok find_huge=err format_p=err format_tbl=ok "
			"seed_none=err seed_value=ok gc=err mt_ok=ok";
	check(f.script->enabled() && f.text() == expected, "guarded library functions:\n           " + f.text());
	check(ms_since(t0) < 100.0, "and none of them runs away");
}

void test_no_addresses() {
	std::printf("no memory addresses\n");
	Fixture f;
	f.load(R"(
		local t = {}
		vehicle.set("text", tostring(t) .. " " .. tostring(print) .. " " .. tostring(t))
		print(t, print)
	)");
	check(f.text() == "table: #1 function: #2 table: #1", "tostring hides addresses: '" + f.text() + "'");
	const auto log = f.io.drain_log();
	check(!log.empty() && log[0].find("0x") == std::string::npos, "print hides addresses: " + (log.empty() ? "" : log[0]));
}

void test_format_and_log_hardening() {
	std::printf("string.format TOCTOU, log escaping, load budget\n");
	Fixture f;
	f.load(R"(
		local victim = setmetatable({}, { __tostring = function() return "victim" end })
		local remover = setmetatable({}, { __tostring = function() setmetatable(victim, nil) return "a" end })
		vehicle.set("text", string.format("%s %s", remover, victim))
		print("line1\nERROR: forged\27[31m")
	)");
	check(f.text().find("0x") == std::string::npos, "__tostring removed mid-format reveals no address: " + f.text());
	const auto log = f.io.drain_log();
	check(!log.empty() && log[0].find('\n') == std::string::npos && log[0].find("\\x0a") != std::string::npos &&
					log[0].find("\\x1b") != std::string::npos,
			"control characters are escaped in the log");
	Fixture c1;
	c1.load("print('\\u{9b}2J \\u{202e}x')");
	const auto c1log = c1.io.drain_log();
	check(!c1log.empty() && c1log[0].find("\\xc2\\x9b") != std::string::npos && c1log[0].find("\\xe2\\x80\\xae") != std::string::npos,
			"C1 controls and bidi overrides are escaped: " + (c1log.empty() ? std::string() : c1log[0]));
	Fixture stall;
	stall.load(R"(
		local big = string.rep("a", 100000)
		function on_tick() local x for i = 1, 350 do x = big:upper() end end
	)");
	auto t1 = std::chrono::steady_clock::now();
	stall.script->tick(0.01);
	check(!stall.script->enabled() && ms_since(t1) < 20.0, "O(n) string functions are charged by length: " + stall.script->error());
	Fixture cat;
	cat.load(R"(
		local s = string.rep("a", 100000)
		function on_tick() for i = 1, 1000 do local x = s .. s end end
	)");
	t1 = std::chrono::steady_clock::now();
	cat.script->tick(0.01);
	check(!cat.script->enabled() && ms_since(t1) < 20.0, "allocated bytes are charged (long-string concatenation): " + cat.script->error());
	Fixture parse;
	parse.load(R"(
		local s = string.rep("a", 500)
		function on_tick() local n = 0 for i = 1, #s do n = n + s:byte(i) + #s:sub(i, i) end end
	)");
	parse.script->tick(0.01);
	check(parse.script->enabled(), "parse loops with byte/sub are charged by result, not input: " + parse.script->error());
	Fixture range;
	range.load("local E = {} function on_tick() for i = 1, 100 do local _ = select('#', table.unpack(E, 1, 10000)) end end");
	t1 = std::chrono::steady_clock::now();
	range.script->tick(0.01);
	check(!range.script->enabled() && ms_since(t1) < 20.0, "table.unpack ranges are charged: " + range.script->error());
	Fixture num;
	num.load("local s = string.rep('1', 100000) function on_tick() for i = 1, 100 do tonumber(s) end end");
	t1 = std::chrono::steady_clock::now();
	num.script->tick(0.01);
	check(!num.script->enabled() && ms_since(t1) < 20.0, "tonumber is charged by length: " + num.script->error());
	ScriptIO nio;
	LuaScript named("scripts/\xe2\x80\xae" "evil.lua", &nio);
	check(named.name().find("\\xe2\\x80\\xae") != std::string::npos, "script names are escaped: " + named.name());
	Fixture fmt;
	fmt.load("local f = string.rep(' ', 200000) .. 'b' function on_tick() for i = 1, 40 do string.unpack(f, 'x') string.packsize(f) end end");
	t1 = std::chrono::steady_clock::now();
	fmt.script->tick(0.01);
	check(!fmt.script->enabled() && ms_since(t1) < 20.0, "string.unpack/packsize formats are charged: " + fmt.script->error());
	Fixture q;
	q.load("vehicle.set('text', string.format('%q %q %s', nil, true, false))");
	check(q.text() == "nil true false", "%q keeps nil and booleans as literals: " + q.text());
	Fixture slow;
	check(!slow.load("local n = 0 for i = 1, 1e9 do n = n + 1 end") && slow.error_contains("while loading"),
			"a load over its budget says so: " + slow.script->error());
	Fixture init;
	check(init.load("local n = 0 function on_init() for i = 1, 30000 do n = n + i end end") && init.script->enabled(),
			"loading has a larger one-off budget than a tick: " + init.script->error());
	init.script->tick(0.01);
	check(init.script->enabled(), "and keeps running");
}

void test_vehicle_cpu_budget() {
	std::printf("vehicle CPU budget\n");
	VehicleCpuBudget b(100.0);
	b.add(0, 30.0);
	b.add(1, 50.0);
	b.add(2, 10.0);
	check(b.victim() == -1, "under the limit nobody is disabled");
	b.add(2, 20.0); // 110 ms in total
	check(b.victim() == 1, "over the limit the heaviest script is chosen");
	b.remove(1);
	check(b.victim() == -1 && std::abs(b.total() - 60.0) < 1e-9, "removing it brings the vehicle back under");
	b.decay(1.0);
	check(std::abs(b.total() - 60.0 * std::exp(-1.0)) < 1e-9, "usage decays over about a second");
}

// Clocks the tests turn by hand: every look at the wall clock moves both on by a step.
struct FakeTime {
	static inline double wall, cpu, wall_step, cpu_step, tick;
	static void set(double p_wall_step, double p_cpu_step, double p_tick = 0.0) {
		wall = cpu = 0.0;
		wall_step = p_wall_step;
		cpu_step = p_cpu_step;
		tick = p_tick;
	}
	static double wall_ms() {
		cpu += cpu_step;
		return wall += wall_step;
	}
	static double cpu_ms() { return tick > 0.0 ? std::floor(cpu / tick) * tick : cpu; }
	static double no_cpu_ms() { return -1.0; }
};
const CpuClock FINE{ &FakeTime::wall_ms, &FakeTime::cpu_ms, 0.0 };
const CpuClock COARSE{ &FakeTime::wall_ms, &FakeTime::cpu_ms, 16.0 };
const CpuClock NONE{ &FakeTime::wall_ms, &FakeTime::no_cpu_ms, 0.0 };

void test_cpu_stopwatch() {
	std::printf("CPU stopwatch\n");
	{
		const CpuStopwatch watch; // the real clock of this platform
		std::this_thread::sleep_for(std::chrono::milliseconds(80));
		check(watch.ms() < 40.0 && !watch.over(40.0), "a sleeping thread uses no CPU time: " + std::to_string(watch.ms()));
	}
	{
		const CpuStopwatch watch;
		const auto t0 = std::chrono::steady_clock::now();
		while (!watch.over(20.0) && ms_since(t0) < 5000.0) {
		}
		check(watch.over(20.0) && watch.ms() > 20.0 && ms_since(t0) >= 20.0, "a busy thread does");
	}
	FakeTime::set(0.0, 0.0, 15.625);
	const CpuStopwatch coarse(COARSE);
	FakeTime::wall = FakeTime::cpu = 10.0;
	check(coarse.ms() == 10.0, "coarse clock: work between two steps counts in full");
	FakeTime::wall = 1000.0;
	check(coarse.ms() == 16.0, "a long stall counts as one step at most");
	FakeTime::wall = FakeTime::cpu = 1000.0;
	check(coarse.ms() == 1000.0, "never more than the wall clock");
	bool enough = true;
	for (int i = 0; i < 1000; ++i) {
		FakeTime::set(0.0, 0.0, 15.625);
		FakeTime::cpu = i * 0.1; // start anywhere between two steps
		const CpuStopwatch w(COARSE);
		FakeTime::cpu += i * 0.37;
		FakeTime::wall = i * 0.37 + 100.0;
		enough = enough && w.ms() >= i * 0.37;
	}
	check(enough, "and never less than the CPU time used");
	FakeTime::set(0.0, 0.0);
	const CpuStopwatch none(NONE);
	FakeTime::wall = 60.0;
	check(none.ms() == 60.0 && none.over(50.0), "without a CPU clock the wall clock counts");
}

void test_stalls_do_not_count() {
	std::printf("stalls of the machine\n");
	const std::string loop = "local n = 0 function on_tick() for i = 1, 4000 do n = n + i end end";
	const std::pair<const CpuClock *, const char *> clocks[] = { { &FINE, "fine" }, { &COARSE, "coarse" } };
	for (const auto &[clock, name] : clocks) {
		const std::string label = std::string(name) + " clock: ";
		const double tick = clock == &COARSE ? 15.625 : 0.0;
		FakeTime::set(0.0, 0.0, tick);
		Fixture f(Limits(), *clock);
		f.load(loop);
		FakeTime::wall_step = 80.0; // the thread is off its core before every look at the clock
		f.script->tick(1.0 / 120.0);
		check(f.script->enabled(), label + "a stalled thread does not disable a script: " + f.script->error());
		int stalled = 1;
		while (f.script->enabled() && stalled < 600) {
			f.script->tick(1.0 / 120.0);
			++stalled;
		}
		if (tick == 0.0) {
			check(f.script->enabled(), label + "nor do stalls in every tick: " + f.script->error());
		} else { // each counts one step towards the sustained limit (cpu_clock.h)
			check(stalled >= 6 && f.error_contains("CPU time limit"), label + "only many stalls in a row do, after " + std::to_string(stalled));
		}

		FakeTime::set(0.0, 0.0, tick);
		Fixture busy(Limits(), *clock);
		busy.load(loop);
		FakeTime::wall_step = FakeTime::cpu_step = 5.0; // the same instructions, each one slow
		busy.script->tick(1.0 / 120.0);
		check(!busy.script->enabled() && busy.error_contains("CPU budget"), label + "slow work still does: " + busy.script->error());

		FakeTime::set(0.0, 0.0, tick);
		Fixture endless(Limits(), *clock);
		endless.load("function on_tick() while true do end end");
		endless.script->tick(1.0 / 120.0); // time stands still: the instruction limit alone
		check(!endless.script->enabled() && endless.error_contains("CPU budget"), label + "an endless loop needs no clock to be stopped");

		// Just under the net every tick: the sustained limit.
		FakeTime::set(0.0, 0.0, tick);
		Fixture steady(Limits(), *clock);
		steady.load("local n = 0 function on_tick() for i = 1, 1000 do n = n + i end end");
		FakeTime::wall_step = FakeTime::cpu_step = 0.5;
		int ticks = 0;
		while (steady.script->enabled() && ticks < 600) {
			steady.script->tick(1.0 / 120.0);
			++ticks;
		}
		check(!steady.script->enabled() && steady.error_contains("CPU time limit"), label + "sustained load is stopped after " + std::to_string(ticks) + " ticks");
	}
}

void test_error_isolation() {
	std::printf("error isolation\n");
	ScriptIO io;
	io.declare_output("lamp.a", 0.0);
	LuaScript bad("bad.lua", &io);
	LuaScript good("good.lua", &io);
	bad.load("function on_tick() local x = nil; x.y = 1 end");
	good.load("local n = 0 function on_tick() n = n + 1 vehicle.set('lamp.a', n) end");
	for (int i = 0; i < 3; ++i) {
		bad.tick(0.01);
		good.tick(0.01);
	}
	check(!bad.enabled() && bad.error().find("bad.lua:1:") != std::string::npos, "runtime error disables: " + bad.error());
	check(good.enabled() && std::get<double>(*io.output("lamp.a")) == 3.0, "the other script keeps running");
	const auto log = io.drain_log();
	check(log.size() == 1 && log[0].find("script disabled") != std::string::npos, "the error is logged once");

	Fixture syntax;
	check(!syntax.load("function on_tick( end"), "syntax error fails the load: " + syntax.script->error());
	Fixture obj;
	obj.load("function on_tick() error({}) end");
	obj.script->tick(0.01);
	check(!obj.script->enabled() && obj.error_contains("error object is a table"), "non-string error objects");
	Fixture unknown;
	unknown.load("function on_tick() vehicle.set('lamp.typo', 1) end");
	unknown.script->tick(0.01);
	check(unknown.error_contains("unknown output 'lamp.typo'"), "unknown outputs are errors");
	Fixture type;
	type.load("function on_tick() vehicle.set('flag', 1) end");
	type.script->tick(0.01);
	check(type.error_contains("needs a boolean"), "outputs are typed");
	Fixture nan;
	nan.load("function on_tick() vehicle.set('lamp.a', 0/0) end");
	nan.script->tick(0.01);
	check(nan.error_contains("finite"), "NaN outputs are refused");
	Fixture longtext;
	longtext.load("function on_tick() vehicle.set('text', string.rep('x', 300)) end");
	longtext.script->tick(0.01);
	check(longtext.error_contains("too long"), "string outputs are limited");
	Fixture timers;
	timers.load("for i = 1, 40 do timer.start('t' .. i, 1) end");
	check(timers.error_contains("too many timers"), "timers are limited");
	Limits small;
	small.max_source_bytes = 10;
	Fixture big(small);
	check(!big.load("-- this comment is longer than ten bytes") && big.error_contains("too large"), "source size limit");
}

// An output whose last writer is disabled is frozen: the game must not obey it any more (doors).
void test_orphaned_outputs() {
	std::printf("orphaned outputs\n");
	ScriptIO io;
	io.declare_output("door.front", false);
	io.declare_output("lamp.x", 0.0);
	LuaScript doors("doors.lua", &io), other("other.lua", &io);
	check(doors.load("function on_event(n) if n == 'open' then vehicle.set('door.front', true) else error('boom') end end") &&
					other.load("function on_event(n) if n == 'close' then vehicle.set('door.front', false) end end"),
			"scripts load");
	check(!io.orphaned("door.front") && !io.orphaned("unknown"), "never written or unknown: not orphaned");
	doors.event("open", Value());
	check(!io.orphaned("door.front"), "the writer is alive");
	doors.event("fail", Value());
	check(!doors.enabled() && io.orphaned("door.front"), "the writer failed: orphaned");
	check(!io.orphaned("lamp.x"), "other outputs are not affected");
	other.event("close", Value());
	check(!io.orphaned("door.front"), "a living script took the output over");
	{
		LuaScript gone("gone.lua", &io);
		gone.load("vehicle.set('lamp.x', 1)");
		check(!io.orphaned("lamp.x"), "written while loading");
	}
	check(io.orphaned("lamp.x"), "a destroyed writer counts as gone");
}

void test_log_flood() {
	std::printf("log limit\n");
	Fixture f;
	f.load("function on_tick() for i = 1, 100 do print(string.rep('y', 500)) end end");
	f.script->tick(0.01);
	const auto log = f.io.drain_log();
	check(f.script->enabled() && log.size() == 20, "lines are limited (burst of 20): " + std::to_string(log.size()) + " " + f.script->error());
	check(log[0].size() <= 220, "long lines are truncated");
	f.script->tick(0.5);
	const auto later = f.io.drain_log();
	check(!later.empty() && later[0].find("80 lines suppressed") != std::string::npos, "suppressed lines are reported");
}

void test_example_script_cost() {
	std::printf("example script (game/vehicles/default/scripts/doors.lua)\n");
	std::ifstream file("game/vehicles/default/scripts/doors.lua", std::ios::binary);
	std::ostringstream src;
	src << file.rdbuf();
	ScriptIO io;
	for (const char *door : { "front", "middle", "rear" }) {
		io.declare_output(std::string("door.") + door, false);
		io.set_input(std::string("door.") + door + ".position", 0.0);
	}
	io.declare_output("sound.stop_chime", false);
	io.declare_output("sound.door_warning", false);
	for (const char *lamp : { "lamp.stop_request", "lamp.door_warning", "lamp.door_open" }) {
		io.declare_output(lamp, 0.0);
	}
	io.set_input("speed", 0.0);
	LuaScript script("doors.lua", &io);
	check(script.load(src.str()), "loads: " + script.error());
	script.event("switch.stop_request", true);
	check(std::get<double>(*io.output("lamp.stop_request")) == 1.0, "stop request lamp");
	script.event("switch.doors", true);
	check(std::get<bool>(*io.output("door.front")), "doors open at a standstill");
	check(std::get<double>(*io.output("lamp.stop_request")) == 0.0, "stop request cleared");
	const auto t0 = std::chrono::steady_clock::now();
	const int ticks = 12000;
	for (int i = 0; i < ticks; ++i) {
		script.tick(1.0 / 120.0);
	}
	std::printf("    %.2f us per tick (120 Hz)\n", ms_since(t0) * 1000.0 / ticks);
	check(script.enabled(), "still running after 100 s");
}

} // namespace

void run_lua_sandbox_tests() {
	test_callbacks_and_outputs();
	test_timers_and_print();
	test_timer_stopped_in_same_tick();
	test_forbidden_globals();
	test_bytecode_rejected();
	test_infinite_loops();
	test_hidden_cpu_work();
	test_memory_limit();
	test_c_function_guards();
	test_no_addresses();
	test_format_and_log_hardening();
	test_vehicle_cpu_budget();
	test_cpu_stopwatch();
	test_stalls_do_not_count();
	test_error_isolation();
	test_orphaned_outputs();
	test_log_flood();
	test_example_script_cost();
}
