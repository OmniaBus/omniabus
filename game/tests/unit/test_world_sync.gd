extends "res://tests/framework/test_case.gd"
## WorldSync + TileDownloader (world/cdn/): start sync, offline rules, rollback, min_game, ETag,
## shards, downloads with sha256, the swap rule, and LineAvailability — against a mini CDN written
## by tests/framework/cdn_fixture.gd, read through the developer source (file://) or the local HTTP
## fixture (ADR 0019 §4).

const CdnFixture := preload("res://tests/framework/cdn_fixture.gd")
const Http := preload("res://tests/framework/http_fixture.gd")
const WorldSyncScript := preload("res://world/cdn/world_sync.gd")
const ROOT := "user://sync-test/1"
const T0 := "18/141475/90765"
const T1 := "18/141476/90765"

var cdn: CdnFixture
var src_dir := ""


func before_each() -> void:
	_clean()
	src_dir = ProjectSettings.globalize_path("user://cdn-src")
	cdn = CdnFixture.new(src_dir)
	cdn.add_region(fixture_tile_dir("mini-region"))


func after_each() -> void:
	_clean()


func _clean() -> void:
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://sync-test"))
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://cdn-src"))


func _sync_node(url: String) -> Node:
	var s: Node = add_to_tree(WorldSyncScript.new())
	s.configure({"url": url, "dev": true, "root": ROOT, "note": ""})
	s.set_backoff(0.01)
	return s


## Counts the signals a WorldSync emits during `sync()`.
func _sync(s: Node) -> Dictionary:
	var seen := {"synced": 0, "failed": [], "offline": 0, "update": 0}
	var on_synced := func(): seen.synced += 1
	var on_failed := func(reason: String): seen.failed.append(reason)
	var on_offline := func(_t: int): seen.offline += 1
	var on_update := func(): seen.update += 1
	s.synced.connect(on_synced)
	s.failed.connect(on_failed)
	s.offline_warning.connect(on_offline)
	s.update_required.connect(on_update)
	seen.state = await s.sync()
	s.synced.disconnect(on_synced)
	s.failed.disconnect(on_failed)
	s.offline_warning.disconnect(on_offline)
	s.update_required.disconnect(on_update)
	return seen


## Downloads `ids` and waits until the downloader is idle; returns {ready: [...], failed: {id: reason}}.
func _download(s: Node, ids: Array) -> Dictionary:
	var d: TileDownloader = s.downloader()
	var out := {"ready": [], "failed": {}}
	var on_ready := func(id: String): out.ready.append(id)
	var on_failed := func(id: String, reason: String): out.failed[id] = reason
	d.tile_ready.connect(on_ready)
	d.tile_failed.connect(on_failed)
	d.want(ids, TileDownloader.PRIO_LOAD)
	var until := Time.get_ticks_msec() + 20000
	await tree.process_frame
	while d.busy() and Time.get_ticks_msec() < until:
		await tree.process_frame
	d.tile_ready.disconnect(on_ready)
	d.tile_failed.disconnect(on_failed)
	return out


