#include "lua_sandbox.h"

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <random>

#include "lua.hpp"
#include "util/printable.h"

// Lua reports errors with longjmp (it is compiled as C). The lua_CFunctions below must therefore
// never hold C++ objects with destructors across a Lua API call that can raise an error (any
// luaL_check*, push of a new string, lua_call, luaL_error …): they check their arguments first,
// do their C++ work in a closed scope and raise errors only afterwards.

namespace omnia::script {

namespace {

constexpr int HOOK_EVERY = 100; // instructions between budget checks
constexpr std::int64_t MAX_TABLE_MOVE = 1 << 20; // elements per table.move call
constexpr double MAX_FIND_WORK = 4.0e6; // subject * needle bytes per string.find call
constexpr double MAX_TIMER_SECONDS = 24.0 * 3600.0;

// Registry keys (addresses are unique).
char HIDDEN_IDS_KEY = 0;

LuaScript *script_of(lua_State *L) {
	return *static_cast<LuaScript **>(lua_getextraspace(L));
}

} // namespace

std::string printable(std::string s) {
	return omnia::util::printable(s);
}

namespace {

bool is_allowed(const char *name, const char *const *list) {
	for (; *list; ++list) {
		if (std::strcmp(name, *list) == 0) {
			return true;
		}
	}
	return false;
}

// Removes every field of the table on top of the stack whose key is not in the list.
void keep_only(lua_State *L, const char *const *allowed) {
	lua_pushnil(L);
	while (lua_next(L, -2) != 0) {
		lua_pop(L, 1); // value
		if (lua_type(L, -1) != LUA_TSTRING || !is_allowed(lua_tostring(L, -1), allowed)) {
			lua_pushvalue(L, -1);
			lua_pushnil(L);
			lua_rawset(L, -4); // clearing existing fields during lua_next is allowed
		}
	}
}

// Replaces field `name` of the table on top of the stack by `fn` with the original as upvalue 1
// and an optional integer tag as upvalue 2.
void wrap(lua_State *L, const char *name, lua_CFunction fn, int tag = 0) {
	lua_getfield(L, -1, name);
	lua_pushinteger(L, tag);
	lua_pushcclosure(L, fn, 2);
	lua_setfield(L, -2, name);
}

// Calls the wrapped original (upvalue 1) with all current arguments.
int call_original(lua_State *L) {
	lua_pushvalue(L, lua_upvalueindex(1));
	lua_insert(L, 1);
	lua_call(L, lua_gettop(L) - 1, LUA_MULTRET);
	return lua_gettop(L);
}

bool has_metafield(lua_State *L, int idx, const char *field) {
	if (luaL_getmetafield(L, idx, field) == LUA_TNIL) {
		return false;
	}
	lua_pop(L, 1);
	return true;
}

// tostring() that never reveals memory addresses (ASLR): tables, functions … without
// __tostring become "table: #3" with a per-script sequence number.
void push_safe_string(lua_State *L, int idx) {
	idx = lua_absindex(L, idx);
	const int t = lua_type(L, idx);
	const bool reference = t == LUA_TTABLE || t == LUA_TFUNCTION || t == LUA_TUSERDATA ||
			t == LUA_TTHREAD || t == LUA_TLIGHTUSERDATA;
	if (!reference || has_metafield(L, idx, "__tostring")) {
		luaL_tolstring(L, idx, nullptr);
		return;
	}
	lua_rawgetp(L, LUA_REGISTRYINDEX, &HIDDEN_IDS_KEY);
	lua_pushvalue(L, idx);
	lua_rawget(L, -2);
	lua_Integer id = lua_tointeger(L, -1);
	lua_pop(L, 1);
	if (id == 0) {
		lua_rawgeti(L, -1, 0); // counter at index 0
		id = lua_tointeger(L, -1) + 1;
		lua_pop(L, 1);
		lua_pushinteger(L, id);
		lua_rawseti(L, -2, 0);
		lua_pushvalue(L, idx);
		lua_pushinteger(L, id);
		lua_rawset(L, -3);
	}
	lua_pop(L, 1);
	lua_pushfstring(L, "%s: #%I", lua_typename(L, t), static_cast<LUAI_UACINT>(id));
}

int l_tostring(lua_State *L) {
	luaL_checkany(L, 1);
	push_safe_string(L, 1);
	return 1;
}

int l_print(lua_State *L) {
	const int n = lua_gettop(L);
	luaL_Buffer b;
	luaL_buffinit(L, &b);
	for (int i = 1; i <= n; ++i) {
		if (i > 1) {
			luaL_addchar(&b, '\t');
		}
		push_safe_string(L, i);
		luaL_addvalue(&b);
	}
	luaL_pushresult(&b);
	size_t len = 0;
	const char *msg = lua_tolstring(L, -1, &len);
	LuaScript *s = script_of(L);
	s->charge(static_cast<std::int64_t>(len / 16));
	{
		const Limits &lim = s->limits();
		if (s->take_log_token()) {
			s->io()->log("[" + s->name() + "] " + printable(std::string(msg, std::min(len, lim.max_log_line_bytes))));
		}
	}
	return 0;
}

int l_setmetatable(lua_State *L) {
	// Finalizers would run Lua code at arbitrary allocation points and on close.
	if (lua_type(L, 2) == LUA_TTABLE) {
		lua_pushliteral(L, "__gc");
		if (lua_rawget(L, 2) != LUA_TNIL) {
			return luaL_error(L, "setmetatable: __gc metamethods are not available in the sandbox");
		}
		lua_pop(L, 1);
	}
	return call_original(L);
}

int l_randomseed(lua_State *L) {
	// Without arguments Lua seeds from time and a heap address and returns the seed.
	if (lua_gettop(L) == 0) {
		return luaL_error(L, "math.randomseed: a seed is required in the sandbox");
	}
	return call_original(L);
}

int l_string_find(lua_State *L) {
	size_t ls = 0, lp = 0;
	luaL_checklstring(L, 1, &ls);
	const char *p = luaL_checklstring(L, 2, &lp);
	const bool plain = lua_toboolean(L, 4) || (std::strlen(p) == lp && std::strpbrk(p, "^$*+?.([%-") == nullptr);
	if (!plain) {
		return luaL_error(L, "string.find: Lua patterns are not available in the sandbox (pass plain = true)");
	}
	if (static_cast<double>(ls) * static_cast<double>(lp) > MAX_FIND_WORK) {
		return luaL_error(L, "string.find: input too large for the sandbox");
	}
	LuaScript *s = script_of(L);
	s->charge(static_cast<std::int64_t>(ls / 16 + ls * lp / 256));
	if (s->out_of_budget()) {
		return luaL_error(L, "CPU budget exceeded");
	}
	lua_settop(L, 3);
	lua_pushboolean(L, 1);
	return call_original(L);
}

int l_string_rep(lua_State *L) {
	size_t l = 0, lsep = 0;
	luaL_checklstring(L, 1, &l);
	const lua_Integer n = luaL_checkinteger(L, 2);
	luaL_optlstring(L, 3, "", &lsep);
	if (n <= 0 || l + lsep == 0) {
		// Upstream loops n times even when nothing is copied.
		lua_pushliteral(L, "");
		return 1;
	}
	const double total = static_cast<double>(n) * static_cast<double>(l) + static_cast<double>(n - 1) * static_cast<double>(lsep);
	LuaScript *s = script_of(L);
	if (total > static_cast<double>(s->limits().memory_bytes)) {
		return luaL_error(L, "string.rep: resulting string too large");
	}
	s->charge(static_cast<std::int64_t>(total / 16.0) + static_cast<std::int64_t>(n / 8));
	if (s->out_of_budget()) {
		return luaL_error(L, "CPU budget exceeded");
	}
	return call_original(L);
}

// O(length) library functions (upper, reverse, sub, …): charge the bytes they read before the
// call (refusing when the budget is gone) and the bytes they return after it.
std::int64_t string_bytes(lua_State *L, int from, int to) {
	std::int64_t bytes = 0;
	for (int i = from; i <= to; ++i) {
		if (lua_type(L, i) == LUA_TSTRING) {
			bytes += static_cast<std::int64_t>(lua_rawlen(L, i));
		}
	}
	return bytes;
}

int l_charged_by_length(lua_State *L) {
	LuaScript *s = script_of(L);
	// Tag 1: the function reads its whole input (upper, reverse, …); tag 0: only what it returns
	// (sub, byte, …: a parse loop calling s:byte(i) must not cost O(#s) per call).
	// Tag 2: reads its first argument whole (the format of unpack/packsize), the rest by result.
	const lua_Integer tag = lua_tointeger(L, lua_upvalueindex(2));
	const int top = lua_gettop(L);
	const std::int64_t read = tag == 1 ? string_bytes(L, 1, top) : tag == 2 ? string_bytes(L, 1, std::min(top, 1)) : 0;
	s->charge(read / 16 + top);
	if (s->out_of_budget()) {
		return luaL_error(L, "CPU budget exceeded");
	}
	const int results = call_original(L);
	s->charge(string_bytes(L, lua_gettop(L) - results + 1, lua_gettop(L)) / 16 + results);
	return results;
}

// Scans a string.format format for the %p conversion (prints addresses).
bool format_has_pointer(const char *f, size_t len) {
	for (size_t i = 0; i < len; ++i) {
		if (f[i] != '%') {
			continue;
		}
		++i;
		if (i < len && f[i] == '%') {
			continue;
		}
		while (i < len && std::strchr("-+ #0123456789.", f[i]) != nullptr) {
			++i;
		}
		if (i < len && f[i] == 'p') {
			return true;
		}
	}
	return false;
}

int l_string_format(lua_State *L) {
	size_t lf = 0;
	const char *f = luaL_checklstring(L, 1, &lf);
	if (format_has_pointer(f, lf)) {
		return luaL_error(L, "string.format: %%p is not available in the sandbox");
	}
	const int n = lua_gettop(L);
	for (int i = 2; i <= n; ++i) {
		// Convert everything but numbers and strings here, once: a __tostring checked now could
		// be removed by an earlier argument's __tostring before the original format runs.
		const int t = lua_type(L, i);
		// nil and booleans have no metatable in the sandbox (no debug.setmetatable): left as they are
		// so %q keeps formatting them as literals.
		if (t != LUA_TNUMBER && t != LUA_TSTRING && t != LUA_TNIL && t != LUA_TBOOLEAN) {
			push_safe_string(L, i);
			lua_replace(L, i);
		}
	}
	const int results = call_original(L);
	size_t len = 0;
	lua_tolstring(L, -1, &len);
	script_of(L)->charge(static_cast<std::int64_t>((lf + len) / 16));
	return results;
}

// Table functions read and write through metamethods; a stateful __len or __index could make
// their C loops run (almost) forever without the instruction hook ever firing.
void check_plain_table(lua_State *L, int idx, const char *fn) {
	luaL_checktype(L, idx, LUA_TTABLE);
	if (has_metafield(L, idx, "__index") || has_metafield(L, idx, "__newindex") || has_metafield(L, idx, "__len")) {
		luaL_error(L, "table.%s: tables with __index/__newindex/__len are not supported in the sandbox", fn);
	}
}

enum TableFn { T_CONCAT, T_INSERT, T_REMOVE, T_UNPACK, T_SORT, T_MOVE };
const char *const TABLE_FN_NAMES[] = { "concat", "insert", "remove", "unpack", "sort", "move" };

int l_table_guarded(lua_State *L) {
	const int fn = static_cast<int>(lua_tointeger(L, lua_upvalueindex(2)));
	const char *name = TABLE_FN_NAMES[fn];
	check_plain_table(L, 1, name);
	LuaScript *s = script_of(L);
	const lua_Integer len = static_cast<lua_Integer>(lua_rawlen(L, 1));
	switch (fn) {
		case T_MOVE: {
			const lua_Integer f = luaL_checkinteger(L, 2);
			const lua_Integer e = luaL_checkinteger(L, 3);
			if (!lua_isnoneornil(L, 5)) {
				check_plain_table(L, 5, name);
			}
			if (e >= f && (static_cast<double>(e) - static_cast<double>(f) >= static_cast<double>(MAX_TABLE_MOVE))) {
				return luaL_error(L, "table.move: range too large for the sandbox");
			}
			s->charge(e >= f ? static_cast<std::int64_t>(e - f + 1) : 0);
			break;
		}
		case T_UNPACK: {
			// The range comes from the arguments, not from the table's length.
			const lua_Integer from = luaL_optinteger(L, 2, 1);
			const lua_Integer to = luaL_opt(L, luaL_checkinteger, 3, len);
			const double n = to >= from ? static_cast<double>(to) - static_cast<double>(from) + 1.0 : 0.0;
			s->charge(static_cast<std::int64_t>(std::min(n, 1e15)));
			break;
		}
		case T_SORT: {
			// Charge the comparisons first: the raw length of a sparse table can be huge, and
			// the scan below must stay within the budget too.
			const double n = static_cast<double>(len);
			s->charge(static_cast<std::int64_t>(std::min(n + n * std::log2(n + 1.0), 1e15)));
			if (s->out_of_budget()) {
				return luaL_error(L, "CPU budget exceeded");
			}
			// Comparing strings is O(length) in C: charge by the longest element.
			size_t longest = 0;
			for (lua_Integer i = 1; i <= len; ++i) {
				if (lua_rawgeti(L, 1, i) == LUA_TSTRING) {
					longest = std::max(longest, static_cast<size_t>(lua_rawlen(L, -1)));
				}
				lua_pop(L, 1);
			}
			s->charge(static_cast<std::int64_t>(n * std::log2(n + 1.0) * static_cast<double>(longest) / 16.0));
			break;
		}
		default:
			s->charge(len > static_cast<lua_Integer>(1e15) ? static_cast<std::int64_t>(1e15) : static_cast<std::int64_t>(len));
			break;
	}
	if (s->out_of_budget()) {
		return luaL_error(L, "CPU budget exceeded");
	}
	const int results = call_original(L);
	if (fn == T_CONCAT) {
		size_t out = 0;
		lua_tolstring(L, -1, &out);
		s->charge(static_cast<std::int64_t>(out / 16));
	}
	return results;
}

// --- OmniaBus API (api version 0) ---

// Reads a name argument and checks its length.
const char *check_name(lua_State *L, int idx, size_t *len) {
	const char *name = luaL_checklstring(L, idx, len);
	if (*len == 0 || *len > script_of(L)->limits().max_string_bytes) {
		luaL_argerror(L, idx, "name empty or too long");
	}
	return name;
}

void push_value(lua_State *L, const Value &v) {
	if (const double *d = std::get_if<double>(&v)) {
		lua_pushnumber(L, *d);
	} else if (const bool *b = std::get_if<bool>(&v)) {
		lua_pushboolean(L, *b);
	} else if (const std::string *str = std::get_if<std::string>(&v)) {
		lua_pushlstring(L, str->data(), str->size());
	} else {
		lua_pushnil(L);
	}
}

int l_vehicle_get(lua_State *L) {
	size_t len = 0;
	const char *name = check_name(L, 1, &len);
	const std::string_view key(name, len);
	const ScriptIO *io = script_of(L)->io();
	const Value *v = io->input(key);
	if (v == nullptr) {
		v = io->output(key);
	}
	if (v == nullptr) {
		lua_pushnil(L);
	} else {
		push_value(L, *v);
	}
	return 1;
}

int l_vehicle_set(lua_State *L) {
	size_t len = 0;
	const char *name = check_name(L, 1, &len);
	luaL_checkany(L, 2);
	const int t = lua_type(L, 2);
	LuaScript *s = script_of(L);
	ScriptIO::Map &outputs = s->io()->mutable_outputs();
	const auto it = outputs.find(std::string_view(name, len));
	if (it == outputs.end()) {
		return luaL_error(L, "vehicle.set: unknown output '%s'", name);
	}
	Value &out = it->second;
	if (std::holds_alternative<double>(out)) {
		if (t == LUA_TBOOLEAN) {
			out = lua_toboolean(L, 2) ? 1.0 : 0.0;
		} else if (t == LUA_TNUMBER) {
			const double d = lua_tonumber(L, 2);
			if (!std::isfinite(d)) {
				return luaL_error(L, "vehicle.set: '%s' needs a finite number", name);
			}
			out = d;
		} else {
			return luaL_error(L, "vehicle.set: '%s' needs a number", name);
		}
	} else if (std::holds_alternative<bool>(out)) {
		if (t != LUA_TBOOLEAN) {
			return luaL_error(L, "vehicle.set: '%s' needs a boolean", name);
		}
		out = static_cast<bool>(lua_toboolean(L, 2));
	} else if (std::holds_alternative<std::string>(out)) {
		if (t != LUA_TSTRING) {
			return luaL_error(L, "vehicle.set: '%s' needs a string", name);
		}
		size_t vlen = 0;
		const char *str = lua_tolstring(L, 2, &vlen);
		if (vlen > s->limits().max_string_bytes) {
			return luaL_error(L, "vehicle.set: string for '%s' too long", name);
		}
		std::get<std::string>(out).assign(str, vlen);
	}
	s->io()->written(it->first, s);
	return 0;
}

int l_timer_start(lua_State *L) {
	size_t len = 0;
	const char *name = check_name(L, 1, &len);
	const double seconds = luaL_checknumber(L, 2);
	const bool repeating = lua_toboolean(L, 3);
	if (!(seconds > 0.0) || seconds > MAX_TIMER_SECONDS) {
		return luaL_argerror(L, 2, "seconds must be > 0 and at most one day");
	}
	LuaScript *s = script_of(L);
	bool full = false;
	{
		std::vector<LuaScript::Timer> &timers = s->timers();
		const std::string_view key(name, len);
		auto it = std::find_if(timers.begin(), timers.end(), [&](const LuaScript::Timer &t) { return t.name == key; });
		if (it == timers.end()) {
			if (static_cast<int>(timers.size()) >= s->limits().max_timers) {
				full = true;
			} else {
				timers.push_back({ std::string(key), seconds, repeating ? seconds : 0.0, s->next_timer_id(), false });
			}
		} else {
			it->remaining = seconds;
			it->interval = repeating ? seconds : 0.0;
			it->id = s->next_timer_id();
			it->expired = false;
		}
	}
	if (full) {
		return luaL_error(L, "timer.start: too many timers (max %d)", s->limits().max_timers);
	}
	return 0;
}

int l_timer_stop(lua_State *L) {
	size_t len = 0;
	const char *name = check_name(L, 1, &len);
	std::vector<LuaScript::Timer> &timers = script_of(L)->timers();
	const std::string_view key(name, len);
	timers.erase(std::remove_if(timers.begin(), timers.end(), [&](const LuaScript::Timer &t) { return t.name == key; }),
			timers.end());
	return 0;
}

int l_timer_active(lua_State *L) {
	size_t len = 0;
	const char *name = check_name(L, 1, &len);
	const std::vector<LuaScript::Timer> &timers = script_of(L)->timers();
	const std::string_view key(name, len);
	const bool active = std::any_of(timers.begin(), timers.end(), [&](const LuaScript::Timer &t) { return t.name == key && !t.expired; });
	lua_pushboolean(L, active);
	return 1;
}

int l_omnia_time(lua_State *L) {
	lua_pushnumber(L, script_of(L)->time());
	return 1;
}

void open_api(lua_State *L) {
	static const luaL_Reg vehicle[] = { { "get", l_vehicle_get }, { "set", l_vehicle_set }, { nullptr, nullptr } };
	static const luaL_Reg timer[] = {
		{ "start", l_timer_start }, { "stop", l_timer_stop }, { "active", l_timer_active }, { nullptr, nullptr }
	};
	static const luaL_Reg omnia[] = { { "time", l_omnia_time }, { nullptr, nullptr } };
	luaL_newlib(L, vehicle);
	lua_setglobal(L, "vehicle");
	luaL_newlib(L, timer);
	lua_setglobal(L, "timer");
	luaL_newlib(L, omnia);
	lua_pushinteger(L, API_VERSION);
	lua_setfield(L, -2, "api");
	lua_setglobal(L, "omnia");
}

const char *const GLOBALS_ALLOWED[] = { "assert", "error", "getmetatable", "ipairs", "next", "pairs", "pcall", "print",
	"rawequal", "rawget", "rawlen", "rawset", "select", "setmetatable", "tonumber", "tostring", "type", "xpcall", "_G",
	"_VERSION", "string", "table", "math", "utf8", nullptr };
// Not available: dump (bytecode), gmatch/gsub/match (pattern matching runs in C without
// budget checks and can backtrack exponentially).
const char *const STRING_ALLOWED[] = { "byte", "char", "find", "format", "len", "lower", "pack", "packsize", "rep",
	"reverse", "sub", "unpack", "upper", nullptr };
const char *const TABLE_ALLOWED[] = { "concat", "insert", "move", "pack", "remove", "sort", "unpack", nullptr };

} // namespace

// --- ScriptIO ---

void ScriptIO::set_input(std::string_view name, Value value) {
	auto it = inputs_.find(name);
	if (it == inputs_.end()) {
		inputs_.emplace(std::string(name), std::move(value));
	} else {
		it->second = std::move(value);
	}
}

const Value *ScriptIO::input(std::string_view name) const {
	auto it = inputs_.find(name);
	return it == inputs_.end() ? nullptr : &it->second;
}

void ScriptIO::declare_output(std::string_view name, Value default_value) {
	auto it = outputs_.find(name);
	if (it == outputs_.end()) {
		outputs_.emplace(std::string(name), std::move(default_value));
	} else {
		it->second = std::move(default_value);
	}
	writers_[std::string(name)] = Writer();
}

void ScriptIO::written(std::string_view name, const LuaScript *by) {
	const auto it = writers_.find(name);
	if (it != writers_.end()) {
		it->second.script = by;
		it->second.orphaned = false;
	}
}

void ScriptIO::release(const LuaScript *by) {
	for (auto &[name, w] : writers_) {
		if (w.script == by) {
			w.script = nullptr;
			w.orphaned = true;
		}
	}
}

bool ScriptIO::orphaned(std::string_view name) const {
	const auto it = writers_.find(name);
	return it != writers_.end() && it->second.orphaned;
}

const Value *ScriptIO::output(std::string_view name) const {
	auto it = outputs_.find(name);
	return it == outputs_.end() ? nullptr : &it->second;
}

void ScriptIO::log(std::string line) {
	constexpr std::size_t MAX_PENDING = 256; // the host drains every tick
	if (log_.size() < MAX_PENDING) {
		log_.push_back(std::move(line));
	}
}

std::vector<std::string> ScriptIO::drain_log() {
	std::vector<std::string> out;
	out.swap(log_);
	return out;
}

// --- LuaScript ---

LuaScript::LuaScript(std::string name, ScriptIO *io, const Limits &limits) :
		name_(printable(std::move(name))), io_(io), limits_(limits), log_tokens_(limits.max_log_lines_per_second) {}

LuaScript::~LuaScript() {
	io_->release(this);
	if (L_ != nullptr) {
		lua_close(L_);
	}
}

void *LuaScript::allocate(void *ud, void *ptr, std::size_t osize, std::size_t nsize) {
	LuaScript *s = static_cast<LuaScript *>(ud);
	const std::size_t old = ptr != nullptr ? osize : 0; // for new blocks osize is a type tag
	if (nsize == 0) {
		s->memory_used_ -= old;
		std::free(ptr);
		return nullptr;
	}
	if (nsize > old && s->memory_used_ - old + nsize > s->limits_.memory_bytes) {
		// Lua runs an emergency full collection and retries, then raises LUA_ERRMEM. Allocating
		// at the limit over and over would make every allocation a full collection.
		if (s->L_ != nullptr && s->elapsed_ms() > s->limits_.time_per_tick_ms) {
			s->budget_exceeded_ = true;
		}
		return nullptr;
	}
	void *p = std::realloc(ptr, nsize);
	if (p != nullptr) {
		s->memory_used_ = s->memory_used_ - old + nsize;
		if (nsize > old) {
			// Bytes written by one VM instruction (a..b on long strings) or a library function are
			// work the instruction count does not see: charge 1 instruction per 64 bytes.
			s->charge(static_cast<std::int64_t>((nsize - old) / 64));
		}
	}
	return p;
}

void LuaScript::count_hook(lua_State *L, lua_Debug *) {
	LuaScript *s = script_of(L);
	s->instructions_left_ -= s->hook_count_;
	if (s->budget_exceeded_ || s->instructions_left_ <= 0 || s->elapsed_ms() > s->limits_.time_per_tick_ms) {
		// Keep failing on every instruction so a pcall inside the script cannot swallow it.
		s->budget_exceeded_ = true;
		s->hook_count_ = 1;
		lua_sethook(L, &LuaScript::count_hook, LUA_MASKCOUNT, 1);
		luaL_error(L, "CPU budget exceeded");
	}
}

bool LuaScript::take_log_token() {
	if (log_tokens_ >= 1.0) {
		log_tokens_ -= 1.0;
		return true;
	}
	++log_suppressed_;
	return false;
}

void LuaScript::refill_log_tokens(double dt) {
	const double burst = static_cast<double>(limits_.max_log_lines_per_second);
	log_tokens_ = std::min(burst, log_tokens_ + std::max(dt, 0.0) * burst);
	if (log_suppressed_ > 0 && log_tokens_ >= 1.0) {
		log_tokens_ -= 1.0;
		io_->log("[" + name_ + "] (" + std::to_string(log_suppressed_) + " lines suppressed)");
		log_suppressed_ = 0;
	}
}

void VehicleCpuBudget::decay(double dt) {
	const double f = std::exp(-std::max(dt, 0.0));
	for (double &r : recent_) {
		r *= f;
	}
}

void VehicleCpuBudget::add(std::size_t script, double ms) {
	if (recent_.size() <= script) {
		recent_.resize(script + 1, 0.0);
	}
	recent_[script] += ms;
}

void VehicleCpuBudget::remove(std::size_t script) {
	if (script < recent_.size()) {
		recent_[script] = 0.0;
	}
}

double VehicleCpuBudget::total() const {
	double sum = 0.0;
	for (double r : recent_) {
		sum += r;
	}
	return sum;
}

int VehicleCpuBudget::victim() const {
	if (recent_.empty() || !(total() > limit_)) {
		return -1;
	}
	return static_cast<int>(std::max_element(recent_.begin(), recent_.end()) - recent_.begin());
}

void LuaScript::charge(std::int64_t instructions) {
	instructions_left_ -= instructions;
	if (instructions_left_ <= 0 && L_ != nullptr && hook_count_ != 1) {
		hook_count_ = 1; // the hook fails on the next instruction
		lua_sethook(L_, &LuaScript::count_hook, LUA_MASKCOUNT, 1);
	}
}

void LuaScript::begin_budget(bool loading) {
	loading_ = loading;
	instructions_left_ = loading ? std::max(limits_.instructions_per_tick, limits_.instructions_per_load)
								 : limits_.instructions_per_tick;
	tick_start_ = std::chrono::steady_clock::now();
	hook_count_ = HOOK_EVERY;
	lua_sethook(L_, &LuaScript::count_hook, LUA_MASKCOUNT, HOOK_EVERY);
}

void LuaScript::fail(std::string message) {
	enabled_ = false;
	io_->release(this);
	error_ = printable(std::move(message));
	if (error_.size() > 300) {
		error_.resize(300);
		error_ += "...";
	}
	io_->log("[" + name_ + "] script disabled: " + error_);
	if (L_ != nullptr) {
		lua_close(L_); // no finalizers can run: __gc is rejected by setmetatable
		L_ = nullptr;
	}
	timers_.clear();
}

int LuaScript::protected_setup(lua_State *L) {
	luaL_requiref(L, LUA_GNAME, luaopen_base, 1);
	luaL_requiref(L, LUA_STRLIBNAME, luaopen_string, 1);
	luaL_requiref(L, LUA_TABLIBNAME, luaopen_table, 1);
	luaL_requiref(L, LUA_MATHLIBNAME, luaopen_math, 1);
	luaL_requiref(L, LUA_UTF8LIBNAME, luaopen_utf8, 1);
	lua_settop(L, 0);

	lua_newtable(L); // ids for push_safe_string, weak keys
	lua_newtable(L);
	lua_pushliteral(L, "k");
	lua_setfield(L, -2, "__mode");
	lua_setmetatable(L, -2);
	lua_rawsetp(L, LUA_REGISTRYINDEX, &HIDDEN_IDS_KEY);

	lua_pushglobaltable(L);
	keep_only(L, GLOBALS_ALLOWED);
	lua_pushcfunction(L, l_print);
	lua_setfield(L, -2, "print");
	lua_pushcfunction(L, l_tostring);
	lua_setfield(L, -2, "tostring");
	wrap(L, "setmetatable", l_setmetatable);
	wrap(L, "tonumber", l_charged_by_length, 1);

	// The string metatable's __index is this same table, so method calls see the changes.
	lua_getfield(L, -1, "string");
	keep_only(L, STRING_ALLOWED);
	wrap(L, "find", l_string_find);
	wrap(L, "rep", l_string_rep);
	wrap(L, "format", l_string_format);
	for (const char *fn : { "lower", "pack", "reverse", "upper" }) {
		wrap(L, fn, l_charged_by_length, 1);
	}
	for (const char *fn : { "byte", "char", "sub" }) {
		wrap(L, fn, l_charged_by_length, 0);
	}
	for (const char *fn : { "unpack", "packsize" }) {
		wrap(L, fn, l_charged_by_length, 2);
	}
	lua_pop(L, 1);

	lua_getfield(L, -1, "table");
	keep_only(L, TABLE_ALLOWED);
	wrap(L, "concat", l_table_guarded, T_CONCAT);
	wrap(L, "insert", l_table_guarded, T_INSERT);
	wrap(L, "remove", l_table_guarded, T_REMOVE);
	wrap(L, "unpack", l_table_guarded, T_UNPACK);
	wrap(L, "sort", l_table_guarded, T_SORT);
	wrap(L, "move", l_table_guarded, T_MOVE);
	lua_pop(L, 1);

	lua_getfield(L, -1, "utf8");
	for (const char *fn : { "len", "offset" }) {
		wrap(L, fn, l_charged_by_length, 1);
	}
	for (const char *fn : { "char", "codepoint" }) {
		wrap(L, fn, l_charged_by_length, 0);
	}
	lua_pop(L, 1);

	lua_getfield(L, -1, "math");
	// Lua seeded the generator with time and the lua_State address; math.random(0) returns raw
	// generator output from which both can be solved. Reseed from the host.
	lua_Integer seed1 = 0, seed2 = 0;
	{
		std::random_device rd;
		seed1 = static_cast<lua_Integer>((static_cast<std::uint64_t>(rd()) << 32) ^ rd());
		seed2 = static_cast<lua_Integer>((static_cast<std::uint64_t>(rd()) << 32) ^ rd());
	}
	lua_getfield(L, -1, "randomseed");
	lua_pushinteger(L, seed1);
	lua_pushinteger(L, seed2);
	lua_call(L, 2, 0);
	wrap(L, "randomseed", l_randomseed);
	lua_pop(L, 1);
	lua_pop(L, 1); // globals

	open_api(L);
	return 0;
}

// Feeds the compiler in small pieces and stops it (end of input -> syntax error) once the
// wall-clock budget is gone: parts of Lua's code generator are quadratic (long and/or chains).
struct SourceReader {
	LuaScript *script;
	std::string_view rest;
};

const char *LuaScript::read_source(lua_State *, void *data, size_t *size) {
	SourceReader *r = static_cast<SourceReader *>(data);
	LuaScript *s = r->script;
	if (s->elapsed_ms() > s->limits_.time_per_tick_ms) {
		s->budget_exceeded_ = true;
		r->rest = {};
	}
	const size_t n = std::min<size_t>(r->rest.size(), 256);
	*size = n;
	const char *p = n > 0 ? r->rest.data() : nullptr;
	r->rest.remove_prefix(n);
	return p;
}

int LuaScript::protected_load(lua_State *L) {
	const Call *call = static_cast<const Call *>(lua_touserdata(L, 1));
	SourceReader reader{ call->self, call->source };
	// Chunk name for error messages: "doors.lua:3: ..."
	const char *chunk = lua_pushfstring(L, "=%s", call->self->name().c_str());
	if (lua_load(L, &LuaScript::read_source, &reader, chunk, "t") != LUA_OK) {
		return lua_error(L);
	}
	lua_call(L, 0, 0);
	return 0;
}

int LuaScript::protected_call(lua_State *L) {
	const Call *call = static_cast<const Call *>(lua_touserdata(L, 1));
	static const char *const NAMES[] = { "on_init", "on_tick", "on_event", "on_timer" };
	if (lua_getglobal(L, NAMES[static_cast<int>(call->callback)]) == LUA_TNIL) {
		return 0; // callbacks are optional
	}
	int nargs = 0;
	switch (call->callback) {
		case Callback::Init:
			break;
		case Callback::Tick:
			lua_pushnumber(L, call->dt);
			nargs = 1;
			break;
		case Callback::Event:
			lua_pushlstring(L, call->name.data(), call->name.size());
			push_value(L, *call->value);
			nargs = 2;
			break;
		case Callback::Timer:
			lua_pushlstring(L, call->name.data(), call->name.size());
			nargs = 1;
			break;
	}
	lua_call(L, nargs, 0);
	return 0;
}

bool LuaScript::run(Call &call, int (*fn)(lua_State *)) {
	if (!enabled_ || L_ == nullptr) {
		return false;
	}
	call.self = this;
	lua_settop(L_, 0);
	// Light C function and light userdata: pushing them never allocates.
	lua_pushcfunction(L_, fn);
	lua_pushlightuserdata(L_, &call);
	const auto start = std::chrono::steady_clock::now();
	int status = lua_pcall(L_, 1, 0, 0);
	const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count();
	// Work the hook cannot see (a long C call or garbage collection at the end of a callback).
	if (elapsed_ms() > limits_.time_per_tick_ms) {
		budget_exceeded_ = true;
	}
	if (fn != &LuaScript::protected_setup && fn != &LuaScript::protected_load && call.callback != Callback::Init) {
		recent_ms_ += ms;
	}
	if (status == LUA_OK && budget_exceeded_) {
		status = LUA_ERRRUN;
	}
	if (status == LUA_OK && recent_ms_ > limits_.time_per_second_ms) {
		fail("CPU time limit exceeded (" + std::to_string(limits_.time_per_second_ms) + " ms per second on average)");
		return false;
	}
	if (status == LUA_OK) {
		lua_settop(L_, 0);
		return true;
	}
	std::string message;
	if (budget_exceeded_) {
		message = loading_ ? "CPU budget exceeded while loading (" +
						std::to_string(std::max(limits_.instructions_per_tick, limits_.instructions_per_load)) +
						" instructions or " + std::to_string(limits_.time_per_tick_ms) + " ms)"
						   : "CPU budget exceeded (" + std::to_string(limits_.instructions_per_tick) + " instructions or " +
						std::to_string(limits_.time_per_tick_ms) + " ms per tick)";
	} else if (status == LUA_ERRMEM) {
		message = "memory limit exceeded (" + std::to_string(limits_.memory_bytes) + " bytes)";
	} else if (lua_type(L_, -1) == LUA_TSTRING) {
		message = lua_tostring(L_, -1);
	} else {
		message = std::string("error object is a ") + luaL_typename(L_, -1);
	}
	fail(std::move(message));
	return false;
}

bool LuaScript::load(std::string_view source) {
	if (L_ != nullptr) {
		fail("load() called twice");
		return false;
	}
	if (source.size() > limits_.max_source_bytes) {
		fail("script too large (" + std::to_string(source.size()) + " bytes, max " +
				std::to_string(limits_.max_source_bytes) + ")");
		return false;
	}
	L_ = lua_newstate(&LuaScript::allocate, this);
	if (L_ == nullptr) {
		fail("memory limit too small for a Lua state");
		return false;
	}
	*static_cast<LuaScript **>(lua_getextraspace(L_)) = this;
	enabled_ = true;
	budget_exceeded_ = false;
	begin_budget(true);
	Call call;
	if (!run(call, &LuaScript::protected_setup)) {
		return false;
	}
	begin_budget(true);
	call.source = source;
	if (!run(call, &LuaScript::protected_load)) {
		return false;
	}
	begin_budget(true);
	call.callback = Callback::Init;
	return run(call, &LuaScript::protected_call);
}

void LuaScript::tick(double dt) {
	if (!enabled_) {
		return;
	}
	begin_budget();
	time_ += dt;
	recent_ms_ *= std::exp(-std::max(dt, 0.0)); // CPU time of about the last second
	refill_log_tokens(dt);
	// Expire first, then call on_timer in start order. A timer stopped or restarted by an
	// earlier callback of this tick does not fire with its old expiry.
	std::vector<std::pair<std::string, std::uint64_t>> fired;
	for (Timer &t : timers_) {
		t.remaining -= dt;
		if (t.remaining > 0.0) {
			continue;
		}
		fired.emplace_back(t.name, t.id);
		if (t.interval > 0.0) {
			t.remaining = std::max(t.remaining + t.interval, t.interval * 0.01);
		} else {
			t.expired = true;
		}
	}
	for (const auto &[name, id] : fired) {
		const std::uint64_t fired_id = id;
		const auto live = std::find_if(timers_.begin(), timers_.end(), [&](const Timer &t) { return t.id == fired_id; });
		if (live == timers_.end()) {
			continue;
		}
		if (live->expired) {
			timers_.erase(live);
		}
		Call call;
		call.callback = Callback::Timer;
		call.name = name;
		if (!run(call, &LuaScript::protected_call)) {
			return;
		}
	}
	Call call;
	call.callback = Callback::Tick;
	call.dt = dt;
	run(call, &LuaScript::protected_call);
}

void LuaScript::event(std::string_view name, const Value &value) {
	if (!enabled_) {
		return;
	}
	begin_budget();
	Call call;
	call.callback = Callback::Event;
	call.name = name;
	call.value = &value;
	run(call, &LuaScript::protected_call);
}

} // namespace omnia::script
