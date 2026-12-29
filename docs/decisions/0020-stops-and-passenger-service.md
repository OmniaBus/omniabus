# ADR 0020: Stops and passenger service (phase 1: serve one line)

- **Status:** Accepted (2026-12-29, by the maintainer, with the decisions at the end)
- **Date:** 2026-12-29 (proposed and accepted)
- **Amends:** ADR 0002 until phase 3 — the phase-1 passenger simulation is GDScript, not C++
  (§2).
- **Builds on:** 0013 (bus packages, Lua API 0), 0014 (placed
  objects: `bus_stop.pole`, `bus_stop.shelter`), 0017 §1 (line catalogue), 0019 (the game
  decides nothing about the world; per-tile routes and stops, §4.8; start at a variant's
  first stop).

## Context

Players pick a line + direction and start at the first stop; nothing happens after that.
Existing pieces: tile `stops {osm_id, name, position, role: stop|platform}` (fmt 0.9) put in
variant order by `WorldRegion.stitch_variant` (no side, no stop/platform pairing, no route
distance); objects `bus_stop.pole[.linz_ag]` + `bus_stop.shelter`; three Lua-driven doors
(`door.<n>`, `door_position()`), kneeling ≤ 5 km/h, the `passenger.stop_request` event (only
the bus-linz-ag package lights HALT + chime on it; the bundled default bus handles only the B
key), `set_destination`, parking brake — no holding brake, no door
interlock; a HUD without stop/schedule info; `drive_progress.gd` (stop "reached" within 30 m).
No timetable/passenger/GTFS code; speed limits reach the game only as signs. Budget: UHD 630
class, Medium ≈ 22 ms GPU, governor steps down above 20 ms → passengers ≤ ~1 ms GPU.

## Decision

### 1. Phase 1 = "Linienfahrt": line 38 from the first to the last stop

**Stops are keyed by the catalogue variant's stop index** (the full list, also for stops in
tiles not loaded yet); each binds to its tile stop entry when the tile loads. Two distances, two
owners: the catalogue's `stop_m`/`run_s` (§3) drive the schedule and whole-line progress; the
**stop zone** is the tile `stop` entry (OSM `stop_position`; the platform if there is none)
projected onto the stitched route, monotonically in stop order — a local measurement on loaded
geometry, not a world decision. Waiting area and door side come per (relation, stop) from the
tile route (WP-S1); without them: the linked pole if it stands on the right of the travel
direction, else 3 m to the right of the stop point (right-hand traffic).

**Served** = standstill (|v| < 0.3 m/s) **and** front-door centre −8…+3 m from the stop point
along the route (Einfach −15…+6 m), widened to 3 m (Einfach 6 m) around the stop pole where it
stands up to 25 m from the stop point (amended 2026-12-29: on line 38 most poles stand 7–16 m
before the OSM stop point, and the pole is what the driver sees; the waiting area and the HUD
distance use the pole too) **and** ≤ 1.2 m from the lane centre **and** ≥ 1 door on the
platform side opened — if the bus has no door on that side (e.g. a `left` stop with a
right-door bus), any open door counts and the case is logged as a data issue. What is
**missed** and what it costs depends on the level (§4): Einfach and Normal demand a stop only with
a request or waiting people (Bedarfshalt; −10 per missed demanded stop, Einfach does not score);
Realistisch counts a missed demanded stop double.

**Start:** a line start places the bus so that its **front door** stands at the projected first
stop point (interpolated on the route, door `z` from the package) instead of today's bus origin at
the nearest route vertex (`StoreStart.pose_at_stop`, which leaves the door ~5 m past the point);
if the route has no geometry behind the first stop, the bus starts with its rear at the route
start and the first stop's zone is widened to cover it. The first stop is served like any other.
Amended 2026-12-29 (line 33 starts in a turning loop, the door stood 1.4 m beside the lane and nobody
got in; 8 of 151 starts in Linz): in a bend the bus is turned so that the **door** stands in the lane,
and wherever the game puts the bus belongs to the first stop's zone. The HUD shows that stop, its
departure and the door key until the doors open. Driving off without opening them is no missed stop
(no message, no points): the people stay behind and the summary says "nicht bedient".