func test_first_sync_and_download_through_the_developer_source() -> void:
	var s := _sync_node(cdn.publish())
	assert_eq(s.state().has_data, false)
	var r := await _sync(s)
	assert_eq(r.synced, 1, "synced: %s" % [r])
	assert_eq(r.state.source, "dev")
	assert_eq(r.state.generation, 1)
	assert_true(r.state.online)
	assert_true(r.state.last_sync > 0)
	var idx: TileIndex = s.index()
	assert_eq(idx.ids().size(), 2)
	var store: TileStore = s.store()
	assert_eq(store.status(T0), TileStore.Status.MISSING)
	# The catalogue is readable through LineCatalogue.
	var cat := LineCatalogue.new(s.catalogue())
	assert_eq(await cat.load_index(), "")
	assert_false((await cat.country("AT")).is_empty(), "country file cached")
	# Tiles.
	var d := await _download(s, [T0, T1])
	assert_eq(d.failed, {})
	assert_eq(d.ready.size(), 2)
	assert_eq(store.status(T0), TileStore.Status.CURRENT)
	assert_true(s.has_data())
	var part: String = store.paths(T1).parts["terrain.bin"]
	assert_eq(FileAccess.get_sha256(part), str(idx.entry(T1).parts["terrain.bin"].sha256))
	assert_true(s.disk_usage().tiles > 0)
	assert_true(s.disk_usage().index > 0)
	assert_true(s.disk_usage().catalogue > 0)
	# The local state survives a restart without network.
	var again := _sync_node("file:///nonexistent/")
	assert_eq(again.index(), null, "the local index is decoded on a worker thread")
	assert_false(again.is_local_ready())
	await again.local_loaded
	assert_true(again.is_local_ready())
	assert_eq(again.index().generation, 1)
	assert_true(again.has_data())


func test_new_generation_updates_only_changed_parts() -> void:
	var server: Node = add_to_tree(Http.new())
	var base: String = server.start() + "/"
	server.routes = cdn.routes("\"g1\"")
	var s := _sync_node(base)
	await _sync(s)
	await _download(s, [T0, T1])
	# Generation 2: T0 v2 with a new tile.json, everything else unchanged.
	cdn.generation = 2
	var e: Dictionary = cdn.tiles[T0]
	var raw := "{\"changed\":true}".to_utf8_buffer()
	var stored := raw.compress(FileAccess.COMPRESSION_ZSTD)
	e.parts["tile.json"] = {"sha256": CdnFixture.sha256(stored), "size": stored.size(), "raw_size": raw.size()}
	e.v = 2
	cdn.objects["tiles/1/%s/%s.tile.json.zst" % [T0, e.parts["tile.json"].sha256]] = stored
	server.routes = cdn.routes("\"g2\"")
	server.requests.clear()
	var r := await _sync(s)
	assert_eq(r.state.generation, 2)
	assert_eq(server.requests[0].headers.get("if-none-match", ""), "\"g1\"", "conditional head request")
	var store: TileStore = s.store()
	assert_eq(store.status(T0), TileStore.Status.OUTDATED)
	assert_eq(store.status(T1), TileStore.Status.CURRENT)
	server.requests.clear()
	var d := await _download(s, [T0, T1])
	assert_eq(d.ready, [T0])
	var tile_requests: Array = server.requests.filter(func(q: Dictionary) -> bool: return q.path.begins_with("/tiles/"))
	assert_eq(tile_requests.size(), 1, "only the changed part is downloaded: %s" % [tile_requests])
	assert_eq(store.installed_version(T0), 2)
	# Unchanged head: 304, nothing else fetched.
	server.requests.clear()
	r = await _sync(s)
	assert_eq(r.synced, 1)
	assert_eq(server.requests.size(), 1, "one conditional request")


func test_bare_304_is_unchanged_and_online() -> void:
	# The real CDN (Cloudflare) answers the conditional head request with a 304 without
	# Content-Length and closes the connection; that is "no change", not "offline".
	var server: Node = add_to_tree(Http.new())
	var base: String = server.start() + "/"
	server.routes = cdn.routes("\"g1\"")
	server.bare_304 = true
	var s := _sync_node(base)
	await _sync(s)
	await _download(s, [T0])
	server.requests.clear()
	var r := await _sync(s)
	assert_eq(server.requests[0].headers.get("if-none-match", ""), "\"g1\"", "conditional head request")
	assert_eq(r.synced, 1)
	assert_eq(r.offline, 0, "no offline warning")
	assert_true(r.state.online, "online after a 304")
	assert_eq(r.state.error, "")


