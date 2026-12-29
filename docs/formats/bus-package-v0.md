# Bus package format v0 (`format_version` "0.1", "0.2", "0.3")

> **Status: accepted** (ADR 0013, 2026-12-03). v0 is experimental:
> breaking changes are allowed until the MVP; every change bumps `format_version`.
>
> **0.2** (game 0.1.0) = 0.1 + `[[sounds]]`. The game loads 0.1 and 0.2 packages; a 0.1 package
> must not use 0.2 keys. Also new in game 0.1.0, for both versions: the package `model` is
> loaded, kneeling is simulated, `game_version` is checked, the inputs `kneel.position`,
> `route.line`, `route.destination` and the events `route.changed`, `passenger.stop_request`.
> New in game 0.2.0, for both versions (ADR 0020): the door interlock, the inputs
> `route.next_stop`, `route.next_stop_index`, `route.at_stop` and the events
> `service.doors_open`, `service.doors_close`.
>
> **0.3** (game 0.3.0) = 0.2 + the optional table `[sound]` with own recordings, and `file` in
> `[[sounds]]`. The game loads 0.1 to 0.3; older
> packages keep working unchanged and get the default sound (every bus sounds, `[sound]` only
> places, weights and shapes it). Packages that use `[sound]` should say `game_version = ">=0.3"`.

A bus package is a directory (later also a zip archive) that the game loads **at runtime**,
without recompiling anything (ADR 0003). It holds:

| File | Required | Content |
|------|----------|---------|
| `package.toml` | yes | Manifest: identity, version, license, dependencies (same for every package type). |
| `vehicle.toml` | yes | Vehicle definition (name set by `definition` in the manifest). |
| `model.glb` | no | glTF 2.0 binary; moving parts are separate named nodes (see *Model node names*). Loaded at runtime (no import step). Without a model the game shows its built-in Linz city bus model. |
| `scripts/*.lua` | no | Vehicle scripts, sandboxed (see *Scripts*). |
| `textures/` | no | Extra textures referenced by the glTF file. |
| `sounds/*.wav` | no | Own recordings (format 0.3), see *Own recordings*. Without them the game synthesizes every sound. |
| `LICENSE`, `README.md` | recommended | License text and description. |

