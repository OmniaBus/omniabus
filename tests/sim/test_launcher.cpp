// state.json as the launcher reads it (launcher/state.h, ADR 0021 §7).

#include "../../launcher/state.h"
#include "check.h"
#include "suites.h"

using namespace omnia::launcher;
using namespace omnia::sim::test;

void run_launcher_tests() {
	check(current_build(R"({"schema":1,"current":112,"previous":null,"trying":null,"bad":[]})") == 112, "current build");
	check(current_build(" {\r\n\t\"bad\" : [1, {\"current\": 5}], \"x\": \"}\\\",\", \"current\" : 113 }\n") == 113,
			"white space, nested values and other key order");
	check(current_build(R"({"schema":9,"new":{"a":[{}]},"current":7,"more":1.5e3})") == 7, "a newer file is still read");
	for (const char *bad : { "", "{", "{}", "[]", "null", R"({"current":null})", R"({"current":"112"})", R"({"current":-3})",
				 R"({"current":112)", R"({"current)", R"({"x":{"current":112}})", "\xff\xfe{" }) {
		check(current_build(bad) == -1, std::string("no build in ") + bad);
	}
	check(build_of_folder("112") == 112, "folder of a version");
	for (const char *bad : { "", "0", "012", "113.part", "x", "-1", "1234567890123456" }) {
		check(build_of_folder(bad) == -1, std::string("not a version folder: ") + bad);
	}
}
