#!/usr/bin/env python
# Build script for the OmniaBus GDExtension (C++ core).
# Usage: scons [target=template_debug|template_release] [platform=linux|windows|macos]
import os
import re
import sys

# Vendored Lua 5.4 (extern/lua, ADR 0003): the core plus only the libraries the vehicle script
# sandbox exposes. lua.c/luac.c, linit.c and the io, os, package, debug and coroutine libraries
# are deliberately not built.
LUA_SOURCES = ["extern/lua/src/" + f + ".c" for f in [
    "lapi", "lcode", "lctype", "ldebug", "ldo", "ldump", "lfunc", "lgc", "llex", "lmem", "lobject",
    "lopcodes", "lparser", "lstate", "lstring", "ltable", "ltm", "lundump", "lvm", "lzio",
    "lauxlib", "lbaselib", "lmathlib", "lstrlib", "ltablib", "lutf8lib",
]]
EXTRA_CPPPATH = ["src/", "extern/lua/src/", "extern/tomlplusplus/", "extern/earcut/include/", "extern/CDT/include/"]
OWN_SOURCES = ["src/sim/*.cpp", "src/script/*.cpp", "src/package/*.cpp", "src/terrain/*.cpp", "src/water/*.cpp",
               "src/structures/*.cpp", "src/rail/*.cpp", "src/audio/*.cpp"]
# The ground mesher (ADR 0018) uses the vendored CDT, which reports bad input by throwing: these
# sources are built with exceptions (caught inside, nothing crosses into the rest of the
# extension) and without FMA contraction, so every platform triangulates the same way.
GROUND_SOURCES = ["src/ground/*.cpp"]
GROUND_FLAGS = ["-fexceptions", "-ffp-contract=off"]

# "scons tests" builds and runs the pure C++ simulation tests without Godot.
if "tests" in COMMAND_LINE_TARGETS:
    msvc = sys.platform == "win32"
    if msvc:
        # /MT like the extension; _USE_MATH_DEFINES for M_PI; /bigobj: toml++ and CDT templates.
        test_env = Environment(CCFLAGS=["/O2", "/MT", "/utf-8", "/bigobj", "/nologo"],
                               CXXFLAGS=["/std:c++17", "/EHsc"], LINKFLAGS=["/STACK:8388608"],
                               CPPDEFINES=["_USE_MATH_DEFINES", "NOMINMAX", "_CRT_SECURE_NO_WARNINGS"],
                               CPPPATH=EXTRA_CPPPATH, ENV=os.environ)
        ground_test_flags = ["/fp:precise"]
    else:
        test_env = Environment(CXXFLAGS=["-std=c++17", "-O2", "-Wall", "-Wextra"], CFLAGS=["-std=gnu99", "-O2"],
                               CPPPATH=EXTRA_CPPPATH, LIBS=["pthread"])
        ground_test_flags = GROUND_FLAGS
    cpp = [f for pattern in OWN_SOURCES + ["tests/sim/*.cpp"] for f in Glob(pattern, strings=True)]
    objs = [
        test_env.Object("build/tests/" + os.path.splitext(str(f))[0] + ".o", f)
        for f in cpp + LUA_SOURCES
    ]
    objs += [
        test_env.Object("build/tests/" + os.path.splitext(f)[0] + ".o", f,
                        CXXFLAGS=test_env["CXXFLAGS"] + ground_test_flags)
        for pattern in GROUND_SOURCES for f in Glob(pattern, strings=True)
    ]
    runner = test_env.Program("build/tests/sim_tests", objs)
    test_env.Alias("tests", runner, runner[0].abspath)
    test_env.AlwaysBuild("tests")
    Return()

