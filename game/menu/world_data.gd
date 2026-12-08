class_name WorldData
extends RefCounted
## The menus' only door to the world data layer (ADR 0019 §4.9: WorldSync, TileStore,
## TileDownloader, LineAvailability). Screens never call those modules themselves, so the data
## layer can change behind this one file, and tests hand the screens a fake
## (tests/framework/fake_world_data.gd) through `WorldData.override`.
##
## This base class is the "no data layer" case: nothing installed, nothing in an index, offline.
## `Live` forwards to the data layer once its autoload `WorldSync` exists. Tile ids are z14
## Web-Mercator Vector2i(x, y); statuses are the strings of STATUSES.

signal synced
signal failed(reason: String)
## A tile finished downloading (TileDownloader.tile_ready).
signal tile_ready(id: Vector2i)
## The downloader has nothing left to do.
signal downloads_idle
## New overview rasters arrived (a map redraws its background).
signal overview_updated
## The local data was (re)read without a sync (data layer start, source change): screens refresh
## what they show. Unlike `synced` it says nothing about reaching the CDN.
signal changed
## A sync started (the home banner switches to "werden heruntergeladen"); nothing changed yet.
signal sync_started

const ZOOM := 14
const STATUSES := ["current", "outdated", "pending", "missing", "too_new", "retired", "unavailable"]
## LineAvailability states.
const LOCAL := "local"
const DOWNLOADABLE := "downloadable"
const UNAVAILABLE := "unavailable"
## TileDownloader priorities used by the menus (lower = sooner).
const PRIORITY_NOW := 0
const PRIORITY_BACKGROUND := 10

## Tests and tools: the instance every screen gets from current() (null = the real one).
static var override: WorldData

static var _live: WorldData


## The instance the screens use: the override, else the data layer if it runs, else "no data".
static func current() -> WorldData:
	if override != null:
		return override
	if _live == null or not _live.valid():
		var ws := _world_sync()
		_live = Live.new(ws) if ws != null else WorldData.new()
	return _live


static func _world_sync() -> Object:
	var tree := Engine.get_main_loop() as SceneTree
	return tree.root.get_node_or_null("WorldSync") if tree != null else null


## False once the object this instance forwards to is gone (a new one is made then).
func valid() -> bool:
	return true


## {source (base URL), dev (a developer source, ADR 0019 §4.1), generation, generated, last_sync
## (unix s, 0 = never), online, error, has_data, syncing, update_game}. has_data = a head + index are on this computer
## and a sync succeeded in this run or a tile is installed (ADR 0019 §4.2, WorldSync.has_data); update_game = the head needs a newer game (min_game).
func state() -> Dictionary:
	return {"source": "", "dev": false, "generation": 0, "generated": "", "last_sync": 0, "online": false,
		"error": "Die Kartendaten-Verwaltung fehlt in diesem Build.", "has_data": false, "syncing": false,
		"update_game": false}


## Starts a background sync (ADR 0019 §4.2); `synced` or `failed` follows. Without a data
## layer nothing happens (the banner already says that the data is missing).
func sync() -> void:
	pass


## One head request: {ok, ms, error}.
func check_reachable() -> Dictionary:
	return {"ok": false, "ms": 0, "error": str(state().error)}


## Bytes on disk: {tiles, pending, index, catalogue, overview}.
func disk_usage() -> Dictionary:
	return {"tiles": 0, "pending": 0, "index": 0, "catalogue": 0, "overview": 0}


## Bytes of the tiles of offline lines (pins), to compare with the cache limit.
func pinned_bytes() -> int:
	return 0


## Deletes tiles, pending versions and partial downloads; with keep_pins those of offline lines stay.
func clear_cache(_keep_pins: bool) -> void:
	pass


## STATUSES entry of tile `id`.
func tile_status(_id: Vector2i) -> String:
	return "unavailable"


## {status, size (bytes of the index's current version, 0 if not in the index), cc: Array,
## v (index version, 0), installed_v (0 = not installed), pinned: bool}.
func tile_info(id: Vector2i) -> Dictionary:
	return {"status": tile_status(id), "size": 0, "cc": [], "v": 0, "installed_v": 0, "pinned": false}