All paths inside the package are **relative, with forward slashes**, never absolute, never
containing `..`, `\` or `:` — the loader refuses anything else. Text files are UTF-8.

Example: `game/vehicles/default/` (the built-in bus, CC0). Schemas for editors and the
mod-index CI: `docs/formats/schemas/` (JSON Schema; TOML maps 1:1 onto JSON), checked by
`tools/validate_bus_package.py`. The game's own validator is `src/package/bus_package.cpp`.

## Why TOML

Modders edit these files by hand. TOML has comments (JSON has none), is unambiguous and small
(YAML's implicit typing turns `no` into `false` and `1.10` into `1.1`; indentation errors are
silent), has real integer/float/boolean types, and maps 1:1 onto JSON, so JSON Schema
describes it. Details and alternatives: ADR 0013.

## Units and coordinates

- **SI units** everywhere (ADR 0007): m, kg, s, N, N·m, rad, Pa, W, V, A, C, m³. The one
  exception are engine and turbine speeds in **rpm**, only in keys ending in `_rpm`.
  Speeds are m/s (80 km/h = 22.22 m/s), angles rad.
- **Vehicle frame** for every position, the same as `BusVehicle` and the bus model
  (see *Model node names*): **+X right, +Y up, −Z forward**, metres. Origin: on the
  ground, below the middle of the body, at nominal ride height. Positions in the package and
  node positions in `model.glb` agree without any conversion. (Note: the glTF convention is
  +Z forward; a model exported from Blender with its front facing −Y must be turned by 180°
  about the vertical axis before export.)

## `package.toml` (manifest)

| Key | Type | Req. | Meaning |
|-----|------|------|---------|
| `format_version` | string | yes | Package format `"MAJOR.MINOR"`, currently `"0.1"`. |
| `id` | string | yes | Globally unique, `publisher.name`: lowercase a–z, 0–9, `-`, `_`, at least one `.`; max 128. |
| `name` | string | yes | Display name. |
| `version` | string | yes | Semantic version of the package (`1.2.0`, `1.2.0-beta.1`; no `+build`, the mod index refuses it). |
| `type` | string | yes | Kebab-case package type (common envelope of ADR 0015): `"vehicle"`. |
| `kind` | string | yes | Kind of vehicle, kebab-case: `"bus"` (later `"trolleybus"`, `"tram"`, `"coach"`, …; format 0.1 accepts `"bus"`). |
| `license` | string | yes | SPDX expression. The mod index accepts only licenses allowing redistribution and modification (ADR 0010). |
| `authors` | string array | yes | At least one. |
| `description` | string | no | Max 4096 bytes. |
| `definition` | string | yes | Path of the vehicle definition (`*.toml`). |
| `model` | string | no | Path of the glTF model (`*.glb`). |
| `repository`, `homepage` | string | no | https URLs. |
| `game_version` | string | no | Requirement on the game version, e.g. `">=0.1"`. The game refuses a package whose requirement its own version (`application/config/version`, SemVer, now **0.3.0**) does not meet. |
| `[dependencies]` | table | no | `"<package id>" = "<version requirement>"`, e.g. `"someone.citaro-sounds" = ">=1.2"`. Checked for syntax, not resolved yet. |

**Version requirements** (Cargo syntax, ADR 0015): comma-separated comparators that all must
hold — `">=1.2, <2"`, `"^1.4"` (also a bare `"1.4"`), `"~1.4.2"`, `"=2.0.0"`, `"*"`, `"1.*"`;
partial versions as in Cargo (`"<=1.2"` = `<1.3.0`, `">1.2"` = `>=1.3.0`, `"^0.2"` = `>=0.2.0,
<0.3.0`). A pre-release version (`0.2.0-beta.1`) only matches a requirement that names a
pre-release of the same `MAJOR.MINOR.PATCH`. Implementation: `src/package/semver.cpp`.

## `vehicle.toml` (definition)

Every key in the tables below is **required** unless marked *opt.*; unknown keys are errors.
"Reserved" sections are validated now (so packages written today stay valid) but **not
simulated in format 0.1**.

### `[body]`

| Key | Unit | Meaning |
|-----|------|---------|
| `mass` | kg | Mass as driven. |
| `center_of_mass` | m, [x, y, z] | Vehicle frame. |
| `inertia` *opt.* | kg·m², [Ixx, Iyy, Izz] | Principal moments about the centre of mass. Default: Godot computes them from the collision box. |
| `length`, `width`, `height` | m | Collision box (format 0.1: one box) and placeholder body. |
| `ground_clearance` | m | Underside of the box above the ground. |
| `friction` | – | Body against walls and kerbs (not the tyres). |
| `drag_coefficient`, `frontal_area` | –, m² | Air drag = ½ ρ c_d A v². |

### `[steering]`

| Key | Unit | Meaning |
|-----|------|---------|
| `max_angle` | rad | Inner front wheel at full lock; the outer wheel follows Ackermann geometry. |
| `wheel_node` *opt.* | – | Steering wheel node in the model. |
| `wheel_ratio` *opt.* | – | Steering wheel angle / road wheel angle. |

### `[suspension]`

`mount_height` (m, spring mount above the ground at nominal ride height), `nominal_length`
(m, mount to wheel centre), `natural_frequency` (Hz), `damping_ratio`. Spring rates follow
from mass, centre of mass and natural frequency.
`[suspension.kneeling]` *opt.*: `side` (`"left"`, `"right"`, `"both"`), `lowering` (m, less than
`nominal_length`),
`lower_time`, `raise_time` (s). Declares the script output `kneel` (bool, true = lower) and the
input `kneel.position` (0 = ride height … 1 = fully lowered). The air springs of the wheels on
`side` lose `lowering` of their free length over `lower_time` (the body there drops by that much;
the anti-roll bar does not resist) and regain it over `raise_time`. Above walking speed
(5 km/h = 1.39 m/s) the request is ignored and a lowered bus rises.

### `[[axles]]` (front to rear; format 0.1: exactly two, front steered, at least one driven)

| Key | Unit | Meaning |
|-----|------|---------|
| `name` | – | Identifier (`a-z0-9_`). |
| `z` | m | Longitudinal position (vehicle frame, −Z = forward). |
| `track` | m | Distance between the wheel centres of the axle. |
| `wheel_radius` | m | Rolling radius. |
| `wheel_inertia` | kg·m² | Per wheel (twin tyres: both together). |
| `steered`, `driven` | bool | |
| `brake_torque` | N·m | Per wheel at full service brake. |
| `parking_brake_torque` | N·m | Per wheel. |
| `anti_roll` | N/m | Anti-roll stiffness of the axle. |
| `tyre` | – | Key into `[tyres.*]`; format 0.1 uses one tyre model for all axles. |
| `twin_tyres` *opt.* | bool | Visual; simulated as one wheel per side. |
| `wheel_nodes` *opt.* | [left, right] | Wheel nodes in the model. |

### `[tyres.<name>]`

Simplified Pacejka "Magic Formula" F = D sin(C atan(Bx − E(Bx − atan Bx))), D = μ F_z:
`mu`, `bx`, `cx`, `ex` (longitudinal, x = slip ratio), `by`, `cy`, `ey` (lateral, x = slip
angle in rad), `rolling_resistance`, `low_speed_threshold` *opt.* (m/s, numerical slip
denominator floor, default 2.0). A full Pacejka coefficient set may replace this in a later
format version (then as a separate tyre file that packages can share).

### `[engine]`

| Key | Unit | Meaning |
|-----|------|---------|
| `type` | – | `"diesel"` (later: `"electric"`, `"cng"`). |
| `full_load` | [[rpm, N·m], …] | Full-load torque curve, 2–64 points, rpm increasing. |
| `idle_rpm`, `governor_rpm` | rpm | Idle speed; fuel cut above the governor speed. |
| `inertia` | kg·m² | Crankshaft, flywheel, converter pump. |
| `drag_torque_base`, `drag_torque_per_rpm` | N·m, N·m/rpm | Motoring friction. |
| `idle_gain` | N·m/rpm | Idle governor. |

Reserved `[engine.fuel]`: `tank_volume` (m³), `bsfc` (kg/J, brake-specific fuel consumption).

### `[transmission]` (`type = "torque_converter_automatic"`)

`ratios` (forward gears, 1–16), `reverse_ratio` (required; reverse speed is limited
to 6 m/s by the game, not configurable), `final_drive`, `efficiency` (0..1],
`output_inertia` (kg·m² at the wheels), `speed_limiter` (m/s).
`[transmission.converter]`: `capacity` (pump torque = capacity · (ω_pump² − ω_turbine²)),
`stall_torque_ratio`, `coupling_speed_ratio`, `lockup_min_gear` (integer),
`lockup_engage_turbine_rpm`, `lockup_release_rpm`.
`[transmission.shifting]`: `min_upshift_interval`, `min_downshift_interval` (s),
`first_gear_speed` (m/s), `upshift_rpm`, `downshift_rpm` (turbine rpm at [no throttle,
full throttle]).
Reserved `[transmission.retarder]`: `max_torque` (N·m), `stages` (integer).

### `[brakes]` (reserved in 0.1; service and parking brake torques are per axle)

Reserved `[brakes.air]`: `system_pressure`, `cut_in_pressure` *opt.* (Pa),
`reservoir_volume` *opt.* (m³), `compressor_flow` *opt.* (m³/s), `build_up_time`,
`release_time` (s) — for the planned air-brake build-up delay.

### `[electrics]` (reserved)

`voltage` (V), `battery_capacity` *opt.* (C; 1 Ah = 3600 C), `alternator_current` *opt.* (A).

### `[[doors]]`

`name`, `side` (`"left"`/`"right"`), `mechanism` *opt.* (`"plug"` default, `"sliding"`,
`"inward_swing"`, `"outward_swing"`, `"folding"`), `z` (m, centre), `width`, `height` (m),
`open_time`, `close_time` (s), `nodes` *opt.* (door leaf nodes, up to 4, e.g.
`["Door1_Front", "Door1_Rear"]`), `open_angles` *opt.* (swing doors: rad per leaf about the
leaf node's local +Y, same order as `nodes`; default: the model's node extras `open_angle`).
Output `door.<name>` (bool, true = open), input `door.<name>.position` (0 closed … 1 open);
the game animates the leaves from the position.

**Door interlock** (ADR 0020 §1, every package, no key): while any door position is above 0 the
game cuts the throttle and brakes all wheels (30 % of the service brake). If the script that last
wrote a door output is disabled by an error while the door is open, the game closes that door
itself. 10 s of steady full throttle override the interlock (with a driver notice) until all doors are closed, so a
script that never closes its doors cannot hold the bus for good — but do not build on it: close
the doors on the driver's switch, not above some speed.

### `[[lights]]`

`name`, `kind` (`headlight`, `high_beam`, `tail`, `brake`, `indicator_left`,
`indicator_right`, `hazard`, `reverse` (also lit by the game while the gearbox is in R), `fog`, `interior`, `telltale`, `marker`), `nodes`
*opt.* (emissive mesh nodes). Output `lamp.<name>` (number 0..1). Light sources (spot
lights of headlights) follow in a later version; format 0.1 keeps the built-in ones.

### `[[displays]]`

`name`, `kind` (`destination`, `side`, `rear`, `route_number`, `interior`, `dashboard`),
`node` *opt.*, `text` *opt.* (initial text, max 256 bytes). Output `display.<name>` (string).
A display with a `node` shows its output on that model mesh (fitted into it; facing: front for
`destination`/`route_number`, back for `rear`/`interior`/`dashboard`, `side` towards the side the
panel is on). A package that binds **no** display node keeps the game's built-in texts on
`Display_Front/_Side/_Rear` ("38  Jäger im Tal", rear: the line).

### `[[switches]]` — switch → function mapping

`name`, `kind` (`"push"`: momentary, `true` on press and `false` on release; `"toggle"`:
latching, each press flips it and sends the new position), `key` *opt.* (default
keyboard key, Godot key name such as `"O"`, `"F5"`), `node` *opt.* (switch in the cockpit).
The scripts receive the event `switch.<name>` and implement the function. Built-in driving controls (pedals,
selector, parking brake) stay on the game's fixed keys in format 0.1.
Keys the game reserves (a package switch on one gets the warning "already used"): `W A S D`, the arrow keys,
`1 2 3` (selector D/N/R), `F` (D), `R` (R), `Space` (parking brake), `C`, `G` (fly mode), `L`, `Esc`, `F1 F2 F3 F4 F6 F7 F8`.

### `[[sounds]]` — warning sounds (format 0.2)

`name`, `kind` (`"buzzer"`: sounds while the output is true, e.g. the door warning; `"chime"`:
rings once each time the output turns true, e.g. the stop request), `node` *opt.* (model node
the sound comes from; default the driver's position), `file` *opt.* (format 0.3: own recording,
a loop for a buzzer, a single sound for a chime). Output `sound.<name>` (bool). Without `file`
the game synthesizes the tones. Up to 16. A package without `[[sounds]]` still gets a door warning and
a stop chime when it has lights named `door_warning` (the buzzer sounds while that lamp is lit,
so a blinking lamp beeps) and `stop_request` (one chime each time it lights).

### `[sound]` — vehicle sound (format 0.3, optional)

The game synthesizes every vehicle sound from the simulation unless the package brings its own
recording: the engine, a
silenced city-bus diesel, follows rpm and load (idle, pulling, coasting), with turbocharger, air
compressor, gearbox and final-drive whine and torque-converter churn; tyres and wind follow the
speed (wet roads hiss, sliding tyres squeal); compressed air sounds for service brake release,
parking brake, the air dryer purging at governor cut-out, door valves and kneeling; door
thumps; indicator relay (lights of kind `indicator_left`, `indicator_right`, `hazard`), selector
clicks and the reversing beeper (in R). `[sound]` places, weights and shapes these. Every key is
optional; volumes are linear gains 0..4 on top of the player's settings (default 1, 0 = off).

| Key | Type | Default | Meaning |
|-----|------|---------|---------|
| `engine.position` | [x, y, z] m | centre line, 0.9 m ahead of the rear end of the body, 0.6 m above its underside | where the engine (and drivetrain) sounds from |
| `engine.cylinders` | integer 1..16 | 6 | even-firing 4-stroke: the firing frequency is rpm / 60 × cylinders / 2 |
| `engine.volume` | number 0..4 | 1 | engine level |
| `engine.turbo` | number 0..4 | 1 | turbocharger whistle (1 = barely audible, 3 = clearly while pulling) |
| `engine.hum` | number 0..3 | 1 | the low, even engine note |
| `engine.growl` | number 0..3 | 1 | rough edge of the note while pulling |
| `engine.clatter` | number 0..3 | 1 | combustion and valve-train noise |
| `engine.roughness` | number 0..3 | 1 | how unevenly it fires: 0 = machine-like, 2 and more = old and worn |
| `engine.muffling` | number 0..3 | 1 | silencer and engine bay cladding; how dull the engine noise is: 0 = open pipe, 2 and more = well silenced |
| `engine.fan` | number 0..3 | 1 | cooling fan and intake |
| `engine.compressor` | number 0..4 | 1 | air compressor |
| `engine.cab_damping` | number 0..2 | 1 | how much of the engine the closed cab keeps out: 0 = hardly anything (engine beside the driver), 2 = nearly everything |
| `drivetrain.volume` | number 0..4 | 1 | gearbox/final-drive whine, converter churn |
| `drivetrain.whine` | number 0..4 | 1 | gearbox and final-drive whine alone (1 = barely audible, 3 = clearly) |
| `road.tyres` | number 0..4 | 1 | tyre roar, rumble, wet hiss, squeal |
| `road.wind` | number 0..4 | 1 | wind noise |
| `air.position` | [x, y, z] m | rear axle, 0.4 m up | brakes, spring brakes, air dryer (door valves sound at their doors, kneeling at the front axle) |
| `air.volume` | number 0..4 | 1 | all air sounds and door thumps |
| `signals.position` | [x, y, z] m | dashboard, in front of the driver | relay and selector clicks, built-in door warning (that one by default right at the driver) |
| `signals.volume` | number 0..4 | 1 | relay, selector, reversing beeper, built-in warning and chime |

```toml
[sound.engine]
position = [0.0, 0.9, 5.3]
cylinders = 6
turbo = 0.8

