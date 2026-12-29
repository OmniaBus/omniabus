#include "bus_package.h"

#include "semver.h"
#include "util/printable.h"

#include <algorithm>
#include <cmath>
#include <cctype>
#include <cstdio>
#include <limits>
#include <set>

// No iostreams: the extension links libstdc++ statically, and with a GPU driver that loads the
// shared libstdc++ the iostream locale facets crashed (float parsing via istringstream).
#define TOML_EXCEPTIONS 0
#define TOML_ENABLE_FORMATTERS 0
// Apple's libc++ lacks floating-point from_chars on older SDKs; macOS links libc++ dynamically, so
// the static-libstdc++ problem does not apply there.
#if defined(__APPLE__)
#define TOML_FLOAT_CHARCONV 0
#else
#define TOML_FLOAT_CHARCONV 1
#endif
#include "toml.hpp"

namespace omnia::package {

namespace {

constexpr double INF = std::numeric_limits<double>::infinity();

using omnia::util::printable;

// Shortest-ish human form of a number for messages ("0", "2.5", "1e+06").
std::string num(double v) {
	char buf[32];
	std::snprintf(buf, sizeof(buf), "%g", v);
	return buf;
}

// Reads the keys of one TOML table, records errors with file:line and path, and reports keys
// that were never read as unknown.
class Section {
public:
	Section(const toml::table *table, std::string path, const std::string &source, std::vector<std::string> &errors) :
			table_(table), path_(std::move(path)), source_(source), errors_(errors) {}

	bool present() const { return table_ != nullptr; }
	const toml::table *table() const { return table_; }

	void error(const toml::node *node, const std::string &key, const std::string &message) {
		std::string s = source_;
		if (node != nullptr && node->source().begin.line > 0) {
			s += ":" + std::to_string(node->source().begin.line);
		} else if (table_ != nullptr && table_->source().begin.line > 0) {
			s += ":" + std::to_string(table_->source().begin.line);
		}
		errors_.push_back(printable(s + ": " + qualified(key) + ": " + message));
	}

	const toml::node *get(const std::string &key, bool required) {
		used_.insert(key);
		const toml::node *n = table_ ? table_->get(key) : nullptr;
		if (n == nullptr && required && table_ != nullptr) { // a missing table is reported once
			error(nullptr, key, "missing");
		}
		return n;
	}

	double number(const std::string &key, double fallback, bool required, double min, double max,
			bool min_exclusive = false) {
		const toml::node *n = get(key, required);
		if (n == nullptr) {
			return fallback;
		}
		return check_number(n, key, min, max, min_exclusive, fallback);
	}

	int integer(const std::string &key, int fallback, bool required, int min, int max) {
		const toml::node *n = get(key, required);
		if (n == nullptr) {
			return fallback;
		}
		const auto v = n->value_exact<int64_t>();
		if (!v) {
			error(n, key, "must be an integer");
			return fallback;
		}
		if (*v < min || *v > max) {
			error(n, key, "must be between " + std::to_string(min) + " and " + std::to_string(max));
			return fallback;
		}
		return static_cast<int>(*v);
	}

	bool boolean(const std::string &key, bool fallback, bool required) {
		const toml::node *n = get(key, required);
		if (n == nullptr) {
			return fallback;
		}
		const auto v = n->value_exact<bool>();
		if (!v) {
			error(n, key, "must be true or false");
			return fallback;
		}
		return *v;
	}

	// Empty strings are errors (absent keys are how optional values are left out), except
	// where an empty text is meaningful (allow_empty).
	std::string string(const std::string &key, const std::string &fallback, bool required, std::size_t max_len = 256,
			bool allow_empty = false) {
		const toml::node *n = get(key, required);
		if (n == nullptr) {
			return fallback;
		}
		const auto v = n->value_exact<std::string>();
		if (!v) {
			error(n, key, "must be a string");
			return fallback;
		}
		if (v->size() > max_len) {
			error(n, key, "longer than " + std::to_string(max_len) + " bytes");
			return fallback;
		}
		if (!allow_empty && v->empty()) {
			error(n, key, "must not be empty");
			return fallback;
		}
		return *v;
	}

	std::string choice(const std::string &key, const std::string &fallback, bool required,
			std::initializer_list<const char *> allowed) {
		const std::string v = string(key, fallback, required);
		for (const char *a : allowed) {
			if (v == a) {
				return v;
			}
		}
		std::string list;
		for (const char *a : allowed) {
			list += (list.empty() ? "" : ", ") + std::string("\"") + a + "\"";
		}
		error(table_ ? table_->get(key) : nullptr, key, "must be one of " + list);
		return fallback;
	}

	// Identifier used to build signal names: lowercase letters, digits, '_'.
	std::string name(const std::string &key, bool required) {
		const std::string v = string(key, "", required, 64);
		bool ok = !v.empty();
		for (char c : v) {
			ok = ok && ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_');
		}
		const toml::node *n = table_ ? table_->get(key) : nullptr;
		if (!ok && n != nullptr && n->is_string()) {
			error(n, key, "must be 1-64 characters a-z, 0-9 or _");
		}
		return ok ? v : std::string();
	}

	std::vector<double> numbers(const std::string &key, bool required, double min, double max, std::size_t min_count,
			std::size_t max_count) {
		std::vector<double> out;
		const toml::node *n = get(key, required);
		if (n == nullptr) {
			return out;
		}
		const toml::array *a = n->as_array();
		if (a == nullptr || a->size() < min_count || a->size() > max_count) {
			error(n, key,
					"must be an array of " + std::to_string(min_count) +
							(max_count == min_count ? "" : " to " + std::to_string(max_count)) + " numbers");
			return out;
		}
		for (std::size_t i = 0; i < a->size(); ++i) {
			out.push_back(check_number(a->get(i), key + "[" + std::to_string(i) + "]", min, max, false, 0.0));
		}
		return out;
	}

