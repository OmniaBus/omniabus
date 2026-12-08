class_name CdnFetch
extends Node
## One HTTP worker for world data (ADR 0019 §1, ADR 0016 §6): GET <base_url><path> through ModHttp
## (HTTPS only, no redirects, size caps, only "User-Agent: OmniaBus/<v>"; file:// and
## http://localhost for a developer source), retries on transport errors, 408/429/5xx with a
## doubling backoff (never on 404), and size + sha256 checks of immutable objects before anything
## opens them. Hashing of files runs on a worker thread.

const ATTEMPTS := 4

var base_url := ""
var backoff := 1.0  # seconds before the first retry (tests shorten it)
var http: ModHttp
var _cancelled := false
var _tasks: Array[int] = []


func _init() -> void:
	http = ModHttp.new()
	add_child(http)


## Stops the running fetch; it returns {"error": "abgebrochen", "cancelled": true}.
func cancel() -> void:
	_cancelled = true
	http.cancel()


## GET with retries. `headers` extra request headers. Returns {code, body, headers} on any HTTP
## answer that is final (200, 304, 404, other 4xx), or {"error", "transport": bool}.
func fetch(path: String, max_bytes: int, to_file := "", headers := PackedStringArray(), attempts := ATTEMPTS) -> Dictionary:
	_cancelled = false
	var url := base_url + path
	var refused := ModHttp.url_problem(url)
	if not refused.is_empty():
		return {"error": refused, "transport": false}
	var wait := backoff
	var last := ""
	for attempt in attempts:
		var r: Dictionary = await http.fetch(url, max_bytes, headers, to_file)
		if _cancelled:
			return {"error": "abgebrochen", "cancelled": true, "transport": false}
		if r.error.is_empty() and not (r.code in [408, 429] or r.code >= 500):
			r.erase("error")  # callers test has("error")
			return r
		last = r.error if not r.error.is_empty() else "HTTP %d" % r.code
		if r.error.begins_with("die Antwort ist größer"):
			return {"error": "%s: %s" % [url, last], "transport": false}
		if attempt + 1 < attempts:
			var until := Time.get_ticks_msec() + int(wait * 1000.0)
			while Time.get_ticks_msec() < until and not _cancelled:
				await get_tree().process_frame
			if _cancelled:
				return {"error": "abgebrochen", "cancelled": true, "transport": false}
			wait *= 2.0
	return {"error": "%s: %s" % [url, last], "transport": true}


## An immutable object named by `ref` {sha256, size}: the bytes must match both. Returns {body} or
## {error, transport}.
func fetch_verified(path: String, ref: Dictionary, cap: int) -> Dictionary:
	var size := int(ref.get("size", -1))
	if size < 0 or size > cap:
		return {"error": "%s: größer als %d Bytes" % [path, cap], "transport": false}
	var r := await fetch(path, size)
	if r.has("error"):
		return r
	if r.code != 200:
		return {"error": "%s: HTTP %d" % [base_url + path, r.code], "transport": false, "code": r.code}
	var body: PackedByteArray = r.body
	if body.size() < size:  # cut: a body without length ends at any close (ModHttp)
		return {"error": "%s: Übertragung abgebrochen (%d von %d Bytes)" % [base_url + path, body.size(), size], "transport": true}
	if body.size() != size or sha256(body) != str(ref.get("sha256", "")):
		return {"error": "%s: Größe oder Prüfsumme stimmt nicht" % (base_url + path), "transport": false}
	return {"body": body}


## Like fetch_verified, into the file `to_file` (deleted again on any problem).
func fetch_verified_file(path: String, ref: Dictionary, to_file: String) -> Dictionary:
	var size := int(ref.get("size", -1))
	var r := await fetch(path, maxi(size, 0), to_file)
	if r.has("error"):
		DirAccess.remove_absolute(to_file)
		return r
	if r.code != 200:
		DirAccess.remove_absolute(to_file)
		return {"error": "%s: HTTP %d" % [base_url + path, r.code], "transport": false, "code": r.code}
	var problem := await check_file(to_file, ref)
	if not problem.is_empty():
		var got := FileAccess.get_size(to_file) if FileAccess.file_exists(to_file) else 0
		DirAccess.remove_absolute(to_file)
		return {"error": "%s: %s" % [base_url + path, problem], "transport": got < size}
	return {"file": to_file}


## "" if the file has the size and sha256 of `ref`, else the problem.
func check_file(path: String, ref: Dictionary) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	var size := f.get_length() if f != null else -1
	f = null
	if size != int(ref.get("size", -2)):
		return "%d statt %d Bytes" % [size, int(ref.get("size", -1))]
	var out := [""]
	var task := WorkerThreadPool.add_task(func(): out[0] = FileAccess.get_sha256(path))
	_tasks.append(task)
	while not WorkerThreadPool.is_task_completed(task):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	_tasks.erase(task)
	return "" if out[0] == str(ref.get("sha256", "")) else "Prüfsumme stimmt nicht"


func _exit_tree() -> void:
	cancel()
	for task in _tasks:
		WorkerThreadPool.wait_for_task_completion(task)
	_tasks.clear()


static func sha256(bytes: PackedByteArray) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(bytes)
	return ctx.finish().hex_encode()