**Holding:** a door interlock ("Türbremse") holds the bus and cuts throttle while any door is
not fully closed. `bus.gd` (which owns the door positions) passes a hold flag to `BusVehicle`,
for every package, with no new package key or Lua output in phase 1 (older games reject unknown `vehicle.toml` keys;
an opt-out key for vintage buses can come later with a `game_version` requirement). If the door
script fails (the sandbox disables it and its outputs freeze), the game closes the doors itself,
releases the hold and shows a HUD notice — the bus is never held for good. For the same reason 10 s
of steady full throttle override the hold, with a driver notice, until all doors are closed: a
working script may simply never close them (added 2026-12-29).

**Door request from the game** (Einfach auto doors, autopilot): new events `service.doors_open`
(on standstill inside the stop zone) and `service.doors_close` (after `exchange_done(i)` and not
before the scheduled departure; without `run_s` right after the exchange; also at the first stop),
sent to the package scripts. The
default package and bus-linz-ag (new release) handle them; a package without a handler ignores
them, and Einfach then shows the door key as a hint.

**Boarding/alighting** only through open (`door_position` ≥ 0.9) platform-side doors, ~1.5 s per
passenger and door; kneeling −10 %. **Boarding doors are a regional rule** (decision 5), kept
with the regional styles (`region_keys` of the tile, most specific first; built into the game
like `object_styles.gd` until the `world` repo exists): `at.ooe.linz` = **all doors** for boarding
and alighting; the builtin default is also all doors. A region with front-door boarding gets a
ticket check there on Realistisch (2.5 s per passenger at that door) — not Linz.

**Stop request from inside:** if someone on board alights at the next stop,
`passenger.stop_request` fires at a random moment 5–40 s after departure, but no later than when
the remaining distance is braking distance at 1.0 m/s² + 3 s reaction + 20 m (line 38 stops are
~400 m apart, ~30 s at 50 km/h); if even that is impossible it fires at departure. The default
package gets a handler (HALT lamp + chime). Waiting people make a stop demanded without an
event — you have to look.

**Announcement:** HUD panel "Nächste Haltestelle: <name>" + scheduled time + deviation; new script
inputs `route.next_stop`, `route.next_stop_index`, `route.at_stop` for interior displays. Chime
only; voice in phase 2.

**Schedule:** scheduled departure per stop (§3), deviation of the actual departure, "on time"
−0:30…+3:00; early is worse than late (passengers miss the bus).

**End of run:** the run finishes after `exchange_done` at the last stop (everyone has alighted;
the last stop's scheduled time is compared with its arrival = the moment it is served, there is
no departure), when the bus passes the last stop zone without serving it (last stop
missed), or "incomplete" when the player leaves via the pause menu. Then a summary screen (menu
framework): per stop
arrival/departure/deviation, served/missed, boarded/alighted; totals: passengers, comfort events,
doors opened outside a stop zone, score. First formula (WP-S2 tunes it): 100 − 2 per minute late
beyond the band − 4 per minute early − 10 per missed demanded stop (×2 Realistisch) − 5 per door opened outside a zone −
1 per comfort event (|a_long| > 3.2 m/s² or |a_lat| > 2.0 m/s², Realistisch 2.0/1.6), floor 0
(tuned 2026-12-29, |a_long| was 1.5/1.2: the default bus peaks at 3.1 m/s² pulling away at full throttle, all a
key can do, and at 1.7 with 20 % brake, so every stop would have cost points).
`LineHistory.record_drive` keeps its rule; one line per run in `user://profile/runs.cfg`.

### 2. Passengers: look, movement, numbers

**Numbers:** waiting count per stop (stop weight × hour factor × an assumed headway of 10 min,
a gameplay constant until GTFS brings real headways),
destination per passenger (by downstream weights), bus load; RNG seeded by (variant, stop
osm_id, game date + hour) so replays match; equal weights if the variant has no `stop_weight`. ≤ ~100 people per bus = a few hundred integers →
**GDScript, no C++**. C++ (ADR 0002) when many buses/lines share a passenger network (phase 3).

**Visible:** only waiting people at stops within ~150 m, people boarding/alighting, and people
inside (interior range 0–40 m). Rendering = vertex animation textures (VAT) on
`MultiMeshInstance3D`: one draw call per body mesh and LOD, clip/phase/tint in `INSTANCE_CUSTOM`
(per-instance data as in Godot's "Animating thousands of fish" page, which animates procedurally,
not with VAT), 4–6 bodies of ~1.5k / 400 triangles, no
skeletons, no shadows (a blob per group). Baker: MIT `godot_vertex_animation_textures_plugin` or a
small own script in `tools/`.