[sound.road]
wind = 1.2
```

The engine keys from `hum` to `cab_damping` and `drivetrain.whine` are amounts: 1 is the default
bus, 0 is none of it. Change one or two at a time, by 0.3 or more, and listen from the driver's
seat and from outside. Starting points:

```toml
# modern and quiet
[sound.engine]
growl = 0.4
clatter = 0.65
muffling = 1.6
cab_damping = 1.3
[sound.drivetrain]
whine = 0.3
```

```toml
# older and loud
[sound.engine]
roughness = 2.0
clatter = 1.8
growl = 1.6
muffling = 0.5
cab_damping = 0.6
```

```toml
# you hear turbo and gearbox
[sound.engine]
turbo = 3.0
[sound.drivetrain]
whine = 3.0
```

Unknown keys and tables are errors, like everywhere in `vehicle.toml`. The rpm range of the
sound comes from `[engine]` (`idle_rpm`, `governor_rpm`).

### Own recordings (format 0.3)

Recordings lie in the package's `sounds/` folder (subfolders are fine) and replace single
sounds; everything you leave out stays synthesized. One engine loop is enough to start:

```toml
[[sound.engine.loops]]
file = "sounds/idle.wav"
rpm = 600

[sound.files]
door_open = "sounds/door_open.wav"
```

A fuller engine:

```toml
[sound.engine]
turbo = 0.0        # the recordings already contain turbo and compressor
compressor = 0.0
[sound.drivetrain]
whine = 0.0