# "scons launcher" builds the small program of the packages that starts the game (launcher/,
# ADR 0021 §7; Windows and Linux). Everything linked in: it must run on a bare system.
if "launcher" in COMMAND_LINE_TARGETS:
    if sys.platform == "win32":
        launcher_env = Environment(CCFLAGS=["/O2", "/MT", "/utf-8", "/nologo", "/W4"], CXXFLAGS=["/std:c++17", "/EHsc"],
                                   CPPDEFINES=["UNICODE", "_UNICODE", "NOMINMAX", "WIN32_LEAN_AND_MEAN"],
                                   CPPPATH=["build/launcher"],  # version.h
                                   LINKFLAGS=["/SUBSYSTEM:WINDOWS", "/MANIFEST:NO"], LIBS=["user32"])
        with open("game/project.godot", encoding="utf-8") as f:
            version = re.search(r'^config/version="(\d+)\.(\d+)\.(\d+)"$', f.read(), re.M).groups()
        os.makedirs("build/launcher", exist_ok=True)
        with open("build/launcher/version.h", "w", encoding="utf-8") as f:
            f.write("#define OMNIA_VERSION_NUMBERS {},{},{},0\n#define OMNIA_VERSION_TEXT \"{}.{}.{}\"\n".format(*version, *version))
        extra = launcher_env.RES("build/launcher/resources", "launcher/launcher.rc")
    else:
        extra = []
        launcher_env = Environment(CXXFLAGS=["-std=c++17", "-Os", "-Wall", "-Wextra"],
                                   LINKFLAGS=["-static-libstdc++", "-static-libgcc", "-s"])
    launcher_env.Alias("launcher", launcher_env.Program(
        "build/launcher/OmniaBus", launcher_env.Object("build/launcher/launcher", "launcher/launcher.cpp") + extra))
    Return()

LIBNAME = "omniabus"
GODOT_API_VERSION = "4.7"  # keep in sync with the pinned Godot version (ADR 0008)
PROJECT_DIR = "game"

if not (os.path.isdir("extern/godot-cpp") and os.listdir("extern/godot-cpp")):
    print("extern/godot-cpp is missing. Run: git submodule update --init --recursive")
    sys.exit(1)

# Without it clang builds for the macOS of this computer. Same minimum as in game/export_presets.cfg.
ARGUMENTS.setdefault("macos_deployment_target", "11.0")
env = SConscript("extern/godot-cpp/SConstruct", {"api_version": GODOT_API_VERSION})

env.Append(CPPPATH=EXTRA_CPPPATH)
if env.get("is_msvc", False):
    env.Append(CPPDEFINES=["_USE_MATH_DEFINES", "NOMINMAX"], CCFLAGS=["/bigobj"])
sources = Glob("src/*.cpp") + [Glob(p) for p in OWN_SOURCES] + LUA_SOURCES
ground_env = env.Clone()
if ground_env.get("is_msvc", False):
    ground_env["CPPDEFINES"] = [d for d in ground_env["CPPDEFINES"] if d != ("_HAS_EXCEPTIONS", 0)]
    ground_env.Append(CXXFLAGS=["/EHsc", "/fp:precise"])
else:
    ground_env["CXXFLAGS"] = [f for f in ground_env["CXXFLAGS"] if f != "-fno-exceptions"] + GROUND_FLAGS
sources += [ground_env.SharedObject(f) for p in GROUND_SOURCES for f in Glob(p, strings=True)]

# ".dev" and ".universal" do not affect compatibility, so keep file names stable.
suffix = env["suffix"].replace(".dev", "").replace(".universal", "")
# No "lib" on Windows, whatever the toolchain: omniabus.gdextension names one file.
# Set in the environment, because SCons adds the prefix to the target by itself.
if env["platform"] == "windows":
    env["SHLIBPREFIX"] = ""
lib_filename = "{}{}{}{}".format(env.subst("$SHLIBPREFIX"), LIBNAME, suffix, env.subst("$SHLIBSUFFIX"))

library = env.SharedLibrary(
    "{}/bin/{}/{}".format(PROJECT_DIR, env["platform"], lib_filename),
    source=sources,
)
Default(library)
