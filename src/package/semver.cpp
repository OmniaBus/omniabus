#include "semver.h"

#include <algorithm>

namespace omnia::package {

namespace {

constexpr uint64_t MAX_COMPONENT = (uint64_t(1) << 53) - 1; // also exact in JSON/GDScript floats

bool is_digit(char c) {
	return c >= '0' && c <= '9';
}

bool is_ident_char(char c) {
	return is_digit(c) || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '-';
}

// A numeric component without leading zeros.
bool parse_number(std::string_view s, uint64_t &out) {
	if (s.empty() || s.size() > 16 || (s.size() > 1 && s[0] == '0')) {
		return false;
	}
	uint64_t v = 0;
	for (char c : s) {
		if (!is_digit(c)) {
			return false;
		}
		v = v * 10 + static_cast<uint64_t>(c - '0');
	}
	if (v > MAX_COMPONENT) {
		return false;
	}
	out = v;
	return true;
}

bool all_digits(std::string_view s) {
	return !s.empty() && std::all_of(s.begin(), s.end(), is_digit);
}

std::vector<std::string_view> split(std::string_view s, char sep) {
	std::vector<std::string_view> parts;
	std::size_t start = 0;
	while (true) {
		const std::size_t end = s.find(sep, start);
		parts.push_back(s.substr(start, end == std::string_view::npos ? std::string_view::npos : end - start));
		if (end == std::string_view::npos) {
			return parts;
		}
		start = end + 1;
	}
}

bool parse_pre(std::string_view s, std::vector<std::string> &out) {
	for (std::string_view id : split(s, '.')) {
		if (id.empty() || !std::all_of(id.begin(), id.end(), is_ident_char)) {
			return false;
		}
		if (all_digits(id) && id.size() > 1 && id[0] == '0') {
			return false; // numeric identifiers without leading zeros
		}
		out.emplace_back(id);
	}
	return true;
}

std::string_view trim(std::string_view s) {
	while (!s.empty() && (s.front() == ' ' || s.front() == '\t')) {
		s.remove_prefix(1);
	}
	while (!s.empty() && (s.back() == ' ' || s.back() == '\t')) {
		s.remove_suffix(1);
	}
	return s;
}

// A version with optional minor/patch ("1", "1.2", "1.2.3-rc.1"); count = components given.
// "*", "x" and "X" stand for a missing component ("1.*" = "1").
bool parse_partial(std::string_view s, Version &v, int &count) {
	std::string_view core = s;
	std::string_view pre;
	const std::size_t dash = s.find('-');
	if (dash != std::string_view::npos) {
		core = s.substr(0, dash);
		pre = s.substr(dash + 1);
	}
	const std::vector<std::string_view> parts = split(core, '.');
	if (parts.size() > 3) {
		return false;
	}
	uint64_t *fields[3] = { &v.major, &v.minor, &v.patch };
	count = 0;
	bool wildcard = false;
	for (std::size_t i = 0; i < parts.size(); ++i) {
		if (parts[i] == "*" || parts[i] == "x" || parts[i] == "X") {
			if (i == 0) {
				return false; // a bare "*" is handled by the caller
			}
			wildcard = true;
			continue;
		}
		if (wildcard || !parse_number(parts[i], *fields[i])) {
			return false; // nothing may follow a wildcard ("1.*.3")
		}
		count = static_cast<int>(i) + 1;
	}
	if (dash != std::string_view::npos) {
		if (count != 3 || pre.empty() || !parse_pre(pre, v.pre)) {
			return false; // a pre-release needs a full version
		}
	}
	return true;
}

Version make(uint64_t major, uint64_t minor, uint64_t patch) {
	Version v;
	v.major = major;
	v.minor = minor;
	v.patch = patch;
	return v;
}

// Adds the comparators of one requirement term (operator + partial version).
bool add_term(std::string_view term, VersionRequirement &req, std::string &error) {
	using Op = VersionRequirement::Op;
	term = trim(term);
	if (term.empty()) {
		error = "empty comparator";
		return false;
	}
	if (term == "*" || term == "x" || term == "X") {
		return true;
	}
	std::string_view op_text;
	for (const char *o : { ">=", "<=", ">", "<", "=", "^", "~" }) {
		const std::string_view ov(o);
		if (term.substr(0, ov.size()) == ov) {
			op_text = ov;
			break;
		}
	}
	const std::string_view rest = trim(term.substr(op_text.size()));
	Version v;
	int n = 0;
	if (!parse_partial(rest, v, n) || n == 0) {
		error = "\"" + std::string(term) + "\" is not a version comparator";
		return false;
	}
	if (!v.pre.empty()) {
		req.pre_anchors.push_back(v);
	}
	auto add = [&](Op op, const Version &x) { req.comparators.push_back({ op, x }); };
	const Version lo = v;
	// Upper bound when the last given component is incremented.
	auto bump = [&](int count) {
		if (count == 1) {
			return make(v.major + 1, 0, 0);
		}
		if (count == 2) {
			return make(v.major, v.minor + 1, 0);
		}
		return make(v.major, v.minor, v.patch + 1);
	};
	if (op_text == "=") {
		if (n == 3) {
			add(Op::EQ, lo);
		} else {
			add(Op::GE, lo);
			add(Op::LT, bump(n));
		}
	} else if (op_text == ">") {
		add(n == 3 ? Op::GT : Op::GE, n == 3 ? lo : bump(n));
	} else if (op_text == ">=") {
		add(Op::GE, lo);
	} else if (op_text == "<") {
		add(Op::LT, lo);
	} else if (op_text == "<=") {
		if (n == 3) {
			add(Op::LE, lo);
		} else {
			add(Op::LT, bump(n));
		}
	} else if (op_text == "~") {
		add(Op::GE, lo);
		add(Op::LT, n == 1 ? bump(1) : bump(2));
	} else { // "^" or bare
		add(Op::GE, lo);
		if (v.major > 0 || n == 1) {
			add(Op::LT, bump(1));
		} else if (v.minor > 0 || n == 2) {
			add(Op::LT, bump(2));
		} else {
			add(Op::LT, bump(3));
		}
	}
	return true;
}

bool holds(const VersionRequirement::Comparator &c, const Version &v) {
	using Op = VersionRequirement::Op;
	const int r = compare_versions(v, c.version);
	switch (c.op) {
		case Op::EQ:
			return r == 0;
		case Op::GT:
			return r > 0;
		case Op::GE:
			return r >= 0;
		case Op::LT:
			return r < 0;
		case Op::LE:
			return r <= 0;
	}
	return false;
}

} // namespace

bool parse_version(std::string_view text, Version &out, bool allow_build) {
	out = Version();
	if (text.size() > 128) {
		return false;
	}
	const std::size_t plus = text.find('+');
	if (plus != std::string_view::npos) {
		const std::string_view build = text.substr(plus + 1);
		if (!allow_build || build.empty()) {
			return false;
		}
		for (std::string_view id : split(build, '.')) {
			if (id.empty() || !std::all_of(id.begin(), id.end(), is_ident_char)) {
				return false;
			}
		}
		text = text.substr(0, plus);
	}
	int n = 0;
	return parse_partial(text, out, n) && n == 3; // a wildcard leaves fewer than 3 components
}

int compare_versions(const Version &a, const Version &b) {
	if (a.major != b.major) {
		return a.major < b.major ? -1 : 1;
	}
	if (a.minor != b.minor) {
		return a.minor < b.minor ? -1 : 1;
	}
	if (a.patch != b.patch) {
		return a.patch < b.patch ? -1 : 1;
	}
	if (a.pre.empty() || b.pre.empty()) {
		return a.pre.empty() == b.pre.empty() ? 0 : (a.pre.empty() ? 1 : -1); // release > pre-release
	}
	for (std::size_t i = 0; i < a.pre.size() && i < b.pre.size(); ++i) {
		const std::string &x = a.pre[i];
		const std::string &y = b.pre[i];
		const bool xn = all_digits(x), yn = all_digits(y);
		if (xn && yn) {
			if (x.size() != y.size()) {
				return x.size() < y.size() ? -1 : 1;
			}
		} else if (xn != yn) {
			return xn ? -1 : 1; // numeric identifiers sort first
		}
		const int c = x.compare(y);
		if (c != 0) {
			return c < 0 ? -1 : 1;
		}
	}
	if (a.pre.size() != b.pre.size()) {
		return a.pre.size() < b.pre.size() ? -1 : 1;
	}
	return 0;
}

bool parse_requirement(std::string_view text, VersionRequirement &out, std::string &error) {
	out = VersionRequirement();
	if (text.size() > 256) {
		error = "longer than 256 bytes";
		return false;
	}
	for (std::string_view term : split(text, ',')) {
		if (!add_term(term, out, error)) {
			return false;
		}
	}
	return true;
}

bool requirement_matches(const VersionRequirement &req, const Version &version) {
	for (const VersionRequirement::Comparator &c : req.comparators) {
		if (!holds(c, version)) {
			return false;
		}
	}
	if (version.pre.empty()) {
		return true;
	}
	for (const Version &a : req.pre_anchors) {
		if (a.major == version.major && a.minor == version.minor && a.patch == version.patch) {
			return true;
		}
	}
	return false;
}

bool version_matches(std::string_view requirement, std::string_view version) {
	VersionRequirement req;
	Version v;
	std::string error;
	return parse_requirement(requirement, req, error) && parse_version(version, v) && requirement_matches(req, v);
}

} // namespace omnia::package