[[sound.engine.loops]]
file = "sounds/idle.wav"
rpm = 600
load = 0.0

[[sound.engine.loops]]
file = "sounds/1400_pull.wav"
rpm = 1400
load = 1.0

[[sound.engine.loops]]
file = "sounds/cab_1200.wav"
rpm = 1200
view = "inside"
```

**`[[sound.engine.loops]]`** — the engine, up to 24 loops:

| Key | Type | Meaning |
|-----|------|---------|
| `file` | path | the loop, `sounds/….wav` |
| `rpm` | number 100..8000 | engine speed of the recording |
| `load` | 0.0 or 1.0, *opt.* | recorded without load (idle, coasting, revving in neutral) or under full load; left out = used for every load |
| `view` | `"outside"` or `"inside"`, *opt.* | `inside` = recorded in the cab. In the cab only these are heard, without the cab filter; the others are heard outside. Without `inside` loops the others are heard in the cab too, muffled by it (`cab_damping`). At least one loop must not be `inside` |
| `volume` | number 0..4, *opt.* | level of this loop (default 1) |

- The game blends neighbouring loops by rpm and load and shifts their pitch to the current
  rpm. Below the lowest and above the highest loop the pitch keeps following the rpm.
- With loops the synthesized engine is off: `hum`, `growl`, `clatter`, `roughness` and `fan`
  then do nothing. `volume`, `position` and `cab_damping` apply to the loops. Turbo, gearbox
  whine, converter and compressor stay synthesized; switch off what your recordings contain
  (`engine.turbo`, `engine.compressor`, `drivetrain.whine`, or `drivetrain.volume` for all of
  the drivetrain).
- A loop for every load beside one without load at the same rpm plays only with the accelerator
  down, and gets louder with it.
- Loops of one load only still react to the accelerator: recorded without load, they get
  louder and brighter under load; recorded under load, softer and duller off the pedal. Loops
  for both loads sound better.

**`[sound.files]`** — one file per sound: `door_open`, `door_close` (the leaves start to move),
`door_opened`, `door_closed` (they arrive), `brake_apply`, `brake_release`, `parking_brake_on`,
`parking_brake_off`, `air_purge` (air dryer), `relay_on`, `relay_off` (indicator), `selector`
(gear selector), `shift` (gear change), and the loops `air_flow` (kneeling) and `reverse_beep`.
Volumes and positions of `[sound.air]` and `[sound.signals]` apply as usual.

**Files:** WAV only (PCM, 16 or 24 bit), 22.05 to 48 kHz, at most 8 MiB each; export Ogg, MP3 or
FLAC as WAV first. Stereo is allowed but mixed to mono, because the game places the sound in the
world: mono files are half the size. 5 s of mono at 48 kHz and 16 bit take about 0.5 MB, a full
engine with 20 such loops about 10 MB. Loops (engine, `air_flow`,
`reverse_beep`, buzzers) last 0.5 to 20 s, single sounds at most 10 s. All sounds of a package
together: 64 MiB decoded, about 6 minutes at 48 kHz; a file used twice counts twice.

**A file that is missing or broken** costs only its own sound: the game logs a warning and plays
the synthesized one (one broken engine loop = the whole engine synthesized). `--check-package`
and `tools/validate_bus_package.py` are strict and refuse the package. `--check-package` also
decodes the files and warns about

- a stretch between `idle_rpm` and `governor_rpm` where the next loop is stretched more than
  twice; it names the rpm worth recording;
- a loop whose end does not meet its start (the game crossfades it, which can blur the sound);
- an engine loop so loud (its `volume` times `engine.volume`) that it clips.

#### How to record an engine

1. **Where:** outside about 1 m from the engine bay, away from the exhaust stream and out of the
   wind; for `inside` loops at the driver's head, windows and doors closed. Fan, heating and radio
   off.
2. **Constant rpm:** hold each speed for 10 s or more. Good steps are idle, 900, 1200, 1500, 1900
   and governed speed; one loop never has to stretch more than about a third then. Three (idle,
   1200, 2000) already work.
3. **Load:** without load = standing, in neutral. Full load = pulling uphill or against the
   brake on a dynamometer, only where it is safe and allowed. Without such recordings leave
   `load` out.
4. **Level:** the same recording level for all speeds, never into clipping. Bring full load to
   about −15 dBFS RMS, which is as loud as the synthesized engine; idle then lies about 10 dB below.
   Other sounds: single ones peak at about −3 to −6 dBFS, the buzzer and `reverse_beep` at about
   −8 dBFS RMS. The game then plays them as loud as its own: a buzzer without `node`
   sounds 5 dB below the recording at the driver's ear, a chime at the recording's level; 4 m away from
   the source they are 24 and 16 dB below it.
5. **Cut the loop** at two rising zero crossings a whole number of engine cycles apart (one cycle
   = 120 / rpm seconds, so 0.2 s at 600 rpm), 2 to 5 s long. Listen to it repeating: a click means
   the ends do not meet, a "wow" means the rpm drifted.
6. Export as WAV, mono, 16 bit.

**Licence:** use your own recordings, or files whose licence allows redistribution and changes
(CC0, CC BY, CC BY-SA). The mod index accepts nothing with NC or ND and no sounds taken from
other games or videos. Name source, author and licence of every foreign file in `CREDITS.md`.

### `[[instruments]]` — cockpit needles

`name`, `node` (needle node), `source` (input signal, e.g. `"speed"`), `input_range`
([min, max] in the signal's unit), `angle_range` ([rad, rad]), `axis` *opt.* (`"z"` default,
rotation axis in the node's frame). The needle angle interpolates linearly and clamps.
Used once a package has a model; the placeholder bus has no cockpit.

### `[scripts]`

`api` (script API version, currently `0`), `files` (up to 16 `*.lua` paths). Each file runs
in its own sandbox.

## Signals

Scripts and instruments see the vehicle through named signals (strings, `a-z0-9_.`):

| Inputs (read) | Unit |
|---------------|------|
| `speed` | m/s, signed, from the driven wheels (speedometer) |
| `engine_rpm` | rpm |
| `gear` | −1 R, 0 N, 1…n |
| `selector` | −1 R, 0 N, 1 D |
| `throttle`, `brake` | 0..1 pedal |
| `steering` | −1 (right) … 1 (left) |
| `parking_brake` | bool |
| `door.<name>.position` | 0..1 |
| `kneel.position` | 0 (ride height) … 1 (lowered) |
| `route.line`, `route.destination` | strings of the current route, `""` = none |
| `route.next_stop` | name of the next stop, `""` = none |
| `route.next_stop_index` | its index in the line variant's stop list, from 0; −1 = none |
| `route.at_stop` | bool: the bus is inside that stop's zone |

Outputs (written by scripts) exist only as declared by the definition: `lamp.<light>`
(0..1), `door.<door>` (bool), `display.<display>` (string), `sound.<sound>` (bool), `kneel`
(bool, with `[suspension.kneeling]`). Writing an undeclared output or a wrong type is an error.
All scripts of a vehicle share one signal table: `vehicle.get` returns an output another script
set, at once.

Events (`on_event(name, value)`): `switch.<name>` (see `[[switches]]`), `route.changed` (value:
the line; `route.*` inputs are already updated), `passenger.stop_request` (value `true`; a
passenger pressed a stop button; packages keep a `stop_request` switch as a stand-in),
`service.doors_open` and `service.doors_close` (value `true`; the game asks for the doors:
automatic doors, autopilot). Open the doors a passenger stop needs as the door switch would; ignore
a request that is already met, and take an open request during the closing warning as "keep them
open". A package without a handler keeps working, its doors then only follow its own switches.

Lamps with `nodes` (kinds other than `headlight`, `tail`, `brake`, which the game drives itself)
glow on those meshes while `lamp.<name>` is above 0.5. The HUD shows the telltales
`stop_request`, `door_open`, `door_warning` and `kneel` by name.

## Model node names

**Normative list** — the single place where bus model node names are defined (the first model,
the generated Linz city bus in `game/assets/vehicles/bus-linz-ag/`, follows it). The definition
binds nodes explicitly (`axles.wheel_nodes`, `doors.nodes`, `lights.nodes`, `displays.node`,
`steering.wheel_node`, `instruments.node`, `switches.node`), so a model may deviate, but the
game's defaults and tools expect these names.

- Frame: the vehicle frame above (x right, y up, −z forward, metres, origin on the ground under
  the body centre at nominal ride height). Names are **unique in the whole file**; the game finds
  them recursively (grouping nodes may change).
- Custom data lives in glTF node `extras` under the key `omniabus`. The root node carries
  `{"format": "bus-model", "version": "0.1"}`.

| Node | Kind | Contract |
|------|------|----------|
| `Wheel_FL`, `Wheel_FR`, `Wheel_RL`, `Wheel_RR` | pivot | At the wheel centre at nominal ride height; extras `radius`. The game sets position (suspension travel) and rotation, Euler YXZ `(−spin, steer, 0)`: spin about local +x (rolling forward = negative), steer about +y. Rear twin tyres are one node. Child meshes `<name>_LOD0`, `<name>_LOD1`. |
| `Door<n>_Front`, `Door<n>_Rear` | pivot + mesh | Door leaves, `n` = 1 (front) … 3 (rear). Origin on the hinge axis at the bottom of the leaf, rotation about local +y; extras `door`, `axis`, `open_angle` (rad, fully open; the sign makes the leaf swing inwards). `doors.open_angles` overrides `open_angle`. |
| `Light_Head_L`, `Light_Head_R`, `Light_Tail_L`, `Light_Tail_R` | mesh | Lamp lenses (tail = tail + brake light); the game puts emissive materials on them and aims the headlight beams from their centres. |
| `Indicator_FL`, `Indicator_FR`, `Indicator_RL`, `Indicator_RR` | mesh | Turn indicators. |
| `Display_Front`, `Display_Side`, `Display_Rear` | mesh | Destination displays (material `Display`); the game adds a child `<name>_Text` (Label3D). |
| `SteeringWheel` | pivot + mesh | Origin at the hub; local +y is the column axis (towards the driver); turned about +y. |
| `Wiper_L`, `Wiper_R` | pivot + mesh | Origin at the spindle; rotation about local +z (extras `axis`). |
| `Mirror_L`, `Mirror_R` | mesh | Origin at the mount point. |
| `Body_LOD0`, `Body_LOD1`, `Body_LOD2` | mesh | Body shell (LOD 2 without door openings). |
| `Cab` | mesh | Interior: driver's cab and passenger saloon (seen through windows and open doors). |
| `DriverEye` | empty | Optional: the seated driver's eye point; the driver camera sits there and looks along −z. Default without it: (−0.75, 1.95, −4.65). |
| `Seat_<n>`, `Stand_<n>` | empty | Optional, `n` = 1, 2, … without gaps: places of passengers inside. `Seat` = on the cushion below the hips, `Stand` = on the floor between the feet; the passenger faces the node's −z. The aisle is at x = 0; where all places from there to the end of the bus stand more than 0.15 m higher than the doors' floor (the floor at a seat is taken as 0.45 m below it) people step up. At most 200 places are used, seats first. Without any nobody sits or stands inside; people getting off then appear at the door. |
| `ShadowProxy` | mesh | All static shadow casters in one mesh (`shadow_only`). |
| `Needle_<gauge>`, `Switch_<name>`, `Lamp_<name>`, `Kneel` | — | **Reserved** for later: cockpit needles (origin at the pivot), switches, dashboard lamps/telltales, kneeling body pivot. |

LOD and shadows via `extras.omniabus` on grouping nodes: `visibility_range: [begin, end]` (m,
`end` 0 = unlimited; current groups `LOD0` 0–40, `LOD1` 40–150, `LOD2` from 150, `LOD01`
0–150, `Interior` 0–40), `cast_shadow: false`, `shadow_only: true`. The lit interior at night
uses the material `Window`.

## Packages outside the game

A package is self-contained: everything it needs is inside its directory, so it can live in its
own repository (one repo per modder, ADR 0005) with the package root as the repository root.
Package files must not reference anything outside the package (also not the glTF file's
`uri`s); assets shared between packages come as dependencies.

**Where the game finds packages** (`game/vehicles/vehicle_catalog.gd`; the main menu lists them
under "Bus", the choice is the setting `vehicle` = package id):

- `res://vehicles/default/` — the one bundled package (the default bus, below);
- `user://vehicles/<id>/` — installed packages; the directory name must be the package id
  (Linux: `~/.local/share/godot/app_userdata/OmniaBus/vehicles/<id>/`); the mod browser
  installs here.
