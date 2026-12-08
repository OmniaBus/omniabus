extends RefCounted
## A mini world CDN (ADR 0019 §1) written by the tests themselves: head latest/index-1.json, the
## tile index (single file or shards), tile parts, catalogue, attribution — content-addressed and
## hashed exactly like the real one. Tiles come from a committed fixture region (its parts are
## copied verbatim) or are made up (add_tile). publish() writes the tree into `dir` (served via
## file:// as a developer source); routes() gives the same tree for tests/framework/http_fixture.gd.
## The importer's mini-CDN generator (work package 1) replaces this once it exists.

const CATALOGUE_DIR := "../tests/fixtures/catalogue/linz"

var dir := ""  # absolute
var generation := 1
var min_game := "0.1.0"
var sharded := false
var with_catalogue := true
var tiles := {}  # id -> index entry
var retired := {}
var objects := {}  # CDN path -> bytes (parts)
var head_extra := {}


func _init(directory: String) -> void:
	dir = directory


## Adds every tile of the fixture region `name` (tests/fixtures/tiles/<name>) at version `v`.
func add_region(region_dir: String, v := 1, cc := ["AT"]) -> void:
	var m: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(region_dir.path_join("manifest.json")))
	for id: String in m.tiles:
		var t: Dictionary = m.tiles[id]
		var parts := {}
		for name: String in t.parts:
			var p: Dictionary = t.parts[name]
			var bytes := FileAccess.get_file_as_bytes(region_dir.path_join(id).path_join(p.file))
			parts[name] = {"sha256": p.sha256, "size": int(p.size), "raw_size": int(p.raw_size)}
			if p.has("part_version"):
				parts[name].part_version = int(p.part_version)
			objects["tiles/1/%s/%s.%s.zst" % [id, p.sha256, name]] = bytes
		tiles[id] = {"v": v, "fmt": str(t.format_version), "min_game": "0.1.0", "cc": cc, "b": "b-test", "parts": parts}


## Adds a made-up tile: `parts` {name: raw bytes} (zstd-compressed here).
func add_tile(id: String, v: int, parts: Dictionary, tile_min_game := "0.1.0", cc := ["AT"]) -> void:
	var entry := {}
	for name: String in parts:
		var raw: PackedByteArray = parts[name]
		var stored := raw.compress(FileAccess.COMPRESSION_ZSTD)
		var sha := sha256(stored)
		entry[name] = {"sha256": sha, "size": stored.size(), "raw_size": raw.size()}
		objects["tiles/1/%s/%s.%s.zst" % [id, sha, name]] = stored
	tiles[id] = {"v": v, "fmt": "0.8", "min_game": tile_min_game, "cc": cc, "b": "b-test", "parts": entry}


## Every object of the tree: CDN path -> bytes.
func build() -> Dictionary:
	var out := objects.duplicate()
	var head := {"format": "omniabus-world-head", "format_version": 1, "major": 1, "generation": generation,
		"generated": "2026-12-08T03:00:00Z", "min_game": min_game}
	if sharded:
		var cells := {}
		for id: String in tiles:
			var t := WorldRegion.parse_tile_id(id)
			var key := "8/%d/%d" % [t[1] >> (t[0] - 8), t[2] >> (t[0] - 8)]
			if not cells.has(key):
				cells[key] = {}
			cells[key][id] = tiles[id]
		head.shards = {}
		for key: String in cells:
			var stored := _index_bytes(cells[key], {})
			var sha := sha256(stored)
			out["index/1/shards/%s/%s.json.zst" % [key, sha]] = stored
			head.shards[key] = {"sha256": sha, "size": stored.size(), "raw_size": _raw_size, "generation": generation}
	else:
		var stored := _index_bytes(tiles, retired)
		var sha := sha256(stored)
		out["index/1/%s.tiles.json.zst" % sha] = stored
		head.tiles = {"sha256": sha, "size": stored.size(), "raw_size": _raw_size}
	var attribution := JSON.stringify({"format": "attribution-v0", "texts": ["Synthetic test data"]}).to_utf8_buffer()
	out["attribution/%s.json" % sha256(attribution)] = attribution
	head.attribution = {"sha256": sha256(attribution), "size": attribution.size()}
	if with_catalogue:
		var cat := ProjectSettings.globalize_path("res://").path_join(CATALOGUE_DIR).simplify_path()
		var index := FileAccess.get_file_as_bytes(cat.path_join("index.json"))
		out["catalogue/0/%s.index.json" % sha256(index)] = index
		head.catalogue = {"sha256": sha256(index), "size": index.size()}
		for c: Dictionary in JSON.parse_string(index.get_string_from_utf8()).countries:
			out["catalogue/0/" + c.file] = FileAccess.get_file_as_bytes(cat.path_join(c.file))
	head.merge(head_extra, true)
	out["latest/index-1.json"] = JSON.stringify(head).to_utf8_buffer()
	return out


## Writes the tree into `dir` (replacing it); returns the file:// base URL.
func publish() -> String:
	PackageArchive.remove_tree(dir)
	var tree := build()
	for path: String in tree:
		var file := dir.path_join(path)
		DirAccess.make_dir_recursive_absolute(file.get_base_dir())
		var f := FileAccess.open(file, FileAccess.WRITE)
		f.store_buffer(tree[path])
	return "file://" + dir + "/"


## The tree as http_fixture routes ("/" + path -> {code, body}); the head gets `etag`.
func routes(etag := "") -> Dictionary:
	var out := {}
	var tree := build()
	for path: String in tree:
		out["/" + path] = {"code": 200, "body": tree[path]}
	if not etag.is_empty():
		out["/latest/index-1.json"].etag = etag
	return out


var _raw_size := 0


func _index_bytes(t: Dictionary, r: Dictionary) -> PackedByteArray:
	var raw := JSON.stringify({"format": "omniabus-tile-index", "format_version": 1, "major": 1,
		"generation": generation, "builds": {"b-test": {"importer": "test", "sources": "sources/world/1/b/b-test/"}},
		"retired": r, "tiles": t}, "", true).to_utf8_buffer()
	_raw_size = raw.size()
	return raw.compress(FileAccess.COMPRESSION_ZSTD)


static func sha256(bytes: PackedByteArray) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(bytes)
	return ctx.finish().hex_encode()
