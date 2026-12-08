extends Node
## WorldSync (autoload): keeps the local copy of the world CDN's head, tile index, catalogue,
## overview index and attribution current (ADR 0019 §4.2, §4.3) and owns the TileStore and the
## TileDownloader of the configured source (WorldSource: the CDN, or a developer source with its
## own cache root).
##
## sync() (the main menu starts it; it never blocks the menu):
##   1. conditional GET of latest/index-1.json (If-None-Match, 10 s); 304 → done;
##   2. 200 → check format/major, no rollback (a lower generation = stale edge cache = no change),
##      min_game (too old → update_required, local data stays); fetch the index (or the changed
##      shards), the catalogue country list and the files of the chosen countries, the overview
##      index and the attribution — each verified by size + sha256, written under its content
##      name, swapped in by rewriting head.json last, then the old files are deleted;
##   3. state.cfg gets the generation, ETag and time.
## Failures: with a local head, index and at least one installed tile → offline_warning(last_sync)
## (everything installed plays); without → failed(reason) (the menu shows the error screen).
## A good sync needs no installed tile: the head + index are the data (has_data()).

signal sync_started
signal synced
signal failed(reason: String)
signal offline_warning(last_sync: int)
signal update_required
signal overview_updated
signal local_loaded  ## the local head and index are read (index() is valid from here on)

const HEAD_PATH := "latest/index-%d.json" % WorldSource.MAJOR
const HEAD_FORMAT := "omniabus-world-head"
const MAX_HEAD := 64 * 1024
const MAX_INDEX := 64 * 1024 * 1024
const MAX_SMALL := 4 * 1024 * 1024  # catalogue index, overview index, attribution
const MAX_COUNTRY := CatalogueSource.MAX_FILE_SIZE
const HEAD_TIMEOUT := 10.0
const RESYNC_AFTER := 15 * 60  # s: returning to the menu checks the head again after this
const _SHA_RE := "^[0-9a-f]{64}$"
const UPDATE := "update"
const UPDATE_TEXT := "Bitte das Spiel aktualisieren, um neue Kartendaten zu bekommen."

var source := {}  # WorldSource.configured()
var _store: TileStore
var _downloader: TileDownloader
var _fetch: CdnFetch
var _head := {}
var _index: TileIndex
var _generation := 0  # highest generation seen
var _etag := ""
var _last_sync := 0  # unix s of the last successful sync
var _last_check := 0  # unix s of the last sync attempt
var _online := false
var _offline := false
var _error := ""
var _min_game_blocked := false
var _syncing := false
var _sync_ok := false  # the last sync of this run succeeded (has_data without tiles)
var _tasks: Array[int] = []
var _overview_fetch: CdnFetch
var _overview := {}
var _overview_sha := ""
var _overview_running := false
var _overview_again := false
var _local_ready := false  # the local head and index are read (on a worker thread)
var _config_gen := 0  # bumped by configure(): a local load of an older configuration is dropped


func _ready() -> void:
	configure(WorldSource.configured())


## (Re)initialises for `src` (WorldSource.configured(); tests pass their own). Loads the local
## head and index; no network.
func configure(src: Dictionary) -> void:
	if _fetch != null:
		_fetch.queue_free()
	if _downloader != null:
		_downloader.cancel_all()
		_downloader.queue_free()
	source = src
	if not str(src.get("note", "")).is_empty():
		print("WorldSync: " + src.note)
	ModHttp.allow_dev_urls = src.get("dev", false) and not OS.is_debug_build()
	DirAccess.make_dir_recursive_absolute(_abs(""))
	_store = TileStore.open(src.root)
	_apply_cap()
	_fetch = CdnFetch.new()
	_fetch.base_url = src.url
	_fetch.http.stall_timeout = HEAD_TIMEOUT
	add_child(_fetch)
	if _overview_fetch != null:
		_overview_fetch.queue_free()
	_overview_fetch = CdnFetch.new()
	_overview_fetch.base_url = src.url
	add_child(_overview_fetch)
	_overview = {}
	_overview_sha = ""
	_overview_running = false
	_downloader = TileDownloader.new()
	_downloader.store = _store
	_downloader.base_url = src.url
	add_child(_downloader)
	_head = {}
	_index = null
	_online = false
	_error = ""
	_min_game_blocked = false
	_offline = false
	_sync_ok = false
	_syncing = false
	var cfg := ConfigFile.new()
	cfg.load(_path("state.cfg"))
	_generation = int(cfg.get_value("sync", "generation", 0))
	_etag = str(cfg.get_value("sync", "etag", ""))
	_last_sync = int(cfg.get_value("sync", "last_sync", 0))
	_last_check = 0
	_local_ready = false
	_load_local()


