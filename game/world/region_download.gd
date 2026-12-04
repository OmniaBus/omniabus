class_name RegionDownload
extends Node
## Downloads a curated region from the world CDN (ADR 0016 section 2, ADR 0017 "curated regions
## eagerly") into user://tiles/<id> — the same layout the importer writes, so PlaceCatalog and
## TileWorld find it like a local region. Chain of trust (phase 1: HTTPS + sha256, no signing):
## latest/world-1.json (head, the only unhashed file) → release index by sha256 → region manifest
## by sha256 → every tile part by sha256. Every file's size and sha256 are checked before it is
## parsed or kept; nothing unverified is ever opened. The download goes to user://tiles/<id>.new
## (PlaceCatalog skips it) and is swapped in only when complete. The highest release seen is
## remembered: a head with a lower release (rollback) or one more than 100 ahead is refused.
## HTTP goes through ModHttp: HTTPS only, no redirects, size caps, only "User-Agent: OmniaBus/<v>".

signal progress(text: String, fraction: float)

const DEFAULT_URL := "https://cdn.omniabus.org/"
const MAJOR := 1
const ROOT := "user://tiles"
const STATE := "user://world_cdn.cfg"  # highest_release per CDN base URL (section = the URL)
const NEW_SUFFIX := ".new"
const PREV_SUFFIX := ".prev"
const MAX_HEAD := 64 * 1024
const MAX_INDEX := 16 * 1024 * 1024  # release index, region manifest
const MAX_PART := 64 * 1024 * 1024
const MAX_REGION := 4 * 1024 * 1024 * 1024
const MAX_RELEASE_JUMP := 100
const WORKERS := 4
const ATTEMPTS := 4
const _SHA_RE := "^[0-9a-f]{64}$"
const _ID_RE := "^[a-z0-9][a-z0-9_-]{0,63}$"
const _FILE_RE := "^[a-z0-9][a-z0-9_-]*(\\.[a-z0-9_-]+)*$"

var base_url := ""  # set in _ready from OMNIABUS_CDN_URL, else DEFAULT_URL; ends with "/"
var backoff := 1.0  # seconds before the first retry, doubled per attempt (tests shorten it)
var busy := false
var _https: Array[ModHttp] = []
var _cancelled := false
var _tasks: Array[int] = []  # running WorkerThreadPool hash tasks


func _ready() -> void:
	if base_url.is_empty():
		base_url = configured_url()
	for i in WORKERS:
		var h := ModHttp.new()
		h.frame_budget_ms = maxi(1, ModHttp.FRAME_BUDGET_MS / WORKERS)  # together one worker's budget
		add_child(h)
		_https.append(h)


## The CDN base URL: OMNIABUS_CDN_URL (development and tests; plain http only to localhost in
## debug builds, see ModHttp) or the official one. Always ends with "/".
static func configured_url() -> String:
	var url := OS.get_environment("OMNIABUS_CDN_URL").strip_edges()
	if url.is_empty():
		url = DEFAULT_URL
	return url if url.ends_with("/") else url + "/"


## Curated regions the game offers to download: {id, name, line (preferred start line)}.
const CURATED := [{ "id": "linz38", "name": "Linz", "line": "38" }]


## Start places for curated regions that are not on this computer: starting one downloads the
## region behind the loading screen (Game.start_at), then starts at `start_place_in()`.
static func offers() -> Array:
	var out := []
	for c: Dictionary in CURATED:
		if not region_available(c.id):
			out.append({ "name": c.name, "region": "Herunterladen", "detail": "Region aus dem Internet laden und starten",
					"line": c.line, "download_region": c.id })
	return out


## Where a downloaded region starts: the first stop of line `line` in `dir`, else its first
## stop; {} if it has none.
static func start_place_in(dir: String, line := "") -> Dictionary:
	var first := {}
	for place: Dictionary in PlaceCatalog.places():
		if place.get("tile_dir", "") != dir:
			continue
		if place.get("line", "") == line and not line.is_empty():
			return place
		if first.is_empty():
			first = place
	return first


