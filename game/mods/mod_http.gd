class_name ModHttp
extends Node
## Downloads for the mod browser: HTTPS with certificate validation, a timeout, a hard size cap,
## no redirects (phase 1: the index host only, ADR 0016) and nothing personal in the request —
## the only identifying header is "User-Agent: OmniaBus/<version>". No cookies, no telemetry.
## Development (index URL override, debug builds or OMNIABUS_DEV_MODS=1 only): file:// URLs and
## plain http:// to localhost / 127.0.0.1.

signal progress(received: int, total: int)

## Seconds without any new byte (connecting included) before a transfer is given up. The whole
## transfer has no limit: a 256 MiB archive on a slow line takes long but keeps moving.
const STALL_TIMEOUT := 60.0

var stall_timeout := STALL_TIMEOUT  # tests shorten it
var _requests: Array[HTTPRequest] = []  # running transfers (cancel())
var _cancelled := false


static func user_agent() -> String:
	return "OmniaBus/" + BusPackage.get_game_version()


## "" if the game may fetch `url`, else the reason.
static func url_problem(url: String) -> String:
	if url.begins_with("https://") and url.length() > 8:
		return ""
	var local := url.begins_with("file://") \
			or RegEx.create_from_string("^http://(localhost|127\\.0\\.0\\.1)(:[0-9]{1,5})?/").search(url) != null
	if local and dev_urls_allowed():
		return ""
	return "nur https://-Adressen sind erlaubt (%s)" % ModText.plain(url, 120)


## Local index URLs (file://, http://localhost) are for development: debug builds (the editor)
## or OMNIABUS_DEV_MODS=1.
static func dev_urls_allowed() -> bool:
	return OS.is_debug_build() or OS.get_environment("OMNIABUS_DEV_MODS") == "1"


## Fetches `url`. With `to_file` the body goes to that file, else into "body". Returns
## {"code": int, "body": PackedByteArray, "headers": {lowercase name: value}, "error": String}
## — "error" is set for transport problems (no connection, timeout, size cap, cancelled).
func fetch(url: String, max_bytes: int, headers := PackedStringArray(), to_file := "") -> Dictionary:
	var out := { "code": 0, "body": PackedByteArray(), "headers": {}, "error": "" }
	out.error = url_problem(url)
	if not out.error.is_empty():
		return out
	_cancelled = false
	if url.begins_with("file://"):
		return _fetch_file(url.trim_prefix("file://"), max_bytes, to_file, out)
	var request := HTTPRequest.new()
	request.timeout = 0.0  # see STALL_TIMEOUT
	request.max_redirects = 0
	request.accept_gzip = false  # the size cap is on the bytes as sent
	request.body_size_limit = max_bytes
	# Polled on the main loop: cancel_request() on a threaded request blocked on a stalled
	# connection. 1 MiB per frame keeps large downloads fast.
	request.use_threads = false
	request.download_chunk_size = 1 << 20
	if not to_file.is_empty():
		request.download_file = to_file
	add_child(request)
	_requests.append(request)
	var all := PackedStringArray(["User-Agent: " + user_agent(), "Accept: */*"])
	all.append_array(headers)
	var done := []
	request.request_completed.connect(func(result, code, hdrs, body): done.append([result, code, hdrs, body]))
	var err := request.request(url, all)
	if err != OK:
		_finish(request)
		out.error = "Anfrage nicht möglich (%s)" % error_string(err)
		return out
	var last_bytes := -1
	var last_change := Time.get_ticks_msec()
	while done.is_empty():
		await get_tree().process_frame
		var got := request.get_downloaded_bytes()
		if got != last_bytes:
			last_bytes = got
			last_change = Time.get_ticks_msec()
		elif Time.get_ticks_msec() - last_change > stall_timeout * 1000.0:
			request.cancel_request()
			done.append([HTTPRequest.RESULT_TIMEOUT, 0, PackedStringArray(), PackedByteArray()])
			break
		progress.emit(got, request.get_body_size())
	var result: int = done[0][0]
	_finish(request)
	if _cancelled:
		out.error = "abgebrochen"
		return out
	match result:
		HTTPRequest.RESULT_SUCCESS:
			pass
		HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED:
			out.error = "die Antwort ist größer als %d Bytes" % max_bytes
		HTTPRequest.RESULT_TIMEOUT:
			out.error = "Zeitüberschreitung"
		HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR:
			out.error = "sichere Verbindung fehlgeschlagen (Zertifikat?)"
		HTTPRequest.RESULT_CANT_RESOLVE, HTTPRequest.RESULT_CANT_CONNECT, HTTPRequest.RESULT_CONNECTION_ERROR:
			out.error = "keine Verbindung zum Server"
		HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED:
			out.error = "Weiterleitungen werden nicht verfolgt"
		_:
			out.error = "Übertragung fehlgeschlagen (Code %d)" % result
	if not out.error.is_empty():
		if not to_file.is_empty():
			DirAccess.remove_absolute(to_file)
		return out
	out.code = done[0][1]
	for h in done[0][2]:
		var kv: PackedStringArray = h.split(":", true, 1)
		if kv.size() == 2:
			out.headers[kv[0].strip_edges().to_lower()] = kv[1].strip_edges()
	out.body = done[0][3]
	return out


## Stops every running fetch (they return "abgebrochen").
func cancel() -> void:
	_cancelled = true
	for request in _requests.duplicate():
		request.cancel_request()
		request.request_completed.emit(HTTPRequest.RESULT_CANT_CONNECT, 0, PackedStringArray(), PackedByteArray())


func _finish(request: HTTPRequest) -> void:
	_requests.erase(request)
	request.queue_free()


func _fetch_file(path: String, max_bytes: int, to_file: String, out: Dictionary) -> Dictionary:
	var f := FileAccess.open(path.uri_decode(), FileAccess.READ)
	if f == null:
		out.code = 404
		return out
	if f.get_length() > max_bytes:
		out.error = "die Antwort ist größer als %d Bytes" % max_bytes
		return out
	var data := f.get_buffer(f.get_length())
	out.code = 200
	if to_file.is_empty():
		out.body = data
		return out
	var w := FileAccess.open(to_file, FileAccess.WRITE)
	if w == null:
		out.error = "kann %s nicht schreiben" % to_file
		return out
	w.store_buffer(data)
	progress.emit(data.size(), data.size())
	return out
