class_name ModIndex
## The compact mod index (ADR 0015 section 6, docs/formats/mod-index-v0/index.schema.json):
## strict validation, the offline cache and the refresh with ETag / If-None-Match.
## Phase 1: HTTPS from cdn-mods.omniabus.org only, no signature (ADR 0016).

const DEFAULT_URL := "https://cdn-mods.omniabus.org/v0/index.json"
const MAX_BYTES := 16 * 1024 * 1024
const CACHE_DIR := "user://mods"
const CACHE_FILE := "user://mods/index.json"
const CACHE_META := "user://mods/index.cfg"  # url, etag, fetched (Unix seconds) of the cached index
const MAX_DEPENDENCIES := 64
const MAX_REQUIREMENT := 64
const MAX_WITHDRAWN_REASON := 500
const _ID_RE := "^[a-z0-9_-]+(\\.[a-z0-9_-]+)+$"
const _SHA_RE := "^[0-9a-f]{64}$"
const _FORMAT_RE := "^(0|[1-9][0-9]{0,3})\\.(0|[1-9][0-9]{0,3})$"
const _TIMESTAMP_RE := "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"
const _INDEX_VERSION_RE := "^0\\.[0-9]+$"
const _VERSION_KEYS := ["sha256", "size", "manifest_sha256", "format_version", "name", "type", "kind",
		"license", "authors", "description", "homepage", "game_version", "dependencies", "yanked",
		"withdrawn", "withdrawn_reason"]
const _STRING_KEYS := ["name", "type", "kind", "license", "description", "homepage", "game_version",
		"withdrawn_reason"]

static var _re := {}


## The index URL in use: the settings override (debug builds / OMNIABUS_DEV_MODS=1) or the
## official one.
static func url_from_settings(settings: Dictionary) -> String:
	var override := String(settings.get("mods_index_url", "")).strip_edges()
	# Another index bypasses the mod-index review: development only.
	return override if not override.is_empty() and ModHttp.dev_urls_allowed() else DEFAULT_URL


## Where the archive with this sha256 lives: next to the index, in packages/ (content-addressed).
static func archive_url(index_url: String, sha256: String) -> String:
	return index_url.get_base_dir().path_join("packages").path_join(sha256 + ".zip")


## Parses and validates index JSON. Returns {"index": {...}} (sizes and release as int) or
## {"error": "..."}. Any schema violation refuses the whole index; unknown top-level keys are
## ignored (later 0.x versions add keys, e.g. `expires` in phase 2).
static func parse(text: String) -> Dictionary:
	var json := JSON.new()
	if json.parse(text) != OK:
		return { "error": "not valid JSON (line %d: %s)" % [json.get_error_line(), json.get_error_message()] }
	var root = json.data
	if not root is Dictionary:
		return { "error": "the index must be a JSON object" }
	for key in ["index_version", "release", "generated", "packages"]:
		if not root.has(key):
			return { "error": "missing key \"%s\"" % key }
	if not root.index_version is String or not _match(_INDEX_VERSION_RE, root.index_version):
		return { "error": "index_version %s is not supported (this game reads 0.x)" % JSON.stringify(root.index_version) }
	var release = _integer(root.release)
	if release == null or release < 1:
		return { "error": "release must be a positive integer" }
	if not root.generated is String or not _match(_TIMESTAMP_RE, root.generated):
		return { "error": "generated must be a UTC timestamp YYYY-MM-DDTHH:MM:SSZ" }
	if not root.packages is Dictionary:
		return { "error": "packages must be an object" }
	var packages := {}
	for id in root.packages:
		var problem := _check_id(id)
		if not problem.is_empty():
			return { "error": "package %s: %s" % [JSON.stringify(id), problem] }
		var pkg = root.packages[id]
		if not pkg is Dictionary or pkg.keys() != ["versions"] or not pkg.versions is Dictionary:
			return { "error": "%s: must be {\"versions\": {...}}" % id }
		var versions := {}
		for version in pkg.versions:
			if not version is String or version.length() > 64 or not BusPackage.is_version(version):
				return { "error": "%s: %s is not a semantic version (no +build)" % [id, JSON.stringify(version)] }
			var checked := _check_version(pkg.versions[version])
			if checked.has("error"):
				return { "error": "%s %s: %s" % [id, version, checked.error] }
			versions[version] = checked.entry
		packages[id] = { "versions": versions }
	return { "index": { "index_version": root.index_version, "release": release,
			"generated": root.generated, "packages": packages } }


