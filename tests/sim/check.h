#pragma once
// Minimal check helpers shared by all simulation test files.

#include <cmath>
#include <cstdio>
#include <string>

namespace omnia::sim::test {

// Counters shared across translation units (inline function statics).
inline int &failures() {
	static int n = 0;
	return n;
}

inline int &checks() {
	static int n = 0;
	return n;
}

inline bool check(bool ok, const std::string &what) {
	++checks();
	std::printf("  [%s] %s\n", ok ? " ok " : "FAIL", what.c_str());
	if (!ok) {
		++failures();
	}
	return ok;
}

// Passes if |value - expected| <= tol; prints both values on failure.
inline bool check_near(double value, double expected, double tol, const std::string &what) {
	const bool ok = std::abs(value - expected) <= tol;
	check(ok, what);
	if (!ok) {
		std::printf("         value %.9g, expected %.9g (tol %.3g)\n", value, expected, tol);
	}
	return ok;
}

} // namespace omnia::sim::test