	std::vector<std::string> strings(const std::string &key, bool required, std::size_t max_count) {
		std::vector<std::string> out;
		const toml::node *n = get(key, required);
		if (n == nullptr) {
			return out;
		}
		const toml::array *a = n->as_array();
		if (a == nullptr || a->size() > max_count) {
			error(n, key, "must be an array of at most " + std::to_string(max_count) + " strings");
			return out;
		}
		for (std::size_t i = 0; i < a->size(); ++i) {
			const auto v = a->get(i)->value_exact<std::string>();
			if (!v || v->empty() || v->size() > 256) {
				error(a->get(i), key + "[" + std::to_string(i) + "]", "must be a non-empty string (max 256 bytes)");
			} else {
				out.push_back(*v);
			}
		}
		return out;
	}

	Vec3 vec3(const std::string &key, bool required, double min, double max) {
		const std::vector<double> v = numbers(key, required, min, max, 3, 3);
		return v.size() == 3 ? Vec3{ v[0], v[1], v[2] } : Vec3{};
	}

	Section sub(const std::string &key, bool required) {
		const toml::node *n = get(key, required);
		const toml::table *t = n ? n->as_table() : nullptr;
		if (n != nullptr && t == nullptr) {
			error(n, key, "must be a table");
		}
		return Section(t, qualified(key), source_, errors_);
	}

	// Array of tables ([[key]]).
	std::vector<Section> list(const std::string &key, bool required, std::size_t max_count) {
		std::vector<Section> out;
		const toml::node *n = get(key, required);
		if (n == nullptr) {
			return out;
		}
		const toml::array *a = n->as_array();
		if (a == nullptr || !a->is_array_of_tables() || a->size() > max_count) {
			error(n, key, "must be an array of at most " + std::to_string(max_count) + " tables ([[" + key + "]])");
			return out;
		}
		for (std::size_t i = 0; i < a->size(); ++i) {
			out.emplace_back(a->get(i)->as_table(), qualified(key) + "[" + std::to_string(i) + "]", source_, errors_);
		}
		return out;
	}

	// Reports every key that no reader asked for.
	void finish() {
		if (table_ == nullptr) {
			return;
		}
		for (const auto &[k, v] : *table_) {
			const std::string key(k.str());
			if (used_.count(key) == 0) {
				error(&v, key, "unknown key");
			}
		}
	}

	std::string qualified(const std::string &key) const { return path_.empty() ? key : path_ + "." + key; }

private:
	double check_number(const toml::node *n, const std::string &key, double min, double max, bool min_exclusive,
			double fallback) {
		const auto v = n->value<double>(); // integers are accepted and converted
		if (!v || !(n->is_floating_point() || n->is_integer())) {
			error(n, key, "must be a number");
			return fallback;
		}
		const double d = *v;
		const bool low = min_exclusive ? !(d > min) : !(d >= min);
		if (!std::isfinite(d) || low || !(d <= max)) {
			std::string s = std::string("must be ") + (min_exclusive ? "> " : ">= ") + num(min);
			if (max < INF) {
				s += " and <= " + num(max);
			}
			error(n, key, s + " (got " + num(d) + ")");
			return fallback;
		}
		return d;
	}