**Assets, all CC0:**
- Clips from the **Quaternius Universal Animation Library** (CC0, free tier about 45 clips,
  humanoid rig; locomotion and sitting are listed — the exact free-tier clip list is to be
  checked; standing passengers fall back to idle). Retargeting to the body rig is part of WP-S3.
- Bodies: **MakeHuman** exports (CC0 from an official unmodified build; decision 4).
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

Run times depend on the world (speed limits, curves, junctions), so the importer computes them
— **in the line catalogue job** (`publish-catalogue`, weekly, which already computes `climb_m`
from OSM + DEM), **not in the tile build** (decision 2). The game only reads them. Timetables,
run times and stop weights never go into tiles; the tile build only carries stop geometry
(stop/platform/side per relation, WP-S1), which belongs to the road geometry (ADR 0019 §4.8).

**Phase 1.** Additive optional fields on each catalogue variant (format stays 0.1, like
`climb_m`):
- `stop_m: [int]`: distance along the route per stop;
- `run_s: [int]`: scheduled cumulative departure offset per stop. The catalogue job computes it
  from OSM `maxspeed`, or from `AT:urban`-style defaults, capped at 50 km/h in town. It
  applies a curve limit of 1.6 m/s², a time per signalised junction and a dwell of 20 s.
- `stop_weight: [float]`: a demand weight per variant stop, for example from building floor
  area and POIs within 300 m (on the variant, so the shared stop table keeps its 4 columns).

The first departure is the game time at start, rounded up to the next full minute. If a
variant has no `run_s`, the run is "ohne Fahrplan": nothing is scored and no deviation is
shown. The game does not invent times.

**Later: GTFS** (phase 2, decision 3: only after the full licence text has been checked; the
account does not exist yet, and nothing in phase 1 depends on it). There is an open static GTFS for Linz AG Linien (and OÖVV and the other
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
entry, sha256 and immutable like the catalogue). Open point before phase 2: the licence of
that part — MVO times (MVO licence, use bans) and the OSM-id mapping (ODbL, share-alike) should
stay separate files so neither licence is forced on the other. The game never talks to MVO. The game
owns only the player's state: chosen trip, runs, score. **Not in tiles:** timetables change
on their own schedule, and tiles must not be rebuilt for them.

### 4. Realism levels

Setting `service_realism`: **Einfach / Normal / Realistisch**, plus single toggles where
they make sense.

| Rule | Einfach | Normal (default) | Realistisch |
|---|---|---|---|
| Doors | opened/closed by the game on standstill in the zone (§1 door request) | key (O/P) | key |
| Stop tolerance | −15…+6 m | −8…+3 m | −8…+3 m, kneeling expected |
| Doors outside a zone | allowed | counted | counted ×2 |
| Bedarfshalt | demand only, missing one is not scored | demand only, −10 per missed | demand only, −20 per missed |
| Schedule | shown, not scored | scored | scored, early departure penalised ×2 |
| Boarding speed | ×2 | ×1 | ×1, ticket check at the front door where the region boards at the front only (not Linz) |
| Comfort score | off | on | on, stricter |

### 5. Later phases

- **2:** GTFS times (§3), tickets and fares following the regional boarding rule (front-door
  selling/checking only in front-boarding regions; in all-door regions such as Linz, tickets are
  not tied to the front door — e.g. validation and spot checks), voice
  announcements, passenger mood (comfort, crowding, delay feeds complaints and score),
  line 33.
- **3:** duties and blocks (Umläufe, several trips, layover and turning at the terminus,
  depot), AI buses on other lines, a C++ passenger network shared between lines.
- **4:** disruptions (diversions, events with crowds, breakdowns), a dispatch centre,
  statistics.

## Work packages for phase 1 (2–3 parallel sessions)

Interfaces (signal names, script inputs/events, `door_portal`, catalogue/tile fields) are fixed
in this ADR first, so the three packages only meet there.

**WP-S1, importer (repo `importer`, independent):**
- in the **line catalogue job** (`catalogue` code + `publish-catalogue.yml`, not the tile build):
  the catalogue scan learns way `maxspeed`/`highway` and `traffic_signals` nodes on route ways
  (today it keeps no way tags), then emits `stop_m` and `run_s`; `stop_weight` (needs
  buildings/POIs) comes later — the game uses equal weights until then;
