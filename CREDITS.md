# Credits

Third-party and contributed material in this repository besides the vendored libraries in
`extern/` (each with its own licence file there).

## Code

| What | Origin | Licence |
|------|--------|---------|
| `src/audio/engine_voice.*` (engine sound: firing clock, combustion and mechanical noise, body rumble, turbo, torque dip at the shifts) | Derived from "diesel_synth" by Peter Buchegger (C++ port of his Python reference, v7.8 tuning). Not copied wholesale: re-implemented on the game's DSP helpers and retuned for a city bus. | GPL-3.0-or-later, with the author's permission (2026-12-29) |

## Sounds

All game sounds are synthesized at runtime (`src/audio/`); the repository ships no recordings.

## Textures

See `game/assets/textures/CREDITS.md`.