## Whether a region with this id is already available locally (the dev data dir, user://tiles,
## OMNIABUS_TILE).
static func region_available(id: String) -> bool:
	for dir in PlaceCatalog.tile_dirs():
		if WorldRegion.peek_id(dir) == id:
			return true
	return false


## Puts back a region whose swap was interrupted (crash between the two renames) and drops
## unfinished downloads.
static func recover() -> void:
	var d := DirAccess.open(ROOT)
	if d == null:
		return
	for sub in d.get_directories():
		var path := _abs(ROOT.path_join(sub))
		if sub.ends_with(PREV_SUFFIX):
			var target := path.trim_suffix(PREV_SUFFIX)
			if DirAccess.dir_exists_absolute(target):
				PackageArchive.remove_tree(path)
			else:
				DirAccess.rename_absolute(path, target)
		elif sub.ends_with(NEW_SUFFIX):
			PackageArchive.remove_tree(path)


## The highest release seen from the CDN at `url` (a dev/test CDN never moves the real one's).
static func highest_release(url := DEFAULT_URL) -> int:
	var cfg := ConfigFile.new()
	cfg.load(STATE)
	return int(cfg.get_value(url, "highest_release", 0))


## Downloads and installs the curated region `id`. Returns {"ok": bool, "error": String (German,
## for the player), "dir": installed directory, "release": int}.
func install(id: String) -> Dictionary:
	if busy:
		return _fail("Es läuft bereits ein Download.")
	if not _match(_ID_RE, id):  # before anything below builds a path from it
		return _fail("ungültige Regions-ID: " + ModText.plain(id, 64))
	busy = true
	_cancelled = false
	var result: Dictionary = await _install(id)
	if result.is_empty():  # a script error inside (should not happen): never stay busy
		result = _fail("interner Fehler beim Download")
	if not result.ok:
		PackageArchive.remove_tree(_abs(ROOT.path_join(id + NEW_SUFFIX)))
	busy = false
	return result


## Stops a running install; it returns "abgebrochen" and leaves nothing behind.
func cancel() -> void:
	_cancelled = true
	for h in _https:
		h.cancel()