## Shortens retry waits (tests).
func set_backoff(seconds: float) -> void:
	_fetch.backoff = seconds
	_overview_fetch.backoff = seconds
	_downloader.backoff = seconds


# --- API (ADR 0019 §4.9) ----------------------------------------------------------------------

## {source: "cdn" | "dev", base_url, generation, generated, last_sync (unix s, 0 = never), online,
## error, min_game_blocked, has_data, syncing}.
func state() -> Dictionary:
	return {"source": "dev" if source.get("dev", false) else "cdn", "base_url": source.get("url", ""),
		"generation": int(_head.get("generation", 0)), "generated": str(_head.get("generated", "")),
		"last_sync": _last_sync, "online": _online, "error": _error, "min_game_blocked": _min_game_blocked,
		"has_data": has_data(), "syncing": _syncing}


## The tile store of the configured source.
func store() -> TileStore:
	return _store


## The tile downloader (4 parallel requests in a session, 2 in the menu: set `parallel`).
func downloader() -> TileDownloader:
	return _downloader


## The current tile index, null before the first good sync.
func index() -> TileIndex:
	return _index


## The cached catalogue as a CatalogueSource for LineCatalogue, null if the head names none.
func catalogue() -> CatalogueSource:
	var ref: Variant = _head.get("catalogue")
	if not ref is Dictionary:
		return null
	return StoreCatalogue.new(_path("catalogue"), "%s.index.json" % ref.sha256)


## True after a sync attempt failed to reach the source (cleared by the next good one).
func is_offline() -> bool:
	return _offline or _downloader.offline


## Whether there is map data (ADR 0019 §4.2): a local head and index, plus either a sync that
## succeeded in this run (tiles download on demand) or at least one installed tile. Before the
## first sync of a run, after a failed one or when the head needs a newer game nothing may be
## downloadable, so installed tiles are needed then (and main_menu.check_data() syncs because of
## it). Failing tile downloads (TileDownloader.offline) do not change it: the start reports them.
func has_data() -> bool:
	if _head.is_empty() or _index == null:
		return false
	return _sync_ok or not _store.installed_ids().is_empty()


## The countries whose catalogue files are kept: the setting world_countries (Array of codes) if
## not empty, else every country code in the index.
func catalogue_countries() -> PackedStringArray:
	var all := _index.countries() if _index != null else PackedStringArray()
	var game := get_node_or_null("/root/Game")
	var chosen: Variant = game.settings.get("world_countries", []) if game != null else []
	if not chosen is Array or chosen.is_empty():
		return all
	var out := PackedStringArray()
	for cc: Variant in chosen:
		if str(cc).to_upper() in all:
			out.append(str(cc).to_upper())
	return out


## The data attribution texts the head names (ODbL / CC BY; shown in the world), [] without one.
func attribution_texts() -> PackedStringArray:
	var ref: Variant = _head.get("attribution")
	if not ref is Dictionary:
		return PackedStringArray()
	var parsed: Variant = TileStore._read_json(_path("attribution/%s.json" % ref.sha256))
	var out := PackedStringArray()
	if parsed is Dictionary and parsed.get("texts") is Array:
		for t: Variant in parsed.texts:
			if t is String:
				out.append(t)
	return out


## The overview raster z/x/y (ADR 0019 §5.5) from the local cache, null if the head names none or
## it is not downloaded yet (the sync fetches them in the background; overview_updated fires).
func overview_image(z: int, x: int, y: int) -> Image:
	var ref: Variant = _overview_levels().get(str(z), {}).get("%d/%d/%d" % [z, x, y])
	if not ref is Dictionary:
		return null
	var path := _path("overview/%d/%d/%d/%s.webp" % [z, x, y, ref.sha256])
	if not FileAccess.file_exists(path):
		return null
	var img := Image.new()
	return img if img.load_webp_from_buffer(FileAccess.get_file_as_bytes(path)) == OK else null