func test_short_body_without_length_is_a_transport_error() -> void:
	# Without Content-Length any close ends the body (ModHttp), so a cut shows only in the size.
	var server: Node = add_to_tree(Http.new())
	var base: String = server.start() + "/"
	server.routes["/obj"] = {"raw": "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\nhel"}
	var f: CdnFetch = add_to_tree(CdnFetch.new())
	f.base_url = base
	f.backoff = 0.01
	var ref := {"size": 5, "sha256": CdnFixture.sha256("hello".to_utf8_buffer())}
	var r: Dictionary = await f.fetch_verified("obj", ref, 100)
	assert_true(r.get("transport", false), "short body: transport error (%s)" % r.get("error", ""))
	var to_file := ProjectSettings.globalize_path("user://sync-test-obj.tmp")
	r = await f.fetch_verified_file("obj", ref, to_file)
	assert_true(r.get("transport", false), "short file: transport error (%s)" % r.get("error", ""))
	assert_false(FileAccess.file_exists(to_file), "the cut file is removed")
	server.routes["/obj"] = {"raw": "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\nhellx"}
	r = await f.fetch_verified("obj", ref, 100)
	assert_false(r.get("transport", true), "full size, wrong hash: not a transport error")


func test_swap_rule_parks_a_loaded_tile_in_pending() -> void:
	var s := _sync_node(cdn.publish())
	await _sync(s)
	await _download(s, [T0])
	cdn.generation = 2
	cdn.tiles[T0].v = 2
	var raw := "{}".to_utf8_buffer()
	var stored := raw.compress(FileAccess.COMPRESSION_ZSTD)
	cdn.tiles[T0].parts["tile.json"] = {"sha256": CdnFixture.sha256(stored), "size": stored.size(), "raw_size": raw.size()}
	cdn.objects["tiles/1/%s/%s.tile.json.zst" % [T0, CdnFixture.sha256(stored)]] = stored
	cdn.publish()
	await _sync(s)
	var store: TileStore = s.store()
	store.set_scene_set([T0])
	var loaded_file := FileAccess.get_file_as_bytes(store.paths(T0).parts["tile.json"])
	var d := await _download(s, [T0])
	assert_eq(d.ready, [T0])
	assert_eq(store.status(T0), TileStore.Status.PENDING)
	assert_eq(FileAccess.get_file_as_bytes(store.paths(T0).parts["tile.json"]), loaded_file, "loaded version untouched")
	store.promote_pending([])
	assert_eq(store.installed_version(T0), 2)


func test_rollback_is_no_change_and_min_game_keeps_local_data() -> void:
	cdn.generation = 3
	var s := _sync_node(cdn.publish())
	await _sync(s)
	await _download(s, [T0])
	cdn.generation = 2
	cdn.publish()
	var r := await _sync(s)
	assert_eq(r.synced, 1, "a stale head is silent")
	assert_eq(s.index().generation, 3, "and changes nothing")
	cdn.generation = 4
	cdn.min_game = "99.0.0"
	cdn.publish()
	r = await _sync(s)
	assert_eq(r.update, 1, "update_required")
	assert_eq(r.synced, 1, "installed data plays")
	assert_true(r.state.min_game_blocked)
	assert_eq(s.index().generation, 3, "head not adopted")
	# Without local data it is an error.
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://sync-test"))
	var fresh := _sync_node(cdn.publish())
	r = await _sync(fresh)
	assert_eq(r.failed.size(), 1)


func test_offline_rules() -> void:
	var url := cdn.publish()
	var s := _sync_node(url)
	await _sync(s)
	var r := await _sync(_sync_node("file:///nonexistent/"))
	assert_eq(r.failed.size(), 1, "offline, head + index but no installed tile: error (%s)" % [r])
	await _download(s, [T0])
	PackageArchive.remove_tree(src_dir)
	r = await _sync(s)
	assert_eq(r.offline, 1, "local head + data: warning")
	assert_eq(r.failed.size(), 0)
	assert_true(s.has_data())
	assert_false(r.state.error.is_empty())
	# No connection at all (closed port): offline flag set.
	var server: Node = add_to_tree(Http.new())
	var base: String = server.start() + "/"
	server.stop()
	s.queue_free()
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://sync-test"))
	var lone := _sync_node(base)
	r = await _sync(lone)
	assert_eq(r.failed.size(), 1)
	assert_true(lone.is_offline())