## Tiles inside `rect` (z14, end exclusive) that are in the index or installed.
func tiles_in(_rect: Rect2i) -> Array[Vector2i]:
	return []


## Country codes of the index, sorted.
func countries() -> PackedStringArray:
	return PackedStringArray()


## z14 extent of the index tiles tagged `cc` (empty Rect2i if none).
func country_extent(_cc: String) -> Rect2i:
	return Rect2i()


## Overview raster (ADR 0019 §5.5) at z/x/y if it is on this computer, else null.
func overview_image(_z: int, _x: int, _y: int) -> Image:
	return null


## True if the head names an overview layer (else the map draws the country fallback).
func has_overview() -> bool:
	return false


## Starts downloading `ids` (missing or outdated tiles; others are skipped).
func download(_ids: Array, _priority := PRIORITY_NOW) -> void:
	pass


## Removes the installed `ids` (not the loaded scene set, not pinned tiles).
func remove(_ids: Array) -> void:
	pass


## {tiles, bytes, total_bytes} of the running downloads.
func download_progress() -> Dictionary:
	return {"tiles": 0, "bytes": 0, "total_bytes": 0}


func is_pinned(_line_id: String) -> bool:
	return false


## "Offline verfügbar machen": pins `tiles` for `line_id` and downloads them (ADR 0019 §4.7).
func pin_line(_line_id: String, _tiles: Array) -> void:
	pass


func unpin_line(_line_id: String) -> void:
	pass


## {state: LOCAL | DOWNLOADABLE | UNAVAILABLE, missing: Array, bytes_total, bytes_local} of a
## parsed catalogue variant (ADR 0019 §2).
func variant_status(variant: Dictionary) -> Dictionary:
	return {"state": UNAVAILABLE, "missing": LineCatalogue.tiles_of(variant), "bytes_total": 0, "bytes_local": 0}


## Where the line catalogue comes from (null = none yet: "Linien noch nicht verfügbar").
func catalogue_source() -> CatalogueSource:
	return null


## Hands the map data settings to the data layer: world_cache_gb (cache limit, 0 = unlimited)
## and world_countries (catalogue countries, [] = all). Called at the menu start and on every
## settings change.
func apply_settings(_settings: Dictionary) -> void:
	pass


## Bytes the tile cache may use (setting world_cache_gb; 0 = unlimited).
static func cache_limit_bytes(gb: float) -> int:
	return int(gb * 1024.0 * 1024.0 * 1024.0)


## German size text for the menus: "46 KB", "412 MB", "3,1 MB", "1,4 GB" (1024-based).
static func size_text(bytes: int) -> String:
	var units := ["B", "KB", "MB", "GB", "TB"]
	var v := float(bytes)
	var u := 0
	while v >= 1024.0 and u < units.size() - 1:
		v /= 1024.0
		u += 1
	var text := ("%d" % roundi(v)) if u == 0 or v >= 100.0 or is_equal_approx(v, roundf(v)) else ("%.1f" % v)
	return "%s %s" % [text.replace(".", ","), units[u]]


## The 3×3 tiles around `id`.
static func ring(id: Vector2i, radius := 1) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	for dy in range(-radius, radius + 1):
		for dx in range(-radius, radius + 1):
			out.append(id + Vector2i(dx, dy))
	return out


## "14/x/y" key of a tile id (index and start place form).
static func key(id: Vector2i) -> String:
	return "%d/%d/%d" % [ZOOM, id.x, id.y]


## Fractional z14 tile coordinates of a WGS84 point.
static func lonlat_to_tile(lon: float, lat: float) -> Vector2:
	var n := float(1 << ZOOM)
	var lat_r := deg_to_rad(clampf(lat, -85.05112878, 85.05112878))
	return Vector2((lon + 180.0) / 360.0 * n, (1.0 - log(tan(lat_r) + 1.0 / cos(lat_r)) / PI) / 2.0 * n)