## Whether the head names an overview layer whose index is cached (ADR 0019 §5.5; without one the
## map draws the country fallback). Rasters may still be downloading (overview_updated).
func has_overview() -> bool:
	return not _overview_levels().is_empty()


## {level: {"z/x/y": {sha256, size}}} of the cached overview index ({} without one).
func _overview_levels() -> Dictionary:
	var ref: Variant = _head.get("overview")
	if not ref is Dictionary:
		return {}
	if _overview_sha != ref.sha256:
		_overview_sha = ref.sha256
		_overview = {}
		var file := _path("overview/%s.index.json" % ref.sha256)
		var parsed: Variant = TileStore._read_json(file)
		if parsed is Dictionary and parsed.get("format") == "omniabus-overview-index" and parsed.get("levels") is Dictionary:
			for level: Variant in parsed.levels:
				var tiles: Variant = parsed.levels[level]
				if not tiles is Dictionary:
					continue
				var ok := {}
				for key: Variant in tiles:
					var t := WorldRegion.parse_tile_id(str(key))
					if not t.is_empty() and str(t[0]) == str(level) and _ref_ok(tiles[key]):
						ok[str(key)] = tiles[key]
				_overview[str(level)] = ok
	return _overview


## Downloads the overview rasters the cache lacks, one at a time (lowest priority).
func _fetch_overview() -> void:
	if _overview_running:
		_overview_again = true  # a newer head may name other rasters: run again afterwards
		return
	_overview_running = true
	_overview_again = false
	var got := 0
	var levels := _overview_levels()
	for level: String in levels:
		for key: String in levels[level]:
			var ref: Dictionary = levels[level][key]
			var rel := "overview/%s/%s.webp" % [key, ref.sha256]
			if FileAccess.file_exists(_path(rel)):
				continue
			if not (await _ensure_with(_overview_fetch, "overview/1/%s/%s.webp" % [key, ref.sha256], rel, ref, MAX_SMALL)).is_empty():
				_overview_running = false
				return  # offline or broken: next sync tries again
			got += 1
	_overview_running = false
	if got > 0:
		overview_updated.emit()
	if _overview_again:
		_fetch_overview()


## One head request: {ok, ms, error}.
func check_reachable() -> Dictionary:
	var t0 := Time.get_ticks_msec()
	var r: Dictionary = await _fetch.fetch(HEAD_PATH, MAX_HEAD, "", PackedStringArray(), 1)
	var ms := Time.get_ticks_msec() - t0
	if r.has("error"):
		return {"ok": false, "ms": ms, "error": r.error}
	if r.code != 200:
		return {"ok": false, "ms": ms, "error": "HTTP %d" % r.code}
	return {"ok": true, "ms": ms, "error": ""}


## Bytes on disk: {tiles, pending, index, catalogue, overview}.
func disk_usage() -> Dictionary:
	var u := _store.usage()
	return {"tiles": u.tiles, "pending": u.pending, "index": _dir_bytes(_path("index")),
		"catalogue": _dir_bytes(_path("catalogue")), "overview": _dir_bytes(_path("overview"))}


## Deletes all tiles, pending versions and partial downloads (with `keep_pins` not those of offline
## lines; without, the pins go too). Head, index and catalogue stay. Menu only.
func clear_cache(keep_pins: bool) -> void:
	_downloader.cancel_all()
	_store.clear(keep_pins)


## Checks the head again if the last check is older than 15 min (returning to the main menu), and
## always while there is no usable data (has_data(): e.g. "Erneut versuchen" on the error screen).
func maybe_resync() -> void:
	if not _syncing and (not has_data() or int(Time.get_unix_time_from_system()) - _last_check > RESYNC_AFTER):
		sync()


## Waits until the local head and index (decoded on a worker thread at configure()) are read.
func wait_local() -> void:
	while not _local_ready:
		await get_tree().process_frame


