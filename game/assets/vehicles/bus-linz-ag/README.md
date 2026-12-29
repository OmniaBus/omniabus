# bus-linz-ag — 12 m low-floor city bus (Linz AG look)

Generic two-axle low-floor solo bus (proportions of a Mercedes-Benz Citaro / MAN Lion's City)
in a "Linz Linien"-like look: glossy black upper body and window band, silver skirt, orange
cant-rail stripe and front corners, white roof. Reference: the LINZ AG LINIEN
"schwarz-silber-orange" livery from their press kits. No logos or trademarks are used. This is
an independent fan-made model, not affiliated with or endorsed by LINZ AG, Mercedes-Benz or MAN;
their names are trademarks of their owners and appear here only to describe the reference.

This folder is self-contained (no game code) so it can move 1:1 into the package repository
`OmniaBus/bus-linz-ag` as a package of type `vehicle`, kind `bus`. The package format (definition file, Lua scripts) and the normative list
of model node names come with ADR 0013 / `docs/formats/bus-package-v0.md`; until then the
names below are what the game (`game/bus/bus.gd`, `bus_lights.gd`) uses.

| File | |
|------|-|
| `model.glb` | Exterior model, glTF 2.0 (Git LFS). **Generated** by `tools/models/make_bus.py` in the omniabus repo (Python standard library only, deterministic): edit the script, never the glb. |
| `LICENSE` | CC BY-SA 4.0 |

Wheel positions and body size match the physics (`src/sim/bus_params.h`), checked by
`game/tests/unit/test_bus_model.gd`. Triangles: ≈ 25 k in view at LOD 0.

## Model notes (v0.1)

### Frame and units

- Metres, Godot/glTF frame of the vehicle: **x right, y up, −z forward**.
- Origin: on the ground, below the centre of the body, at nominal ride height (all wheels
  loaded statically). The body of the 12 m bus spans z = −6.0675 … +6.0675.
- Node names are **unique in the whole file**; find them recursively (`find_child(name)`), not
  by path — grouping nodes may change.
- Custom data lives in glTF node `extras` under the key `omniabus` (Godot imports it as node
  metadata `extras`). The root node carries `{"format": "bus-model", "version": "0.1"}`.

### Nodes

| Name | Kind | Notes |
|------|------|-------|
| `Wheel_FL`, `Wheel_FR`, `Wheel_RL`, `Wheel_RR` | pivot | Wheel centre at nominal ride height; extras `radius`. The game sets position (suspension travel) and rotation each frame: Euler YXZ `(−spin, steer, 0)` — spin about local +x (rolling forward = negative), steer about +y. Rear twin tyres are one node. Children `<name>_LOD0`, `<name>_LOD1`. |
| `Door<n>_Front`, `Door<n>_Rear` | pivot + mesh | Door leaves, `n` = 1 (front) … 3 (rear), all on the right side. Origin on the hinge axis at the bottom of the leaf; rotation about local +y; extras `door`, `axis`, `open_angle` (rad, fully open; the sign makes the leaf swing inwards). |
| `Light_Head_L/R`, `Light_Tail_L/R` | mesh | Lamp lenses (tail = tail + brake light). `game/bus/bus_lights.gd` puts its emissive materials on them and aims the headlight beams from their centres. |
| `Indicator_FL/FR/RL/RR` | mesh | Turn indicators (not driven yet). |
| `Display_Front`, `Display_Side`, `Display_Rear` | mesh | Destination displays (material `Display`). The game adds a child `<name>_Text` (Label3D) with line and destination; a dynamic display can replace that. |
| `Mirror_L`, `Mirror_R` | mesh | Origin at the mount point on the roof. Number plates are blank areas of the body (colour `Plate`). |
| `Wiper_L`, `Wiper_R` | pivot + mesh | Origin at the wiper spindle; rotation about local +z (extras `axis`). |
| `SteeringWheel` | pivot + mesh | Origin at the hub; local +y is the column axis (pointing at the driver). The game turns it about +y with the steering input. |
| `Body_LOD0/1/2` | mesh | Body shell with roof units (LOD 0/1 also underbody and wheel housings). LOD 2 has no door openings (doors painted on). LOD 1/2 contain a plain inward-facing box (floor, walls, light ceiling) that stands in for the interior behind windows and open doors. |
| `Cab` | mesh | Interior seen through windows, windscreen and open doors and from the driver's seat: inner skin of walls, pillars and ceiling, floor with door thresholds and jambs, wheel housings, raised rear platform, double seats and rear bench, grab rails and poles, driver's partition, console and seat. Without it the open doors would show the far-side wheels and the sky through a hollow shell. |
| `DriverEye` | empty | The seated driver's eye point (-0.75, 1.95, -4.65); the driver camera sits here and looks along −z. |
| `Seat_1` … `Seat_39`, `Stand_1` … `Stand_34` | empty | Places of the passengers inside: on the cushion below the hips / on the floor; they face the node's −z. |
| `ShadowProxy` | mesh | All static shadow casters in one mesh (`shadow_only`): coarse body, mirrors, wheels at nominal height. Body, doors, wheels and details cast no shadow themselves — every shadow-casting instance costs draw calls in each shadow split. |

### Level of detail and shadows

Tags in `extras.omniabus`, applied by `game/bus/bus.gd`:

- `visibility_range: [begin, end]` (m, `end` 0 = unlimited) — Godot visibility range for every
  mesh at or below the node (nearest tag wins).
- `cast_shadow: false` — no shadow for the meshes at or below the node.
- `shadow_only: true` — this mesh only casts shadows (`ShadowProxy`).

Current ranges: `LOD0` 0–40 m (≈ 25 k triangles in view incl. wheels, doors and interior; body 14 k), `LOD1`
40–150 m (body ≈ 7 k), `LOD2` from 150 m (body ≈ 3.5 k); `LOD01` (doors, mirrors, displays) 0–150 m; `Interior` (cab and saloon) 0–40 m, like LOD 0 — the far LODs bring their own inner box;
wheel `_LOD1` meshes from 40 m; indicators 0–150 m. Head and tail lamps have no range (visible at night from far away).

### Materials and colours

To keep draw calls down (≈ 0.1 ms per 10 on the UHD 630) the model uses a few shared materials
and puts the colours into the **vertex colours** (`COLOR_0`, linear): `Paint` (glossy: body
paint, trim), `Glass` (reflective: door glass, door and mirror frames), `Matte` (tyres, rims,
plastics, underbody, plates, the far LODs' inner box), `Interior` (cab and saloon, double-sided). Godot's importer does not enable
vertex colours by itself; `bus.gd` turns on `vertex_color_use_as_albedo` for every surface that
has them. Materials without vertex colours: `Window` (alpha blend, tinted: side and rear windows; `bus_lights.gd` makes a
copy glow while the lights are on — the lit interior at night), `Glass_Clear` (alpha blend, lighter: windscreen, driver's
window, the glass of all door leaves), `Lamp_Head`, `Lamp_Tail`, `Lamp_Indicator`, `Display`. The livery lives in
`COLOURS` of `tools/models/make_bus.py`. No textures yet.

## Licence

© OmniaBus contributors, licensed under **CC BY-SA 4.0** (own game asset, ADR 0010); full text in
`LICENSE`.
