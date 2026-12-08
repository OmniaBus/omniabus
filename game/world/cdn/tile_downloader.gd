class_name TileDownloader
extends Node
## Downloads tiles named by the index into the TileStore (ADR 0019 §4.4, §4.5): a priority queue
## (lower number = sooner), `parallel` requests at a time (4 in a session, 2 in the menu), every
## part checked by size and sha256 before it is installed. Parts whose sha256 the installed or
## pending version already has are copied locally, so a new tile version downloads only what
## changed. A failed tile is dropped from the queue (a later want() retries it).

signal tile_ready(id: String)
signal tile_failed(id: String, reason: String)
signal idle

const PRIO_LOAD := 0
const PRIO_PREFETCH := 1
const PRIO_CORRIDOR := 2
const PRIO_BACKGROUND := 3
const MAX_WORKERS := 4
const SESSION_PARALLEL := 4
const MENU_PARALLEL := 2

var store: TileStore
var base_url := "":
	set(v):
		base_url = v
		for w in _workers:
			w.base_url = v
var backoff := 1.0:
	set(v):
		backoff = v
		for w in _workers:
			w.backoff = v
var parallel := MENU_PARALLEL:
	set(v):
		parallel = clampi(v, 1, MAX_WORKERS)
		_pump.call_deferred()
## True after a transport error (no connection), false after the next successful download.
var offline := false
var _workers: Array[CdnFetch] = []
var _free: Array[CdnFetch] = []
var _queue := {}  # id -> [priority, sequence]
var _active := {}  # id -> worker
var _inflight := {}  # worker -> bytes of its running fetch
var _seq := 0
var _batch_total := 0
var _batch_done := 0
var _ran := false
var _active_gen := {}  # id -> _generation when its download started
var _requeue := {}  # id -> priority: wanted again while its cancelled download winds down
var _generation := 0  # bumped by cancel_all(): running downloads of an older one give up


func _init() -> void:
	for i in MAX_WORKERS:
		var w := CdnFetch.new()
		w.http.frame_budget_ms = maxi(1, ModHttp.FRAME_BUDGET_MS / MAX_WORKERS)
		add_child(w)
		_workers.append(w)
		_free.append(w)
		w.http.progress.connect(func(got: int, _total: int): _inflight[w] = got)


## Queues `ids` ("z/x/y") at `priority`; ids already queued move up if this is sooner.
func want(ids: Array, priority: int) -> void:
	for id: String in ids:
		if _active.has(id):
			if _active_gen.get(id, _generation) != _generation:  # cancelled, still winding down
				_requeue[id] = mini(priority, int(_requeue.get(id, priority)))
			continue
		if _queue.has(id):
			if priority < _queue[id][0]:
				_queue[id] = [priority, _queue[id][1]]
			continue
		if not _needs_work(id):
			continue
		_seq += 1
		_queue[id] = [priority, _seq]
		_batch_total += _missing_bytes(id)
	_pump.call_deferred()


## Replaces the queue (not the running downloads) by `groups` = [[ids, priority], …] — used on a
## tile change, when the needed set is recomputed.
func set_wanted(groups: Array) -> void:
	for id: String in _queue:
		_batch_total -= _missing_bytes(id)
	_batch_total = maxi(_batch_total, _batch_done)
	_queue.clear()
	for g: Array in groups:
		want(g[0], g[1])


## Ids queued or running (the downloads' own protect list for eviction).
func wanted_ids() -> Array:
	return _queue.keys() + _active.keys()


func is_wanted(id: String) -> bool:
	return _queue.has(id) or _active.has(id)


func busy() -> bool:
	return not _queue.is_empty() or not _active.is_empty()


## Drops the queue and cancels running downloads (they end with tile_failed "abgebrochen").
func cancel_all() -> void:
	_generation += 1
	_queue.clear()
	_requeue.clear()
	_batch_total = _batch_done
	for w: CdnFetch in _active.values():
		w.cancel()