## has_data() (ADR 0019 §4.2): after a good sync in this run the head + index are the data (tiles
## come on demand); else (not synced yet, offline, game too old) it needs an installed tile as
## well; never without a local index.
func test_has_data_in_the_three_states() -> void:
	# Fresh profile, offline: nothing.
	var none := _sync_node("file:///nonexistent/")
	var r := await _sync(none)
	assert_false(none.has_data(), "offline + no index")
	assert_eq(r.failed.size(), 1)
	none.queue_free()
	# Fresh profile, first sync OK, no tile installed: data.
	var s := _sync_node(cdn.publish())
	r = await _sync(s)
	assert_eq(r.synced, 1)
	assert_true(s.store().installed_ids().is_empty())
	assert_true(s.has_data(), "fresh + synced")
	assert_true(r.state.has_data)
	# A restart reads the local head + index; without a tile that is no data until a sync succeeds
	# (main_menu.check_data() then syncs even within RECHECK_S).
	var restart := _sync_node("file:///nonexistent/")
	await restart.wait_local()
	assert_false(restart.has_data(), "local index, no tile, not synced in this run")
	# Offline with the local index but no tile: nothing playable → error.
	r = await _sync(restart)
	assert_false(restart.has_data(), "offline + index, no tile")
	assert_eq(r.failed.size(), 1)
	assert_eq(r.offline, 0)
	restart.queue_free()
	# The head needs a newer game, no tile installed: nothing playable → error.
	cdn.generation = 2
	cdn.min_game = "99.0.0"
	var too_old := _sync_node(cdn.publish())
	await too_old.wait_local()
	r = await _sync(too_old)
	assert_eq(r.update, 1)
	assert_eq(r.failed.size(), 1, "min_game blocked, no tile: error (%s)" % [r])
	assert_false(too_old.has_data(), "min_game blocked + index, no tile")
	too_old.queue_free()
	# Offline with the local index and an installed tile: warning, data.
	await _download(s, [T0])
	PackageArchive.remove_tree(src_dir)
	r = await _sync(s)
	assert_true(s.has_data(), "offline + index + tile")
	assert_eq(r.offline, 1)
	assert_eq(r.failed.size(), 0)


func test_damaged_index_keeps_the_old_data() -> void:
	var s := _sync_node(cdn.publish())
	await _sync(s)
	await _download(s, [T0])
	cdn.generation = 2
	cdn.publish()
	# Corrupt the published index (its name still claims the old sha256).
	for f in DirAccess.get_files_at(src_dir.path_join("index/1")):
		var file := FileAccess.open(src_dir.path_join("index/1").path_join(f), FileAccess.READ_WRITE)
		file.seek(10)
		file.store_8(0x55)
	var r := await _sync(s)
	assert_eq(r.offline, 1, "treated like offline")
	assert_true(s.is_offline(), "is_offline() too (LineAvailability shows 'needs download — offline')")
	assert_eq(s.index().generation, 1, "old index stays")
	assert_eq(s.state().generation, 1)


func test_sharded_index() -> void:
	cdn.sharded = true
	var s := _sync_node(cdn.publish())
	var r := await _sync(s)
	assert_eq(r.synced, 1, "%s" % [r])
	assert_true(s.index().is_sharded)
	assert_eq(s.index().ids().size(), 2)
	var d := await _download(s, [T0, T1])
	assert_eq(d.ready.size(), 2)
	var again := _sync_node("file:///nonexistent/")
	await again.wait_local()
	assert_true(again.index().is_sharded, "reloads from disk")


