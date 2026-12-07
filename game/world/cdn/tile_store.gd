class_name TileStore
extends RefCounted
## The local tile cache of one world source (ADR 0019 §4.1, §4.6, §4.7):
##   <root>/tiles/<z>/<x>/<y>/   installed version: entry.json (the index entry it came from) +
##                               <part>.zst verbatim (verified again whenever a part is read)
##   <root>/pending/<z>/<x>/<y>/ a verified newer version waiting for the swap rule
##   <root>/tmp/                 downloads in progress (cleared by recover())
##   <root>/pins.json            offline lines {line id: {cc, tiles: [...], pinned: unix s}}
##   <root>/lru.cfg              last use per tile (unix seconds)
## SWAP RULE: a tile in the loaded scene set (set_scene_set / promote_pending(loaded)) is never
## replaced or deleted; a newer version waits in pending/ and is promoted once the tile is not
## loaded. Every swap is two renames (tiles → .old, pending → tiles), finished or undone by
## recover() after a crash.

enum Status { CURRENT, OUTDATED, PENDING, MISSING, TOO_NEW, RETIRED, UNAVAILABLE }

const ENTRY := "entry.json"
const OLD_SUFFIX := ".old"
const STAGE_SUFFIX := ".stage"
const GB := 1024 * 1024 * 1024
const MIN_CAP_GB := 0.5

var root := ""  # user:// path
var index: TileIndex  # set by WorldSync after each good sync (null: nothing known online)
var game_version := ""
## Bytes the tiles and pending versions may use; <= 0 = unlimited (setting world_cache_gb).
var cache_cap_bytes := 5 * GB
var _installed := {}  # id -> {v, bytes, entry}
var _pending := {}  # id -> {v, bytes, entry}
var _scene_set := {}  # ids of the loaded scene set (TileWorld)
var _session := {}  # load + prefetch + corridor of a running session (TileWorld): never evicted
var _lru_dirty := false
const _PART_RE := "^[a-z0-9][a-z0-9_-]*(\\.[a-z0-9_-]+)*$"
var _pins := {}
var _pinned_tiles := {}  # id -> true (union of all pins)
var _lru := ConfigFile.new()


## The store in `dir` (created if needed); scans what is installed.
static func open(dir: String) -> TileStore:
	var s := TileStore.new()
	s.root = dir
	s.game_version = BusPackage.get_game_version()
	DirAccess.make_dir_recursive_absolute(s._abs("tiles"))
	s.recover()
	s.rescan()
	return s


## Re-reads the installed and pending versions, pins and LRU marks from disk.
func rescan() -> void:
	_installed = _scan("tiles")
	_pending = _scan("pending")
	_lru = ConfigFile.new()
	_lru.load(root.path_join("lru.cfg"))
	_pins = {}
	var pins_path := root.path_join("pins.json")
	var parsed: Variant = _read_json(pins_path)
	if parsed is Dictionary:
		for line: Variant in parsed:
			if parsed[line] is Dictionary and parsed[line].get("tiles") is Array:
				_pins[str(line)] = parsed[line]
	_rebuild_pinned()


## Finishes or undoes swaps a crash interrupted and drops unfinished downloads.
func recover() -> void:
	for base in ["tiles", "pending"]:
		for dir in _leaf_dirs(base, true):
			if dir.ends_with(OLD_SUFFIX):
				var target := dir.trim_suffix(OLD_SUFFIX)
				if DirAccess.dir_exists_absolute(target):
					PackageArchive.remove_tree(dir)  # the new version made it in: drop the old one
				else:
					DirAccess.rename_absolute(dir, target)  # crashed between the renames: put it back
			elif dir.ends_with(STAGE_SUFFIX):
				PackageArchive.remove_tree(dir)
	PackageArchive.remove_tree(_abs("tmp"))
	DirAccess.make_dir_recursive_absolute(_abs("tmp"))


