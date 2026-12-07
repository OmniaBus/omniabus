class_name TileIndex
extends RefCounted
## The global tile index of the world CDN (ADR 0019 §1.2): every built tile with its per-tile
## version `v`, tile format, `min_game`, countries, build id and parts. Two forms, both parsed from
## the first version on (§1.4): one file `index/1/<sha>.tiles.json.zst`, or shards per z8 cell with
## the same format, merged by from_shards(). Strict: a malformed index is refused as a whole (the
## old one stays in use, ADR 0019 §4.2).

const FORMAT := "omniabus-tile-index"
const FORMAT_VERSION := 1
const MAJOR := 1
const MAX_RAW_SIZE := 256 * 1024 * 1024  # decompressed bytes of one index file or shard
const MAX_PART := 256 * 1024 * 1024  # stored bytes of one tile part
const SHARD_Z := 8
const _SHA_RE := "^[0-9a-f]{64}$"
const _PART_RE := "^[a-z0-9][a-z0-9_-]*(\\.[a-z0-9_-]+)*$"
const _CC_RE := "^[A-Z]{2}$"
const _BUILD_RE := "^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$"

## Compiled once at class load (on the main thread); search() is read-only, safe on worker threads.
static var _res := {_SHA_RE: RegEx.create_from_string(_SHA_RE), _PART_RE: RegEx.create_from_string(_PART_RE),
	_CC_RE: RegEx.create_from_string(_CC_RE), _BUILD_RE: RegEx.create_from_string(_BUILD_RE)}

var generation := 0
var is_sharded := false
var builds := {}  # build id -> {importer, sources, inputs}
var _tiles := {}  # "z/x/y" -> entry {v, fmt, min_game, cc, b, parts}
var _retired := {}  # "z/x/y" -> last v


func has(id: String) -> bool:
	return _tiles.has(id)


## The index entry of tile `id` ({} if the index lacks it): {v: int, fmt, min_game, cc:
## PackedStringArray, b, parts: {name: {sha256, size: int, raw_size: int, part_version?: int}}}.
func entry(id: String) -> Dictionary:
	return _tiles.get(id, {})


## Every tile id in the index.
func ids() -> Array[String]:
	var out: Array[String] = []
	out.assign(_tiles.keys())
	return out


## Tile ids at zoom `z` inside `rect` (tile x/y; position inclusive, end exclusive), optionally only
## those carrying one of the country codes `cc`.
func ids_in(rect: Rect2i, cc := [], z := 14) -> Array[String]:
	var out: Array[String] = []
	for id: String in _tiles:
		var t := WorldRegion.parse_tile_id(id)
		if t[0] != z or not rect.has_point(Vector2i(t[1], t[2])):
			continue
		if not cc.is_empty():
			var hit := false
			for c: String in _tiles[id].cc:
				hit = hit or c in cc
			if not hit:
				continue
		out.append(id)
	return out


## The last `v` of a tile retired from the index, 0 if it is not retired.
func retired(id: String) -> int:
	return int(_retired.get(id, 0))


## Every country code that occurs in the index, sorted.
func countries() -> PackedStringArray:
	var seen := {}
	for e: Dictionary in _tiles.values():
		for c: String in e.cc:
			seen[c] = true
	var out := PackedStringArray(seen.keys())
	out.sort()
	return out


## The sum of the stored part sizes of the index entry of `id` (0 if absent).
func bytes_of(id: String) -> int:
	var total := 0
	for p: Dictionary in entry(id).get("parts", {}).values():
		total += int(p.size)
	return total


## {index: TileIndex, error: ""} from a stored (zstd) index file whose reference {sha256, size,
## raw_size} the head gave; the bytes must match it. `cell` = [8, x, y] for a shard (every tile
## must lie in that z8 cell), [] for the single file.
static func decode(stored: PackedByteArray, ref: Dictionary, cell: Array = []) -> Dictionary:
	if stored.size() != int(ref.get("size", -1)) or _sha256(stored) != str(ref.get("sha256", "")):
		return _err("size or sha256 does not match the head")
	var raw_size := LineCatalogue.zstd_content_size(stored)
	if raw_size < 0 or raw_size > MAX_RAW_SIZE or (ref.has("raw_size") and raw_size != int(ref.raw_size)):
		return _err("zstd frame without a plausible content size (%d)" % raw_size)
	var raw := stored.decompress(raw_size, FileAccess.COMPRESSION_ZSTD)
	if raw.size() != raw_size:
		return _err("does not decompress to %d bytes" % raw_size)
	return parse(raw, cell)


