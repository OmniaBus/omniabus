# ADR 0020: Stops and passenger service (phase 1: serve one line)

- **Status:** Proposed (draft for the maintainer; nothing here is decided yet)
- **Date:** 2026-12-29
- **Builds on:** ADR 0002 (GDScript + C++), 0013 (bus packages, Lua API 0), 0014 (placed
  objects: `bus_stop.pole`, `bus_stop.shelter`), 0017 §1 (line catalogue), 0019 (the game
  decides nothing about the world; per-tile routes and stops, §4.8; start at a variant's
  first stop).

## Context

Players pick a line + direction and start at the first stop; nothing happens after that.
Existing pieces: tile `stops {osm_id, name, position, role: stop|platform}` (fmt 0.9) put in
variant order by `WorldRegion.stitch_variant` (no side, no stop/platform pairing, no route
distance); objects `bus_stop.pole[.linz_ag]` + `bus_stop.shelter`; three Lua-driven doors
(`door.<n>`, `door_position()`), kneeling ≤ 5 km/h, the `passenger.stop_request` event (packages
already light HALT + chime), `set_destination`, parking brake — no holding brake, no door
interlock; a HUD without stop/schedule info; `drive_progress.gd` (stop "reached" within 30 m).
No timetable/passenger/GTFS code; speed limits reach the game only as signs. Budget: UHD 630
class, Medium ≈ 22 ms GPU, governor steps down above 20 ms → passengers ≤ ~1 ms GPU.

## Decision (proposed)

### 1. Phase 1 = "Linienfahrt": line 38 from the first to the last stop

**Stop point** = the variant stop's tile `stop` entry (OSM `stop_position`; platform if
there is none) projected onto the stitched route → `stop_m`. Route distance is a measurement on
the stitched geometry, not a world decision, so the game computes it. Waiting area = the platform,
else the linked pole, on the door side.

**Served** = standstill (|v| < 0.3 m/s) **and** front-door centre −8…+3 m from the stop point
along the route (Einfach −15…+6 m) **and** ≤ 1.2 m from the lane centre **and** ≥ 1 door on the
platform side opened. A stop with demand (request or waiting people) passed without that is
**missed**; without demand it may be driven through (Bedarfshalt).

**Holding:** a door interlock ("Türbremse") holds the bus and cuts throttle while a door is not
closed — a vehicle feature via two additive Lua API 0 outputs `brake.hold` (0..1) and
`throttle.inhibit` (bool), implemented in the default package's `doors.lua`.

**Boarding/alighting** only through open (`door_position` ≥ 0.9) platform-side doors, ~1.5 s per
passenger and door (2.5 s at a front door with ticket check); boarding doors = regional rule
(Q5); kneeling −10 %.

**Stop request from inside:** if someone on board alights at the next stop,
`passenger.stop_request` fires 5–40 s after departure (packages already light HALT). Waiting
people make a stop demanded without an event — you have to look.

**Announcement:** HUD panel "Nächste Haltestelle: <name>" + scheduled time + deviation; new script
inputs `route.next_stop`, `route.next_stop_index`, `route.at_stop` for interior displays. Chime
only; voice in phase 2.

**Schedule:** scheduled departure per stop (§3), deviation of the actual departure, "on time"
−0:30…+3:00; early is worse than late (passengers miss the bus).

**End of line:** at the last stop with doors open, a summary screen (menu framework): per stop
arrival/departure/deviation, served/missed, boarded/alighted; totals: passengers, comfort (jerk,
lateral acceleration), door violations, score 0–100. `LineHistory.record_drive` keeps its rule;
one line per run in `user://profile/runs.cfg`.

### 2. Passengers: look, movement, numbers

**Numbers:** waiting count per stop (grows since the previous bus by stop weight × hour),
destination per passenger (by downstream weights), bus load; RNG seeded by (variant, stop
osm_id, game date + hour) so replays match. ≤ ~100 people per bus = a few hundred integers →
**GDScript, no C++**. C++ (ADR 0002) when many buses/lines share a passenger network (phase 3).