## {tiles: queued + running, bytes: downloaded in this batch, total_bytes: to download in it}.
## Queued tiles that cannot be downloaded (not built, too new) do not count: they only wait to
## end with tile_failed and would show as "n tiles, 0 MB" after every tile change.
func progress() -> Dictionary:
	var running := 0
	for got: int in _inflight.values():
		running += got
	var tiles := _active.size()
	for id: String in _queue:
		if _downloadable(id):
			tiles += 1
	return {"tiles": tiles, "bytes": _batch_done + running, "total_bytes": maxi(_batch_total, _batch_done + running)}


func _downloadable(id: String) -> bool:
	return store != null and store.status(id) in [TileStore.Status.MISSING, TileStore.Status.OUTDATED]


func _needs_work(id: String) -> bool:
	return store != null and store.status(id) in [TileStore.Status.MISSING, TileStore.Status.OUTDATED,
		TileStore.Status.TOO_NEW, TileStore.Status.UNAVAILABLE]


## Bytes that must come over the network for the index version of `id` (0 if it cannot be had).
func _missing_bytes(id: String) -> int:
	if store == null or store.index == null or not _downloadable(id):
		return 0
	var total := 0
	var e := store.index.entry(id)
	for name: String in e.get("parts", {}):
		var p: Dictionary = e.parts[name]
		if store.local_part(id, name, p.sha256).is_empty():
			total += int(p.size)
	return total


func _pump() -> void:
	while _active.size() < parallel and not _queue.is_empty() and not _free.is_empty():
		var best := ""
		for id: String in _queue:
			if best.is_empty() or _queue[id][0] < _queue[best][0] \
					or (_queue[id][0] == _queue[best][0] and _queue[id][1] < _queue[best][1]):
				best = id
		_queue.erase(best)
		var w: CdnFetch = _free.pop_back()
		_active[best] = w
		_active_gen[best] = _generation
		_ran = true
		_run(best, w)


func _run(id: String, w: CdnFetch) -> void:
	var problem: String = await _download(id, w)
	_inflight.erase(w)
	_active.erase(id)
	_active_gen.erase(id)
	_free.append(w)
	if problem.is_empty():
		tile_ready.emit(id)
	else:
		tile_failed.emit(id, problem)
	if _requeue.has(id):  # wanted again after cancel_all() while this run wound down
		var prio: int = _requeue[id]
		_requeue.erase(id)
		want([id], prio)
	_pump()
	if _ran and _active.is_empty() and _queue.is_empty():
		_ran = false
		_batch_total = 0
		_batch_done = 0
		idle.emit()


## Downloads and installs `id`; "" or the problem.
func _download(id: String, w: CdnFetch) -> String:
	var st := store.status(id)
	if st == TileStore.Status.TOO_NEW:
		return "braucht eine neuere Spielversion"
	if st == TileStore.Status.UNAVAILABLE:
		return "nicht gebaut"
	if not st in [TileStore.Status.MISSING, TileStore.Status.OUTDATED]:
		return ""  # meanwhile current (another download, a promote)
	var gen := _generation
	var e := store.index.entry(id)
	var need := _missing_bytes(id)
	store.evict(wanted_ids(), need)
	var files := {}
	var problem := ""
	for name: String in e.parts:
		var p: Dictionary = e.parts[name]
		var tmp := store.tmp_path("%s.%s.zst" % [id.replace("/", "_"), name])
		var local := store.local_part(id, name, p.sha256)
		if not local.is_empty() and DirAccess.copy_absolute(local, tmp) == OK and (await w.check_file(tmp, p)).is_empty():
			files[name] = tmp
			if gen != _generation:
				problem = "abgebrochen"
				break
			continue
		_inflight[w] = 0
		var r: Dictionary = await w.fetch_verified_file("tiles/1/%s/%s.%s.zst" % [id, p.sha256, name], p, tmp)
		_inflight[w] = 0
		if r.has("error"):
			problem = r.error
			if r.get("transport", false):
				offline = true
			break
		files[name] = tmp
		if gen != _generation:
			problem = "abgebrochen"
			break
		_batch_done += int(p.size)
	if problem.is_empty():
		var err := store.install(id, e, files)
		if err != OK:
			problem = "kann Kachel %s nicht speichern (%s)" % [id, error_string(err)]
		else:
			offline = false
	if not problem.is_empty():
		for f: String in files.values():
			DirAccess.remove_absolute(f)
		push_warning("TileDownloader: %s: %s" % [id, problem])
	return problem
