# ADR 0001: Engine — Godot 4 with Jolt

- **Status:** Accepted
- **Date:** 2026-12-02

## Context

Earlier community attempts (vBus2, vbcpp) built their own engines; the foundation consumed
most of the available energy and the projects stalled. OmniaBus must run on Windows, Linux
and macOS and must be open source end to end.

## Decision

Use **Godot 4** (current stable release; exact version pinned at project start) with the
**Jolt** physics backend.

## Consequences

- MIT-licensed engine, cross-platform export, editor usable as a base for our own tools
  (world editor starts as a Godot editor plugin).
- Jolt is used only for vehicle bodies and collisions; the driving physics itself is our own
  (see ADR 0002).
- Large-world precision is handled by a floating origin (see ADR 0007); no double-precision
  engine build required.
- We depend on Godot's release cadence; engine upgrades must be deliberate.