## Runs a sync (see the class comment) and returns state(). A second call while one runs waits for
## the running one.
func sync() -> Dictionary:
	await wait_local()
	if _syncing:
		while _syncing:
			await get_tree().process_frame
		return state()
	_syncing = true
	_last_check = int(Time.get_unix_time_from_system())
	sync_started.emit()
	var problem: String = await _sync()
	_syncing = false
	# Any failure but "update the game" counts as offline (a hash mismatch too, ADR 0019 §4.2).
	_offline = not problem.is_empty() and problem != UPDATE
	_sync_ok = problem.is_empty()
	if problem.is_empty():
		_error = ""
		_online = true
		_last_sync = int(Time.get_unix_time_from_system())
		_save_state()
		_after_sync()
		synced.emit()
	elif problem == UPDATE:
		# The head needs a newer game: installed data plays (update_required already fired).
		_error = UPDATE_TEXT
		_online = true
		if has_data():
			synced.emit()
		else:
			failed.emit(UPDATE_TEXT)
	else:
		_error = problem
		push_warning("WorldSync: " + problem)
		if has_data():
			offline_warning.emit(_last_sync)
		else:
			failed.emit(problem)
	return state()


# --- Sync -------------------------------------------------------------------------------------

## "" on success (also "no change"), UPDATE when the head needs a newer game, else the problem.
func _sync() -> String:
	var headers := PackedStringArray()
	if not _etag.is_empty() and not _head.is_empty() and _index != null:
		headers.append("If-None-Match: " + _etag)
	var r: Dictionary = await _fetch.fetch(HEAD_PATH, MAX_HEAD, "", headers)
	if r.has("error"):
		_online = not r.get("transport", false)
		return "Keine Verbindung zu den Kartendaten (%s)" % r.error
	if r.code == 304:
		return await _complete(_head, true)  # unchanged head: only fill gaps (countries chosen since)
	if r.code != 200:
		return "Kartendaten nicht verfügbar: %s%s (HTTP %d)" % [source.url, HEAD_PATH, r.code]
	var head := parse_head(r.body)
	if head.has("error"):
		return "Kartendaten-Kennung ungültig: " + str(head.error)
	if int(head.generation) < _generation:
		return ""  # a stale edge cache may serve the previous head for a while: no change
	if not BusPackage.version_matches(">=" + str(head.min_game), BusPackage.get_game_version()):
		_min_game_blocked = true
		update_required.emit()
		return UPDATE
	_min_game_blocked = false
	var problem: String = await _complete(head)
	if not problem.is_empty():
		return problem
	_etag = str(r.headers.get("etag", ""))
	var f := FileAccess.open(_path("head.json.tmp"), FileAccess.WRITE)
	if f == null:
		return "Kann %s nicht schreiben" % _path("head.json")
	f.store_buffer(r.body)
	f.close()
	var err := DirAccess.rename_absolute(_abs("head.json.tmp"), _abs("head.json"))
	if err != OK:
		return "Kann %s nicht schreiben (%s)" % [_path("head.json"), error_string(err)]
	_head = head
	_generation = maxi(_generation, int(head.generation))
	_prune()
	return ""