func _install(id: String) -> Dictionary:
	recover()
	# 1. Head: the only unhashed file; it names the release index by sha256.
	_step("Weltdaten werden gesucht …", 0.0)
	var r := await _fetch("latest/world-%d.json" % MAJOR, MAX_HEAD)
	if r.has("error"):
		return _fail(r.error)
	var head: Variant = _parse_json(r.body)
	if not head is Dictionary or not _is_str(head.get("format"), "head-v0") or not _is_str(head.get("channel"), "world") \
			or not _is_int(head.get("major")) or int(head.major) != MAJOR or not _is_int(head.get("release")) \
			or int(head.release) < 1 or not _is_ref(head.get("release_index")):
		return _fail("Die Weltdaten-Kennung (latest/world-%d.json) ist ungültig." % MAJOR)
	var release := int(head.release)
	var highest := highest_release(base_url)
	if release < highest:
		return _fail("Die angebotenen Weltdaten (Version %d) sind älter als bereits gesehene (Version %d) und werden ignoriert." % [release, highest])
	if highest > 0 and release > highest + MAX_RELEASE_JUMP:
		return _fail("Die angebotenen Weltdaten (Version %d) liegen unplausibel weit vor der bekannten Version %d." % [release, highest])
	# 2. Release index.
	var ref: Dictionary = head.release_index
	r = await _get_verified("releases/%d/%s.json" % [MAJOR, ref.sha256], ref, MAX_INDEX)
	if r.has("error"):
		return _fail(r.error)
	var index: Variant = _parse_json(r.body)
	if not index is Dictionary or not _is_str(index.get("format"), "release-v0") or not _is_int(index.get("major")) \
			or int(index.major) != MAJOR or not _is_int(index.get("release")) or int(index.release) != release \
			or not index.get("regions") is Dictionary or not index.get("curated") is Array:
		return _fail("Der Weltdaten-Index ist ungültig.")
	_remember_release(release)
	var curated: Dictionary = {}
	for c: Variant in index.curated:
		if c is Dictionary and _is_str(c.get("id"), id):
			curated = c
	if curated.is_empty():
		return _fail("Die Region „%s“ wird (noch) nicht online angeboten." % id)
	var cell := WorldRegion.parse_tile_id(str(curated.get("region", "")))
	if cell.is_empty() or cell[0] != 8 or not _is_ref(index.regions.get(curated.region)):
		return _fail("Der Weltdaten-Index nennt für „%s“ keine gültige Region." % id)
	# 3. Region manifest: kept verbatim as manifest.json.
	_step("Regionsbeschreibung wird geladen …", 0.0)
	var mref: Dictionary = index.regions[curated.region]
	r = await _get_verified("manifests/%d/%s/%s.json" % [MAJOR, curated.region, mref.sha256], mref, MAX_INDEX)
	if r.has("error"):
		return _fail(r.error)
	var manifest_bytes: PackedByteArray = r.body
	var manifest: Variant = _parse_json(manifest_bytes)
	if not manifest is Dictionary or not _is_str(manifest.get("id"), id):
		return _fail("Die Regionsbeschreibung passt nicht zu „%s“." % id)
	var jobs: Variant = _part_jobs(manifest, cell)
	if jobs is String:
		return _fail("Die Regionsbeschreibung ist ungültig: " + jobs)
	var tmp := _abs(ROOT.path_join(id + NEW_SUFFIX))
	PackageArchive.remove_tree(tmp)
	if DirAccess.make_dir_recursive_absolute(tmp) != OK:
		return _fail("Kann %s nicht anlegen." % tmp)
	var f := FileAccess.open(tmp.path_join("manifest.json"), FileAccess.WRITE)
	if f == null:
		return _fail("Kann %s nicht schreiben." % tmp.path_join("manifest.json"))
	f.store_buffer(manifest_bytes)
	f.close()
	# The game's own checks (format, part limits, mesher version) before 200 MB are fetched.
	if WorldRegion.open(tmp) == null:
		return _fail("Diese Region braucht eine neuere Spielversion oder ist beschädigt.")
	# 4. Every part, by sha256, WORKERS at a time.
	var total := 0
	for j: Dictionary in jobs:
		total += j.size
	var state := { "done": 0, "running": {}, "error": "", "next": 0, "total": total, "active": 0,
			"name": ModText.plain(str(curated.get("name", id)), 64) }
	for i in mini(WORKERS, jobs.size()):
		state.active += 1
		_worker(i, jobs, tmp, state)
	while state.active > 0:
		await get_tree().process_frame
	if not state.error.is_empty():
		return _fail(state.error)
	if _cancelled:
		return _fail("abgebrochen")
	# 5. Swap in: the old copy (if any) goes aside and comes back if the move fails.
	_step("Region wird installiert …", 1.0)
	var target := _abs(ROOT.path_join(id))
	var prev := target + PREV_SUFFIX
	var had_old := DirAccess.dir_exists_absolute(target)
	if had_old:
		PackageArchive.remove_tree(prev)
		var err := DirAccess.rename_absolute(target, prev)
		if err != OK:
			return _fail("Kann die alte Kopie von „%s“ nicht beiseitelegen (%s)." % [id, error_string(err)])
	var err := DirAccess.rename_absolute(tmp, target)
	if err != OK:
		if had_old:
			DirAccess.rename_absolute(prev, target)
		return _fail("Kann „%s“ nicht installieren (%s)." % [id, error_string(err)])
	PackageArchive.remove_tree(prev)
	return { "ok": true, "error": "", "dir": ROOT.path_join(id), "release": release }