- in the **tile build** (stop geometry only, no times): tile `routes` pieces gain optional `stops: [[stop key, platform osm_id | 0, side]]`, per
  relation, because one stop node serves both directions (e.g. on line 38). `stop key` = the
  catalogue's key (stop position, else the platform — negative for ways — for platform-only
  stops); `side` = `"right"|"left"` of the travel direction, always given. The pairing is done
  **inside each relation** with the catalogue's own rule (`catalogue.py` `_stops`: adjacent
  members in either order, each consumed once, distance/name check), ideally the same function —
  not `furniture.py`'s per-node pairing (first relation wins); a name match within 40 m on the
  right of the travel direction only as a fallback after it;
- spec in `line-catalogue-v0.md` and `tile-v0.md` (additive keys, no format bump), golden
  fixture for line 38.

**WP-S2, game service logic + HUD + summary (GDScript, unit-tested):** first extends the Testland
catalogue fixture (`game/tests/unit/fixtures/catalogue_fixture.gd`) with the new fields; in
`game/service/`:
- `route_track.gd`: `route_m(pos)`, `stop_m[]` on the stitched route, and re-matching when
  `route_changed` fires;
- the line-start pose (front door at the first stop point) in `store_start.gd`;
- `stop_service.gd`: state per stop `ahead → approach → in_zone → served|missed`;
- `timetable.gd`;
- `passenger_flow.gd`: counts, destinations, seeded RNG;
- `boarding_rules.gd`: the regional boarding rule (`region_keys` → all doors / front only;
  `at.ooe.linz` and builtin = all doors; front-door ticket check only on Realistisch), unit-tested;
- `run_report.gd`.

Node `Service` under `TileWorld`, with signals `next_stop_changed(i)`, `waiting_changed(i, n)`,
`stop_served(i, dev_s)`, `stop_missed(i)`, `boarding(i, door, n, duration_s)`,
`alighting(i, door, n, duration_s)`, `exchange_done(i)` and `run_finished(report)`, plus
read-only `Service.waiting_area(i) -> {position, heading}`; the HUD panel and the summary screen. **S2 owns
all timing:** dwell = walk distance (waiting area → door portal) / 1.3 m/s + per-passenger door
time, so delay does not depend on the visuals; S3 only animates within that time and never
reports back. The autopilot in `route_drive_test.gd` learns to stop and send
`service.doors_open` / `service.doors_close` at every demanded stop; this end-to-end test lands after S3's first PR.

**WP-S3, bus side + passenger visuals (game + bus-linz-ag; mocks the S2 signals).** First PR =
the small bus-side part, so S2's end-to-end test can use it:
- door interlock in `BusVehicle`; script inputs `route.next_stop`, `route.next_stop_index`,
  `route.at_stop`; events `service.doors_open/close`; handlers in the default package
  (+ `passenger.stop_request` chime — `[[sounds]]` needs package format 0.2, the default package
  is 0.1, so it moves to 0.2) and a bus-linz-ag release; `bus-package-v0.md` updated;
  `core/package_check.gd` `GAME_EVENTS` gains `service.doors_open/close`;
- `Bus.door_portal(name) -> {outside, inside, open}`;
- the asset pipeline: CC0 bodies + UAL clips (retargeted) → VAT bake in `tools/`, LFS, credits;
- `service/passenger_crowd.gd` listens to `waiting_changed`, `boarding`, `alighting`,
  `exchange_done`; interior slots;
- the reserved model nodes `Seat_<n>` and `Stand_<n>`, and `make_bus.py` emitting them.

**First, a measurement gate:** a full bus (~100 inside) plus ~40 waiting at Linz Hbf
(`spot_probe.sh`) must cost ≤ 1 ms GPU on the UHD 630, measured on Low and Medium (the governor
leaves Medium for Low there). If they don't, the triangle count or the visible count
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

## Decisions of the maintainer (2026-12-29)

1. **Default level:** "Normal" is the default, with demand stops (Bedarfshalt) and the schedule
   scored; Einfach keeps demand stops but scores nothing. (As recommended.)
2. **Phase-1 run times:** yes, generated by the importer — by the job that builds the **line
   catalogue** (`publish-catalogue`, weekly), **not** by the tile build. A variant without
   `run_s` runs "ohne Fahrplan".
3. **GTFS via MVO:** yes, later (phase 2), and only after the full licence text has been checked.
   The account does not exist yet; nothing in phase 1 depends on it.
4. **Passenger look:** realistic, simple figures — MakeHuman CC0 bodies + Quaternius CC0 clips,
   VAT. (As recommended.)
5. **Boarding in Linz:** at **all doors**. Kept as a regional rule; `at.ooe.linz` = all doors.
   Front-door ticket checks (Realistisch, phase-2 fares) apply only in front-boarding regions.