## Fetches what `head` names and the local copy lacks, then makes it current. "" or the problem.
## `same_head`: the head is the one already in use (304), so its loaded index is kept as is.
func _complete(head: Dictionary, same_head := false) -> String:
	if head.is_empty():
		return "keine Kartendaten-Kennung"
	var idx: TileIndex
	if same_head and _index != null:
		idx = _index
	elif head.has("shards"):
		var shards: Array = []
		for key: String in head.shards:
			var ref: Dictionary = head.shards[key]
			var cell := TileIndex.shard_cell(key)
			var rel := "index/shards/%s/%s.json.zst" % [key, ref.sha256]
			var problem: String = await _ensure("index/1/shards/%s/%s.json.zst" % [key, ref.sha256], rel, ref, MAX_INDEX)
			if not problem.is_empty():
				return problem
			var d := await _decode_index(_path(rel), ref, cell)
			if d.index == null:
				return "Kachelindex-Teil %s ungültig: %s" % [key, d.error]
			shards.append(d.index)
		idx = TileIndex.from_shards(shards, int(head.generation))
	else:
		var ref: Dictionary = head.tiles
		var rel := "index/%s.tiles.json.zst" % ref.sha256
		var problem: String = await _ensure("index/1/%s.tiles.json.zst" % ref.sha256, rel, ref, MAX_INDEX)
		if not problem.is_empty():
			return problem
		var d := await _decode_index(_path(rel), ref)
		if d.index == null:
			return "Kachelindex ungültig: " + d.error
		idx = d.index
	for kind: String in ["attribution", "overview"]:
		var ref: Variant = head.get(kind)
		if ref is Dictionary:
			var name := "%s.json" % ref.sha256 if kind == "attribution" else "%s.index.json" % ref.sha256
			var remote := "attribution/%s" % name if kind == "attribution" else "overview/1/%s" % name
			var problem: String = await _ensure(remote, "%s/%s" % [kind, name], ref, MAX_SMALL)
			if not problem.is_empty():
				return problem
	var cat: Variant = head.get("catalogue")
	if cat is Dictionary:
		var rel := "catalogue/%s.index.json" % cat.sha256
		var problem: String = await _ensure("catalogue/0/%s.index.json" % cat.sha256, rel, cat, MAX_SMALL)
		if not problem.is_empty():
			return problem
		var parsed := LineCatalogue.parse_index(FileAccess.get_file_as_bytes(_path(rel)))
		if not parsed.error.is_empty():
			return "Linienkatalog ungültig: " + parsed.error
		var previous := _index
		_index = idx  # catalogue_countries() reads the new index
		var wanted := catalogue_countries()
		_index = previous
		for c: Dictionary in parsed.index.countries:
			if not c.cc in wanted:
				continue
			problem = await _ensure("catalogue/0/" + c.file, "catalogue/" + c.file, c, MAX_COUNTRY)
			if not problem.is_empty():
				return problem
	_index = idx
	_store.index = idx
	return ""


## Makes sure `rel` (local, under the cache root) holds the object at `remote`; "" or the problem.
func _ensure(remote: String, rel: String, ref: Dictionary, cap: int) -> String:
	return await _ensure_with(_fetch, remote, rel, ref, cap)


func _ensure_with(fetcher: CdnFetch, remote: String, rel: String, ref: Dictionary, cap: int) -> String:
	if not ref.get("sha256", "") is String or not _match(_SHA_RE, ref.sha256) or not _is_count(ref.get("size")):
		return "ungültiger Verweis auf " + remote
	var path := _path(rel)
	if FileAccess.file_exists(path) and (await fetcher.check_file(ProjectSettings.globalize_path(path), ref)).is_empty():
		return ""  # already here and intact (size first, sha256 on a worker thread)
	var r: Dictionary = await fetcher.fetch_verified(remote, ref, cap)
	if r.has("error"):
		if fetcher == _fetch:
			_online = not r.get("transport", false)
		return str(r.error)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	var tmp := path + ".tmp"
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return "Kann %s nicht schreiben" % path
	f.store_buffer(r.body)
	f.close()
	var err := DirAccess.rename_absolute(ProjectSettings.globalize_path(tmp), ProjectSettings.globalize_path(path))
	if err != OK:
		return "Kann %s nicht schreiben (%s)" % [path, error_string(err)]
	return ""


## Decodes an index file on a worker thread: {index, error}.
func _decode_index(path: String, ref: Dictionary, cell: Array = []) -> Dictionary:
	var box := {}
	var task := WorkerThreadPool.add_task(func():
		box.result = TileIndex.decode(FileAccess.get_file_as_bytes(path), ref, cell))
	_tasks.append(task)
	while not WorkerThreadPool.is_task_completed(task):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	_tasks.erase(task)
	return box.result


## After a good sync: migrate old region dirs (CDN source only), evict over the cap, keep pinned
## tiles and the last driven line current in the background.
func _after_sync() -> void:
	if not source.get("dev", false):
		var adopted := _store.adopt_regions()
		if not adopted.is_empty():
			print("WorldSync: adopted %d tiles from old region downloads" % adopted.size())
	_apply_cap()
	_store.evict(_downloader.wanted_ids())
	var outdated: Array = []
	var cfg := ConfigFile.new()
	cfg.load(_path("state.cfg"))
	var candidates: Array = cfg.get_value("menu", "last_line_tiles", [])
	for p: Dictionary in _store.pins().values():
		candidates.append_array(p.tiles)
	for id: Variant in candidates:
		if _store.status(str(id)) == TileStore.Status.OUTDATED:
			outdated.append(str(id))
	if not outdated.is_empty():
		_downloader.want(outdated, TileDownloader.PRIO_BACKGROUND)
	_fetch_overview()