	const toml::table *table_;
	std::string path_;
	const std::string &source_;
	std::vector<std::string> &errors_;
	std::set<std::string> used_;
};

// toml++ limits the nesting of arrays and inline tables but not of dotted keys or table headers
// (`a.a.a….b = 1`, `[a.a.a…]`): it builds and destroys those tables recursively, so a few
// hundred KB of dots overflow the stack. Before parsing, count the dots of every key and the
// bracket nesting ([ and {) outside strings; their product bounds the table depth.
constexpr int MAX_KEY_DEPTH = 32;
constexpr int MAX_BRACKET_DEPTH = 16;

bool key_depth_ok(std::string_view text, const std::string &source, std::vector<std::string> &errors) {
	int line = 1, dots = 0, brackets = 0;
	char open[MAX_BRACKET_DEPTH + 1] = {}; // kinds of the open brackets ('[' or '{')
	char quote = 0; // inside a single-line string
	bool header = false;
	bool line_start = true; // only blanks so far on this line
	// toml++ skips a UTF-8 byte order mark: so must this scan, or the first line is not a line start.
	std::size_t i = text.substr(0, 3) == "\xEF\xBB\xBF" ? 3 : 0;
	auto fail = [&](const char *what) {
		errors.push_back(source + ":" + std::to_string(line) + ": " + what);
		return false;
	};
	while (i < text.size()) {
		const char c = text[i];
		if (quote == 0 && (text.substr(i, 3) == "\"\"\"" || text.substr(i, 3) == "'''")) {
			// Multi-line string: basic ones (""") have escapes; the closing delimiter may be
			// followed by up to two more quotes that belong to the string.
			const char q = c;
			std::size_t k = i + 3;
			while (k < text.size()) {
				if (q == '"' && text[k] == '\\') {
					line += k + 1 < text.size() && text[k + 1] == '\n';
					k += 2;
					continue;
				}
				if (text.substr(k, 3) == std::string_view(&text[i], 3)) {
					k += 3;
					for (int extra = 0; extra < 2 && k < text.size() && text[k] == q; ++extra) {
						++k;
					}
					break;
				}
				line += text[k] == '\n';
				++k;
			}
			i = std::min(k, text.size());
			continue;
		}
		if (quote != 0) {
			if (c == '\\' && quote == '"') {
				i += 2;
				continue;
			}
			if (c == quote || c == '\n') {
				quote = 0;
			}
		} else if (c == '"' || c == '\'') {
			quote = c;
		} else if (c == '#') {
			const std::size_t end = text.find('\n', i);
			i = end == std::string_view::npos ? text.size() : end;
			continue;
		} else if (c == ':' ||
				(c == '-' && i >= 4 && i + 1 < text.size() && std::isdigit(static_cast<unsigned char>(text[i + 1])) &&
						std::isdigit(static_cast<unsigned char>(text[i - 1])) &&
						std::isdigit(static_cast<unsigned char>(text[i - 2])) &&
						std::isdigit(static_cast<unsigned char>(text[i - 3])) &&
						std::isdigit(static_cast<unsigned char>(text[i - 4])))) {
			// Dates and times (1979-05-27, 07:32:00) are not used by the format, and toml++'s
			// date-time parser asserts on some malformed ones: refuse them outside strings.
			return fail("dates and times are not supported");
		} else if (c == '.') {
			if (++dots > MAX_KEY_DEPTH && header) {
				return fail("keys nested deeper than 32 levels");
			}
		} else if (c == '=') {
			if (dots > MAX_KEY_DEPTH) {
				return fail("keys nested deeper than 32 levels");
			}
			dots = 0;
		} else if (c == '[' && brackets == 0 && line_start) {
			// Table header: toml++ asserts (and assumes in release builds) that a key follows.
			std::size_t k = i + 1 < text.size() && text[i + 1] == '[' ? i + 2 : i + 1;
			while (k < text.size() && (text[k] == ' ' || text[k] == '\t')) {
				++k;
			}
			const char next = k < text.size() ? text[k] : '\n';
			if (!(std::isalnum(static_cast<unsigned char>(next)) || next == '_' || next == '-' || next == '"' ||
						next == '\'')) {
				return fail("table header without a key");
			}
			brackets = 1;
			open[0] = '[';
			header = true;
			dots = 0;
		} else if (c == '[' || c == '{') {
			if (++brackets > MAX_BRACKET_DEPTH) {
				return fail("arrays or inline tables nested deeper than 16 levels");
			}
			open[brackets - 1] = c;
			header = header || (c == '[' && brackets == 1);
			dots = 0;
		} else if (c == ']' || c == '}') {
			// toml++ asserts when a bracket closes the wrong kind (`x = [}`).
			if (brackets > 0 && open[brackets - 1] != (c == ']' ? '[' : '{')) {
				return fail("mismatched brackets");
			}
			brackets = std::max(0, brackets - 1);
			dots = 0;
			if (brackets == 0) {
				header = false;
			}
		} else if (c == ',') {
			dots = 0;
		}
		if (c == '\n') {
			++line;
			dots = 0;
			quote = 0;
			line_start = true;
		} else if (c != ' ' && c != '\t' && c != '\r') {
			line_start = false;
		}
		++i;
	}
	return true;
}

bool parse_toml(std::string_view text, const std::string &source, toml::table &out, std::vector<std::string> &errors) {
	if (!key_depth_ok(text, source, errors)) {
		return false;
	}
	toml::parse_result result = toml::parse(text, source);
	if (!result) {
		const toml::parse_error &err = result.error();
		errors.push_back(printable(source + ":" + std::to_string(err.source().begin.line) + ": " + std::string(err.description())));
		return false;
	}
	out = std::move(result).table();
	return true;
}

bool parse_format_version(Section &root, Manifest &m) {
	const toml::node *n = root.table() ? root.table()->get("format_version") : nullptr;
	const std::string v = root.string("format_version", "", true, 16);
	if (v.empty()) {
		return false;
	}
	int major = -1, minor = -1;
	char tail = 0;
	if (std::sscanf(v.c_str(), "%d.%d%c", &major, &minor, &tail) != 2 || major < 0 || minor < 0) {
		root.error(n, "format_version", "must be \"MAJOR.MINOR\"");
		return false;
	}
	m.format_major = major;
	m.format_minor = minor;
	if (major != FORMAT_MAJOR || minor > FORMAT_MINOR) {
		root.error(n, "format_version",
				"package format " + v + " is not supported by this game version (supported: " +
						std::to_string(FORMAT_MAJOR) + ".0 to " + std::to_string(FORMAT_MAJOR) + "." +
						std::to_string(FORMAT_MINOR) + ")");
		return false;
	}
	return true;
}

bool valid_package_id(const std::string &id) {
	// "<publisher>.<name>", lowercase letters, digits, '-', '_' and at least one dot.
	if (id.size() < 3 || id.size() > 128 || id.front() == '.' || id.back() == '.' || id.find('.') == std::string::npos) {
		return false;
	}
	for (char c : id) {
		if (!((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.')) {
			return false;
		}
	}
	return id.find("..") == std::string::npos;
}

bool valid_semver(const std::string &v) {
	Version parsed;
	return parse_version(v, parsed, false); // the mod index refuses +build metadata (ADR 0015)
}

// A version requirement (Cargo syntax, ADR 0015); reports malformed ones.
void check_requirement(Section &s, const std::string &key, const std::string &requirement) {
	VersionRequirement req;
	std::string why;
	if (!requirement.empty() && !parse_requirement(requirement, req, why)) {
		s.error(s.table() ? s.table()->get(key) : nullptr, key, "is not a version requirement (" + why + ")");
	}
}

void check_path(Section &s, const std::string &key, const std::string &path, const char *extension) {
	if (path.empty()) {
		return;
	}
	const toml::node *n = s.table() ? s.table()->get(key) : nullptr;
	if (!is_safe_relative_path(path)) {
		s.error(n, key, "must be a relative path inside the package (no \"..\", \"\\\", \":\" or leading \"/\")");
	} else if (extension != nullptr) {
		const std::string ext(extension);
		if (path.size() <= ext.size() || path.compare(path.size() - ext.size(), ext.size(), ext) != 0) {
			s.error(n, key, "must end in " + ext);
		}
	}
}

// A recording: sounds/<...>.wav.
std::string sound_file(Section &s, const std::string &key, bool required) {
	const std::string path = s.string(key, "", required);
	if (path.empty()) {
		return path;
	}
	const toml::node *n = s.table()->get(key);
	std::string ext = path.size() > 4 ? path.substr(path.size() - 4) : "";
	for (char &c : ext) { // ".WAV" is as good, as in the archive rules
		c = c >= 'A' && c <= 'Z' ? static_cast<char>(c - 'A' + 'a') : c;
	}
	if (!is_safe_relative_path(path) || path.rfind("sounds/", 0) != 0) {
		s.error(n, key, "must be a file in the package's sounds/ folder, like \"sounds/idle.wav\"");
	} else if (ext != ".wav") {
		s.error(n, key, "must end in .wav: only WAV is supported, export as WAV");
	}
	return path;
}

// The sounds a package may replace with its own recording ([sound.files]).
constexpr const char *SOUND_FILE_KEYS[] = { "door_open", "door_opened", "door_close", "door_closed", "brake_apply",
	"brake_release", "parking_brake_on", "parking_brake_off", "air_purge", "relay_on", "relay_off", "selector", "shift",
	"air_flow", "reverse_beep" };

void read_sound_loops(Section &engine, std::vector<SoundLoop> &loops) {
	bool outside = false;
	const toml::node *first = nullptr;
	for (Section &s : engine.list("loops", false, 24)) {
		SoundLoop l;
		l.file = sound_file(s, "file", true);
		l.rpm = s.number("rpm", 0.0, true, 100.0, 8000.0);
		if (const toml::node *n = s.get("load", false)) {
			const double load = s.number("load", 0.0, false, 0.0, 1.0);
			if (load != 0.0 && load != 1.0) {
				s.error(n, "load", "must be 0.0 (no load) or 1.0 (full load); leave it out for a loop that fits both");
			}
			l.load = load >= 0.5 ? 1 : 0;
		}
		if (s.get("view", false) != nullptr) {
			l.view = s.choice("view", "outside", false, { "outside", "inside" });
		}
		l.volume = s.number("volume", 1.0, false, 0.0, 4.0);
		s.finish();
		for (const SoundLoop &o : loops) {
			if (o.rpm == l.rpm && o.load == l.load && (o.view == "inside") == (l.view == "inside")) {
				s.error(s.table()->get("rpm"), "rpm", "another loop has the same rpm, load and view");
				break;
			}
		}
		outside = outside || l.view != "inside";
		first = first != nullptr ? first : s.table();
		loops.push_back(std::move(l));
	}
	if (!loops.empty() && !outside) {
		engine.error(first, "loops", "needs a loop for the outside too (one without view = \"inside\")");
	}
}

void read_kneeling(Section s, omnia::sim::KneelingParams &k) {
	const std::string side = s.choice("side", "right", true, { "left", "right", "both" });
	k.enabled = true;
	k.left = side != "right";
	k.right = side != "left";
	k.lowering = s.number("lowering", 0.0, true, 0.0, 0.3, true);
	k.lower_time = s.number("lower_time", 1.0, true, 0.0, 30.0, true);
	k.raise_time = s.number("raise_time", 1.0, true, 0.0, 30.0, true);
	s.finish();
}

// Reserved sections are validated now so packages written today stay valid, but the game
// does not simulate them yet.

void read_retarder(Section s) {
	s.number("max_torque", 0.0, true, 0.0, INF, true);
	s.integer("stages", 1, true, 1, 10);
	s.finish();
}

void read_air_brakes(Section s) {
	s.number("system_pressure", 0.0, true, 1.0e5, 2.0e6);
	s.number("cut_in_pressure", 0.0, false, 1.0e5, 2.0e6);
	s.number("reservoir_volume", 0.0, false, 0.0, 1.0, true);
	s.number("compressor_flow", 0.0, false, 0.0, 1.0, true);
	s.number("build_up_time", 0.0, true, 0.0, 5.0);
	s.number("release_time", 0.0, true, 0.0, 5.0);
	s.finish();
}

void read_electrics(Section s) {
	s.number("voltage", 0.0, true, 0.0, 1000.0, true);
	s.number("battery_capacity", 0.0, false, 0.0, INF, true);
	s.number("alternator_current", 0.0, false, 0.0, INF, true);
	s.finish();
}

void read_fuel(Section s) {
	s.number("tank_volume", 0.0, false, 0.0, 10.0, true);
	s.number("bsfc", 0.0, false, 0.0, 1.0e-6, true);
	s.finish();
}

} // namespace

bool is_safe_relative_path(std::string_view path) {
	if (path.empty() || path.size() > 256 || path.front() == '/' || path.back() == '/') {
		return false;
	}
	for (char c : path) {
		if (static_cast<unsigned char>(c) < 0x20 || c == 0x7f) {
			return false;
		}
	}
	if (path.find('\\') != std::string_view::npos || path.find(':') != std::string_view::npos ||
			path.find('\0') != std::string_view::npos || path.find("//") != std::string_view::npos) {
		return false;
	}
	std::size_t start = 0;
	while (start <= path.size()) {
		const std::size_t end = std::min(path.find('/', start), path.size());
		const std::string_view part = path.substr(start, end - start);
		if (part == ".." || part == ".") {
			return false;
		}
		start = end + 1;
	}
	return true;
}

bool parse_manifest(std::string_view text, const std::string &source, Manifest &m, std::vector<std::string> &errors) {
	const std::size_t before = errors.size();
	toml::table doc;
	if (!parse_toml(text, source, doc, errors)) {
		return false;
	}
	Section root(&doc, "", source, errors);
	if (!parse_format_version(root, m)) {
		return false; // a different format cannot be checked against these rules
	}
	m.id = root.string("id", "", true, 128);
	if (!m.id.empty() && !valid_package_id(m.id)) {
		root.error(doc.get("id"), "id", "must look like \"publisher.name\" (lowercase, digits, '-', '_')");
	}
	m.name = root.string("name", "", true, 128);
	m.version = root.string("version", "", true, 64);
	if (!m.version.empty() && !valid_semver(m.version)) {
		root.error(doc.get("version"), "version", "must be a semantic version like \"1.2.0\"");
	}
	m.type = root.choice("type", "vehicle", true, { "vehicle" });
	// Kind of vehicle, kebab-case (later "trolleybus", "tram", "coach"); format 0.1 simulates buses.
	m.kind = root.choice("kind", "bus", true, { "bus" });
	m.license = root.string("license", "", true, 128);
	m.authors = root.strings("authors", true, 64);
	if (m.authors.empty() && doc.get("authors")) {
		root.error(doc.get("authors"), "authors", "needs at least one entry");
	}
	m.description = root.string("description", "", false, 4096, true);
	m.definition = root.string("definition", "", true);
	check_path(root, "definition", m.definition, ".toml");
	for (const char *key : { "repository", "homepage" }) {
		std::string &url = key[0] == 'r' ? m.repository : m.homepage;
		url = root.string(key, "", false, 256);
		if (!url.empty() && url.rfind("https://", 0) != 0) {
			root.error(doc.get(key), key, "must be an https:// URL");
		}
	}
	// Requirement on the game version, e.g. ">=0.3"; BusPackage checks it against the game.
	m.game_version = root.string("game_version", "", false, 64);
	check_requirement(root, "game_version", m.game_version);
	m.model = root.string("model", "", false);
	check_path(root, "model", m.model, ".glb");
	Section deps = root.sub("dependencies", false);
	if (deps.present()) {
		for (const auto &[k, v] : *deps.table()) {
			const std::string id(k.str());
			const std::string req = deps.string(id, "", true, 64);
			if (!valid_package_id(id)) {
				deps.error(&v, id, "is not a valid package id");
			} else if (!req.empty()) {
				check_requirement(deps, id, req);
				m.dependencies.emplace_back(id, req);
			}
		}
		deps.finish();
	}
	root.finish();
	return errors.size() == before;
}

bool parse_vehicle(std::string_view text, const std::string &source, VehicleDefinition &d, std::vector<std::string> &errors,
		int format_minor) {
	const std::size_t before = errors.size();
	toml::table doc;
	if (!parse_toml(text, source, doc, errors)) {
		return false;
	}
	Section root(&doc, "", source, errors);
	omnia::sim::BusParams &p = d.sim;

	{
		Section s = root.sub("body", true);
		Body &b = d.body;
		b.mass = s.number("mass", 0.0, true, 0.0, 1.0e6, true);
		b.center_of_mass = s.vec3("center_of_mass", true, -50.0, 50.0);
		b.has_inertia = s.table() && s.table()->get("inertia");
		b.inertia = s.vec3("inertia", false, 0.0, 1.0e9);
		if (b.has_inertia && !(b.inertia.x > 0.0 && b.inertia.y > 0.0 && b.inertia.z > 0.0)) {
			s.error(s.table()->get("inertia"), "inertia", "all three moments must be > 0");
		}
		b.length = s.number("length", 0.0, true, 0.0, 50.0, true);
		b.width = s.number("width", 0.0, true, 0.0, 5.0, true);
		b.height = s.number("height", 0.0, true, 0.0, 6.0, true);
		b.ground_clearance = s.number("ground_clearance", 0.0, true, 0.0, 2.0);
		b.friction = s.number("friction", 0.0, true, 0.0, 2.0);
		b.drag_coefficient = s.number("drag_coefficient", 0.0, true, 0.0, 3.0);
		b.frontal_area = s.number("frontal_area", 0.0, true, 0.0, 30.0);
		s.finish();
		p.drag_area = b.drag_coefficient * b.frontal_area;
	}
	{
		Section s = root.sub("steering", true);
		p.max_steer_angle = s.number("max_angle", p.max_steer_angle, true, 0.0, 1.4, true);
		d.steering_wheel_node = s.string("wheel_node", "", false);
		d.steering_wheel_ratio = s.number("wheel_ratio", 0.0, false, 0.0, 50.0, true);
		s.finish();
	}
	{
		Section s = root.sub("suspension", true);
		omnia::sim::SuspensionParams &sp = p.suspension;
		sp.mount_height = s.number("mount_height", sp.mount_height, true, 0.0, 3.0, true);
		sp.nominal_length = s.number("nominal_length", sp.nominal_length, true, 0.0, 2.0, true);
		sp.natural_frequency = s.number("natural_frequency", sp.natural_frequency, true, 0.0, 10.0, true);
		sp.damping_ratio = s.number("damping_ratio", sp.damping_ratio, true, 0.0, 5.0);
		Section kneeling = s.sub("kneeling", false);
		if (kneeling.present()) {
			read_kneeling(kneeling, d.kneeling);
			d.has_kneeling = true;
			// The springs lose `lowering` of their free length: it must leave travel.
			if (d.kneeling.lowering >= sp.nominal_length && kneeling.table()->get("lowering")) {
				kneeling.error(kneeling.table()->get("lowering"), "lowering",
						"must be less than suspension.nominal_length (" + num(sp.nominal_length) + " m)");
			}
		}
		s.finish();
	}

	std::string tyre_ref;
	{
		std::vector<Section> axles = root.list("axles", true, 8);
		if (axles.size() != 2 && doc.get("axles")) {
			root.error(doc.get("axles"), "axles", "format 0.1 supports exactly two axles (got " + std::to_string(axles.size()) + ")");
		}
		for (std::size_t i = 0; i < axles.size() && i < 2; ++i) {
			Section &s = axles[i];
			Axle a;
			a.name = s.name("name", true);
			a.z = s.number("z", 0.0, true, -50.0, 50.0);
			a.track = s.number("track", 0.0, true, 0.0, 5.0, true);
			omnia::sim::WheelParams w;
			w.radius = s.number("wheel_radius", w.radius, true, 0.0, 2.0, true);
			w.inertia = s.number("wheel_inertia", w.inertia, true, 0.0, 1000.0, true);
			w.steered = s.boolean("steered", false, true);
			w.driven = s.boolean("driven", false, true);
			w.max_brake_torque = s.number("brake_torque", 0.0, true, 0.0, 1.0e6);
			w.max_parking_brake_torque = s.number("parking_brake_torque", 0.0, true, 0.0, 1.0e6);
			const double anti_roll = s.number("anti_roll", 0.0, true, 0.0, 1.0e7);
			const std::string tyre = s.name("tyre", true);
			a.twin_tyres = s.boolean("twin_tyres", false, false);
			a.wheel_nodes = s.strings("wheel_nodes", false, 2);
			if (s.table() && s.table()->get("wheel_nodes") && a.wheel_nodes.size() != 2) {
				s.error(s.table()->get("wheel_nodes"), "wheel_nodes", "needs two names: [left, right]");
			}
			s.finish();
			if (i == 0) {
				tyre_ref = tyre;
				p.suspension.anti_roll_front = anti_roll;
			} else {
				if (tyre != tyre_ref) {
					s.error(s.table()->get("tyre"), "tyre", "format 0.1 uses one tyre model for all axles");
				}
				p.suspension.anti_roll_rear = anti_roll;
			}
			// Left wheel first (-X).
			const double z = a.z;
			omnia::sim::WheelParams left = w, right = w;
			left.x = -0.5 * a.track;
			right.x = 0.5 * a.track;
			left.z = right.z = z;
			p.wheels[2 * i] = left;
			p.wheels[2 * i + 1] = right;
			d.axles.push_back(std::move(a));
		}
		if (d.axles.size() == 2) {
			p.wheelbase = d.axles[1].z - d.axles[0].z;
			p.front_track = d.axles[0].track;
			if (!(p.wheelbase > 0.5)) {
				root.error(doc.get("axles"), "axles", "must be listed from front to rear (wheelbase > 0.5 m)");
			}
			if (!p.wheels[0].driven && !p.wheels[2].driven) {
				root.error(doc.get("axles"), "axles", "at least one axle must be driven");
			}
			if (!p.wheels[0].steered || p.wheels[2].steered) {
				root.error(doc.get("axles"), "axles", "format 0.1 steers the front axle only");
			}
		}
	}
	{
		Section tyres = root.sub("tyres", true);
		if (tyres.present()) {
			for (const auto &[k, v] : *tyres.table()) {
				const std::string key(k.str());
				Section s = tyres.sub(key, true);
				omnia::sim::TyreParams t;
				t.mu = s.number("mu", t.mu, true, 0.0, 3.0, true);
				t.bx = s.number("bx", t.bx, true, 0.0, 100.0, true);
				t.cx = s.number("cx", t.cx, true, 0.0, 3.0, true);
				t.ex = s.number("ex", t.ex, true, -10.0, 1.0);
				t.by = s.number("by", t.by, true, 0.0, 100.0, true);
				t.cy = s.number("cy", t.cy, true, 0.0, 3.0, true);
				t.ey = s.number("ey", t.ey, true, -10.0, 1.0);
				t.rolling_resistance = s.number("rolling_resistance", t.rolling_resistance, true, 0.0, 0.1);
				t.low_speed_threshold = s.number("low_speed_threshold", t.low_speed_threshold, false, 0.0, 10.0, true);
				s.finish();
				if (key == tyre_ref) {
					p.tyre = t;
				}
			}
			if (!tyre_ref.empty() && !tyres.table()->get(tyre_ref)) {
				root.error(tyres.table(), "tyres", "no [tyres." + tyre_ref + "] for the axles");
			}
			tyres.finish();
		}
	}
	{
		Section s = root.sub("engine", true);
		omnia::sim::EngineParams &e = p.engine;
		s.choice("type", "diesel", true, { "diesel" });
		const toml::node *curve = s.get("full_load", true);
		const toml::array *pairs = curve ? curve->as_array() : nullptr;
		if (curve != nullptr) {
			if (pairs == nullptr || pairs->size() < 2 || pairs->size() > 64) {
				s.error(curve, "full_load", "must be an array of 2 to 64 [rpm, torque] pairs");
			} else {
				e.full_load.clear();
				for (std::size_t i = 0; i < pairs->size(); ++i) {
					const toml::array *pair = pairs->get(i)->as_array();
					const auto rpm = pair && pair->size() == 2 ? pair->get(0)->value<double>() : std::nullopt;
					const auto nm = pair && pair->size() == 2 ? pair->get(1)->value<double>() : std::nullopt;
					const std::string at = "full_load[" + std::to_string(i) + "]";
					if (!rpm || !nm || !std::isfinite(*rpm) || !std::isfinite(*nm) || *rpm < 0.0 || *nm < 0.0 ||
							*rpm > 20000.0 || *nm > 1.0e5) {
						s.error(pairs->get(i), at, "must be [rpm, N*m] with 0 <= rpm <= 20000 and 0 <= N*m <= 100000");
					} else if (!e.full_load.empty() && !(*rpm > e.full_load.back().first)) {
						s.error(pairs->get(i), at, "rpm must increase");
					} else {
						e.full_load.emplace_back(*rpm, *nm);
					}
				}
			}
		}
		e.idle_rpm = s.number("idle_rpm", e.idle_rpm, true, 0.0, 5000.0, true);
		e.governor_rpm = s.number("governor_rpm", e.governor_rpm, true, 0.0, 20000.0, true);
		if (e.governor_rpm <= e.idle_rpm) {
			s.error(s.table() ? s.table()->get("governor_rpm") : nullptr, "governor_rpm", "must be above idle_rpm");
		}
		e.inertia = s.number("inertia", e.inertia, true, 0.0, 100.0, true);
		e.drag_torque_base = s.number("drag_torque_base", e.drag_torque_base, true, 0.0, 1.0e4);
		e.drag_torque_per_rpm = s.number("drag_torque_per_rpm", e.drag_torque_per_rpm, true, 0.0, 10.0);
		e.idle_gain = s.number("idle_gain", e.idle_gain, true, 0.0, 1000.0);
		Section fuel = s.sub("fuel", false);
		if (fuel.present()) {
			read_fuel(fuel);
		}
		s.finish();
	}
	{
		Section s = root.sub("transmission", true);
		omnia::sim::GearboxParams &g = p.gearbox;
		s.choice("type", "torque_converter_automatic", true, { "torque_converter_automatic" });
		const std::vector<double> ratios = s.numbers("ratios", true, 0.1, 20.0, 1, 16);
		if (!ratios.empty()) {
			g.ratios = ratios;
		}
		g.reverse_ratio = s.number("reverse_ratio", g.reverse_ratio, true, 0.1, 20.0);
		g.final_drive = s.number("final_drive", g.final_drive, true, 0.1, 50.0);
		g.efficiency = s.number("efficiency", g.efficiency, true, 0.0, 1.0, true);
		g.output_inertia = s.number("output_inertia", g.output_inertia, true, 0.0, 1000.0);
		g.max_speed = s.number("speed_limiter", g.max_speed, true, 0.0, 100.0, true);

		Section c = s.sub("converter", true);
		omnia::sim::ConverterParams &cv = p.converter;
		cv.capacity = c.number("capacity", cv.capacity, true, 0.0, 10.0, true);
		cv.stall_torque_ratio = c.number("stall_torque_ratio", cv.stall_torque_ratio, true, 1.0, 5.0);
		cv.coupling_speed_ratio = c.number("coupling_speed_ratio", cv.coupling_speed_ratio, true, 0.0, 1.0, true);
		cv.lockup_min_gear = c.integer("lockup_min_gear", cv.lockup_min_gear, true, 1, 16);
		cv.lockup_engage_turbine_rpm = c.number("lockup_engage_turbine_rpm", cv.lockup_engage_turbine_rpm, true, 0.0, 10000.0, true);
		cv.lockup_release_rpm = c.number("lockup_release_rpm", cv.lockup_release_rpm, true, 0.0, 10000.0, true);
		c.finish();

		Section sh = s.sub("shifting", true);
		g.min_upshift_interval = sh.number("min_upshift_interval", g.min_upshift_interval, true, 0.0, 10.0);
		g.min_downshift_interval = sh.number("min_downshift_interval", g.min_downshift_interval, true, 0.0, 10.0);
		g.first_gear_speed = sh.number("first_gear_speed", g.first_gear_speed, true, 0.0, 10.0);
		const std::vector<double> up = sh.numbers("upshift_rpm", true, 0.0, 10000.0, 2, 2);
		const std::vector<double> down = sh.numbers("downshift_rpm", true, 0.0, 10000.0, 2, 2);
		if (up.size() == 2) {
			g.upshift_rpm_low = up[0];
			g.upshift_rpm_high = up[1];
		}
		if (down.size() == 2) {
			g.downshift_rpm_low = down[0];
			g.downshift_rpm_high = down[1];
		}
		if (up.size() == 2 && down.size() == 2 && !(up[0] > down[0] && up[1] > down[1])) {
			sh.error(sh.table()->get("upshift_rpm"), "upshift_rpm", "must be above downshift_rpm (at both throttle ends)");
		}
		sh.finish();

		Section retarder = s.sub("retarder", false);
		if (retarder.present()) {
			read_retarder(retarder);
		}
		s.finish();
	}
	{
		Section s = root.sub("brakes", false);
		if (s.present()) {
			Section air = s.sub("air", false);
			if (air.present()) {
				read_air_brakes(air);
			}
			s.finish();
		}
	}
	{
		Section s = root.sub("electrics", false);
		if (s.present()) {
			read_electrics(s);
		}
	}

	std::set<std::string> names; // signal names must be unique per kind
	auto unique = [&](Section &s, const char *kind, const std::string &name) {
		if (!name.empty() && !names.insert(std::string(kind) + "." + name).second) {
			s.error(s.table()->get("name"), "name", "\"" + name + "\" is used twice");
		}
	};
	for (Section &s : root.list("doors", false, 8)) {
		Door door;
		door.name = s.name("name", true);
		door.side = s.choice("side", "right", true, { "left", "right" });
		door.mechanism = s.choice("mechanism", "plug", false, { "plug", "sliding", "inward_swing", "outward_swing", "folding" });
		door.z = s.number("z", 0.0, true, -50.0, 50.0);
		door.width = s.number("width", 0.0, true, 0.0, 5.0, true);
		door.height = s.number("height", 0.0, true, 0.0, 5.0, true);
		door.open_time = s.number("open_time", 0.0, true, 0.0, 30.0, true);
		door.close_time = s.number("close_time", 0.0, true, 0.0, 30.0, true);
		door.nodes = s.strings("nodes", false, 4);
		door.open_angles = s.numbers("open_angles", false, -3.2, 3.2, 1, 4);
		if (!door.open_angles.empty() && door.open_angles.size() != door.nodes.size()) {
			s.error(s.table()->get("open_angles"), "open_angles", "needs one angle per entry of nodes");
		}
		s.finish();
		unique(s, "door", door.name);
		d.doors.push_back(std::move(door));
	}
	for (Section &s : root.list("lights", false, 64)) {
		Light l;
		l.name = s.name("name", true);
		l.kind = s.choice("kind", "telltale", true,
				{ "headlight", "high_beam", "tail", "brake", "indicator_left", "indicator_right", "hazard", "reverse",
						"fog", "interior", "telltale", "marker" });
		l.nodes = s.strings("nodes", false, 16);
		s.finish();
		unique(s, "lamp", l.name);
		d.lights.push_back(std::move(l));
	}
	for (Section &s : root.list("displays", false, 16)) {
		Display x;
		x.name = s.name("name", true);
		x.kind = s.choice("kind", "destination", true, { "destination", "side", "rear", "route_number", "interior", "dashboard" });
		x.node = s.string("node", "", false);
		x.text = s.string("text", "", false, 256, true);
		s.finish();
		unique(s, "display", x.name);
		d.displays.push_back(std::move(x));
	}
	for (Section &s : root.list("switches", false, 128)) {
		Switch x;
		x.name = s.name("name", true);
		x.kind = s.choice("kind", "push", true, { "push", "toggle" });
		x.key = s.string("key", "", false, 16);
		for (char c : x.key) {
			if (!std::isalnum(static_cast<unsigned char>(c)) && c != '+' && c != ' ') {
				s.error(s.table()->get("key"), "key", "must be a key name like \"O\" or \"F5\" (letters, digits, '+', ' ')");
				x.key.clear();
				break;
			}
		}
		x.node = s.string("node", "", false);
		s.finish();
		unique(s, "switch", x.name);
		d.switches.push_back(std::move(x));
	}
	if (format_minor < 2 && doc.get("sounds")) {
		root.error(doc.get("sounds"), "sounds", "needs format_version \"0.2\" in package.toml");
	}
	for (Section &s : root.list("sounds", false, 16)) {
		Sound x;
		x.name = s.name("name", true);
		x.kind = s.choice("kind", "buzzer", true, { "buzzer", "chime" });
		x.node = s.string("node", "", false);
		x.file = sound_file(s, "file", false);
		if (format_minor < 3 && !x.file.empty()) {
			s.error(s.table()->get("file"), "file", "needs format_version \"0.3\" in package.toml");
		}
		s.finish();
		unique(s, "sound", x.name);
		d.sounds.push_back(std::move(x));
	}
	if (format_minor < 3 && doc.get("sound")) {
		root.error(doc.get("sound"), "sound", "needs format_version \"0.3\" in package.toml");
	}
	{
		Section s = root.sub("sound", false);
		if (s.present()) {
			SoundConfig &x = d.sound;
			x.present = true;
			Section engine = s.sub("engine", false);
			if (engine.present()) {
				x.has_engine_position = engine.table()->get("position") != nullptr;
				x.engine_position = engine.vec3("position", false, -50.0, 50.0);
				x.cylinders = engine.integer("cylinders", x.cylinders, false, 1, 16);
				x.engine_volume = engine.number("volume", x.engine_volume, false, 0.0, 4.0);
				x.turbo = engine.number("turbo", x.turbo, false, 0.0, 4.0);
				x.hum = engine.number("hum", x.hum, false, 0.0, 3.0);
				x.growl = engine.number("growl", x.growl, false, 0.0, 3.0);
				x.clatter = engine.number("clatter", x.clatter, false, 0.0, 3.0);
				x.roughness = engine.number("roughness", x.roughness, false, 0.0, 3.0);
				x.muffling = engine.number("muffling", x.muffling, false, 0.0, 3.0);
				x.fan = engine.number("fan", x.fan, false, 0.0, 3.0);
				x.cab_damping = engine.number("cab_damping", x.cab_damping, false, 0.0, 2.0);
				x.compressor = engine.number("compressor", x.compressor, false, 0.0, 4.0);
				read_sound_loops(engine, x.loops);
				engine.finish();
			}
			Section drivetrain = s.sub("drivetrain", false);
			if (drivetrain.present()) {
				x.drivetrain_volume = drivetrain.number("volume", x.drivetrain_volume, false, 0.0, 4.0);
				x.whine = drivetrain.number("whine", x.whine, false, 0.0, 4.0);
				drivetrain.finish();
			}
			Section road = s.sub("road", false);
			if (road.present()) {
				x.tyres = road.number("tyres", x.tyres, false, 0.0, 4.0);
				x.wind = road.number("wind", x.wind, false, 0.0, 4.0);
				road.finish();
			}
			Section air = s.sub("air", false);
			if (air.present()) {
				x.has_air_position = air.table()->get("position") != nullptr;
				x.air_position = air.vec3("position", false, -50.0, 50.0);
				x.air_volume = air.number("volume", x.air_volume, false, 0.0, 4.0);
				air.finish();
			}
			Section signals = s.sub("signals", false);
			if (signals.present()) {
				x.has_signals_position = signals.table()->get("position") != nullptr;
				x.signals_position = signals.vec3("position", false, -50.0, 50.0);
				x.signals_volume = signals.number("volume", x.signals_volume, false, 0.0, 4.0);
				signals.finish();
			}
			Section files = s.sub("files", false);
			if (files.present()) {
				for (const char *key : SOUND_FILE_KEYS) {
					const std::string path = sound_file(files, key, false);
					if (!path.empty()) {
						x.files.emplace_back(key, path);
					}
				}
				files.finish();
			}
			s.finish();
		}
	}
	for (Section &s : root.list("instruments", false, 64)) {
		Instrument x;
		x.name = s.name("name", true);
		x.node = s.string("node", "", true);
		x.source = s.string("source", "", true, 64);
		x.axis = s.choice("axis", "z", false, { "x", "y", "z" });
		const std::vector<double> in = s.numbers("input_range", true, -1.0e6, 1.0e6, 2, 2);
		const std::vector<double> out = s.numbers("angle_range", true, -100.0, 100.0, 2, 2);
		if (in.size() == 2 && out.size() == 2) {
			x.input_min = in[0];
			x.input_max = in[1];
			x.angle_min = out[0];
			x.angle_max = out[1];
			if (in[0] == in[1]) {
				s.error(s.table()->get("input_range"), "input_range", "needs two different values");
			}
		}
		s.finish();
		unique(s, "instrument", x.name);
		d.instruments.push_back(std::move(x));
	}
	{
		Section s = root.sub("scripts", false);
		if (s.present()) {
			d.script_api = s.integer("api", 0, true, 0, 0);
			d.scripts = s.strings("files", true, 16);
			for (std::size_t i = 0; i < d.scripts.size(); ++i) {
				check_path(s, "files", d.scripts[i], ".lua");
			}
			s.finish();
		}
	}
	root.finish();
	return errors.size() == before;
}

} // namespace omnia::package