- `OMNIABUS_BUS=<package dir>` overrides the choice (development).

Without a choice the game takes `omniabus.bus-linz-ag` if present, else the default bus.

**Headless check** (package CI, mod index, ADR 0015):

```sh
godot --headless --path <omniabus>/game --import          # once after checkout
godot --headless --path <omniabus>/game -- --check-package <package dir>
```

It loads manifest and definition (including `game_version`), loads the model and checks that
every node the definition binds exists (and the wheels `Wheel_FL/FR/RL/RR` without
`axles.wheel_nodes`), loads the scripts in the sandbox and runs them through the game events,
one press and release of every switch and a few seconds of ticks at a standstill and driving.
A relative directory is taken from the shell's working directory. Output: `check-package: <id>
<version>: OK` on stdout; problems on stderr as `check-package: ERROR: …` (warnings
`check-package: WARNING: …`, script prints `check-package: script: …`). Exit code **0** valid,
**1** invalid, **2** usage error (no or missing directory).

A package repository runs both checks (JSON Schemas + load test) with the reusable workflow
`.github/workflows/check-package.yml` of this repository — it builds the game from source at
`game-ref` and downloads the pinned Godot:

```yaml
jobs:
  check:
    uses: OmniaBus/omniabus/.github/workflows/check-package.yml@main
    # with: { package-path: ".", game-ref: main, package-artifact: "<artifact with one .zip>" }