## Remembers the tiles of the line just driven (kept current from the menu, ADR 0019 §4.3).
func remember_line_tiles(ids: Array) -> void:
	var cfg := ConfigFile.new()
	cfg.load(_path("state.cfg"))
	cfg.set_value("menu", "last_line_tiles", ids)
	cfg.save(_path("state.cfg"))


## Parses and checks a head (ADR 0019 §1.1): the head dictionary or {error}.
static func parse_head(bytes: PackedByteArray) -> Dictionary:
	var json := JSON.new()
	if json.parse(bytes.get_string_from_utf8()) != OK or not json.data is Dictionary:
		return {"error": "kein JSON"}
	var h: Dictionary = json.data
	if not (h.get("format") is String and h.format == HEAD_FORMAT) or not _is_count(h.get("format_version")) \
			or int(h.format_version) != 1 or not _is_count(h.get("major")) or int(h.major) != WorldSource.MAJOR:
		return {"error": "kein %s 1 der Hauptversion %d" % [HEAD_FORMAT, WorldSource.MAJOR]}
	if not _is_count(h.get("generation")) or int(h.generation) < 1 or not h.get("generated") is String:
		return {"error": "generation/generated fehlen"}
	if not h.get("min_game") is String or not BusPackage.is_version(h.min_game):
		return {"error": "min_game ist keine Version"}
	if h.has("shards"):
		if not h.shards is Dictionary or h.shards.is_empty():
			return {"error": "shards muss ein nicht leeres Objekt sein"}
		for key: Variant in h.shards:
			if TileIndex.shard_cell(str(key)).is_empty() or not _ref_ok(h.shards[key]):
				return {"error": "ungültiger Shard %s" % str(key).left(32)}
	elif not _ref_ok(h.get("tiles")):
		return {"error": "tiles fehlt"}
	if not _ref_ok(h.get("attribution")):
		return {"error": "attribution fehlt"}
	for k in ["catalogue", "overview"]:
		if h.has(k) and not _ref_ok(h[k]):
			return {"error": "%s ist ungültig" % k}
	h.generation = int(h.generation)
	return h


# --- Local state ------------------------------------------------------------------------------

## Reads the local head and index on a worker thread (an Austria-scale index takes ~1 s); sets
## _local_ready when done (also when there is nothing or it is unreadable).
func _load_local() -> void:
	_config_gen += 1
	var gen := _config_gen
	if not FileAccess.file_exists(_path("head.json")):
		_set_local_ready.call_deferred(gen)
		return
	var head := parse_head(FileAccess.get_file_as_bytes(_path("head.json")))
	if head.has("error"):
		push_warning("WorldSync: local head unreadable: " + str(head.error))
		_set_local_ready.call_deferred(gen)
		return
	var idx: TileIndex = null
	if head.has("shards"):
		var shards: Array = []
		for key: String in head.shards:
			var ref: Dictionary = head.shards[key]
			var d := await _decode_index(_path("index/shards/%s/%s.json.zst" % [key, ref.sha256]), ref, TileIndex.shard_cell(key))
			if d.index == null:
				push_warning("WorldSync: local index shard %s unreadable: %s" % [key, d.error])
				shards = []
				break
			shards.append(d.index)
		if not shards.is_empty():
			idx = TileIndex.from_shards(shards, int(head.generation))
	else:
		var d := await _decode_index(_path("index/%s.tiles.json.zst" % head.tiles.sha256), head.tiles)
		if d.index == null:
			push_warning("WorldSync: local index unreadable: " + d.error)
		idx = d.index
	# Always on a later frame, even when the decode finished at once: listeners connected right
	# after configure() still see local_loaded, and index() stays null until then.
	_adopt_local.call_deferred(gen, head, idx)


func _adopt_local(gen: int, head: Dictionary, idx: TileIndex) -> void:
	if gen != _config_gen:
		return  # configured again meanwhile
	if idx != null:
		_head = head
		_index = idx
		_store.index = idx
	_set_local_ready(gen)


func _set_local_ready(gen: int) -> void:
	if gen != _config_gen:
		return  # configured again meanwhile
	_local_ready = true
	local_loaded.emit()


