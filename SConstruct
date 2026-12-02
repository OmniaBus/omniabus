#!/usr/bin/env python
# Build script for the OmniaBus GDExtension (C++ core).
# Usage: scons [target=template_debug|template_release] [platform=linux|windows|macos]
import os
import sys

# "scons tests" builds and runs the pure C++ simulation tests without Godot.
if "tests" in COMMAND_LINE_TARGETS:
    test_env = Environment(CXXFLAGS=["-std=c++17", "-O2", "-Wall", "-Wextra"], CPPPATH=["src/"])
    objs = [
        test_env.Object("build/tests/" + os.path.splitext(str(f))[0] + ".o", f)
        for f in Glob("src/sim/*.cpp", strings=True) + Glob("tests/sim/*.cpp", strings=True)
    ]
    runner = test_env.Program("build/tests/sim_tests", objs)
    test_env.Alias("tests", runner, runner[0].abspath)
    test_env.AlwaysBuild("tests")
    Return()

LIBNAME = "omniabus"
GODOT_API_VERSION = "4.7"  # keep in sync with the pinned Godot version (ADR 0008)
PROJECT_DIR = "game"

if not (os.path.isdir("extern/godot-cpp") and os.listdir("extern/godot-cpp")):
    print("extern/godot-cpp is missing. Run: git submodule update --init --recursive")
    sys.exit(1)

env = SConscript("extern/godot-cpp/SConstruct", {"api_version": GODOT_API_VERSION})

env.Append(CPPPATH=["src/"])
sources = Glob("src/*.cpp") + Glob("src/sim/*.cpp")

# ".dev" and ".universal" do not affect compatibility, so keep file names stable.
suffix = env["suffix"].replace(".dev", "").replace(".universal", "")
lib_filename = "{}{}{}{}".format(env.subst("$SHLIBPREFIX"), LIBNAME, suffix, env.subst("$SHLIBSUFFIX"))

library = env.SharedLibrary(
    "{}/bin/{}/{}".format(PROJECT_DIR, env["platform"], lib_filename),
    source=sources,
)
Default(library)
