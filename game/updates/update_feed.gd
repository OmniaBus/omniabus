class_name UpdateFeed
## Reads the signed update files (ADR 0021 §4/§5, written by tools/release/feed.py). Pure: bytes in,
## Dictionary out, {"error": one of the constants} if they must not be used. Everything in a file
## counts as hostile until its signature is checked.

const SCHEMA := 1
const CHANNELS: Array[String] = ["test", "stable"]
const RELEASES := "https://github.com/OmniaBus/omniabus/releases/"
const BACKUP := "backup"
const MAX_BYTES := 65536

## Not one of our files at all: an error page, a captive portal, a cut download.
const GARBAGE := "garbage"
## Ours perhaps, but not provably: signed by no key this game accepts, or a newer format.
const UNTRUSTED := "untrusted"


## The payload of an envelope {"payload": base64, "sigs": [{"key", "sig"}]} signed by one of
## `keys` (id -> public PEM), or {"error"}.
static func open(bytes: PackedByteArray, keys: Dictionary) -> Dictionary:
	var outer := _json(bytes)
	if not outer.get("payload") is String or not outer.get("sigs") is Array:
		return {"error": GARBAGE}
	var payload := Marshalls.base64_to_raw(outer.payload) if _is_base64(outer.payload) else PackedByteArray()
	if payload.is_empty():
		return {"error": GARBAGE}
	var hashing := HashingContext.new()
	hashing.start(HashingContext.HASH_SHA256)
	hashing.update(payload)
	var digest := hashing.finish()
	for s: Variant in outer.sigs.slice(0, 8):
		if not s is Dictionary or not s.get("key") is String or not s.get("sig") is String \
				or not keys.has(s.key) or not _is_base64(s.sig):
			continue
		var key := CryptoKey.new()
		if key.load_from_string(keys[s.key], true) == OK \
				and Crypto.new().verify(HashingContext.HASH_SHA256, digest, Marshalls.base64_to_raw(s.sig), key):
			var d := _json(payload)
			return d if not d.is_empty() else {"error": GARBAGE}
	return {"error": UNTRUSTED}


## {number: int, keys: {channel: {id: PEM}}} of a key list signed by the backup key.
static func read_keys(bytes: PackedByteArray, backup_pem: String) -> Dictionary:
	var d := open(bytes, {BACKUP: backup_pem})
	if d.has("error"):
		return d
	if not _is_count(d.get("schema")) or int(d.schema) != SCHEMA:
		return {"error": UNTRUSTED}
	if not _is_count(d.get("number")) or not d.get("keys") is Dictionary:
		return {"error": GARBAGE}
	var out := {"number": int(d.number), "keys": {}}
	for channel in CHANNELS:
		var keys := {}
		var list: Variant = d.keys.get(channel)
		for k: Variant in list if list is Array else []:
			if k is Dictionary and k.get("id") is String and k.get("pem") is String:
				keys[k.id] = k.pem
		out.keys[channel] = keys
	return out


## {channel, version, build: int, notes, page} of the feed of `channel`, signed by one of `keys`.
static func read_feed(bytes: PackedByteArray, keys: Dictionary, channel: String) -> Dictionary:
	var d := open(bytes, keys)
	if d.has("error"):
		return d
	if not _is_count(d.get("schema")) or int(d.schema) != SCHEMA:
		return {"error": UNTRUSTED}
	if d.get("channel") != channel or not _is_count(d.get("build")) or not d.get("version") is String \
			or not d.get("notes") is String or not d.get("page") is String or not is_release_page(d.page):
		return {"error": GARBAGE}
	return {"channel": channel, "version": ModText.plain(d.version, 40), "build": int(d.build),
		"notes": ModText.plain(d.notes, 4000, true), "page": d.page}


## The game opens nothing but pages of our own releases.
static func is_release_page(url: String) -> bool:
	return RegEx.create_from_string("^%stag/[A-Za-z0-9.-]{1,40}$" % RELEASES.replace(".", "\\.")).search(url) != null


static func _json(bytes: PackedByteArray) -> Dictionary:
	var json := JSON.new()
	if bytes.is_empty() or bytes.size() > MAX_BYTES or json.parse(bytes.get_string_from_utf8()) != OK or not json.data is Dictionary:
		return {}
	return json.data


## Whole number from 1 up, exact in a double.
static func _is_count(v: Variant) -> bool:
	return (v is float or v is int) and v >= 1 and v < 9.0e15 and v == floorf(v)


## base64_to_raw logs an engine error for anything else.
static func _is_base64(s: String) -> bool:
	return s.length() % 4 == 0 and RegEx.create_from_string("^[A-Za-z0-9+/]+={0,2}$").search(s) != null