## Whether the local head and index have been read (before that index() is null and every tile
## reads UNAVAILABLE; wait for local_loaded or wait_local()).
func is_local_ready() -> bool:
	return _local_ready


func _save_state() -> void:
	var cfg := ConfigFile.new()
	cfg.load(_path("state.cfg"))
	cfg.set_value("sync", "generation", _generation)
	cfg.set_value("sync", "etag", _etag)
	cfg.set_value("sync", "last_sync", _last_sync)
	cfg.save(_path("state.cfg"))


## Deletes index, catalogue, overview and attribution files the current head no longer names.
func _prune() -> void:
	var keep := {}
	if _head.has("shards"):
		for key: String in _head.shards:
			keep[_abs("index/shards/%s/%s.json.zst" % [key, _head.shards[key].sha256])] = true
	else:
		keep[_abs("index/%s.tiles.json.zst" % _head.tiles.sha256)] = true
	if _head.get("attribution") is Dictionary:
		keep[_abs("attribution/%s.json" % _head.attribution.sha256)] = true
	if _head.get("overview") is Dictionary:
		keep[_abs("overview/%s.index.json" % _head.overview.sha256)] = true
		var levels := _overview_levels()
		for level: String in levels:
			for key: String in levels[level]:
				keep[_abs("overview/%s/%s.webp" % [key, levels[level][key].sha256])] = true
	var cat: Variant = _head.get("catalogue")
	if cat is Dictionary:
		keep[_abs("catalogue/%s.index.json" % cat.sha256)] = true
		var parsed := LineCatalogue.parse_index(FileAccess.get_file_as_bytes(_path("catalogue/%s.index.json" % cat.sha256)))
		if parsed.error.is_empty():
			for c: Dictionary in parsed.index.countries:
				keep[_abs("catalogue/" + c.file)] = true
	for dir in ["index", "attribution", "overview", "catalogue"]:
		_prune_dir(_abs(dir), keep)


static func _prune_dir(dir: String, keep: Dictionary) -> void:
	if not DirAccess.dir_exists_absolute(dir):
		return
	for sub in DirAccess.get_directories_at(dir):
		_prune_dir(dir.path_join(sub), keep)
	for f in DirAccess.get_files_at(dir):
		if not keep.has(dir.path_join(f)) and not f.ends_with(".tmp"):  # .tmp: a download in flight
			DirAccess.remove_absolute(dir.path_join(f))


func _apply_cap() -> void:
	var game := get_node_or_null("/root/Game")
	_store.set_cap_gb(float(game.settings.get("world_cache_gb", 5.0)) if game != null else 5.0)


func _exit_tree() -> void:
	for task in _tasks:
		WorkerThreadPool.wait_for_task_completion(task)
	_tasks.clear()


func _path(rel: String) -> String:
	return str(source.root).path_join(rel) if not rel.is_empty() else str(source.root)


func _abs(rel: String) -> String:
	return ProjectSettings.globalize_path(_path(rel))


static func _dir_bytes(path: String) -> int:
	var total := 0
	var abs_path := ProjectSettings.globalize_path(path)
	if not DirAccess.dir_exists_absolute(abs_path):
		return 0
	for sub in DirAccess.get_directories_at(abs_path):
		total += _dir_bytes(abs_path.path_join(sub))
	for f in DirAccess.get_files_at(abs_path):
		var file := FileAccess.open(abs_path.path_join(f), FileAccess.READ)
		if file != null:
			total += file.get_length()
	return total


static func _ref_ok(v: Variant) -> bool:
	return v is Dictionary and v.get("sha256") is String and _match(_SHA_RE, v.sha256) and _is_count(v.get("size"))


static func _is_count(v: Variant) -> bool:
	return (v is int or v is float) and float(v) >= 0.0 and float(v) == floorf(float(v)) and float(v) < 1e15


static func _match(pattern: String, text: String) -> bool:
	return RegEx.create_from_string(pattern).search(text) != null


## The cached catalogue: "index.json" maps to the head's <sha256>.index.json.
class StoreCatalogue extends CatalogueSource.Local:
	var index_name := ""

	func _init(directory: String, index_file: String) -> void:
		super(directory)
		index_name = index_file

	func fetch(file_name: String) -> PackedByteArray:
		return super.fetch(index_name if file_name == LineCatalogue.INDEX_FILE else file_name)