## Status of tile `id` for this game (ADR 0019 §4.9).
func status(id: String) -> Status:
	var inst: Dictionary = _installed.get(id, {})
	var e: Dictionary = index.entry(id) if index != null else {}
	if not inst.is_empty():
		var target := int(e.get("v", 0)) if not e.is_empty() and loadable(e) else -1
		if _pending.has(id) and int(_pending[id].v) >= target:
			return Status.PENDING
		if e.is_empty() and index != null and index.retired(id) > 0:
			return Status.RETIRED
		if target > int(inst.v):
			return Status.OUTDATED
		return Status.CURRENT
	if not e.is_empty():
		return Status.MISSING if loadable(e) else Status.TOO_NEW
	return Status.UNAVAILABLE


## Whether this game can load a tile with index entry `e` (its min_game).
func loadable(e: Dictionary) -> bool:
	return BusPackage.version_matches(">=" + str(e.get("min_game", "0.0.0")), game_version)


## Whether a tile is usable for play right now (installed in some version).
func is_local(id: String) -> bool:
	return _installed.has(id)


## The installed version `v` of `id`, -1 if not installed (0 = adopted, outdated).
func installed_version(id: String) -> int:
	return int(_installed[id].v) if _installed.has(id) else -1


## The index entry the installed version came from ({} if not installed).
func installed_entry(id: String) -> Dictionary:
	return _installed.get(id, {}).get("entry", {})


## The waiting pending version's entry ({} if none).
func pending_entry(id: String) -> Dictionary:
	return _pending.get(id, {}).get("entry", {})


func installed_ids() -> Array[String]:
	var out: Array[String] = []
	out.assign(_installed.keys())
	return out


## {dir, entry, parts: {name: path}} of the installed version, {} if not installed.
func paths(id: String) -> Dictionary:
	if not _installed.has(id):
		return {}
	var dir := tile_dir("tiles", id)
	var parts := {}
	for name: String in _installed[id].entry.get("parts", {}):
		parts[name] = dir.path_join(name + ".zst")
	return {"dir": dir, "entry": dir.path_join(ENTRY), "parts": parts}


## Stored bytes of the installed version (plus a pending one) of `id`.
func bytes_of(id: String) -> int:
	return int(_installed.get(id, {}).get("bytes", 0)) + int(_pending.get(id, {}).get("bytes", 0))


## Bytes of all installed and pending tiles.
func total_bytes() -> int:
	var total := 0
	for i: Dictionary in _installed.values():
		total += int(i.bytes)
	for p: Dictionary in _pending.values():
		total += int(p.bytes)
	return total


## {tiles, pending} stored bytes.
func usage() -> Dictionary:
	var t := 0
	var p := 0
	for i: Dictionary in _installed.values():
		t += int(i.bytes)
	for i: Dictionary in _pending.values():
		p += int(i.bytes)
	return {"tiles": t, "pending": p}


# --- Installing -------------------------------------------------------------------------------

## A fresh path in tmp/ for a download.
func tmp_path(name: String) -> String:
	DirAccess.make_dir_recursive_absolute(_abs("tmp"))
	return _abs("tmp").path_join(name)


## A local file holding the part with this sha256 (installed or pending version of `id`), or "".
func local_part(id: String, part: String, sha256: String) -> String:
	for which in [["pending", _pending], ["tiles", _installed]]:
		var info: Dictionary = which[1].get(id, {})
		var p: Variant = info.get("entry", {}).get("parts", {}).get(part)
		if p is Dictionary and p.get("sha256") == sha256:
			return ProjectSettings.globalize_path(tile_dir(which[0], id).path_join(part + ".zst"))
	return ""


## Installs a verified version of `id`: `entry` is its index entry, `files` {part name: absolute
## path of the verified file} — moved, not copied. It goes to pending/ and is promoted at once
## unless the tile is in the loaded scene set. Returns OK or the error.
func install(id: String, entry: Dictionary, files: Dictionary) -> Error:
	var target := ProjectSettings.globalize_path(tile_dir("pending", id))
	var stage := target + STAGE_SUFFIX
	PackageArchive.remove_tree(stage)
	var err := DirAccess.make_dir_recursive_absolute(stage)
	if err != OK:
		return err
	for name: String in files:
		err = DirAccess.rename_absolute(files[name], stage.path_join(name + ".zst"))
		if err != OK:
			PackageArchive.remove_tree(stage)
			return err
	var f := FileAccess.open(stage.path_join(ENTRY), FileAccess.WRITE)
	if f == null:
		PackageArchive.remove_tree(stage)
		return FileAccess.get_open_error()
	f.store_string(JSON.stringify(_entry_json(entry), "", true))
	f.close()
	PackageArchive.remove_tree(target)
	err = DirAccess.rename_absolute(stage, target)
	if err != OK:
		PackageArchive.remove_tree(stage)
		return err
	_pending[id] = {"v": int(entry.v), "bytes": _bytes(entry), "entry": entry}
	used(id)
	if not _scene_set.has(id):
		return _promote(id)
	return OK


