extends WorldData
## A world data layer in memory for menu tests and screenshots (menu/world_data.gd). Set the
## tiles' statuses and sizes, then `WorldData.override = fake`. Downloads, removals, pins and
## cache clears are recorded and applied at once (a download makes the tile "current").
##
## Line availability follows ADR 0019 §2: local = every variant tile installed, downloadable =
## every tile installed or in the index for this game, else unavailable.

## Catalogue fixture: a subset of the real Austrian catalogue (Linz lines).
static func catalogue_dir() -> String:
	return ProjectSettings.globalize_path("res://").path_join("../tests/fixtures/catalogue").simplify_path()


var st := {"source": "https://cdn.omniabus.org/", "dev": false, "generation": 7, "generated": "2026-12-07T03:12:00Z",
	"last_sync": 1796700000, "online": true, "error": "", "has_data": true, "syncing": false,
	"update_game": false}
var statuses := {}  # Vector2i -> status string
var sizes := {}  # Vector2i -> bytes (default DEFAULT_SIZE)
var cc := {}  # Vector2i -> Array (default ["AT"])
var pins := {}  # line id -> Array of tiles
var overview := {}  # "z/x/y" -> Image
var overview_present := false
var reachable := {"ok": true, "ms": 42, "error": ""}
var usage := {"tiles": 412 * 1024 * 1024, "pending": 3 * 1024 * 1024, "index": 46 * 1024,
	"catalogue": 1400 * 1024, "overview": 0}
var catalogue_path := catalogue_dir()
## Recorded calls.
var downloads: Array = []
var removed: Array = []
var cleared: Array = []  # keep_pins of each clear_cache call
var syncs := 0
var applied: Array = []  # settings handed over by apply_settings

const DEFAULT_SIZE := 3 * 1024 * 1024
const INSTALLED := ["current", "outdated", "pending", "retired"]


## Puts every tile of `tiles` into the index with `status` (keeps existing ones unless `force`).
func add_tiles(tiles: Array, status := "missing", force := false) -> void:
	for t: Vector2i in tiles:
		if force or not statuses.has(t):
			statuses[t] = status


func apply_settings(settings: Dictionary) -> void:
	applied.append({"world_cache_gb": settings.world_cache_gb, "world_countries": settings.world_countries.duplicate()})


func state() -> Dictionary:
	return st.duplicate()


func sync() -> void:
	syncs += 1
	if st.online:
		synced.emit.call_deferred()
	else:
		failed.emit.call_deferred(str(st.error))


func check_reachable() -> Dictionary:
	await (Engine.get_main_loop() as SceneTree).process_frame
	return reachable.duplicate()


func disk_usage() -> Dictionary:
	return usage.duplicate()


func pinned_bytes() -> int:
	var seen := {}
	var total := 0
	for tiles: Array in pins.values():
		for t: Vector2i in tiles:
			if not seen.has(t) and tile_status(t) in INSTALLED:
				seen[t] = true
				total += sizes.get(t, DEFAULT_SIZE)
	return total


func clear_cache(keep_pins: bool) -> void:
	cleared.append(keep_pins)
	var keep := {}
	if keep_pins:
		for tiles: Array in pins.values():
			for t in tiles:
				keep[t] = true
	else:
		pins.clear()
	for t: Vector2i in statuses.keys():
		if statuses[t] in INSTALLED and not keep.has(t):
			statuses[t] = "missing" if statuses[t] != "retired" else "unavailable"
	usage.tiles = 0
	usage.pending = 0


func tile_status(id: Vector2i) -> String:
	return statuses.get(id, "unavailable")


func tile_info(id: Vector2i) -> Dictionary:
	var s := tile_status(id)
	var pinned := pins.values().any(func(tiles: Array) -> bool: return tiles.has(id))
	return {"status": s, "size": sizes.get(id, DEFAULT_SIZE) if s != "unavailable" else 0,
		"cc": cc.get(id, ["AT"]) if s != "unavailable" else [], "v": 3 if s != "unavailable" else 0,
		"installed_v": (2 if s == "outdated" else 3) if s in INSTALLED else 0, "pinned": pinned}


func tiles_in(rect: Rect2i) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	for t: Vector2i in statuses:
		if rect.has_point(t) and statuses[t] != "unavailable":
			out.append(t)
	return out


func countries() -> PackedStringArray:
	var seen := {}
	for t: Vector2i in statuses:
		for c in cc.get(t, ["AT"]):
			seen[c] = true
	var out := PackedStringArray(seen.keys())
	out.sort()
	return out


func country_extent(code: String) -> Rect2i:
	var r := Rect2i()
	for t: Vector2i in statuses:
		if code in cc.get(t, ["AT"]) and statuses[t] != "unavailable":
			r = Rect2i(t, Vector2i.ONE) if r.size == Vector2i.ZERO else r.expand(t).expand(t + Vector2i.ONE)
	return r


func overview_image(z: int, x: int, y: int) -> Image:
	return overview.get("%d/%d/%d" % [z, x, y])


func has_overview() -> bool:
	return overview_present


func download(ids: Array, priority := PRIORITY_NOW) -> void:
	downloads.append({"ids": ids.duplicate(), "priority": priority})
	for t: Vector2i in ids:
		if tile_status(t) in ["missing", "outdated"]:
			statuses[t] = "current"
			tile_ready.emit(t)
	downloads_idle.emit()


func remove(ids: Array) -> void:
	removed.append(ids.duplicate())
	var pinned := {}
	for tiles: Array in pins.values():
		for t in tiles:
			pinned[t] = true
	for t: Vector2i in ids:
		if tile_status(t) in INSTALLED and not pinned.has(t):
			statuses[t] = "missing" if statuses[t] != "retired" else "unavailable"


func is_pinned(line_id: String) -> bool:
	return pins.has(line_id)


func pin_line(line_id: String, tiles: Array) -> void:
	pins[line_id] = tiles.duplicate()
	download(tiles, PRIORITY_BACKGROUND)


func unpin_line(line_id: String) -> void:
	pins.erase(line_id)


func variant_status(variant: Dictionary) -> Dictionary:
	var missing: Array = []
	var total := 0
	var local := 0
	var downloadable := true
	for t in LineCatalogue.tiles_of(variant):
		var s := tile_status(t)
		var size: int = sizes.get(t, DEFAULT_SIZE)
		if s in INSTALLED:
			if s != "retired":
				total += size
			if s in ["current", "pending"]:
				local += size
		else:
			missing.append(t)
			if s == "missing":
				total += size
			else:
				downloadable = false
	var state := LOCAL if missing.is_empty() else (DOWNLOADABLE if downloadable else UNAVAILABLE)
	if variant.tiles.is_empty():
		state = UNAVAILABLE  # no tiles known: nothing to load
	return {"state": state, "missing": missing, "bytes_total": total, "bytes_local": local}


func catalogue_source() -> CatalogueSource:
	return CatalogueSource.Local.new(catalogue_path) if not catalogue_path.is_empty() else null
