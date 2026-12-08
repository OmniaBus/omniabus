class_name WorldSource
## Where world data comes from (ADR 0019 §4.1): the official CDN, or a developer source — a local
## directory (or http://localhost) laid out exactly like the CDN, with the same hashing and
## verification. The developer source is named by OMNIABUS_WORLD_SOURCE=<url> or the command-line
## flag --world-source=<url>; it is honoured only in debug builds, or in release builds together
## with the flag --dev-world-source. It replaces OMNIABUS_TILE, OMNIABUS_CDN_URL and
## OMNIABUS_CATALOGUE. A developer source has its own cache root, so its data and its generation
## mark never mix with the CDN cache.

const CDN_URL := "https://cdn.omniabus.org/"
const MAJOR := 1
const CDN_ROOT := "user://world/1"
const DEV_ROOT := "user://world-dev"  # + /<first 12 hex of sha256(url)>/1
const ENV := "OMNIABUS_WORLD_SOURCE"
const FLAG := "--world-source="
const DEV_FLAG := "--dev-world-source"


## {url (ends with "/"), dev: bool, root (user:// cache root of this source), note (why a
## requested developer source was ignored, else "")}.
static func configured() -> Dictionary:
	var requested := OS.get_environment(ENV).strip_edges()
	var args := OS.get_cmdline_args() + OS.get_cmdline_user_args()
	for a in args:
		if a.begins_with(FLAG):
			requested = a.substr(FLAG.length()).strip_edges()
	if requested.is_empty():
		return {"url": CDN_URL, "dev": false, "root": CDN_ROOT, "note": ""}
	if not (OS.is_debug_build() or DEV_FLAG in args):
		return {"url": CDN_URL, "dev": false, "root": CDN_ROOT,
			"note": "developer world source %s ignored: release build without %s" % [requested, DEV_FLAG]}
	var url := requested if requested.ends_with("/") else requested + "/"
	if not (url.begins_with("file:///") or url.begins_with("https://")
			or RegEx.create_from_string("^http://(localhost|127\\.0\\.0\\.1)(:[0-9]{1,5})?/").search(url) != null):
		return {"url": CDN_URL, "dev": false, "root": CDN_ROOT,
			"note": "developer world source %s ignored: only file:///, https:// and http://localhost" % requested}
	return {"url": url, "dev": true, "root": dev_root(url), "note": ""}


## The cache root of the developer source `url`.
static func dev_root(url: String) -> String:
	return DEV_ROOT.path_join(url.sha256_text().left(12)).path_join(str(MAJOR))


## Base URL of every world request.
static func base_url() -> String:
	return configured().url


static func cache_root() -> String:
	return configured().root


static func is_dev() -> bool:
	return configured().dev
