#pragma once
// state.json of the package folder (ADR 0021 §7), as far as the launcher of step 1 needs it:
//   {"schema": 1, "current": 112, "previous": null, "trying": null, "bad": []}
// Only "current" is read. Unknown keys are skipped, so a newer file is still understood.

#include <cctype>
#include <cstddef>
#include <string>

namespace omnia::launcher {

// One pass over JSON text. It only has to find a number in an object, not to validate.
class StateReader {
public:
	explicit StateReader(const std::string &text) : s_(text) {}

	// The top-level "current", or -1 if the text is broken or has none.
	long long current() {
		long long found = -1;
		if (!take('{')) {
			return -1;
		}
		if (take('}')) {
			return -1;
		}
		do {
			std::string key;
			if (!string(key) || !take(':')) {
				return -1;
			}
			space();
			if (key == "current") {
				const size_t start = i_;
				long long n = 0;
				while (i_ < s_.size() && std::isdigit(static_cast<unsigned char>(s_[i_])) && i_ - start < 15) {
					n = n * 10 + (s_[i_++] - '0');
				}
				if (i_ > start) {
					found = n;
				}
			}
			if (!skip_value()) {
				return -1;
			}
		} while (take(','));
		return take('}') ? found : -1;
	}

private:
	void space() {
		while (i_ < s_.size() && std::isspace(static_cast<unsigned char>(s_[i_]))) {
			++i_;
		}
	}
	bool take(char c) {
		space();
		if (i_ >= s_.size() || s_[i_] != c) {
			return false;
		}
		++i_;
		return true;
	}
	bool string(std::string &out) {
		if (!take('"')) {
			return false;
		}
		while (i_ < s_.size() && s_[i_] != '"') {
			if (s_[i_] == '\\' && ++i_ >= s_.size()) {
				return false;
			}
			out += s_[i_++];
		}
		return i_ < s_.size() && s_[i_++] == '"';
	}
	// To the ',' or '}' that ends the value of a top-level key.
	bool skip_value() {
		int depth = 0;
		while (i_ < s_.size()) {
			const char c = s_[i_];
			if (c == '"') {
				std::string ignored;
				if (!string(ignored)) {
					return false;
				}
				continue;
			}
			if (depth == 0 && (c == ',' || c == '}')) {
				return true;
			}
			depth += (c == '{' || c == '[') ? 1 : (c == '}' || c == ']') ? -1 : 0;
			++i_;
		}
		return false;
	}

	const std::string &s_;
	size_t i_ = 0;
};

inline long long current_build(const std::string &json) {
	return StateReader(json).current();
}

// The build number a folder below versions/ stands for, -1 for anything else ("113.part").
inline long long build_of_folder(const std::string &name) {
	if (name.empty() || name.size() > 15 || name[0] == '0') {
		return -1;
	}
	long long n = 0;
	for (const char c : name) {
		if (c < '0' || c > '9') {
			return -1;
		}
		n = n * 10 + (c - '0');
	}
	return n;
}

} // namespace omnia::launcher
