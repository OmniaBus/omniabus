extends "res://tests/framework/test_case.gd"
## TileStore (world/cdn/tile_store.gd): statuses, install + swap rule, recover(), eviction, pins
## and the migration of old region downloads (ADR 0019 §4.1, §4.6, §4.7, §8).

const ROOT := "user://store-test/1"
const A := "14/8842/5674"
const B := "14/8843/5674"
const C := "14/8844/5674"

var store: TileStore


func before_each() -> void:
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://store-test"))
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://tiles"))
	store = TileStore.open(ROOT)


func after_each() -> void:
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://store-test"))
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://tiles"))


## An index entry with one part "tile.json" holding `text` (zstd) and the files for install().
func _version(id: String, v: int, text: String, min_game := "0.1.0") -> Array:
	var stored := text.to_utf8_buffer().compress(FileAccess.COMPRESSION_ZSTD)
	var sha := _sha(stored)
	var entry := {"v": v, "fmt": "0.8", "min_game": min_game, "cc": PackedStringArray(["AT"]), "b": "b1",
		"parts": {"tile.json": {"sha256": sha, "size": stored.size(), "raw_size": text.length()}}}
	var path := store.tmp_path("%s-%d" % [id.replace("/", "_"), v])
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(stored)
	f.close()
	return [entry, {"tile.json": path}]


func _index(entries: Dictionary, retired := {}) -> TileIndex:
	var tiles := {}
	for id: String in entries:
		var e: Dictionary = entries[id].duplicate(true)
		e.cc = Array(e.cc)
		tiles[id] = e
	var r := TileIndex.parse(JSON.stringify({"format": "omniabus-tile-index", "format_version": 1, "major": 1,
		"generation": 1, "retired": retired, "tiles": tiles}).to_utf8_buffer())
	assert_eq(r.error, "", "test index")
	return r.index


func _install(id: String, v: int, text := "") -> Dictionary:
	var ver := _version(id, v, text if text else "%s v%d" % [id, v])
	assert_eq(store.install(id, ver[0], ver[1]), OK, "install %s v%d" % [id, v])
	return ver[0]


static func _sha(bytes: PackedByteArray) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(bytes)
	return ctx.finish().hex_encode()


func test_status_matrix() -> void:
	var a1: Dictionary = _version(A, 1, "a1")[0]
	var b2: Dictionary = _version(B, 2, "b2", "99.0.0")[0]
	assert_eq(store.status(A), TileStore.Status.UNAVAILABLE, "no index, not installed")
	store.index = _index({A: a1, B: b2}, {C: 3})
	assert_eq(store.status(A), TileStore.Status.MISSING)
	assert_eq(store.status(B), TileStore.Status.TOO_NEW, "min_game above the game")
	assert_eq(store.status(C), TileStore.Status.UNAVAILABLE, "retired, not installed")
	_install(A, 1)
	assert_eq(store.status(A), TileStore.Status.CURRENT)
	_install(C, 3)
	assert_eq(store.status(C), TileStore.Status.RETIRED)
	_install(B, 1)
	assert_eq(store.status(B), TileStore.Status.CURRENT, "a newer version for a newer game keeps it CURRENT")
	store.index = _index({A: _version(A, 2, "a2")[0]})
	assert_eq(store.status(A), TileStore.Status.OUTDATED)
	assert_eq(store.installed_version(A), 1)
	assert_eq(store.installed_version("14/1/1"), -1)
	assert_true(store.paths(A).parts["tile.json"].ends_with(A + "/tile.json.zst"))
	assert_true(FileAccess.file_exists(store.paths(A).parts["tile.json"]))