## Download jobs {key, file, sha256, size} for every part of every tile, or the problem. All tiles
## must lie inside the region's z8 cell (phase 1: one region per cell).
func _part_jobs(manifest: Dictionary, cell: Array[int]) -> Variant:
	if not manifest.get("tiles") is Dictionary or manifest.tiles.is_empty():
		return "keine Kacheln"
	var jobs := []
	var total := 0
	for key: Variant in manifest.tiles:
		var t := WorldRegion.parse_tile_id(str(key))
		if t.is_empty() or t[0] < 8 or t[1] >> (t[0] - 8) != cell[1] or t[2] >> (t[0] - 8) != cell[2]:
			return "Kachel %s liegt nicht in der Region %d/%d/%d" % [ModText.plain(str(key), 32), cell[0], cell[1], cell[2]]
		var entry: Variant = manifest.tiles[key]
		if not entry is Dictionary or not entry.get("parts") is Dictionary:
			return "Kachel %s hat keine Teile" % key
		for part: Variant in entry.parts:
			var p: Variant = entry.parts[part]
			# Stored as <part>.zst: the name WorldRegion.part() reads (a part under any other
			# name would be swapped in unreadable).
			if not _is_ref(p) or not _match(_FILE_RE, str(part)) or not p.get("file") is String \
					or p.file != str(part) + ".zst" or int(p.size) > MAX_PART:
				return "Teil %s von Kachel %s" % [ModText.plain(str(part), 32), key]
			total += int(p.size)
			jobs.append({ "key": str(key), "file": p.file, "sha256": p.sha256, "size": int(p.size) })
	if total > MAX_REGION:
		return "größer als %d Bytes" % MAX_REGION
	return jobs


## Takes jobs from the shared queue until it is empty or anything failed.
func _worker(i: int, jobs: Array, tmp: String, state: Dictionary) -> void:
	var http := _https[i]
	var on_progress := func(got: int, _total: int): state.running[i] = got
	http.progress.connect(on_progress)
	while state.error.is_empty() and not _cancelled and state.next < jobs.size():
		var job: Dictionary = jobs[state.next]
		state.next += 1
		var dir := tmp.path_join(job.key)
		DirAccess.make_dir_recursive_absolute(dir)
		var path := dir.path_join(job.file)
		var problem: String = await _fetch_part(http, job, path)
		state.running.erase(i)
		if not problem.is_empty():
			if state.error.is_empty():
				state.error = problem
				cancel()  # the other workers stop too
			break
		state.done += job.size
		if _cancelled:
			break  # no progress after cancel(): the listener may be gone
		var running := 0
		for got: int in state.running.values():
			running += got
		_step("%s wird heruntergeladen … %.0f / %.0f MB" % [state.name, (state.done + running) / 1e6, state.total / 1e6],
				float(state.done + running) / maxf(1.0, state.total))
	http.progress.disconnect(on_progress)
	state.active -= 1


func _fetch_part(http: ModHttp, job: Dictionary, path: String) -> String:
	var url := "tiles/%d/%s/%s.%s" % [MAJOR, job.key, job.sha256, job.file]
	var r := await _fetch(url, job.size, path, http)
	if r.has("error"):
		return r.error
	var size := FileAccess.open(path, FileAccess.READ).get_length() if FileAccess.file_exists(path) else -1
	if size != job.size:
		return "%s: %d statt %d Bytes" % [url, size, job.size]
	var digest: String = await _sha256_of_file(path)
	if digest != job.sha256:
		return "%s: Prüfsumme stimmt nicht — die Datei wird verworfen." % url
	return ""