## The load, prefetch and corridor tiles of the running session (ADR 0019 §4.7): never evicted.
func set_session_tiles(ids: Array) -> void:
	_session = {}
	for id: String in ids:
		_session[id] = true


## The loaded scene set (TileWorld): these tiles are never replaced or deleted.
func set_scene_set(loaded: Array) -> void:
	_scene_set = {}
	for id: String in loaded:
		_scene_set[id] = true


## Promotes every pending version whose tile is not in `loaded` (the loaded scene set, which is
## also remembered for later installs). Returns the promoted ids.
func promote_pending(loaded: Array) -> Array[String]:
	set_scene_set(loaded)
	var out: Array[String] = []
	for id: String in _pending.keys():
		if not _scene_set.has(id) and _promote(id) == OK:
			out.append(id)
	return out


func _promote(id: String) -> Error:
	var pend := ProjectSettings.globalize_path(tile_dir("pending", id))
	var live := ProjectSettings.globalize_path(tile_dir("tiles", id))
	var old := live + OLD_SUFFIX
	DirAccess.make_dir_recursive_absolute(live.get_base_dir())
	if DirAccess.dir_exists_absolute(live):
		PackageArchive.remove_tree(old)
		var err := DirAccess.rename_absolute(live, old)
		if err != OK:
			return err
	var err := DirAccess.rename_absolute(pend, live)
	if err != OK:
		if DirAccess.dir_exists_absolute(old):
			DirAccess.rename_absolute(old, live)
		return err
	PackageArchive.remove_tree(old)
	_installed[id] = _pending[id]
	_pending.erase(id)
	return OK


## Deletes the tiles `ids` (installed and pending versions), except loaded and pinned ones (the map
## menu's "Entfernen"). Returns the freed bytes.
func remove(ids: Array) -> int:
	var freed := 0
	for id: String in ids:
		if not _pinned_tiles.has(id):
			freed += _remove(id)
	flush()
	return freed


func _remove(id: String) -> int:
	if _scene_set.has(id):
		return 0
	var freed := bytes_of(id)
	PackageArchive.remove_tree(ProjectSettings.globalize_path(tile_dir("tiles", id)))
	PackageArchive.remove_tree(ProjectSettings.globalize_path(tile_dir("pending", id)))
	_installed.erase(id)
	_pending.erase(id)
	if _lru.has_section_key("used", id):
		_lru.erase_section_key("used", id)
		_lru_dirty = true
	return freed


# --- LRU, cap, pins ---------------------------------------------------------------------------

## Marks `id` as used now (loaded or downloaded).
func used(id: String) -> void:
	_lru.set_value("used", id, int(Time.get_unix_time_from_system()))
	_lru_dirty = true
	flush()


## Writes lru.cfg if anything changed since the last write.
func flush() -> void:
	if _lru_dirty:
		_lru_dirty = false
		_save_lru()


func last_used(id: String) -> int:
	return int(_lru.get_value("used", id, 0))


## Sets the cap from the setting world_cache_gb (<= 0 = unlimited, else at least 0.5 GB).
func set_cap_gb(gb: float) -> void:
	cache_cap_bytes = 0 if gb <= 0.0 else int(maxf(gb, MIN_CAP_GB) * GB)