## The data layer of ADR 0019 §4.9 through its autoload WorldSync (WP2 API as published in
## the cdn-client contract: tile ids are "14/x/y" strings, TileStore.Status is an enum).
## Looked up dynamically: the menus must load (and say "no data") in builds without it.
class Live extends WorldData:
	var ws: Object
	var _overview_known := false
	var _has_overview := false

	func _init(world_sync: Object) -> void:
		ws = world_sync
		ws.connect("synced", _on_synced)
		ws.connect("failed", _on_failed)
		if ws.has_signal("offline_warning"):  # local data, but the sync failed
			ws.connect("offline_warning", _on_offline)
		if ws.has_signal("local_loaded"):  # the local head and index are read (no sync happened)
			ws.connect("local_loaded", _on_local_loaded)
		if ws.has_signal("sync_started"):
			ws.connect("sync_started", sync_started.emit)
		if ws.has_signal("overview_updated"):
			ws.connect("overview_updated", _on_overview)
		var dl := _downloader()
		if dl != null:
			dl.connect("tile_ready", _on_tile_ready)
			dl.connect("idle", _on_idle)

	func valid() -> bool:
		return is_instance_valid(ws)

	func _on_synced() -> void:
		_overview_known = false
		synced.emit()

	func _on_overview() -> void:
		_overview_known = false
		overview_updated.emit()

	func _on_local_loaded() -> void:
		_overview_known = false
		changed.emit()

	func _on_failed(reason: String) -> void:
		failed.emit(reason)

	func _on_offline(_last_sync: int) -> void:
		failed.emit(str(ws.call("state").get("error", "")))

	func _on_tile_ready(id: String) -> void:
		tile_ready.emit(_vec(id))

	func _on_idle() -> void:
		downloads_idle.emit()

	func _store() -> Object:
		return ws.call("store")

	func _downloader() -> Object:
		return ws.call("downloader")

	func _index() -> Object:
		return ws.call("index")

	static func _vec(id: String) -> Vector2i:
		var parts := id.split("/")
		return Vector2i(int(parts[1]), int(parts[2])) if parts.size() == 3 else Vector2i(-1, -1)

	static func _ids(tiles: Array) -> Array:
		return tiles.map(func(t) -> String: return WorldData.key(t) if t is Vector2i else str(t))

	func state() -> Dictionary:
		var s: Dictionary = ws.call("state")
		var out := WorldData.new().state()
		out.error = str(s.get("error", ""))
		out.source = str(s.get("base_url", s.get("source", "")))
		out.dev = s.get("source", "cdn") == "dev"
		for k in ["generation", "generated", "last_sync", "online", "has_data", "syncing"]:
			if s.has(k):
				out[k] = s[k]
		out.update_game = s.get("min_game_blocked", false)
		return out

	func sync() -> void:
		var st: Dictionary = ws.call("state")
		if ws.has_method("maybe_resync") and int(st.get("last_sync", 0)) > 0:
			ws.call("maybe_resync")  # conditional GET only if the last check is old
		else:
			ws.call("sync")

	func check_reachable() -> Dictionary:
		return await ws.call("check_reachable")

	func apply_settings(settings: Dictionary) -> void:
		if ws.has_method("apply_settings"):  # the data layer takes the settings itself
			ws.call("apply_settings", settings)
			return
		var gb := float(settings.get("world_cache_gb", 5.0))
		var store := _store()
		if store != null and store.has_method("set_cap_gb"):  # WP2: <= 0 = unlimited
			store.call("set_cap_gb", gb)
		elif store != null and "cache_cap_bytes" in store:
			store.set("cache_cap_bytes", WorldData.cache_limit_bytes(gb) if gb > 0.0 else 1 << 62)  # unlimited

	func disk_usage() -> Dictionary:
		return ws.call("disk_usage")

	func pinned_bytes() -> int:
		var store := _store()
		if store != null and store.has_method("pinned_bytes"):
			return int(store.call("pinned_bytes"))
		var seen := {}
		var total := 0
		for line in store.call("pins"):
			for id in _pin_tiles(store.call("pins")[line]):
				if not seen.has(id):
					seen[id] = true
					total += int(store.call("bytes_of", id))
		return total

	static func _pin_tiles(pin: Variant) -> Array:
		return pin.get("tiles", []) if pin is Dictionary else (pin if pin is Array else [])

	func clear_cache(keep_pins: bool) -> void:
		ws.call("clear_cache", keep_pins)

	func tile_status(id: Vector2i) -> String:
		var store := _store()
		if store == null:
			return "unavailable"
		var st := int(store.call("status", WorldData.key(id)))
		return STATUSES[st] if st >= 0 and st < STATUSES.size() else "unavailable"

	func tile_info(id: Vector2i) -> Dictionary:
		var info := super.tile_info(id)
		var k := WorldData.key(id)
		var index := _index()
		if index != null and index.call("has", k):
			var e: Dictionary = index.call("entry", k)
			var size := 0
			for p: Dictionary in e.get("parts", {}).values():
				size += int(p.get("size", 0))
			info.size = size
			info.cc = e.get("cc", [])
			info.v = int(e.get("v", 0))
		var store := _store()
		if store != null:
			info.installed_v = maxi(0, int(store.call("installed_version", k)))
			info.pinned = store.call("is_pinned", k)
		return info

	func tiles_in(rect: Rect2i) -> Array[Vector2i]:
		var out: Array[Vector2i] = []
		var seen := {}
		var index := _index()
		if index != null:
			for id: String in index.call("ids_in", rect):
				seen[id] = true
				out.append(_vec(id))
		var store := _store()
		if store != null and store.has_method("installed_ids"):
			for id: String in store.call("installed_ids"):  # retired tiles are no longer in the index
				var v := _vec(id)
				if not seen.has(id) and rect.has_point(v):
					out.append(v)
		return out

	func countries() -> PackedStringArray:
		if ws.has_method("catalogue_countries"):
			return ws.call("catalogue_countries")
		return PackedStringArray()

	func country_extent(cc: String) -> Rect2i:
		var index := _index()
		var r := Rect2i()
		if index == null:
			return r
		for id: String in index.call("ids_in", Rect2i(0, 0, 1 << ZOOM, 1 << ZOOM), [cc]):
			var v := _vec(id)
			r = Rect2i(v, Vector2i.ONE) if r.size == Vector2i.ZERO else r.expand(v).expand(v + Vector2i.ONE)
		return r

	func overview_image(z: int, x: int, y: int) -> Image:
		return ws.call("overview_image", z, x, y) if ws.has_method("overview_image") else null

	## WorldSync.has_overview, cached until the next sync / local load / overview update (the map asks
	## every frame).
	func has_overview() -> bool:
		if not _overview_known:
			_overview_known = true
			_has_overview = ws.has_method("has_overview") and ws.call("has_overview")
		return _has_overview

	func download(ids: Array, priority := PRIORITY_NOW) -> void:
		# Menu priorities map onto the downloader's: now = PRIO_LOAD (0), background = PRIO_BACKGROUND (3).
		_downloader().call("want", _ids(ids), 0 if priority == PRIORITY_NOW else 3)

	func remove(ids: Array) -> void:
		var store := _store()
		if store.has_method("remove"):
			store.call("remove", _ids(ids))

	func download_progress() -> Dictionary:
		return _downloader().call("progress")

	func is_pinned(line_id: String) -> bool:
		return _store().call("pins").has(line_id)

	func pin_line(line_id: String, tiles: Array) -> void:
		var ids := _ids(tiles)
		_store().call("pin", line_id, ids)
		download(ids, PRIORITY_BACKGROUND)

	func unpin_line(line_id: String) -> void:
		_store().call("unpin", line_id)

	func variant_status(variant: Dictionary) -> Dictionary:
		var path := "res://catalogue/line_availability.gd"
		if not ResourceLoader.exists(path):
			return super.variant_status(variant)
		var r: Dictionary = load(path).call("variant_status", variant)
		var states := [LOCAL, DOWNLOADABLE, UNAVAILABLE]
		var st: Variant = r.get("state", 2)
		return {"state": states[int(st)] if typeof(st) == TYPE_INT else str(st).to_lower(),
			"missing": r.get("missing", []).map(func(id) -> Vector2i: return _vec(str(id))),
			"bytes_total": int(r.get("bytes_total", 0)), "bytes_local": int(r.get("bytes_local", 0)),
			"offline": r.get("offline", false)}

	func catalogue_source() -> CatalogueSource:
		return ws.call("catalogue")
