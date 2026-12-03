#pragma once
// Text from untrusted packages and scripts goes to logs and terminals: escape everything that
// could forge log lines or control a terminal. Pure C++, shared by src/package and src/script.

#include <cstdio>
#include <string>

namespace omnia::util {

// Escapes C0 controls (except tab), DEL, UTF-8 encoded C1 controls (U+0080-U+009F, e.g. CSI),
// line/paragraph separators (U+2028/9) and bidi overrides (U+202A-202E, U+2066-2069) as \xNN
// per byte.
inline std::string printable(const std::string &s) {
	std::string out;
	out.reserve(s.size());
	auto escape = [&out](unsigned char c) {
		char buf[8];
		std::snprintf(buf, sizeof(buf), "\\x%02x", c);
		out += buf;
	};
	for (std::size_t i = 0; i < s.size(); ++i) {
		const unsigned char c = static_cast<unsigned char>(s[i]);
		const unsigned char c1 = i + 1 < s.size() ? static_cast<unsigned char>(s[i + 1]) : 0;
		const unsigned char c2 = i + 2 < s.size() ? static_cast<unsigned char>(s[i + 2]) : 0;
		if ((c < 0x20 && c != '\t') || c == 0x7f) {
			escape(c);
		} else if (c == 0xc2 && c1 >= 0x80 && c1 <= 0x9f) {
			escape(c);
			escape(c1);
			i += 1;
		} else if (c == 0xe2 && c1 == 0x80 && (c2 == 0xa8 || c2 == 0xa9 || (c2 >= 0xaa && c2 <= 0xae))) {
			escape(c);
			escape(c1);
			escape(c2);
			i += 2;
		} else if (c == 0xe2 && c1 == 0x81 && c2 >= 0xa6 && c2 <= 0xa9) {
			escape(c);
			escape(c1);
			escape(c2);
			i += 2;
		} else {
			out += static_cast<char>(c);
		}
	}
	return out;
}

} // namespace omnia::util