## Evicts tiles until the store fits the cap with `need_bytes` to spare: RETIRED tiles first, then
## the least recently used. Never the loaded scene set, `protect` (load/prefetch/corridor of a
## session), tiles with a pending version, or pinned tiles. Returns the freed bytes.
func evict(protect: Array, need_bytes := 0) -> int:
	if cache_cap_bytes <= 0:
		return 0
	var over := total_bytes() + need_bytes - cache_cap_bytes
	if over <= 0:
		return 0
	var keep := {}
	for id: String in protect:
		keep[id] = true
	var candidates: Array = []
	for id: String in _installed:
		if keep.has(id) or _session.has(id) or _scene_set.has(id) or _pending.has(id) or _pinned_tiles.has(id):
			continue
		candidates.append([0 if status(id) == Status.RETIRED else 1, last_used(id), id])
	candidates.sort()
	var freed := 0
	for c: Array in candidates:
		if freed >= over:
			break
		freed += _remove(c[2])
	flush()
	return freed


## Pins the tiles of line `line_id` against eviction ("make line available offline").
func pin(line_id: String, tiles: Array, cc := "") -> void:
	_pins[line_id] = {"cc": cc, "tiles": tiles.duplicate(), "pinned": int(Time.get_unix_time_from_system())}
	_save_pins()


func unpin(line_id: String) -> void:
	if _pins.erase(line_id):
		_save_pins()


func pins() -> Dictionary:
	return _pins.duplicate(true)


## {line id: [tile ids]} of the offline lines.
func pinned_lines() -> Dictionary:
	var out := {}
	for line: String in _pins:
		out[line] = _pins[line].tiles.duplicate()
	return out


func is_pinned(id: String) -> bool:
	return _pinned_tiles.has(id)


## Stored bytes of all pinned tiles (installed or pending).
func pinned_bytes() -> int:
	var total := 0
	for id: String in _pinned_tiles:
		total += bytes_of(id)
	return total


## Deletes every tile, pending version and partial download; with `keep_pins` the pinned tiles
## stay, else the pins go too (pins.json emptied). Loaded tiles are never touched (the menus call
## this only outside a world scene).
func clear(keep_pins: bool) -> void:
	if not keep_pins:
		_pins = {}
		_save_pins()
	for id: String in _installed.keys() + _pending.keys():
		if keep_pins and _pinned_tiles.has(id):
			continue
		_remove(id)
	flush()
	PackageArchive.remove_tree(_abs("tmp"))
	DirAccess.make_dir_recursive_absolute(_abs("tmp"))


# --- Migration (ADR 0019 §8) ------------------------------------------------------------------

## Moves every tile of the old region dirs `user://tiles/*/manifest.json` that the index lists into
## this store: with the index entry's `v` if every part hash matches, else with v = 0 (outdated but
## playable). Tiles the index does not list are deleted, then the region dir. Does nothing without
## an index (offline before the first sync). Returns the adopted ids.
func adopt_regions(regions_root := "user://tiles") -> Array[String]:
	var out: Array[String] = []
	if index == null:
		return out
	var base := ProjectSettings.globalize_path(regions_root)
	var d := DirAccess.open(base)
	if d == null:
		return out
	for sub in d.get_directories():
		var dir := base.path_join(sub)
		if sub.ends_with(".new") or sub.ends_with(".prev") or not FileAccess.file_exists(dir.path_join("manifest.json")):
			continue
		var m: Variant = _read_json(dir.path_join("manifest.json"))
		if not m is Dictionary or not m.get("tiles") is Dictionary:
			continue
		var complete := true  # every listed tile adopted, already installed or not in the index
		for key: Variant in m.tiles:
			var id := str(key)
			var t: Variant = m.tiles[key]
			if WorldRegion.parse_tile_id(id).is_empty() or not index.has(id) or _installed.has(id):
				continue
			if not t is Dictionary or not t.get("parts") is Dictionary or _adopt(id, t, dir.path_join(id)) != OK:
				complete = false
				push_warning("TileStore: could not adopt tile %s from %s" % [id, dir])
				continue
			out.append(id)
		if complete:
			PackageArchive.remove_tree(dir)
	return out