static func _check_version(v) -> Dictionary:
	if not v is Dictionary:
		return { "error": "must be an object" }
	for key in v:
		if key not in _VERSION_KEYS:
			return { "error": "unknown key \"%s\"" % key }
	for key in ["sha256", "size", "manifest_sha256", "format_version"]:
		if not v.has(key):
			return { "error": "missing key \"%s\"" % key }
	for key in ["sha256", "manifest_sha256"]:
		if not v[key] is String or not _match(_SHA_RE, v[key]):
			return { "error": "%s must be 64 lowercase hex digits" % key }
	var size = _integer(v.size)
	if size == null or size < 1:
		return { "error": "size must be a positive integer" }
	if not v.format_version is String or not _match(_FORMAT_RE, v.format_version):
		return { "error": "format_version must be \"MAJOR.MINOR\"" }
	for key in _STRING_KEYS:
		if v.has(key) and not v[key] is String:
			return { "error": "%s must be a string" % key }
	var entry: Dictionary = v.duplicate(true)
	entry.size = size
	if v.has("withdrawn"):
		if v.withdrawn != true:
			return { "error": "withdrawn must be true" }
		if not v.has("withdrawn_reason") or v.size() > 6:
			return { "error": "a withdrawn version has only the hashes, size, format_version and withdrawn_reason" }
		if v.withdrawn_reason.length() > MAX_WITHDRAWN_REASON:
			return { "error": "withdrawn_reason longer than %d characters" % MAX_WITHDRAWN_REASON }
		return { "entry": entry }
	if v.has("withdrawn_reason"):
		return { "error": "withdrawn_reason without withdrawn" }
	for key in ["name", "type", "license", "authors", "dependencies"]:
		if not v.has(key):
			return { "error": "missing key \"%s\"" % key }
	if v.has("yanked") and v.yanked != true:
		return { "error": "yanked must be true" }
	if not v.authors is Array or v.authors.any(func(a): return not a is String):
		return { "error": "authors must be an array of strings" }
	if not v.dependencies is Dictionary or v.dependencies.size() > MAX_DEPENDENCIES:
		return { "error": "dependencies must be an object with at most %d entries" % MAX_DEPENDENCIES }
	for dep in v.dependencies:
		var problem := _check_id(dep)
		if not problem.is_empty():
			return { "error": "dependency %s: %s" % [JSON.stringify(dep), problem] }
		var req = v.dependencies[dep]
		if not req is String or req.is_empty() or req.length() > MAX_REQUIREMENT or not BusPackage.is_requirement(req):
			return { "error": "dependency %s: %s is not a version requirement" % [dep, JSON.stringify(req)] }
	if v.has("game_version") and not BusPackage.is_requirement(v.game_version):
		return { "error": "game_version %s is not a version requirement" % JSON.stringify(v.game_version) }
	return { "entry": entry }


static func _check_id(id) -> String:
	if not id is String or id.length() < 3 or id.length() > 128 or not _match(_ID_RE, id):
		return "not a package id (<publisher>.<name>, lowercase)"
	return ""


## JSON numbers arrive as float: an exact integer (below 2^53) as int, else null.
static func _integer(v) -> Variant:
	if v is int:
		return v
	if v is float and is_finite(v) and v == floorf(v) and absf(v) < 9007199254740992.0:
		return int(v)
	return null


