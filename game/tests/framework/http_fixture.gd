extends Node
## A tiny HTTP/1.1 server on 127.0.0.1 for the mod browser tests (runs in the main loop; add it
## to the tree). Routes: path -> {"code", "body" (PackedByteArray or String), "etag"}; requests
## with a matching If-None-Match get 304; {"hang": true} accepts the connection and never answers; {"raw": bytes} sends a complete
## hand-made response (broken bodies). `bare_304` answers 304 like Cloudflare does: no
## Content-Length, "Connection: close", then the connection drops. Every request is recorded in `requests`
## ({"path", "headers": {lowercase name: value}}).

var routes := {}
var requests: Array[Dictionary] = []
var port := 0
var bare_304 := false
var _server := TCPServer.new()
var _conns: Array = []  # [StreamPeerTCP, received, unsent answer or null]


## Starts listening on a free port; returns the base URL "http://127.0.0.1:<port>".
func start() -> String:
	var err := _server.listen(0, "127.0.0.1")
	assert(err == OK)
	port = _server.get_local_port()
	return "http://127.0.0.1:%d" % port


func stop() -> void:
	_server.stop()
	for c in _conns:
		c[0].disconnect_from_host()
	_conns.clear()


func _exit_tree() -> void:
	stop()


func _process(_delta: float) -> void:
	while _server.is_listening() and _server.is_connection_available():
		_conns.append([_server.take_connection(), PackedByteArray(), null])
	for c in _conns.duplicate():
		var peer: StreamPeerTCP = c[0]
		peer.poll()
		if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			_conns.erase(c)
			continue
		if c[2] == null:
			var n := peer.get_available_bytes()
			if n > 0:
				c[1].append_array(peer.get_data(n)[1])
			var text: String = c[1].get_string_from_ascii()
			if "\r\n\r\n" in text:
				c[2] = _answer(text)
		if c[2] is String:
			continue  # a "hang" route: accepted, never answered
		if c[2] != null:
			# Non-blocking: the client may stop reading (size cap) and this runs on the main loop.
			var sent: Array = peer.put_partial_data(c[2])
			if sent[0] != OK:
				_conns.erase(c)
				continue
			c[2] = c[2].slice(sent[1])
			if c[2].is_empty():
				peer.disconnect_from_host()
				_conns.erase(c)


func _answer(text: String) -> Variant:
	var lines := text.split("\r\n")
	var path := lines[0].get_slice(" ", 1)
	var headers := {}
	for line in lines.slice(1):
		var kv := line.split(":", true, 1)
		if kv.size() == 2:
			headers[kv[0].strip_edges().to_lower()] = kv[1].strip_edges()
	requests.append({ "path": path, "headers": headers })
	if routes.get(path, {}).get("hang", false):
		return "hang"
	var route: Dictionary = routes.get(path, { "code": 404, "body": "not found" })
	if route.has("raw"):
		return route.raw.to_ascii_buffer() if route.raw is String else route.raw  # sent as is, then closed
	var body: PackedByteArray = route.body.to_utf8_buffer() if route.body is String else route.body
	var code: int = route.code
	var extra := ""
	if route.has("etag"):
		extra = "ETag: %s\r\n" % route.etag
		if headers.get("if-none-match", "") == route.etag:
			code = 304
			body = PackedByteArray()
	if code == 304 and bare_304:
		return ("HTTP/1.1 304 Not Modified\r\nConnection: close\r\n%s\r\n" % extra).to_ascii_buffer()
	var head := "HTTP/1.1 %d X\r\nContent-Length: %d\r\nConnection: close\r\n%s\r\n" % [code, body.size(), extra]
	return head.to_ascii_buffer() + body
