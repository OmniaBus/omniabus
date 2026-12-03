#pragma once
// Semantic versions (SemVer 2.0) and version requirements in Cargo syntax (ADR 0015):
// comma-separated comparators that all must hold — ">=1.2, <2", "^1.4" (also a bare "1.4"),
// "~1.4.2", "=2.0.0", "*", "1.*"; partial versions as in Cargo ("<=1.2" = "<1.3.0",
// ">1.2" = ">=1.3.0"). A pre-release version matches only a requirement that names a
// pre-release of the same MAJOR.MINOR.PATCH. Pure C++ (tests/sim/).

#include <cstdint>
#include <string>
#include <string_view>
#include <vector>

namespace omnia::package {

struct Version {
	uint64_t major = 0, minor = 0, patch = 0;
	std::vector<std::string> pre; // pre-release identifiers, empty = release
};

// "1.2.3", "1.2.3-beta.1", "1.2.3+build" (build metadata is accepted and ignored if allow_build).
bool parse_version(std::string_view text, Version &out, bool allow_build = true);
// <0, 0, >0 by SemVer precedence (build metadata ignored).
int compare_versions(const Version &a, const Version &b);

struct VersionRequirement {
	enum class Op { EQ, GT, GE, LT, LE };
	struct Comparator {
		Op op = Op::EQ;
		Version version;
	};
	std::vector<Comparator> comparators; // all must hold; empty = any release
	std::vector<Version> pre_anchors; // pre-release versions named by the requirement
};

// Returns false and sets `error` for malformed requirements.
bool parse_requirement(std::string_view text, VersionRequirement &out, std::string &error);
bool requirement_matches(const VersionRequirement &req, const Version &version);
// Convenience: false if either string is malformed.
bool version_matches(std::string_view requirement, std::string_view version);

} // namespace omnia::package