static func _match(pattern: String, text: String) -> bool:
	if not _re.has(pattern):
		_re[pattern] = RegEx.create_from_string(pattern)
	return _re[pattern].search(text) != null


## The cached index: {"index", "url", "etag", "fetched"} or {} if there is none (or it is invalid).
static func load_cache() -> Dictionary:
	var meta := ConfigFile.new()
	if meta.load(CACHE_META) != OK or not FileAccess.file_exists(CACHE_FILE):
		return {}
	var f := FileAccess.open(CACHE_FILE, FileAccess.READ)
	if f == null or f.get_length() > MAX_BYTES:
		return {}
	var parsed := parse(f.get_as_text())
	if parsed.has("error"):
		push_warning("Ignoring the cached mod index: " + parsed.error)
		return {}
	return { "index": parsed.index, "url": str(meta.get_value("index", "url", "")),
			"etag": str(meta.get_value("index", "etag", "")), "fetched": int(meta.get_value("index", "fetched", 0)) }


static func save_cache(text: String, url: String, etag: String) -> Error:
	DirAccess.make_dir_recursive_absolute(CACHE_DIR)
	# Write next to the cache and rename: a crash never leaves half an index behind.
	var tmp := CACHE_FILE + ".tmp"
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_string(text)
	f.close()
	var err := DirAccess.rename_absolute(ProjectSettings.globalize_path(tmp), ProjectSettings.globalize_path(CACHE_FILE))
	if err != OK:
		return err
	return _save_meta(url, etag)


## Downloads the index (if allowed) and falls back to the cache. Returns
## {"index": Dictionary or null, "source": "network" | "cache" | "none", "warning": String}.
## A downloaded index with a lower `release` than the cached one is ignored (no rollback).
static func refresh(http: ModHttp, url: String, allow_network: bool) -> Dictionary:
	var cache := load_cache()
	if not cache.is_empty() and cache.url != url:
		cache = {}  # another index (URL override): never mix them
	var cached_result := func(warning: String) -> Dictionary:
		if cache.is_empty():
			return { "index": null, "source": "none", "warning": warning }
		return { "index": cache.index, "source": "cache", "warning": warning, "fetched": cache.fetched }
	if not allow_network:
		return cached_result.call("Netzwerkzugriff ist in den Einstellungen ausgeschaltet.")
	var headers := PackedStringArray()
	if not cache.is_empty() and not cache.etag.is_empty():
		headers.append("If-None-Match: " + cache.etag)
	var r := await http.fetch(url, MAX_BYTES, headers)
	if not r.error.is_empty():
		return cached_result.call("Index nicht erreichbar: " + r.error)
	if r.code == 304 and not cache.is_empty():
		_save_meta(url, cache.etag)
		return { "index": cache.index, "source": "network", "warning": "", "fetched": int(Time.get_unix_time_from_system()) }
	if r.code != 200:
		return cached_result.call("Index nicht erreichbar: HTTP %d" % r.code)
	var text: String = r.body.get_string_from_utf8()
	var parsed := parse(text)
	if parsed.has("error"):
		return cached_result.call("Der heruntergeladene Index ist ungültig: " + parsed.error)
	if not cache.is_empty() and parsed.index.release < cache.index.release:
		return cached_result.call("Der heruntergeladene Index ist älter als der gespeicherte und wird ignoriert.")
	var err := save_cache(text, url, r.headers.get("etag", ""))
	if err != OK:
		push_warning("Cannot cache the mod index: " + error_string(err))
	return { "index": parsed.index, "source": "network", "warning": "", "fetched": int(Time.get_unix_time_from_system()) }


static func _save_meta(url: String, etag: String) -> Error:
	var meta := ConfigFile.new()
	meta.set_value("index", "url", url)
	meta.set_value("index", "etag", etag)
	meta.set_value("index", "fetched", int(Time.get_unix_time_from_system()))
	return meta.save(CACHE_META)
