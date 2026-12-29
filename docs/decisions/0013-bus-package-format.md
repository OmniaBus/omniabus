# ADR 0013: Bus package format and vehicle script sandbox

- **Status:** Accepted (maintainer, 2026-12-03; all recommendations, see *Decisions recorded*)
- **Date:** 2026-12-03

## Context

ADR 0003 fixes the shape of a bus package (glTF model with separate moving parts +
definition file + sandboxed Lua scripts, loaded at runtime) but not the formats. Phase 2
(physics, real bus model, cockpit, doors, kneeling, air brakes, sound) needs them: every
vehicle system that becomes moddable needs a home in the definition, and the scripting API
becomes a public interface that is hard to change once mods exist. Until now the only bus was
hard-coded in `src/sim/bus_params.h`, `game/bus/bus.tscn` and `game/bus/bus.gd`.

Requirements: hand-editable by modders (comments matter), strictly validated (typos must not
pass silently, untrusted packages must not reach outside their directory), versioned, SI units
(ADR 0007), checkable by the `mod-index` CI (ADR 0005), and the existing driving behaviour
reproduced exactly.

## Decision

1. **Package = directory** with `package.toml` (manifest, identical for every package type —
   the mod index reads only this), `vehicle.toml` (definition), optional `model.glb`,
   `scripts/*.lua`, `textures/`, later `sounds/`. Full specification:
   `docs/formats/bus-package-v0.md`; JSON Schemas in `docs/formats/schemas/`.
2. **Definition language: TOML.**
   - *JSON*: no comments, no trailing commas, unfriendly for hand editing; Godot reads it
     natively, but that saves only a 0.5 MB header-only parser.
   - *YAML*: comments, but implicit typing (`no` → false, `1.10` → 1.1, `0755` octal),
     indentation-sensitive, a large spec; parsers differ in edge cases (a risk for a format
     validated both by the game and by CI).
   - *TOML*: comments, explicit types (integer/float/bool/string/arrays/tables), unambiguous,
     small spec, maps 1:1 onto JSON so JSON Schema can describe it; Python reads it with the
     standard library (`tomllib`, for the importer and the mod-index CI). Parser in the game:
     **toml++ 3.4.0** (MIT, single header, vendored in `extern/tomlplusplus/`).
3. **Units and frames:** SI everywhere, rpm only in keys ending in `_rpm`, angles in rad.
   Positions are given in the **vehicle frame** of `BusVehicle` and of the bus model
   (+X right, +Y up, −Z forward, origin on the ground under the
   middle of the body), so definition, model and physics agree without conversion. Node names
   follow the normative list in the format doc (`Wheel_FL`, `Door1_Front`, `Light_Head_L`, `Display_Front`, …);
   the definition binds them explicitly.
