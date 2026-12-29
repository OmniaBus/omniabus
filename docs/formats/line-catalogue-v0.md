# Line catalogue, format 0.1

The worldwide list of bus lines the game's line browser shows (ADR 0017 §1). Written by the
importer (`omniabus-import catalogue`) from OSM `route=bus`/`trolleybus`/`tram` relations,
monthly with each recipe; read by `game/catalogue/line_catalogue.gd`. The game rejects a file
that breaks any rule below as a whole.

## Layout

A directory (locally) or the CDN prefix `catalogue/<major>/` (ADR 0017, ADR 0016):

| File | Content |
|---|---|
| `index.json` (CDN: `<sha256>.index.json`) | the country list, plain JSON |
| `<sha256>.<CC>.json.zst` | one country, zstd-compressed JSON; `sha256` of the compressed bytes |
| `<snapshot>/lines/<line id>.json` | per-line tile list for the build service (the game does not read it) |

JSON is UTF-8, keys sorted, compact. zstd: one frame **with the content size** in its header.

## Index

```json
{"format": "omniabus-line-catalogue-index", "format_version": "0.1",
 "snapshot": "20261201T205813Z",
 "countries": [{"cc": "AT", "name": "Österreich", "names": {"en": "Austria"}, "lines": 812,
                "file": "<sha256>.AT.json.zst", "sha256": "<64 hex>", "size": 412345, "raw_size": 2345678}]}
```

- `snapshot`: `[0-9A-Za-z._:-]+`, at most 64 characters (the importer writes the OSM replication
  time, e.g. `20261201T205813Z`); every country file repeats it.
- `cc`: ISO 3166-1 alpha-2 in upper case, `ZZ` = unknown; listed once.
- `file` must be exactly `<sha256>.<cc>.json.zst` (default if missing) — nothing else reaches the
  file source. `size` = compressed bytes (≤ 64 MiB), `raw_size` = decompressed bytes (≤ 256 MiB;
  0 or missing → taken from the zstd frame header).

## Country file

```json
{"format": "omniabus-line-catalogue", "format_version": "0.1", "cc": "AT", "snapshot": "…",
 "regions": [{"name": "Oberösterreich", "level": 4, "parent": -1, "osm": 102303},
             {"name": "Linz", "level": 6, "parent": 0, "osm": 86708}],
 "stops": [["Rudolfstraße", 48311642, 14283275, 889360480]],
 "lines": [{"id": "r32260", "mode": "bus", "ref": "38", "name": "Bus 38",
            "network": "…", "operator": "Linz Linien GmbH", "colour": "#DE7A36",
            "region": 1, "also_in": [], "countries": ["AT"], "bbox": [s, w, n, e],
            "length_m": 4469, "stop_count": 20,
            "variants": [{"relation": 32260, "name": "Bus 38: Rudolfstraße => Jäger im Tal",
                          "from": "Rudolfstraße", "to": "Jäger im Tal", "length_m": 4369,
                          "stops": [0, 1, 2], "tiles": [8842, 5674, 1, 0, -1, -1], "issues": [],
                          "stop_m": [0, 256, 488], "run_s": [0, 78, 135]}]}]}
```

- `regions`: flat; `parent` = index of an **earlier** region or `-1` (the country). `level` =
  OSM admin_level (state usually 4, municipality 6–8). The browser shows country → state →
  municipality and hides regions without lines.
- `stops`: shared table `[name, lat_e6, lon_e6, osm_id]`, coordinates as integer micro-degrees
  (WGS84), `osm_id` node id positive, platform way id negative, 0 unknown; `""` = unnamed.
- `lines`: `id` = route_master relation (`r<id>`; a lone route uses its own relation), the same
  in every country file it appears in. Strings are `""` when missing. `colour` = `#RRGGBB` or
  `""`. `region` = deepest region with most of the stops or `-1`; `also_in` = other
  municipalities. `length_m` / `stop_count` optional (game: longest variant / distinct stops).
- `variants` (at least one): `relation` > 0; `stops` index the stop table in route order;
  `tiles` = z14 Web-Mercator XYZ tiles of the route plus one ring, delta-coded
  (`x0, y0, dx1, dy1, …`); `issues`: `gap` (route incomplete — the browser warns and links
  `https://www.openstreetmap.org/relation/<relation>`), `missing_members`, `unordered`, `ptv1`,
  `stop_without_platform`, `unnamed_stop`, `no_stops`, `no_ways`; unknown issues are kept.
  Optional `climb_m` (ADR 0019 §2, additive in 0.1): metres climbed along the route (sum of the
  positive height differences, sampled every 100 m); a missing or malformed value means unknown
  (the line page shows "—").
  Optional per-stop arrays (ADR 0020 §3, additive in 0.1), each as long as `stops`: `stop_m` and
  `run_s`, whole numbers >= 0 that never decrease; `stop_weight` (relative demand, numbers from 0 to
  1e6). A missing or malformed array means unknown: without `run_s` the run has no timetable,
  without `stop_weight` all stops weigh the same.
  `stop_m[i]` = metres along the route (the variant's OSM ways chained in order) at stop i; the
  first stop need not be at 0 nor the last at `length_m`. `run_s[i]` = scheduled **departure** at
  stop i, in seconds after the departure at the first stop (`run_s[0]` = 0), dwell included; for the
  last stop it is the **arrival**. The importer generates `run_s` from speed limits, curves, traffic
  lights and a 20 s dwell (importer `docs/line-catalogue.md`). It writes `stop_m` and `run_s`
  together or not at all: not where the route has a gap, has fewer than two stops, or has a stop
  that is over 150 m away or out of order. Neighbouring values can be equal: a
  terminus listed twice at one place gives a last leg of 0 m and 0 s. The importer does not write
  `stop_weight` yet.
- Unknown keys are ignored (additions within 0.x need no version bump if old games may ignore
  them); a changed meaning bumps `format_version`.

## In the game

- Source: the CDN (`catalogue/0/…`, ADR 0019 §2) through the data layer (`WorldSync.catalogue()`,
  menus: `WorldData.catalogue_source()`), or a developer source (ADR 0019 §4.1). Nothing is
  bundled; tests use `tests/fixtures/catalogue/` (Linz lines cut from a real importer catalogue)
  and `game/tests/unit/fixtures/catalogue_fixture.gd`.
- Austria (~2500 lines, 10 MB JSON) takes ~1.5–3 s to check and index, including the search
  fields, ref order and region tree; it runs on a worker thread. A search over it takes 3–25 ms.
- Starting from a line (ADR 0019 §5.2): the drive starts at the first stop of the chosen direction;
  whether a direction can be driven comes from the data layer (`WorldData.variant_status`: its
  tiles installed, or in the tile index). There is no stop picker.