func test_downloader_progress_counts_only_tiles_to_download() -> void:
	cdn.tiles[T1].min_game = "99.0.0"
	var s := _sync_node(cdn.publish())
	await _sync(s)
	var d: TileDownloader = s.downloader()
	d.want([T1, "18/1/1"], TileDownloader.PRIO_PREFETCH)  # too new, not built: nothing to fetch
	assert_true(d.busy())
	assert_eq(d.progress(), {"tiles": 0, "bytes": 0, "total_bytes": 0}, "no \"2 tiles · 0 MB\"")
	d.want([T0], TileDownloader.PRIO_PREFETCH)
	var size := 0
	for p: Dictionary in cdn.tiles[T0].parts.values():
		size += int(p.size)
	assert_eq(d.progress(), {"tiles": 1, "bytes": 0, "total_bytes": size}, "the index part sizes")
	await _download(s, [])
	assert_eq(s.store().status(T0), TileStore.Status.CURRENT)
	assert_eq(d.progress().tiles, 0)


func test_downloader_refuses_too_new_and_unbuilt_tiles() -> void:
	cdn.tiles[T1].min_game = "99.0.0"
	var s := _sync_node(cdn.publish())
	await _sync(s)
	assert_eq(s.store().status(T1), TileStore.Status.TOO_NEW)
	var d := await _download(s, [T1, "18/1/1"])
	assert_eq(d.failed.size(), 2)
	assert_eq(d.ready, [])
	# A part whose bytes do not match the index is never installed.
	cdn.tiles.erase(T1)
	cdn.generation = 2
	var url := cdn.publish()
	await _sync(s)
	var p: Dictionary = cdn.tiles[T0].parts["meshes.glb"]
	var file := FileAccess.open(src_dir.path_join("tiles/1/%s/%s.meshes.glb.zst" % [T0, p.sha256]), FileAccess.READ_WRITE)
	file.seek(5)
	file.store_8(0xAA)
	file.close()
	d = await _download(s, [T0])
	assert_true(d.failed.has(T0))
	assert_eq(s.store().status(T0), TileStore.Status.MISSING)
	assert_true(url.begins_with("file://"))


func test_clear_cache() -> void:
	var s := _sync_node(cdn.publish())
	await _sync(s)
	await _download(s, [T0, T1])
	var store: TileStore = s.store()
	store.pin("line", [T0])
	s.clear_cache(true)
	assert_true(store.is_local(T0))
	assert_false(store.is_local(T1))
	s.clear_cache(false)
	assert_false(store.is_local(T0))
	assert_eq(store.pins(), {})
	assert_true(s.index() != null, "index stays")


func test_line_availability() -> void:
	# The Linz catalogue's line 38 against an index of made-up z14 tiles.
	var cat := LineCatalogue.new(CatalogueSource.Local.new(
		ProjectSettings.globalize_path("res://").path_join(CdnFixture.CATALOGUE_DIR).simplify_path()))
	await cat.load_index()
	var variant := {}
	for line: Dictionary in (await cat.country("AT")).lines:
		if line.ref == "38":
			variant = line.variants[0]
	assert_false(variant.is_empty(), "line 38 in the fixture catalogue")
	var tiles := LineCatalogue.tiles_of(variant)
	assert_true(tiles.size() > 3)
	cdn = CdnFixture.new(src_dir)
	for t in tiles:
		cdn.add_tile(NeededSet.id(t), 1, {"tile.json": ("tile %s" % t).repeat(20).to_utf8_buffer()})
	var s := _sync_node(cdn.publish())
	await _sync(s)
	var st := LineAvailability.variant_status(variant, s.store())
	assert_eq(st.state, LineAvailability.State.DOWNLOADABLE)
	assert_eq(st.missing.size(), tiles.size())
	assert_true(st.bytes_total > 0)
	assert_eq(st.bytes_local, 0)
	var first := NeededSet.id(tiles[0])
	await _download(s, [first])
	st = LineAvailability.variant_status(variant, s.store())
	assert_eq(st.bytes_local, s.store().bytes_of(first), "installed part counted as local")
	assert_eq(st.missing.size(), tiles.size() - 1)
	assert_true(LineAvailability.variant_status(variant, s.store(), false).offline)
	await _download(s, NeededSet.ids(tiles))
	st = LineAvailability.variant_status(variant, s.store())
	assert_eq(st.state, LineAvailability.State.LOCAL)
	assert_eq(st.bytes_local, st.bytes_total)
	# One tile not built: unavailable.
	cdn.tiles.erase(NeededSet.id(tiles[1]))
	s.store().remove([NeededSet.id(tiles[1])])
	cdn.generation = 2
	cdn.publish()
	await _sync(s)
	assert_eq(LineAvailability.variant_status(variant, s.store()).state, LineAvailability.State.UNAVAILABLE)