func _adopt(id: String, region_tile: Dictionary, src: String) -> Error:
	var e := index.entry(id)
	var parts := {}
	var same: bool = region_tile.parts.size() == e.parts.size()
	for name: Variant in region_tile.parts:
		var p: Variant = region_tile.parts[name]
		if not p is Dictionary or not p.get("sha256") is String \
				or not RegEx.create_from_string(_PART_RE).search(str(name)):
			return ERR_INVALID_DATA
		parts[str(name)] = {"sha256": str(p.sha256).to_lower(), "size": int(p.get("size", 0)),
			"raw_size": int(p.get("raw_size", 0))}
		if p.has("part_version"):
			parts[str(name)].part_version = int(p.part_version)
		same = same and e.parts.has(name) and e.parts[name].sha256 == parts[str(name)].sha256
	var entry := e.duplicate(true) if same else {"v": 0, "fmt": str(region_tile.get("format_version", e.fmt)),
		"min_game": e.min_game, "cc": e.cc, "b": "", "parts": parts}
	var files := {}
	for name: String in parts:
		var path := src.path_join(name + ".zst")
		if not FileAccess.file_exists(path):
			return ERR_FILE_NOT_FOUND
		files[name] = path
	return install(id, entry, files)


# --- Helpers ----------------------------------------------------------------------------------

## user:// path of tile `id` under `base` ("tiles" or "pending").
func tile_dir(base: String, id: String) -> String:
	return root.path_join(base).path_join(id)


func _abs(rel: String) -> String:
	return ProjectSettings.globalize_path(root.path_join(rel))


## Parsed JSON of a file, null if it is missing or broken (no engine error).
static func _read_json(path: String) -> Variant:
	if not FileAccess.file_exists(path):
		return null
	var json := JSON.new()
	return json.data if json.parse(FileAccess.get_file_as_string(path)) == OK else null


static func _bytes(entry: Dictionary) -> int:
	var total := 0
	for p: Dictionary in entry.get("parts", {}).values():
		total += int(p.get("size", 0))
	return total


static func _entry_json(entry: Dictionary) -> Dictionary:
	var out := entry.duplicate(true)
	out.cc = Array(entry.get("cc", PackedStringArray()))
	return out


## id -> {v, bytes, entry} of every <base>/z/x/y with a readable entry.json; broken dirs are removed.
func _scan(base: String) -> Dictionary:
	var out := {}
	for dir in _leaf_dirs(base, false):
		var rel := dir.trim_prefix(_abs(base) + "/")
		var id := rel
		var parsed: Variant = _read_json(dir.path_join(ENTRY))
		if WorldRegion.parse_tile_id(id).is_empty() or not parsed is Dictionary or not parsed.get("parts") is Dictionary \
				or not (parsed.get("v") is float or parsed.get("v") is int):
			push_warning("TileStore: dropping unreadable %s" % dir)
			PackageArchive.remove_tree(dir)
			continue
		var e: Dictionary = parsed
		e.v = int(e.v)
		e.cc = PackedStringArray(e.get("cc", []))
		for p: Dictionary in e.parts.values():
			p.size = int(p.get("size", 0))
			p.raw_size = int(p.get("raw_size", 0))
			if p.has("part_version"):
				p.part_version = int(p.part_version)
		out[id] = {"v": e.v, "bytes": _bytes(e), "entry": e}
	return out


## Absolute paths of the <base>/z/x/y tile dirs, or with `special` only the *.old / *.stage ones.
func _leaf_dirs(base: String, special_only: bool) -> PackedStringArray:
	var out := PackedStringArray()
	var b := _abs(base)
	if not DirAccess.dir_exists_absolute(b):
		return out
	for z in DirAccess.get_directories_at(b):
		for x in DirAccess.get_directories_at(b.path_join(z)):
			for y in DirAccess.get_directories_at(b.path_join(z).path_join(x)):
				var special := y.ends_with(OLD_SUFFIX) or y.ends_with(STAGE_SUFFIX)
				if special == special_only:
					out.append(b.path_join(z).path_join(x).path_join(y))
	return out


func _rebuild_pinned() -> void:
	_pinned_tiles = {}
	for p: Dictionary in _pins.values():
		for id: Variant in p.tiles:
			_pinned_tiles[str(id)] = true


func _save_pins() -> void:
	_rebuild_pinned()
	var f := FileAccess.open(root.path_join("pins.json"), FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(_pins, "", true))


func _save_lru() -> void:
	_lru.save(root.path_join("lru.cfg"))