func test_swap_rule_keeps_loaded_tiles() -> void:
	store.index = _index({A: _version(A, 2, "a2")[0]})
	_install(A, 1, "old")
	var old_file := FileAccess.get_file_as_bytes(store.paths(A).parts["tile.json"])
	store.set_scene_set([A])
	_install(A, 2, "new")
	assert_eq(store.status(A), TileStore.Status.PENDING, "a loaded tile gets a pending version")
	assert_eq(store.installed_version(A), 1)
	assert_eq(FileAccess.get_file_as_bytes(store.paths(A).parts["tile.json"]), old_file, "loaded files untouched")
	assert_eq(store.remove([A]), 0, "a loaded tile is never deleted")
	assert_eq(store.promote_pending([A]), [] as Array[String], "still loaded: nothing promoted")
	assert_eq(store.promote_pending([]), [A] as Array[String], "unloaded: promoted")
	assert_eq(store.installed_version(A), 2)
	assert_eq(store.status(A), TileStore.Status.CURRENT)
	# Survives a restart.
	var again := TileStore.open(ROOT)
	assert_eq(again.installed_version(A), 2)


func test_recover_finishes_or_undoes_a_swap() -> void:
	_install(A, 1)
	_install(B, 1)
	var live_a := ProjectSettings.globalize_path(store.tile_dir("tiles", A))
	var live_b := ProjectSettings.globalize_path(store.tile_dir("tiles", B))
	# Crash between the two renames of A: only A.old exists -> put back.
	DirAccess.rename_absolute(live_a, live_a + ".old")
	# Crash after B's second rename: B and B.old exist -> drop the old one.
	DirAccess.make_dir_recursive_absolute(live_b + ".old")
	# A half-written staging dir and a partial download.
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(store.tile_dir("pending", C)) + ".stage")
	FileAccess.open(store.tmp_path("partial"), FileAccess.WRITE).store_string("x")
	var s := TileStore.open(ROOT)
	assert_eq(s.installed_version(A), 1, "A is back")
	assert_true(DirAccess.dir_exists_absolute(live_b) and not DirAccess.dir_exists_absolute(live_b + ".old"))
	assert_false(DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(store.tile_dir("pending", C)) + ".stage"))
	assert_false(FileAccess.file_exists(s.tmp_path("partial")))


func test_eviction_order_and_protection() -> void:
	var ids := ["14/1/1", "14/1/2", "14/1/3", "14/1/4", "14/1/5", "14/1/6"]
	var entries := {}
	for i in ids.size():
		entries[ids[i]] = _install(ids[i], 1, "tile %d %s" % [i, "x".repeat(200)])
	var retired_id := "14/1/6"
	entries.erase(retired_id)
	store.index = _index(entries, {retired_id: 1})
	var each := store.bytes_of(ids[0])
	# LRU: 14/1/1 oldest ... 14/1/5 newest.
	for i in 5:
		store._lru.set_value("used", ids[i], 1000 + i)
	store.pin("line", ["14/1/1"])
	store.set_scene_set(["14/1/2"])
	store.cache_cap_bytes = store.total_bytes() - 2 * each  # two tiles must go
	var freed := store.evict(["14/1/3"])
	assert_true(freed >= 2 * each)
	assert_false(store.is_local(retired_id), "RETIRED first")
	assert_false(store.is_local("14/1/4"), "then the least recently used unprotected one")
	for kept in ["14/1/1", "14/1/2", "14/1/3", "14/1/5"]:
		assert_true(store.is_local(kept), "%s kept (pinned / loaded / protected / newer)" % kept)
	# The session's load/prefetch/corridor tiles are never evicted either.
	store.set_session_tiles(["14/1/5"])
	store.set_scene_set([])
	store.cache_cap_bytes = 1
	store.evict([])
	assert_true(store.is_local("14/1/5"), "session tile kept")
	store.cache_cap_bytes = 0
	assert_eq(store.evict([]), 0, "unlimited")


func test_set_cap_gb() -> void:
	store.set_cap_gb(5.0)
	assert_eq(store.cache_cap_bytes, 5 * TileStore.GB)
	store.set_cap_gb(0.1)
	assert_eq(store.cache_cap_bytes, int(0.5 * TileStore.GB), "at least 0.5 GB")
	store.set_cap_gb(0.0)
	assert_eq(store.cache_cap_bytes, 0, "0 = unlimited")