func test_downloader_priorities_and_cancel() -> void:
	var server: Node = add_to_tree(Http.new())
	var base: String = server.start() + "/"
	server.routes = cdn.routes()
	var s := _sync_node(base)
	await _sync(s)
	var d: TileDownloader = s.downloader()
	d.parallel = 1
	server.requests.clear()
	d.want([T1], TileDownloader.PRIO_CORRIDOR)
	d.want([T0], TileDownloader.PRIO_LOAD)
	var order: Array = []
	d.tile_ready.connect(func(id: String): order.append(id))
	await tree.process_frame
	while d.busy():
		await tree.process_frame
	assert_eq(order, [T0, T1], "lower priority number first")
	# cancel_all() stops a running download; nothing half is installed.
	s.store().clear(false)
	var hang_part: Dictionary = cdn.tiles[T0].parts["meshes.glb"]
	server.routes["/tiles/1/%s/%s.meshes.glb.zst" % [T0, hang_part.sha256]] = {"hang": true}
	var failed := {}
	d.tile_failed.connect(func(id: String, reason: String): failed[id] = reason)
	d.want([T0, T1], TileDownloader.PRIO_LOAD)
	for i in 30:
		await tree.process_frame
	assert_true(d.busy())
	d.cancel_all()
	for i in 10:
		await tree.process_frame
	assert_false(d.busy(), "idle after cancel_all")
	assert_true(failed.has(T0), "the running tile ends with tile_failed")
	assert_eq(s.store().status(T0), TileStore.Status.MISSING, "nothing half installed")
	assert_eq(d.progress().tiles, 0)
	# Wanted again right after cancel_all(), while the cancelled run still winds down: re-queued.
	server.routes["/tiles/1/%s/%s.meshes.glb.zst" % [T0, hang_part.sha256]] = {"hang": true}
	d.want([T0], TileDownloader.PRIO_LOAD)
	for i in 20:
		await tree.process_frame
	d.cancel_all()
	server.routes = cdn.routes()
	d.want([T0], TileDownloader.PRIO_LOAD)
	for i in 600:
		if s.store().status(T0) == TileStore.Status.CURRENT:
			break
		await tree.process_frame
	assert_eq(s.store().status(T0), TileStore.Status.CURRENT, "re-queued and installed")
	# A transport failure of the downloader counts as offline too.
	d.offline = true
	assert_true(s.is_offline())


func test_maybe_resync_checks_again_after_15_minutes() -> void:
	var server: Node = add_to_tree(Http.new())
	var base: String = server.start() + "/"
	server.routes = cdn.routes("\"g1\"")
	var s := _sync_node(base)
	await _sync(s)
	server.requests.clear()
	s.maybe_resync()
	await tree.process_frame
	assert_eq(server.requests.size(), 0, "checked a moment ago")
	s._last_check -= WorldSyncScript.RESYNC_AFTER + 1
	s.maybe_resync()
	while s.state().syncing or server.requests.is_empty():
		await tree.process_frame
	assert_eq(server.requests[0].path, "/latest/index-1.json")
	assert_eq(server.requests[0].headers.get("if-none-match", ""), "\"g1\"")