4. **Strict validation and versioning:** unknown keys, wrong types and out-of-range values are
   errors with `file:line: key.path: message`; a package that fails is not loaded and the
   built-in bus is used. `format_version = "MAJOR.MINOR"` (now `"0.1"`); the game refuses
   other majors and newer minors. Package-relative paths only (no `..`, absolute paths, `\`,
   `:`). Sections for systems not simulated yet (kneeling, retarder, air brakes, electrics,
   fuel) are *reserved*: specified and validated now, simulated later.
5. **Scripts: Lua 5.4** (5.4.9, MIT, vendored unmodified in `extern/lua/`), one `lua_State` per
   script with:
   - a whitelisted environment (`base` subset, `string`, `table`, `math`, `utf8`; no `io`,
     `os`, `package`, `debug`, `coroutine`, `load*`, bytecode), library functions whose C loops
     could run unbounded are guarded or removed (Lua patterns, `string.rep("", huge)`,
     `table.*` through metamethods), no memory addresses, no `__gc`;
   - a memory limit through a custom allocator, a CPU budget through an instruction-count
     hook plus a wall-clock safety net, error isolation (a failing script disables itself);
   - **API 0**: callbacks `on_init/on_tick/on_event/on_timer`, `vehicle.get/set` on named
     signals (inputs = vehicle state, outputs = declared lamps/doors/displays/kneel), timers,
     `print`.
6. **Prototype:** `BusPackage` (loader), `BusVehicle.apply_package()`, `VehicleScriptHost`
   (runs the scripts), the built-in bus as `game/vehicles/default/` with a door/stop-request
   script. The hard-coded defaults stay as the fallback.

## Decisions recorded (maintainer, 2026-12-03)

All points that were open were accepted as recommended:

1. **TOML** as the definition language (kept after discussing YAML).
2. Positions in the **Godot vehicle frame** (−Z forward, +X right), like the first bus model.
3. **Separate manifest and definition** files; package id scheme `publisher.name`; manifest
   `type = "vehicle"` with a required kebab-case `kind` (`"bus"` now, later `"trolleybus"`,
   `"tram"`, `"coach"`, …).
4. **Strict validation:** unknown keys are errors; the game refuses newer minor format
   versions. Possible future option (not implemented): `x-` prefixed extension keys that
   validators ignore.
5. **SI units only** in files; the only exception are engine/turbine speeds in rpm.
6. **Lua 5.4.9** (not Lua 5.5, LuaJIT or Luau).
7. **Sandbox restrictions** of v0.1 as proposed: no Lua pattern matching
   (`gsub/match/gmatch`, patterns in `find`), no coroutines, no `__gc`, `table.*` refuses
   tables with `__index/__newindex/__len`. Follow-up: a bounded pattern-matching API (step
   counted) for destination displays.
8. **Default limits** as proposed: 512 KiB memory per script; 20 000 instructions per tick and
   per event shared by the scripts of a vehicle (max 32 events per tick), 200 000 for loading;
   50 ms wall clock per batch per script (since 2026-12-29 the script's own CPU time, so that a
   stall of the machine disables nobody); 100 ms per second sustained per script and per
   vehicle; max 16 scripts; scripts run at the physics rate (120 Hz).
9. **Named-signal script API** (`vehicle.set("lamp.stop_request", 1)`); outputs must be
   declared by the definition.
10. **Node names** of the first bus model (`Wheel_FL`, `Door1_Front`, `Light_Head_L`,
    `Display_Front`, `SteeringWheel`, …; `Needle_*`, `Switch_*`, `Lamp_*`, `Kneel` reserved) are
    the normative list in the format doc.
11. **License of the default package: CC0-1.0** (example package; `game/vehicles/default/LICENSE`).

## Consequences

- Buses become data: new vehicles need no recompilation; the mod-index CI can validate
  packages with `tools/validate_bus_package.py` and the JSON Schemas.
- Two validators (C++ in the game, Python/JSON Schema for tools) must be kept in step; the
  self-test of the Python validator mirrors the C++ tests.
- The script API and the signal names are a public interface: changes need an API version.
- Format 0.1 still hard-wires a solo bus (two axles, one tyre model, one collision box);
  articulated buses, a real glTF model, sounds and the reserved systems extend it.
- `*.toml` and `*.lua` must be added to the export filter of every export preset.
- Next step: the Linz city bus model (`game/assets/vehicles/bus-linz-ag/`) as the first real package in its own
  repository — `model.glb`, a `vehicle.toml` binding its nodes, scripts for doors, kneeling,
  stop request and destination display; the game then needs the model loader to animate door
  leaves, wheels, steering wheel and lamps from the package instead of `bus.gd`'s placeholder.

## Amendment: vehicle sound (confirmed 2026-12-29)

1. `[sound]` in `vehicle.toml` places, weights and shapes the synthesized sounds. A key is an
   amount with a musical name, 1 = the default bus, not a DSP constant: the synthesis may change
   as long as the names keep their meaning.
2. **Format 0.3 stays open** until the sound work is complete (character keys, then own recordings
   in `sounds/`): no game release and no published package uses it yet, so one bump covers all of
   it. Everything in it is optional; packages without it keep the default sound. After the first
   release or published 0.3 package, new keys need 0.4 as usual.
3. **Own recordings** (`sounds/*.wav`) replace single sounds; everything else stays
   synthesized. The game is lenient (a broken file costs only its own sound, with a warning in the
   log), the checkers are strict (error). Files are untrusted: format, size and length are
   checked before anything is decoded. With engine loops the pitch always follows the rpm, also
   outside the recorded range; the checker names the rpm that is missing.
4. **WAV only for now.** Compressed formats would hand untrusted files to a third-party decoder
   inside the game, already while a mod is being installed. WAV is read by our own small, bounded
   and tested reader; the cost is larger packages. Ogg Vorbis can be added later without breaking
   any package, once its files can be decoded safely.