```

**Only the default bus is bundled** (ADR 0019 §7, superseding the official packages bundled
since 2026-12-03): every other package, also the Linz AG bus (`omniabus.bus-linz-ag`), comes
from the mod index like any mod (mod browser: Herunterladen / Aktualisieren / Löschen). A saved
`vehicle` that is not installed falls back to the default bus with the notice "Bus nicht
installiert — unter Mods herunterladen". `tools/package_archive.py --unpack ZIP DIR` checks an
archive with the installer's rules (safe relative paths, regular files, file types `.toml .lua
.glb .png .jpg .jpeg .webp .wav .md .txt` and `LICENSE*`/`CREDITS*`/`README*`/`COPYING*`, size and
compression limits, shared vectors `tests/fixtures/archives/vectors.json`) and unpacks it with
"keep" `.import` files; `check-package.yml` uses it for archive artifacts.

## Scripts (API 0)

```lua
function on_init() end              -- after the chunk ran
function on_tick(dt) end            -- every physics tick (dt in s)
function on_event(name, value) end  -- e.g. "switch.doors", true
function on_timer(name) end         -- a timer expired
```

All callbacks are optional. Functions:

| Function | Meaning |
|----------|---------|
| `vehicle.get(name)` | Input or output value (number, boolean, string) or `nil`. |
| `vehicle.set(name, value)` | Sets a declared output; numbers must be finite, strings ≤ 256 bytes. |
| `timer.start(name, seconds[, repeating])` | (Re)starts a timer, 0 < seconds ≤ 1 day, max 32 per script. |
| `timer.stop(name)`, `timer.active(name)` | |
| `omnia.time()`, `omnia.api` | Script time (s, sum of `dt`), API version. |
| `print(...)` | To the game log, max 20 lines per second (burst 20; dropped lines are counted and reported), lines cut at 200 bytes, control characters escaped (`\x0a`). |

**Available Lua:** `assert error getmetatable ipairs next pairs pcall print rawequal rawget
rawlen rawset select setmetatable tonumber tostring type xpcall _G _VERSION`, `math.*`,
`utf8.*`, `table.concat insert move pack remove sort unpack`, `string.byte char find format
len lower pack packsize rep reverse sub unpack upper`.

**Not available**, with the reason:

| Missing | Why |
|---------|-----|
| `io`, `os`, `package`/`require`, `debug`, `dofile`, `loadfile`, `load`, `collectgarbage`, `warn` | File/system/network access, loading code, inspecting or changing internals. |
| `coroutine` | Not needed by the API yet; keeps the CPU accounting simple. |
| Bytecode, `string.dump` | Lua bytecode is not verified and can crash the VM. Only text chunks load. |
| `string.gsub`, `match`, `gmatch`; patterns in `find` | Pattern matching runs inside C without budget checks and can backtrack for minutes. `string.find(s, x, init, true)` (plain) works. A bounded (step-counted) pattern API for destination displays is planned. |
| `__gc` metamethods | Finalizers would run script code at arbitrary points (and when the state is closed). |
| `math.randomseed()` without argument | It seeds from time and a heap address and returns the seed; pass a seed. |
| `string.format("%p")`, addresses in `tostring` | Memory addresses would weaken ASLR; `tostring({})` gives `table: #1`. |
| `table.*` on tables with `__index`, `__newindex` or `__len` | A stateful metamethod could make the C loop run forever. |

