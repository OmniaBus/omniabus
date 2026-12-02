# ADR 0003: Sandboxed Lua for vehicle scripts

- **Status:** Accepted
- **Date:** 2026-12-02

## Context

Vehicle behaviour (doors, kneeling, stop request, destination display, on-board computer …)
must be moddable without recompiling the game. Mods are downloaded from third parties, so
scripts are untrusted code.

## Decision

Vehicle scripts are written in **Lua** and run in a **mandatory, strict sandbox**:

- no `io`, `os`, `debug`, `package`/`require` of native modules, no network access;
- only an explicit, documented OmniaBus API is exposed;
- per-script limits on CPU time (instruction/time budget) and memory.

A bus package is: glTF model (moving parts as separate objects) + definition file +
Lua scripts, loaded at runtime.

## Consequences

- Lua is small, fast and well known among modders.
- The scripting API becomes a versioned public interface and must be designed carefully.
- `mod-index` CI can statically check that scripts only use allowed APIs.
- A sandbox escape is a security bug and has top priority.
