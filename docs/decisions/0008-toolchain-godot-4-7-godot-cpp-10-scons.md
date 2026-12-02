# ADR 0008: Toolchain — Godot 4.7, godot-cpp 10, SCons

- **Status:** Accepted
- **Date:** 2026-12-02

## Context

ADR 0001 chose Godot 4 and left the exact version to be pinned at project start.
The C++ core (ADR 0002) needs the godot-cpp bindings and a build system that works on
Windows, Linux and macOS.

As of 2026-12-02 the current stable release is **Godot 4.7.2**. Since version 10,
godot-cpp is versioned independently from Godot and targets a Godot API version via the
`api_version` build option (supports Godot 4.3+).

## Decision

- **Engine:** Godot **4.7.x** (developed and tested with 4.7.2). Projects declare
  `config/features = 4.7`; the GDExtension sets `compatibility_minimum = "4.7"`.
- **Bindings:** **godot-cpp 10.0.0-stable** as a git submodule in `extern/godot-cpp`,
  built with `api_version=4.7`.
- **Build system:** **SCons** (the build system used by Godot and godot-cpp themselves;
  best documented for all three platforms).
- **Physics:** Jolt (built into Godot), fixed tick of 120 Hz to start with.

## Consequences

- Contributors need Python 3 + SCons and a C++ compiler (GCC/Clang, MSVC, Xcode).
- Upgrading Godot (e.g. to 4.8) is a deliberate step: bump `GODOT_API_VERSION` in
  `SConstruct`, `compatibility_minimum`, `config/features`, and this ADR.
- Known upstream issue: a cold headless import of a project with a GDExtension crashes at
  exit (godotengine/godot#111645). The import itself succeeds; our scripts retry once.