**Visible:** only waiting people at stops within ~150 m, people boarding/alighting, and people
inside (interior range 0–40 m). Rendering = vertex animation textures (VAT) on
`MultiMeshInstance3D`: one draw call per body mesh and LOD, clip/phase/tint in `INSTANCE_CUSTOM`
(Godot's "Animating thousands of fish" method), 4–6 bodies of ~1.5k / 400 triangles, no
skeletons, no shadows (a blob per group). Baker: MIT `godot_vertex_animation_textures_plugin` or a
small own script in `tools/`.

**Assets, all CC0:**
- Clips: idle, walk, sit and stand-hold from the **Quaternius Universal Animation Library**
  (free tier, about 45 clips, humanoid glTF rig).
- Bodies: **MakeHuman** exports (CC0 from an official unmodified build) or Quaternius
  characters (each pack's licence to be checked when it is added).
- Credits go in the assets' `CREDITS.md`.
- Not allowed: **Mixamo** (its terms forbid redistributing the raw files, and it is not
  CC), CMU mocap (custom licence, not CC0/BY/BY-SA) and the 4TU FBX conversion (NC).
- UAL has no step-up clip: the walk clip is lifted along the step ramp, which is fine at
  bus-step heights.

**Movement without navigation.** Every path is a few straight segments:
1. A waiting passenger stands on a spot in a ring around the waiting area, facing the road.
2. On door open they walk to a queue point 1 m outside the door: `Bus.door_portal(name)`
   returns `{outside, inside, open}` in world space.
3. Then they go through the door, up the step, to an interior slot (model nodes
   `Seat_<n>` / `Stand_<n>`, added as optional reserved names in bus-package-v0), and
   become a static seated or standing instance.

Alighting is the same in reverse; then they walk off 15 m away from the road and fade out.

There is no avoidance beyond the queue order (one passenger per door at a time). If the
bus stops far from the waiting area, the walk gets longer. That costs time and shows up as
delay, which is the natural feedback for a poor stop.

### 3. Timetable data: where it comes from (ADR 0019)

Run times depend on the world (speed limits, curves, junctions), so **the importer
computes them**. The game only reads them.

**Phase 1.** Additive optional fields on each catalogue variant (format stays 0.1, like
`climb_m`):
- `stop_m: [int]`: distance along the route per stop;
- `run_s: [int]`: scheduled cumulative departure offset per stop. The importer computes it
  from OSM `maxspeed`, or from `AT:urban`-style defaults, capped at 50 km/h in town. It
  applies a curve limit of 1.6 m/s², a time per signalised junction and a dwell of 20 s.
- `stop_weight: [float]`: a demand weight per variant stop, for example from building floor
  area and POIs within 300 m (on the variant, so the shared stop table keeps its 4 columns).

The first departure is the game time at start, rounded up to the next full minute. If a
variant has no `run_s`, the run is "ohne Fahrplan": nothing is scored and no deviation is
shown. The game does not invent times.

**Later: GTFS.** There is an open static GTFS for Linz AG Linien (and OÖVV and the other
associations) from **Mobilitätsverbünde Österreich (MVO)**, data.mobilitaetsverbuende.at:
- **Registration is required:** an account, the licence accepted by hand, an OIDC token for
  the API, one file per timetable year, updated at irregular intervals.
- **Licence:** "Datenlizenz Mobilitätsverbünde Österreich". It is close to CC BY 4.0, and
  redistributing and adapting the data, also commercially, is allowed. It adds
  content-based use bans, and attribution is required: "Datenquelle: Mobilitätsverbünde
  Österreich OG – data.mobilitaetsverbuende.at".
- **Not verified:** whether `shapes.txt` is in the feed, and the full licence text (the
  sample contract returned 403).
- **Realtime:** no public GTFS-Realtime feed was found.

The plan, following ADR 0012's GTFS layer: the importer, holding a CI secret, matches GTFS
stops to OSM stop ids and writes a **timetable part per feed on the CDN** (a new head
entry, sha256 and immutable like the catalogue). The game never talks to MVO. The game
owns only the player's state: chosen trip, runs, score. **Not in tiles:** timetables change
on their own schedule, and tiles must not be rebuilt for them.

### 4. Realism levels

Setting `service_realism`: **Einfach / Normal / Realistisch**, plus single toggles where
they make sense.

| Rule | Einfach | Normal (default) | Realistisch |
|---|---|---|---|
| Doors | open/close automatically when served | key (O/P) | key; moving off with a door open counts |
| Door interlock | always | always | lifts only with doors fully closed |
| Stop tolerance | −15…+6 m | −8…+3 m | −8…+3 m, kneeling expected |
| Bedarfshalt | stop at every stop | demand only | demand only, a missed stop counts |
| Schedule | shown, not scored | scored | scored, early departure penalised ×2 |
| Boarding speed | ×2 | ×1 | ×1, ticket check at the front door |
| Comfort score | off | on | on, stricter |

### 5. Later phases

- **2:** GTFS times (§3), tickets and fares at the front door (selling, checking), voice
  announcements, passenger mood (comfort, crowding, delay feeds complaints and score),
  line 33.
- **3:** duties and blocks (Umläufe, several trips, layover and turning at the terminus,
  depot), AI buses on other lines, a C++ passenger network shared between lines.
- **4:** disruptions (diversions, events with crowds, breakdowns), a dispatch centre,
  statistics.

## Work packages for phase 1 (2–3 parallel sessions)

**WP-S1, importer (repo `importer`, independent):**
- catalogue `stop_m`, `run_s`, `stop_weight`;
- tile `stops` gain optional `pair` (the matching stop/platform osm_id, the 40 m name
  pairing it already does) and `side` (`right`/`left` of the route);
- spec in `line-catalogue-v0.md` and `tile-v0.md` (additive keys, no format bump), plus a
  golden fixture for line 38. A Testland catalogue fixture with the new fields comes first,
  so S2 can start on day 1.

**WP-S2, game service logic (pure GDScript, unit-tested, no visuals):** in `game/service/`:
- `route_track.gd`: `route_m(pos)`, `stop_m[]` on the stitched route, and re-matching when
  `route_changed` fires;
- `stop_service.gd`: state per stop `ahead → approach → in_zone → served|missed`;
- `timetable.gd`;
- `passenger_flow.gd`: counts, destinations, seeded RNG;
- `run_report.gd`.

Node `Service` under `TileWorld`, with signals `next_stop_changed(i)`, `stop_served(i, dev_s)`,
`stop_missed(i)`, `boarding(door, n)`, `alighting(door, n)` and `run_finished(report)`. The
bus side:
- script inputs `route.next_stop*` and `route.at_stop`;
- outputs `brake.hold` and `throttle.inhibit` (`src/script/`, sandbox tests);
- `Bus.door_portal()`;
- the HUD panel and the summary screen.

The autopilot in `route_drive_test.gd` learns to stop and open the doors at every demanded
stop (the CI end-to-end test).

**WP-S3, passenger visuals (game, independent apart from the S2 signal API, which it can
mock):**
- the asset pipeline: CC0 bodies + UAL clips → VAT bake in `tools/`, LFS, credits;
- `service/passenger_crowd.gd`: `show_waiting(stop, n)`, `board(door, n)`,
  `alight(door, n)`, interior slots;
- the reserved model nodes `Seat_<n>` and `Stand_<n>`, and `make_bus.py` emitting them.

**First, a measurement gate:** 60 animated instances at Linz Hbf (`spot_probe.sh`) must cost
≤ 1 ms GPU on Medium on the UHD 630. If they don't, the triangle count or the visible count
comes down.

## Risks

- GPU budget (VAT overdraw at crowded stops) → measurement gate first.
- OSM quality: missing `stop_position`, wrong side, no pairing → the maintainer checks line 38's
  12 stops; the catalogue already flags `stop_without_platform`.
- Streaming: the stop list comes from the catalogue variant and binds to tile stops on load.
- Multi-lane roads: lateral tolerance is measured from the route's lane offset — right only if
  the importer puts the route in the kerb lane at stops.
- Generated times may feel unfair → tune by driving line 38; Einfach does not score.
- Foot sliding / clipping at the door; licence check for every asset pack; MVO licence is not CC.

## Questions for the maintainer

1. **Default level and Bedarfshalt.** Should "Normal" be the default, with demand stops
   (Bedarfshalt) and the schedule scored?
   *Recommendation: yes. Einfach stops everywhere and doesn't score.*
2. **Phase-1 timetable.** Should the importer generate run times (from maxspeed, curves and
   dwell) into the catalogue, and should a variant without them run "ohne Fahrplan"?
   *Recommendation: yes. The alternative, the game's 5.5 m/s estimate, breaks ADR 0019.*
3. **GTFS.** Will you create an MVO account and accept the "Datenlizenz Mobilitätsverbünde
   Österreich" (CC BY-like, with extra use bans) for phase 2, with the token as an importer
   CI secret?
   *Recommendation: yes. It is the only Linz AG timetable source and allows
   redistribution.*
4. **Passenger look.** Somewhat realistic low-poly people (MakeHuman CC0 bodies + Quaternius
   CC0 clips, VAT), or a stylised look?
   *Recommendation: MakeHuman + Quaternius. It matches the realistic city, and the cost is
   the same.*
5. **Boarding in Linz.** Do Linz AG buses board at all doors, or at the front only (ticket
   check)?
   *Recommendation: make it a regional rule (`at.ooe.linz` style). Default "all doors, any
   door to alight" until you confirm.*