**Limits** (game defaults, not set by the package). The instruction budget per tick is shared by
all scripts of a **vehicle** (split evenly); memory and the per-batch time net are per script:

- **Memory** 512 KiB (custom allocator; allocations beyond it fail).
- **Instructions** 20 000 per callback batch (the tick with its timers, each event); loading
  (chunk + `on_init`) gets at least 200 000 once,
  counted by a hook every 100 instructions; library functions charge the work they do in C
  (copying, case conversion, sorting — by the length of the longest string —, searching) to the
  same budget and refuse before doing it when the budget is gone; every allocated byte is
  charged too (1 instruction per 64 bytes), which covers long-string concatenation.
- **CPU time** 50 ms per batch as a safety net for work no instruction count sees (comparing
  or copying long strings in one instruction, garbage collection): checked in the hook, in the
  allocator when it is at the memory limit (no endless emergency collections), after every
  callback and while compiling (the source is fed to the compiler in 256-byte pieces; parts
  of Lua's code generator are quadratic). It is the time the script's thread was running, so a
  stall of the machine does not count. Windows counts it in steps of about 16 ms: one step is
  added there, but never more than the wall-clock time, so the net is a little stricter
  (from about 34 ms of CPU time on, if the batch also took over 50 ms).
- **Sustained CPU** 100 ms per second (decaying average over about one second of game time,
  callbacks including garbage collection), per script **and** for all scripts of a vehicle
  together (then the heaviest script is disabled): stops scripts that stay just under the
  per-batch net. On Windows each callback stalled by the machine counts up to one step (16 ms)
  here, so about seven such stalls within a second can still disable a script.
- The instruction budget at 120 Hz (≈ 2.4 M instructions per second, a few tens of ms) stays
  below the sustained limit, so a script using its full budget every tick is not disabled.
- At most 32 events per tick reach the scripts. Source ≤ 256 KiB. The random generator is
  seeded by the host (Lua's own seed is the time and a heap address, recoverable from
  `math.random(0)`).
- Known residual: the iteration order of `next`/`pairs` over tables used as keys depends on
  their addresses, so a script can learn some address bits. This only matters together with a
  memory-safety bug and is accepted for now (fixing it means patching Lua's hashing).

**Error isolation:** an error that escapes a callback — runtime error, CPU budget, memory —
**disables that script** (logged once, its Lua state is freed); the bus and other scripts go
on. Budget errors cannot be swallowed by `pcall`: once exceeded, every further instruction
fails. A sandbox escape is a security bug with top priority (ADR 0003); every hole found
gets a test in `tests/sim/test_lua_sandbox.cpp`.

## Versioning and validation

- `format_version` is `"MAJOR.MINOR"`. The game loads packages with its own MAJOR and a
  MINOR up to its own; newer ones are refused with "package format X is not supported by
  this game version". Before 1.0 any change may break (then MAJOR stays 0 and MINOR is bumped).
  From 1.0: new optional keys → MINOR, anything else → MAJOR.
- The script API version (`scripts.api`) is versioned separately; format 0.1 supports API 0.
- Keys may be nested at most 32 levels (dotted keys and table headers) and arrays/inline tables
  at most 16 levels, brackets must close their own kind, and TOML dates/times are not allowed
  outside strings (all checked before parsing: the parser asserts on some malformed input).
  Switch keys are key names (letters, digits, `+`, space); paths contain no control characters.
- **Strict:** unknown keys, wrong types (`true` is not `1`, `2.5` is not an integer), values
  out of range and references to missing tables or files are errors, reported as
  `file:line: path.to.key: message`. A package that does not validate is not loaded; the game
  falls back to the built-in bus.

## The built-in bus as a package

`game/vehicles/default/` reproduces what was hard-coded before (tests: `tests/sim/test_bus_package.cpp`
compares every parameter and a 40 s drive with `BusParams()`, `game/tests/unit/test_bus_package.gd`
mass, centre of mass and body with `bus.tscn`):

| Before | Package |
|--------|---------|
| `bus.tscn` `mass`, `center_of_mass` (0, 1.1, 0.54), body friction 0.3 | `[body]` |
| `bus.gd` `BODY_SIZE`, `BODY_BOTTOM`, door positions | `[body]` size and clearance, `[[doors]]` |
| `bus_params.h` `EngineParams` | `[engine]` |
| `ConverterParams`, `GearboxParams` | `[transmission]`, `.converter`, `.shifting` (`max_speed` → `speed_limiter`) |
| `TyreParams` | `[tyres.default]` |
| `SuspensionParams` (`anti_roll_front/rear` → per axle) | `[suspension]`, `[[axles]]` |
| `WheelParams` ×4, `wheelbase`, `front_track` | two `[[axles]]` |
| `max_steer_angle`, `drag_area` = 0.7 · 7.4 | `[steering]`, `[body]` |
| `air_density` | stays in the game (environment, not vehicle) |

`BusVehicle.apply_package()` applies a loaded package; without one (or if it fails to load)
the defaults in `bus_params.h` and `bus.tscn` remain. `OMNIABUS_BUS=<dir>` selects another
package for testing.

**Model:** a package with `model` is shown with its own glTF file, loaded at runtime
(`game/bus/package_model.gd`: read as a package file, ≤ 128 MiB; every external `uri` must be a
`.png/.jpg/.jpeg/.webp` image (no KTX2: its layers inflate before the size is known) or `.bin` buffer inside the package, ≤ 256 of them, ≤ 128 MiB
together; at most 64 images, each ≤ 4096 px per side and ≤ 64 M pixels together, measured from
the image headers before decoding; accessors ≤ 32 M components together and over all their references
(primitives, morph targets, skins, animation channels), accessors without a `bufferView` ≤ 1 M,
≤ 4096 mesh primitives, ≤ 4096 animation channels, ≤ 4096 entries per top-level glTF array
(nodes, meshes, …), ≤ 65536 skin joints, the node hierarchy a tree (one parent per node, no cycles); no animations, no morph targets and no
glTF extensions except `GODOT_single_root`, `KHR_materials_emissive_strength`, `KHR_materials_unlit`,
`KHR_texture_transform` (each costs time or memory out of proportion to the file size in Godot's
importer — they come back with explicit limits when a vehicle needs them); textures get mipmaps at load); without one (or if it fails to load) with the built-in Linz city bus model
(`game/assets/vehicles/bus-linz-ag/`). `[body]` sets only the collision box. Door leaves
(`doors.nodes`, else `Door<n>_Front/_Rear`) turn with the package's doors (n = door number
from the front, angles from `open_angles` or the nodes' `open_angle` extras); wheels and the
steering wheel follow `axles.wheel_nodes` and `steering.wheel_node` (defaults: the normative
names).

Package files are read only if they are regular files whose real path stays inside the package
(symlinks to other places, devices and FIFOs are refused).

**Exporting the game:** `*.toml`, `*.lua` and the licence/readme files are not Godot resources; an
export preset must include them (*Resources → Filters to export non-resource files*: `*.toml,
*.lua, *.md, *.txt, LICENSE*, CREDITS*`).
