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
const FRAME_BUDGET_MS := 8  # reading per frame, so the menu stays smooth

var stall_timeout := STALL_TIMEOUT  # tests shorten it
var frame_budget_ms := FRAME_BUDGET_MS  # several parallel instances share the frame
var _clients: Array[HTTPClient] = []  # running transfers
var _cancelled := false


static func user_agent() -> String:
	return "OmniaBus/" + BusPackage.get_game_version()


## "" if the game may fetch `url`, else the reason.
static func url_problem(url: String) -> String:
	if (url.begins_with("https://") or url.begins_with("http://")) and _split_url(url).has("error"):
		return "ungültige Adresse: %s (%s)" % [ModText.plain(url, 120), _split_url(url).error]
	if url.begins_with("https://") and url.length() > 8:
		return ""
	var local := url.begins_with("file://") \
			or RegEx.create_from_string("^http://(localhost|127\\.0\\.0\\.1)(:[0-9]{1,5})?/").search(url) != null
	if local and dev_urls_allowed():
		return ""
	return "nur https://-Adressen sind erlaubt (%s)" % ModText.plain(url, 120)


## Set by WorldSync when a developer world source was explicitly enabled (--dev-world-source).
static var allow_dev_urls := false


## Local index URLs (file://, http://localhost) are for development: debug builds (the editor),
## OMNIABUS_DEV_MODS=1 or an enabled developer world source (WorldSource).
static func dev_urls_allowed() -> bool:
	return OS.is_debug_build() or OS.get_environment("OMNIABUS_DEV_MODS") == "1" or allow_dev_urls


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
	var target := _split_url(url)
	var client := HTTPClient.new()
	client.blocking_mode_enabled = false
	client.read_chunk_size = 1 << 16
	_clients.append(client)
	var result := await _transfer(client, target, max_bytes, headers, to_file, out)
	client.close()
	_clients.erase(client)
	if _cancelled:
		result = "abgebrochen"
	if not result.is_empty():
		out.error = result
		out.body = PackedByteArray()
		if not to_file.is_empty():
			DirAccess.remove_absolute(to_file)
	return out