## GET base_url + path with retries (transport errors, 408/429/5xx) and doubling backoff.
## Returns {"body"} or {"error"}.
func _fetch(path: String, max_bytes: int, to_file := "", http: ModHttp = null) -> Dictionary:
	if http == null:
		http = _https[0]
	var url := base_url + path
	var refused := ModHttp.url_problem(url)
	if not refused.is_empty():
		return { "error": refused }
	var wait := backoff
	var last := ""
	for attempt in ATTEMPTS:
		if _cancelled:
			return { "error": "abgebrochen" }
		var r: Dictionary = await http.fetch(url, max_bytes, PackedStringArray(), to_file)
		if _cancelled:
			return { "error": "abgebrochen" }
		if r.error.is_empty() and r.code == 200:
			return { "body": r.body }
		if r.error.is_empty() and r.code == 404:
			return { "error": "Die Weltdaten sind (noch) nicht online verfügbar: %s nicht gefunden (HTTP 404)." % url }
		last = r.error if not r.error.is_empty() else "HTTP %d" % r.code
		var retry: bool = not r.error.is_empty() or r.code in [408, 429] or r.code >= 500
		if not retry or r.error.begins_with("die Antwort ist größer"):
			break
		if attempt + 1 < ATTEMPTS:
			var until := Time.get_ticks_msec() + int(wait * 1000.0)
			while Time.get_ticks_msec() < until and not _cancelled:  # cancel() acts at once
				await get_tree().process_frame
			wait *= 2.0
	return { "error": "Download fehlgeschlagen (%s): %s" % [url, last] }


## Like _fetch, for a file named by `ref` {sha256, size}: the bytes must match both.
func _get_verified(path: String, ref: Dictionary, cap: int) -> Dictionary:
	if int(ref.size) > cap:
		return { "error": "%s ist größer als %d Bytes." % [path, cap] }
	var r := await _fetch(path, int(ref.size))
	if r.has("error"):
		return r
	var body: PackedByteArray = r.body
	if body.size() != int(ref.size) or _sha256(body) != ref.sha256:
		return { "error": "%s: Größe oder Prüfsumme stimmt nicht — die Datei wird verworfen." % (base_url + path) }
	return r


## sha256 of a file on a worker thread (the menu stays smooth).
func _sha256_of_file(path: String) -> String:
	var out := [""]
	var task := WorkerThreadPool.add_task(func(): out[0] = FileAccess.get_sha256(path))
	_tasks.append(task)
	while not WorkerThreadPool.is_task_completed(task):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	_tasks.erase(task)
	return out[0]


func _exit_tree() -> void:
	cancel()
	for task in _tasks:
		WorkerThreadPool.wait_for_task_completion(task)
	_tasks.clear()


func _remember_release(release: int) -> void:
	if release <= highest_release(base_url):
		return
	var cfg := ConfigFile.new()
	cfg.load(STATE)
	cfg.set_value(base_url, "highest_release", release)
	if cfg.save(STATE) != OK:
		push_warning("RegionDownload: cannot save " + STATE)


func _step(text: String, fraction: float) -> void:
	progress.emit(text, clampf(fraction, 0.0, 1.0))


static func _fail(msg: String) -> Dictionary:
	return { "ok": false, "error": msg, "dir": "", "release": 0 }


static func _parse_json(bytes: PackedByteArray) -> Variant:
	var json := JSON.new()
	return json.data if json.parse(bytes.get_string_from_utf8()) == OK else null


static func _sha256(bytes: PackedByteArray) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(bytes)
	return ctx.finish().hex_encode()


## `v` is the String `s` (JSON from the network may hold any type; comparing a number with a
## String is a script error in Godot 4).
static func _is_str(v: Variant, s: String) -> bool:
	return v is String and v == s


static func _is_int(v: Variant) -> bool:
	return (v is int or v is float) and float(v) == floorf(float(v)) and absf(float(v)) < 1e15


## {sha256: lowercase hex, size: count} — a reference to an immutable file.
static func _is_ref(v: Variant) -> bool:
	return v is Dictionary and v.get("sha256") is String and _match(_SHA_RE, v.sha256) \
			and _is_int(v.get("size")) and int(v.size) >= 0


static func _match(pattern: String, text: String) -> bool:
	return RegEx.create_from_string(pattern).search(text) != null


static func _abs(path: String) -> String:
	return ProjectSettings.globalize_path(path)
