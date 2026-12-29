# ADR 0002: Languages — GDScript + C++ via GDExtension, no C#

- **Status:** Accepted, **amended by [ADR 0020](0020-stops-and-passenger-service.md)**
  (the phase-1 passenger simulation is GDScript, until phase 3)
- **Date:** 2026-12-02

## Context

Most of the game (UI, missions, glue logic) benefits from fast iteration. Some parts —
driving physics at 120–240 Hz, drivetrain, passenger simulation — are performance-critical.
Godot's C# support adds a .NET dependency and has had platform gaps.

## Decision

- **GDScript** for game logic, UI and missions.
- **C++ via GDExtension** for performance-critical systems: driving physics
  (engine map → gearbox → differential → Pacejka tyres → air suspension), drivetrain,
  passenger simulation.
- **No C#.**

## Consequences

- Two languages with a clear boundary; C++ modules expose small, documented APIs to GDScript.
- We need a C++ build setup (godot-cpp) for all three platforms and CI for it.
- Own driving physics instead of `VehicleBody3D`: more work, but full control over realism.