## {index, error} from the decompressed JSON.
static func parse(raw: PackedByteArray, cell: Array = []) -> Dictionary:
	var json := JSON.new()
	if json.parse(raw.get_string_from_utf8()) != OK or not json.data is Dictionary:
		return _err("not JSON")
	var d: Dictionary = json.data
	if not _is_str(d.get("format"), FORMAT) or not _is_int(d.get("format_version")) \
			or int(d.format_version) != FORMAT_VERSION or not _is_int(d.get("major")) or int(d.major) != MAJOR:
		return _err("not an %s %d of major %d" % [FORMAT, FORMAT_VERSION, MAJOR])
	if not _is_int(d.get("generation")) or int(d.generation) < 1:
		return _err("generation must be a positive integer")
	var idx := TileIndex.new()
	idx.generation = int(d.generation)
	var builds_v: Variant = d.get("builds", {})
	if not builds_v is Dictionary:
		return _err("builds must be an object")
	idx.builds = builds_v
	var retired_v: Variant = d.get("retired", {})
	if not retired_v is Dictionary:
		return _err("retired must be an object")
	for key: Variant in retired_v:
		if not _tile_ok(str(key), cell) or not _is_int(retired_v[key]) or int(retired_v[key]) < 1:
			return _err("retired entry %s" % str(key).left(32))
		idx._retired[str(key)] = int(retired_v[key])
	var tiles_v: Variant = d.get("tiles")
	if not tiles_v is Dictionary:
		return _err("tiles must be an object")
	for key: Variant in tiles_v:
		var id := str(key)
		if not _tile_ok(id, cell):
			return _err("invalid tile id %s" % id.left(32))
		var e := _entry(tiles_v[key])
		if e.has("error"):
			return _err("tile %s: %s" % [id, e.error])
		idx._tiles[id] = e
	return {"index": idx, "error": ""}


## One index from the parsed shards (ADR 0019 §1.4) at head generation `head_generation`.
static func from_shards(shards: Array, head_generation: int) -> TileIndex:
	var idx := TileIndex.new()
	idx.is_sharded = true
	idx.generation = head_generation
	for s: TileIndex in shards:
		idx._tiles.merge(s._tiles)
		idx._retired.merge(s._retired)
		idx.builds.merge(s.builds)
	return idx


## The z8 cell [8, x, y] of a shard key "8/x/y", or [].
static func shard_cell(key: String) -> Array[int]:
	var t := WorldRegion.parse_tile_id(key)
	if t.is_empty() or t[0] != SHARD_Z:
		return []
	return t


static func _tile_ok(id: String, cell: Array) -> bool:
	var t := WorldRegion.parse_tile_id(id)
	if t.is_empty():
		return false
	if cell.is_empty():
		return true
	return t[0] >= SHARD_Z and t[1] >> (t[0] - SHARD_Z) == cell[1] and t[2] >> (t[0] - SHARD_Z) == cell[2]


static func _entry(v: Variant) -> Dictionary:
	if not v is Dictionary:
		return {"error": "not an object"}
	if not _is_int(v.get("v")) or int(v.v) < 1:
		return {"error": "v must be a positive integer"}
	if not v.get("fmt") is String or str(v.fmt).is_empty():
		return {"error": "fmt must be a string"}
	if not v.get("min_game") is String or not BusPackage.is_version(v.min_game):
		return {"error": "min_game must be a version"}
	var cc := PackedStringArray()
	if not v.get("cc", []) is Array:
		return {"error": "cc must be a list"}
	for c: Variant in v.get("cc", []):
		if not c is String or not _match(_CC_RE, c):
			return {"error": "cc must be ISO country codes"}
		cc.append(c)
	if not v.get("b", "") is String or (not str(v.get("b", "")).is_empty() and not _match(_BUILD_RE, v.b)):
		return {"error": "b must be a build id"}
	if not v.get("parts") is Dictionary or v.parts.is_empty():
		return {"error": "parts must be a non-empty object"}
	var parts := {}
	for name: Variant in v.parts:
		var p: Variant = v.parts[name]
		if not _match(_PART_RE, str(name)) or not p is Dictionary or not p.get("sha256") is String \
				or not _match(_SHA_RE, p.sha256) or not _is_int(p.get("size")) or int(p.size) < 0 \
				or int(p.size) > MAX_PART or not _is_int(p.get("raw_size")) or int(p.raw_size) < 0:
			return {"error": "part %s needs sha256, size and raw_size" % str(name).left(32)}
		var part := {"sha256": p.sha256, "size": int(p.size), "raw_size": int(p.raw_size)}
		if p.has("part_version"):
			if not _is_int(p.part_version) or int(p.part_version) < 1:
				return {"error": "part %s has an invalid part_version" % name}
			part.part_version = int(p.part_version)
		parts[str(name)] = part
	return {"v": int(v.v), "fmt": v.fmt, "min_game": v.min_game, "cc": cc, "b": str(v.get("b", "")), "parts": parts}


static func _sha256(bytes: PackedByteArray) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(bytes)
	return ctx.finish().hex_encode()


static func _err(message: String) -> Dictionary:
	return {"index": null, "error": message}


static func _is_str(v: Variant, s: String) -> bool:
	return v is String and v == s


static func _is_int(v: Variant) -> bool:
	return (v is int or v is float) and float(v) == floorf(float(v)) and absf(float(v)) < 1e15


static func _match(pattern: String, text: String) -> bool:
	return _regex(pattern).search(text) != null


static func _regex(pattern: String) -> RegEx:
	return _res[pattern]