## Drives a non-blocking HTTPClient from the main loop: reads as much as is available per frame
## (within frame_budget_ms), so HTTPS downloads are not limited to one TLS record per frame, and
## a stalled server never blocks anything (HTTPRequest's threaded mode blocks in a read; its
## unthreaded mode reads one chunk per frame). Returns "" or the transport error.
func _transfer(client: HTTPClient, t: Dictionary, max_bytes: int, headers: PackedStringArray,
		to_file: String, out: Dictionary) -> String:
	var tls: TLSOptions = TLSOptions.client() if t.tls else null
	if client.connect_to_host(t.host, t.port, tls) != OK:
		return "keine Verbindung zum Server"
	var last_change := Time.get_ticks_msec()
	var stalled := func() -> bool: return Time.get_ticks_msec() - last_change > stall_timeout * 1000.0
	# Connect (DNS, TCP, TLS handshake).
	while client.get_status() in [HTTPClient.STATUS_RESOLVING, HTTPClient.STATUS_CONNECTING]:
		client.poll()
		if _cancelled or stalled.call():
			return "Zeitüberschreitung" if not _cancelled else "abgebrochen"
		await get_tree().process_frame
	match client.get_status():
		HTTPClient.STATUS_CONNECTED:
			pass
		HTTPClient.STATUS_TLS_HANDSHAKE_ERROR:
			return "sichere Verbindung fehlgeschlagen (Zertifikat?)"
		_:
			return "keine Verbindung zum Server"
	var all := PackedStringArray(["User-Agent: " + user_agent(), "Accept: */*", "Connection: close"])
	all.append_array(headers)
	if client.request(HTTPClient.METHOD_GET, t.path, all) != OK:
		return "Anfrage nicht möglich"
	last_change = Time.get_ticks_msec()
	while client.get_status() == HTTPClient.STATUS_REQUESTING:
		client.poll()
		if _cancelled or stalled.call():
			return "Zeitüberschreitung" if not _cancelled else "abgebrochen"
		if client.get_status() == HTTPClient.STATUS_REQUESTING:
			await get_tree().process_frame
	# The headers must have arrived; a server that closes right after a body-less answer (304)
	# leaves the client in CONNECTION_ERROR, which is fine then.
	if not client.has_response():
		return "keine Verbindung zum Server"
	out.code = client.get_response_code()
	var response_headers := client.get_response_headers_as_dictionary()
	for name in response_headers:
		out.headers[str(name).to_lower()] = str(response_headers[name])
	# 1xx, 204 and 304 never have a body (RFC 9112 §6.3), whatever the headers say. Cloudflare
	# answers If-None-Match with a 304 without Content-Length and closes: HTTPClient then waits
	# for a body until the close and ends in CONNECTION_ERROR. (Requests here are always GET.)
	if out.code < 200 or out.code in [204, 304]:
		return ""
	var total := client.get_response_body_length()  # -1 = unknown (chunked)
	if total > max_bytes:
		return "die Antwort ist größer als %d Bytes" % max_bytes
	var file: FileAccess = null
	if not to_file.is_empty() and out.code == 200:
		file = FileAccess.open(to_file, FileAccess.WRITE)
		if file == null:
			return "kann %s nicht schreiben" % to_file
	var got := 0
	var had_body := client.get_status() == HTTPClient.STATUS_BODY
	last_change = Time.get_ticks_msec()
	while client.get_status() == HTTPClient.STATUS_BODY:
		var frame_start := Time.get_ticks_msec()
		while client.get_status() == HTTPClient.STATUS_BODY and Time.get_ticks_msec() - frame_start < frame_budget_ms:
			client.poll()
			if client.get_status() != HTTPClient.STATUS_BODY:
				break
			var chunk := client.read_response_body_chunk()
			if chunk.is_empty():
				break
			got += chunk.size()
			if got > max_bytes:
				return "die Antwort ist größer als %d Bytes" % max_bytes
			if file != null:
				file.store_buffer(chunk)
			elif out.code == 200 or out.body.size() < 4096:
				out.body.append_array(chunk)
			last_change = Time.get_ticks_msec()
		progress.emit(got, total)
		if _cancelled or stalled.call():
			return "Zeitüberschreitung" if not _cancelled else "abgebrochen"
		if client.get_status() == HTTPClient.STATUS_BODY:
			await get_tree().process_frame
	if file != null:
		file.close()
	# Chunked bodies are complete only when the terminating 0-chunk arrived (HTTPClient is then
	# CONNECTED; a cut anywhere, even a clean close or TLS close_notify, leaves DISCONNECTED or an
	# error). Bodies without length or chunking end with the connection (RFC 9112 §6.3): a close
	# seen by read_response_body_chunk() leaves DISCONNECTED, one seen by poll() first (e.g. an
	# empty body) CONNECTION_ERROR — both are the normal end. A cut connection looks the same
	# there, so truncation is undetectable: callers check size/sha256 (CdnFetch counts a short
	# body as a transport error). With a known length the byte count below decides (a server
	# closing after "Content-Length: 0" is fine).
	var chunked: bool = out.headers.get("transfer-encoding", "").to_lower().contains("chunked")
	if had_body and total < 0 and chunked and client.get_status() != HTTPClient.STATUS_CONNECTED:
		return "Übertragung abgebrochen (%d Bytes erhalten)" % got
	if total >= 0 and got != total:
		return "Übertragung abgebrochen (%d von %d Bytes)" % [got, total]
	return ""


## {tls, host, port, path} of an http(s) URL, or {"error"}. The fragment is dropped; user info
## ("user@host") is refused; IPv6 literals in brackets are supported.
static func _split_url(url: String) -> Dictionary:
	var tls := url.begins_with("https://")
	var rest := url.substr(8 if tls else 7).get_slice("#", 0)
	var slash := rest.find("/")
	var authority := rest if slash < 0 else rest.substr(0, slash)
	var path := "/" if slash < 0 else rest.substr(slash)
	if authority.is_empty() or "@" in authority:
		return { "error": "kein oder unzulässiger Host" }
	var host := authority
	var port_text := ""
	if authority.begins_with("["):
		var close := authority.find("]")
		if close < 0:
			return { "error": "kein gültiger IPv6-Host" }
		host = authority.substr(1, close - 1)
		var after := authority.substr(close + 1)
		if not after.is_empty():
			if not after.begins_with(":"):
				return { "error": "kein gültiger IPv6-Host" }
			port_text = after.substr(1)
	elif ":" in authority:
		host = authority.get_slice(":", 0)
		port_text = authority.substr(host.length() + 1)
	var port := 443 if tls else 80
	if not port_text.is_empty():
		if not port_text.is_valid_int() or port_text.to_int() < 1 or port_text.to_int() > 65535:
			return { "error": "ungültiger Port" }
		port = port_text.to_int()
	if host.is_empty():
		return { "error": "kein Host" }
	return { "tls": tls, "host": host, "port": port, "path": path }


## Stops every running fetch (they return "abgebrochen" on their next frame).
func cancel() -> void:
	_cancelled = true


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
