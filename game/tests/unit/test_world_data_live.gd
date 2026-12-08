extends "res://tests/framework/test_case.gd"
## WorldData.Live (menu/world_data.gd) maps the WP2 data layer API (cdn-client contract: string
## tile ids "14/x/y", TileStore.Status enum, pins(), offline_warning) onto the menus' API. Checked
## against a stand-in WorldSync that implements exactly that published API.


class MockStore extends RefCounted:
	var status_of := {"14/1/2": 1, "14/2/2": 5}  # OUTDATED, RETIRED
	var pin_map := {}
	var cache_cap_bytes := 0
	func status(id: String) -> int: return status_of.get(id, 3)  # MISSING
	func installed_version(id: String) -> int: return 2 if status_of.has(id) else -1
	func is_pinned(id: String) -> bool: return pin_map.values().any(func(p): return p.has(id))
	func pins() -> Dictionary: return pin_map
	func pin(line: String, tiles: Array) -> void: pin_map[line] = tiles
	func unpin(line: String) -> void: pin_map.erase(line)
	func bytes_of(_id: String) -> int: return 1000
	func installed_ids() -> Array: return status_of.keys()


class MockIndex extends RefCounted:
	func has(id: String) -> bool: return id in ["14/1/2", "14/1/3"]
	func entry(_id: String) -> Dictionary:
		return {"v": 3, "cc": ["AT"], "parts": {"terrain.bin": {"size": 700}, "tile.json": {"size": 300}}}
	func ids_in(rect: Rect2i, _cc := []) -> Array:
		return ["14/1/2", "14/1/3"].filter(func(id): return rect.has_point(Vector2i(int(id.split("/")[1]), int(id.split("/")[2]))))


class MockDownloader extends Node:
	signal tile_ready(id: String)
	signal tile_failed(id: String, reason: String)
	signal idle
	var wanted := []
	func want(ids: Array, priority: int) -> void: wanted.append([ids, priority])
	func progress() -> Dictionary: return {"tiles": 0, "bytes": 0, "total_bytes": 0}


class MockSync extends Node:
	signal synced
	signal failed(reason: String)
	signal offline_warning(last_sync: int)
	signal local_loaded
	var s := MockStore.new()
	var i := MockIndex.new()
	var d := MockDownloader.new()
	var syncs := 0
	func _ready() -> void: add_child(d)
	func state() -> Dictionary:
		return {"source": "dev", "base_url": "file:///tmp/cdn/", "generation": 2, "generated": "x", "last_sync": 0,
			"online": false, "error": "offline", "has_data": true, "syncing": false, "min_game_blocked": true}
	func sync() -> Dictionary:
		syncs += 1
		return state()
	func store() -> Object: return s
	func index() -> Object: return i
	func downloader() -> Object: return d
	func catalogue_countries() -> PackedStringArray: return PackedStringArray(["AT"])


func test_live_maps_the_wp2_api() -> void:
	var ws: MockSync = add_to_tree(MockSync.new())
	var w := WorldData.Live.new(ws)
	var st := w.state()
	assert_true(st.dev, "developer source")
	assert_eq(st.source, "file:///tmp/cdn/")
	assert_true(st.update_game, "min_game_blocked → update notice")
	assert_eq(w.tile_status(Vector2i(1, 2)), "outdated")
	assert_eq(w.tile_status(Vector2i(2, 2)), "retired")
	assert_eq(w.tile_status(Vector2i(9, 9)), "missing")
	var info := w.tile_info(Vector2i(1, 2))
	assert_eq(info.size, 1000, "sum of the part sizes")
	assert_eq(info.v, 3)
	assert_eq(info.installed_v, 2)
	assert_eq(w.tile_info(Vector2i(9, 9)).installed_v, 0, "-1 (not installed) → 0")
	var ids := w.tiles_in(Rect2i(0, 0, 4, 4))
	assert_true(ids.has(Vector2i(1, 3)) and ids.has(Vector2i(2, 2)), "index tiles + installed retired tiles: %s" % [ids])
	assert_eq(w.countries(), PackedStringArray(["AT"]))
	assert_eq(w.country_extent("AT"), Rect2i(1, 2, 1, 2))
	w.pin_line("r1", [Vector2i(1, 2)])
	assert_eq(ws.s.pin_map, {"r1": ["14/1/2"]}, "pins with string ids")
	assert_true(w.is_pinned("r1"))
	assert_true(w.tile_info(Vector2i(1, 2)).pinned)
	assert_eq(w.pinned_bytes(), 1000)
	assert_eq(ws.d.wanted.back(), [["14/1/2"], 3], "pinned tiles download in the background")
	w.download([Vector2i(1, 3)])
	assert_eq(ws.d.wanted.back(), [["14/1/3"], 0], "a menu download is PRIO_LOAD")
	w.unpin_line("r1")
	assert_false(w.is_pinned("r1"))
	w.sync()
	assert_eq(ws.syncs, 1)
	var got := []
	w.tile_ready.connect(func(id): got.append(id))
	w.failed.connect(func(r): got.append(r))
	ws.d.tile_ready.emit("14/1/3")
	ws.offline_warning.emit(0)
	assert_eq(got, [Vector2i(1, 3), "offline"], "signals forwarded with Vector2i ids")
	var seen := []
	w.synced.connect(func(): seen.append("synced"))
	w.changed.connect(func(): seen.append("changed"))
	ws.local_loaded.emit()
	assert_eq(seen, ["changed"], "a local load is no sync (the error screen must not close on it)")
	w.apply_settings({"world_cache_gb": 2.0, "world_countries": []})
	assert_eq(ws.s.cache_cap_bytes, 2 * 1024 * 1024 * 1024, "the cache limit reaches the store")
	w.apply_settings({"world_cache_gb": 0.0, "world_countries": []})
	assert_true(ws.s.cache_cap_bytes > 1 << 60, "unlimited")


func after_each() -> void:
	WorldData.override = null
	WorldData._live = null  # the next test binds afresh


func test_current_adapts_the_real_world_sync() -> void:
	WorldData.override = null
	var ws: Node = tree.root.get_node_or_null("WorldSync")
	assert_true(ws != null, "WP2's WorldSync autoload runs")
	var w := WorldData.current()
	assert_true(w is WorldData.Live, "the menus use the data layer")
	var st := w.state()
	for k in ["source", "dev", "generation", "last_sync", "online", "error", "has_data", "syncing", "update_game"]:
		assert_true(st.has(k), "state has %s" % k)
	assert_true(w.tile_status(Vector2i(8842, 5674)) in WorldData.STATUSES)
	assert_true(w.disk_usage().has("tiles"))
	assert_true(w.has_overview() is bool)
	w.apply_settings({"world_cache_gb": 0.0, "world_countries": []})
	assert_eq(ws.store().cache_cap_bytes, 0, "unlimited through TileStore.set_cap_gb")
	w.apply_settings({"world_cache_gb": 5.0, "world_countries": []})
	assert_eq(ws.store().cache_cap_bytes, 5 * 1024 * 1024 * 1024)