func test_pins_and_clear() -> void:
	_install(A, 1)
	_install(B, 1)
	store.pin("r1148642", [A], "AT")
	assert_true(store.is_pinned(A))
	assert_eq(store.pinned_lines(), {"r1148642": [A]})
	var b_bytes := store.bytes_of(B)
	assert_eq(store.remove([A, B]), b_bytes, "remove skips the pinned tile")
	assert_true(store.is_local(A))
	assert_false(store.is_local(B))
	_install(B, 1)
	store.clear(true)
	assert_true(store.is_local(A), "pinned tile kept")
	store.clear(false)
	assert_false(store.is_local(A))
	assert_eq(store.pins(), {}, "clear without keep_pins unpins")
	assert_eq(TileStore.open(ROOT).pins(), {}, "pins.json emptied")


func test_adopt_regions() -> void:
	var src := fixture_tile_dir("mini-region")
	var dst := ProjectSettings.globalize_path("user://tiles/linz38")
	_copy_tree(src, dst)
	var m: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(src.path_join("manifest.json")))
	var ids: Array = m.tiles.keys()
	ids.sort()
	assert_eq(store.adopt_regions(), [] as Array[String], "no index yet: nothing adopted")
	assert_true(DirAccess.dir_exists_absolute(dst), "and nothing deleted")
	# Index: tile 0 with identical parts (v 5), tile 1 with a changed part; a third tile unknown.
	var same := _entry_of(m.tiles[ids[0]], 5)
	var changed := _entry_of(m.tiles[ids[1]], 3)
	changed.parts["tile.json"].sha256 = "1".repeat(64)
	store.index = _index({ids[0]: same, ids[1]: changed})
	var adopted := store.adopt_regions()
	adopted.sort()
	assert_eq(adopted.size(), 2)
	assert_eq(store.installed_version(ids[0]), 5, "hashes match: index v")
	assert_eq(store.status(ids[0]), TileStore.Status.CURRENT)
	assert_eq(store.installed_version(ids[1]), 0, "changed: v 0")
	assert_eq(store.status(ids[1]), TileStore.Status.OUTDATED)
	assert_false(DirAccess.dir_exists_absolute(dst), "region dir removed")
	# A region whose tile cannot be adopted (unsafe part name) stays.
	_copy_tree(src, dst)
	var mm: Dictionary = m.duplicate(true)
	var bad: Dictionary = mm.tiles[ids[0]]
	bad.parts["../evil"] = bad.parts["tile.json"]
	var f := FileAccess.open(dst.path_join("manifest.json"), FileAccess.WRITE)
	f.store_string(JSON.stringify(mm))
	f.close()
	store.remove([ids[0], ids[1]])
	assert_eq(store.adopt_regions(), [ids[1]] as Array[String], "the good tile is adopted")
	assert_true(DirAccess.dir_exists_absolute(dst), "the region with the refused tile is kept")
	# The adopted parts are the region's files, readable through paths().
	var p: String = store.paths(ids[1]).parts["tile.json"]
	assert_eq(FileAccess.get_sha256(p), str(m.tiles[ids[1]].parts["tile.json"].sha256))


func _entry_of(t: Dictionary, v: int) -> Dictionary:
	var parts := {}
	for name: String in t.parts:
		parts[name] = {"sha256": t.parts[name].sha256, "size": int(t.parts[name].size), "raw_size": int(t.parts[name].raw_size)}
		if t.parts[name].has("part_version"):
			parts[name].part_version = int(t.parts[name].part_version)
	return {"v": v, "fmt": "0.7", "min_game": "0.1.0", "cc": PackedStringArray(["AT"]), "b": "b1", "parts": parts}


static func _copy_tree(src: String, dst: String) -> void:
	DirAccess.make_dir_recursive_absolute(dst)
	for f in DirAccess.get_files_at(src):
		DirAccess.copy_absolute(src.path_join(f), dst.path_join(f))
	for d in DirAccess.get_directories_at(src):
		_copy_tree(src.path_join(d), dst.path_join(d))
