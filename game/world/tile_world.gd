extends Node3D
## Loads a region of map tiles (format 0.7, docs/formats/tile-v0.md; a format 0.4 tile directory
## as a one-tile region) and places the bus at its start place or spawn point. Every tile gets
## its own node, placed with the exact transform from its East-North-Up frame into the frame of
## the anchor tile (the tile the bus starts in, ADR 0012); all tiles of the region load at start.
## Region directory: environment variable OMNIABUS_TILE, else the start place's, else
## ~/OmniaBus/data/tiles/linz38 (or the 0.4 tile linz38-dev while that is all there is).

const TERRAIN_ENCODINGS := {"0.4": "int16-le-pred2d-zstd", "0.7": "int16-le-pred2d", "0.8": "int16-le-pred2d",
	"0.9": "int16-le-pred2d"}
const GROUNDCOVER_ENCODING := "uint8"
const LAMP_RECORD := 13  # floats per lamp in lamps.bin
const GroundCover := preload("res://world/ground_cover.gd")
const SurfaceMap := preload("res://world/surface_map.gd")
## render_priority of the ground materials (lit_surface.gdshader): drawn after buildings, vehicles
## and objects, so the depth they leave rejects the ground hidden behind them before it is shaded.
## With SSAO the normal/roughness prepass runs the whole ground shader and builds the depth itself:
## drawn first, the ground was shaded wherever anything stood in front of it (~3-5 ms at the
## Linz rail yard on a UHD 630). rail_layer.gd uses the same value for its ballast and bed.
const GROUND_PRIORITY := 1
const GroundMask := preload("res://world/ground_mask.gd")
const Water := preload("res://world/water.gd")
const GROUND_MASK_MARGIN := 30.0  # m around a tile: its ground mask also shows the neighbours' roads

@export var bus_path: NodePath
## Road and building collision is built at load for tiles within this distance (m) of the bus,
## for the others once the bus comes this close (a few ms per physics frame). Terrain collision
## is always built at load.
@export var collision_reach := 600.0
## What the ground masks follow instead of the bus: the ghost camera of the fly mode
## (world/fly_mode.gd) while flying, else null. Same reach either way. Road/building collision
## stays with the bus (the ghost passes through buildings and needs only terrain and decks).
var focus: Node3D

## Every tile near the bus has its ground mask (each takes a few frames with a GPU read-back;
## measure after this).
signal ground_masks_done

## The region in the scene frame (WorldRegion.view): id, name, origin (anchor tile, for the sun),
## stops, routes (whole, stitched across tiles), spawn, attribution.
var tile: Dictionary
var region: WorldRegion
var anchor := ""  # id of the tile whose frame is the scene frame
var _route_line: MeshInstance3D
var _materials: Dictionary  # name prefix -> material, shared by all tiles
var _surface_look: Dictionary  # shader parameters of the hard ground looks (surface_map.gd)
var _mask_tiles: Array = []  # [tile node, world x/z rect, its ground materials with a mask or null]
var _mask_running := false
var _masks_done := false  # ground_masks_done sent since the last mask started
const MASK_REACH := 300.0  # m: tiles this close to the bus get a mask (verges fade out by ~260 m)
var _collision_tiles: Array = []  # [rect in this node's x/z, mesh root, tile node] without road/building collision yet
var _collision_jobs: Array = []  # [faces, body, tile node, transform in the tile, scene x/z Rect2, name, kind] waiting for their shape
enum {COL_BUILDING, COL_ROAD, COL_STRUCTURE}  # kinds of _collision_jobs: roads and decks are urgent near the bus
var _collision_tick := 0
var _collision_frame := -1  # process frame of the last streaming collision/ground step (once per frame)
var _ground_due := false  # a ground update is due (every 5 physics steps), run in the next frame's first step
var ground_updates := 0  # count of _ground_update() calls from the physics step (tests)
var _lamp_view: Array = []  # [[records, lamp_cells(records)], …] per tile with lamps (scene frame); replaced, never changed in place, so workers can keep a reference
const LAMP_CELL := 200.0  # m, grid for finding the lamps near a tile
const LAMP_REACH := 40.0  # m around a tile whose lamps light its ground (mesher reach 30 m)
const COLLISION_BUDGET_USEC := 3000  # main-thread collision building per frame (all physics steps of it together)
## Jolt builds a trimesh shape on the main thread when its body enters the tree, ~1.3 ms per 1000
## triangles: shapes are cut into pieces of at most this many triangles, so one piece stays
## within the frame budget and the pieces nearest to the bus come first.
const COLLISION_PIECE_TRIS := 2000
## m: ground collision this close to the bus is built at once, whatever the budget.
const COLLISION_URGENT_REACH := 60.0
var _ms := {}  # load time per step, summed over the tiles
var structures: StructureLayer  # bridges and tunnels of all tiles
var rail: RailLayer  # tracks, crossings and overhead wires of all tiles (part rail.bin)
## Traffic-light controllers of all tiles (world/objects/traffic_signals.gd).
var signals: TrafficSignals
var _tile_lamps := {}  # tile id -> its lamp records in the scene frame
var _tile_lamp_cells := {}  # tile id -> lamp_cells() of them
var _tree_models: Array = []  # [broadleaf, conifer] x TREE_LODS ArrayMesh, shared by all tiles
var _water_quality := 1
var _t0 := 0  # usec, start of the region load

## Background loading (_load_in_background): set before the node enters the tree (Game sets it
## for a start from the menu); otherwise _ready loads synchronously.
var async_load := false
var loading := false  # the background load is running
var load_fraction := 0.0  # 0..1, never decreasing
var load_text := ""  # what is being loaded (German UI text)
var load_error := OK
var load_error_text := ""  # why the load failed, for the player (German); "" = only load_error
## A start from the tile store (ADR 0019 §6, StoreStart): the place, and once resolved
## {kind, start_tile, load, prefetch, corridor_rest, corridor, route_index, variant, stops, ref, towards}.
var store_place := {}
var store_start := {}
var _left_box := {"left": false}  # set when the scene is left (read by the static start download)
## Progress of the background load (fraction 0..1 never decreases, text for the loading screen).
signal load_progress(fraction: float, text: String)
## The background load ended: OK, or why the region could not be loaded.
signal load_finished(error: Error)
var _ticker: _Ticker  # drives the loading frames while the tree is paused (freed with this node)
var _left := false  # the scene was left during the background load
var _texture_requests := PackedStringArray()  # threaded texture loads not collected yet
const TILES_FROM := 0.02  # progress range of the tiles; the rest is collision near the start
const TILES_TO := 0.92
const FRAME_BUDGET_USEC := 16000  # main-thread work per loading frame (stays well above 30 fps)
const PREPARE_SHARE := 0.6  # progress share of a tile's worker part (the rest: its main-thread jobs)
const COLLISION_PIECE := 257  # samples per side of a terrain collision piece
const TEXTURE_DIR := "res://assets/textures"
var _was_paused := false  # the tree's pause state before the background load
var _task := -1  # WorkerThreadPool task preparing a tile (TASK_INLINE: prepared on the main thread)
const TASK_INLINE := -2
var _prepared := {}  # its result (_prepare_tile), read once the task is done
var _pending_nodes: Array[Node] = []  # prepared tile nodes waiting for their turn to enter the tree
var _step_lock := Mutex.new()
var _step_fraction := 0.0  # worker progress within the current tile (under _step_lock)
var _step_text := ""


func _ready() -> void:
	add_to_group("tile_world")
	var dir := OS.get_environment("OMNIABUS_TILE")
	# The tile store (ADR 0019): a line or tile start from the menu, or OMNIABUS_START for tools.
	# OMNIABUS_TILE (debug-only region dirs for the synthetic fixtures) wins.
	var place: Dictionary = Game.start_place if StoreStart.is_store_place(Game.start_place) else StoreStart.from_env()
	if dir.is_empty() and StoreStart.is_store_place(place):
		store_place = place
		async_load = true
		_load_in_background("", "")
		return
	if dir.is_empty() and Game.start_place.has("tile_dir"):
		dir = Game.start_place.tile_dir
	if dir.is_empty():
		dir = default_dir()
	var anchor_tile := str(Game.start_place.get("tile", ""))
	if async_load or Game.async_world_load:
		async_load = true
		_load_in_background(dir, anchor_tile)
		return
	var err := load_region(dir, anchor_tile)
	if err != OK:
		push_error("could not load the map from %s (%s)" % [dir, error_string(err)])
		return
	_place_bus()
	var t := Time.get_ticks_usec()
	_ground_update(true)  # LOD 0 and collision around the start before the first physics step
	_queue_near_collision()
	var near := _collision_jobs.size()
	while not _collision_jobs.is_empty():  # around the start: before the first physics step
		_build_collision_job()
	print("road/building collision near the start: %d meshes in %d ms (%d tiles later)"
		% [near, (Time.get_ticks_usec() - t) / 1000, _collision_tiles.size()])


func _exit_tree() -> void:
	_left_box.left = true
	if not store_start.is_empty() and has_node("/root/WorldSync"):  # nothing of this scene stays loaded
		var sync := get_node("/root/WorldSync")
		streaming = false
		sync.store().set_scene_set([])
		sync.store().set_session_tiles([])
		var d: TileDownloader = sync.downloader()
		if d.tile_ready.is_connected(_on_tile_ready):
			d.tile_ready.disconnect(_on_tile_ready)
			d.tile_failed.disconnect(_on_tile_failed)
	if loading:  # a background load stops here (the scene was left)
		loading = false
		get_tree().paused = _was_paused
	if _task >= 0:  # a tile still being prepared: it refers to this node's layers
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
	if _ground_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_ground_task)
		_ground_task = -1
	if _view_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_view_task)
		_view_task = -1
	for path in _texture_requests:  # a threaded request keeps its token until it is collected
		ResourceLoader.load_threaded_get(path)
	_texture_requests = PackedStringArray()
	# Prepared tiles (and their street lights) that never made it into the tree.
	for node: Node in _pending_nodes + ([_prepared.node] if _prepared.get("node") else []) \
			+ ([_prepared.light_holder] if _prepared.get("light_holder") else []):
		if is_instance_valid(node) and not node.is_inside_tree():
			node.free()
	_pending_nodes.clear()
	_prepared = {}
	if _ticker:  # the waiting load ends now (else its suspended state outlives this node)
		_left = true
		_ticker.tick.emit()


## ~/OmniaBus/data/tiles/linz38, or the 0.4 tile linz38-dev if only that exists.
static func default_dir() -> String:
	var tiles := OS.get_environment("HOME").path_join("OmniaBus/data/tiles")
	if WorldRegion.is_region_dir(tiles.path_join("linz38")) or not WorldRegion.is_region_dir(tiles.path_join("linz38-dev")):
		return tiles.path_join("linz38")
	return tiles.path_join("linz38-dev")


## Loads every tile of the region in `dir`; the scene frame is the frame of tile `anchor_tile`
## (default: the tile of the region's spawn point). Synchronous (tests, tools, scenes started
## directly); the menu start loads in the background (_load_in_background).
func load_region(dir: String, anchor_tile := "") -> Error:
	var err := _begin_region(dir, anchor_tile)
	if err != OK:
		return err
	for id in region.tile_ids():
		err = _finish_tile(_prepare_tile(id, _ground_focus))
		if err != OK:
			return err
	_end_region()
	return OK


## Loading in the background, started from _ready with `async_load`: every tile is prepared on a
## worker thread (parts read and checked, decoded, meshed, its nodes built outside the tree);
## the main thread puts prepared tiles into the tree as small jobs (terrain collision in pieces,
## objects, road/building collision near the start) within FRAME_BUDGET_USEC per frame. On the
## Forward+/Mobile renderers the worker prepares the next tile meanwhile; the headless dummy
## renderer cannot create resources from two threads at once, so there they take turns. The
## scene tree stays paused until the region is complete (no physics on half a map). Progress:
## load_progress, then load_finished (also on failure, with the error; the tree stays paused).
func _load_in_background(dir: String, anchor_tile: String) -> void:
	loading = true
	load_error = OK
	_was_paused = get_tree().paused
	get_tree().paused = true
	# Only the ticker runs while paused: this node and its layers (structures, signals) stay paused.
	_ticker = _Ticker.new()
	add_child(_ticker)
	if not store_place.is_empty():
		var problem: String = await _prepare_store()
		if _left:
			return
		if not problem.is_empty():
			load_error_text = problem
			_report(0.0, problem)
			_fail_later(ERR_CANT_ACQUIRE_RESOURCE, "tile store")
			return
	var err := _open_region(dir, anchor_tile)
	if err != OK:
		_report(0.0, "Lade Region …")
		_fail_later(err, dir)
		return
	_report(0.0, "Lade Region %s …" % region.id)
	if await _next_frame(): return
	_task = WorkerThreadPool.add_task(_read_lamps, false, "region lamps")
	# Meanwhile the textures of the shared materials load on resource threads (else ~130 ms in one frame).
	var textures := PackedStringArray()
	for path in texture_paths(TEXTURE_DIR):
		if ResourceLoader.load_threaded_request(path) == OK:
			textures.append(path)
	_texture_requests = textures
	while not WorkerThreadPool.is_task_completed(_task) \
			or Array(textures).any(func(path: String) -> bool:
				return ResourceLoader.load_threaded_get_status(path) == ResourceLoader.THREAD_LOAD_IN_PROGRESS):
		if await _next_frame(): return
	WorkerThreadPool.wait_for_task_completion(_task)
	_task = -1
	var loaded := []  # held until the load ends (the objects' sign atlas is first used by a tile)
	for path in textures:
		loaded.append(ResourceLoader.load_threaded_get(path))
	_texture_requests = PackedStringArray()
	for step in _setup_steps():
		step.call()
		if await _next_frame(): return
	_place_bus()
	_ground_focus = _ground_points()  # the tiles mesh their LOD 0 around the start right away
	var overlap := DisplayServer.get_name() != "headless" \
		and RenderingServer.get_current_rendering_method() in ["forward_plus", "mobile"]
	var ids := region.tile_ids()
	var n := ids.size()
	var next := 0  # next tile to prepare
	var preparing := -1  # tile on the worker
	var units := 0.0  # finished work in tiles (PREPARE_SHARE per prepared tile + its jobs' share)
	var jobs: Array = []  # [Callable -> Error, units, text, heavy]
	var near_jobs := 0
	while true:
		if preparing >= 0 and WorkerThreadPool.is_task_completed(_task):
			WorkerThreadPool.wait_for_task_completion(_task)
			_task = -1
			units += PREPARE_SHARE
			var tile_jobs := _finish_jobs(_prepared)
			for job: Array in tile_jobs:
				jobs.append([job[0], (1.0 - PREPARE_SHARE) / tile_jobs.size(),
					"Kachel %d/%d: %s" % [preparing + 1, n, job[1]], job.size() > 2])
			_prepared = {}
			preparing = -1
		if preparing < 0 and next < n and (overlap or jobs.is_empty()):
			_start_prepare(ids[next])
			preparing = next
			next += 1
		var t0 := Time.get_ticks_usec()
		while (overlap or preparing < 0) and Time.get_ticks_usec() - t0 < FRAME_BUDGET_USEC:
			if not jobs.is_empty():
				if jobs[0][3] and Time.get_ticks_usec() - t0 > 1000:
					break  # a heavy job gets a frame of its own
				var job: Array = jobs.pop_front()
				_report(TILES_FROM + (TILES_TO - TILES_FROM) * units / n, job[2])
				err = (job[0] as Callable).call()
				units += job[1]
				if err != OK:
					break
			elif not _collision_jobs.is_empty():
				near_jobs += 1
				_build_collision_job()
			else:
				break
		if err != OK:
			break
		if preparing < 0 and next >= n and jobs.is_empty():
			break
		if preparing >= 0:
			var step := _worker_step()
			_report(TILES_FROM + (TILES_TO - TILES_FROM) * (units + PREPARE_SHARE * step[0]) / n,
				"Kachel %d/%d: %s" % [preparing + 1, n, step[1]])
		if await _next_frame(): return
	if err != OK:
		if _task >= 0:
			WorkerThreadPool.wait_for_task_completion(_task)
			_task = -1
		_end_background(err, "could not load the map from %s (%s)" % [dir, error_string(err)])
		return
	_report(TILES_TO, "Haltestellen und Straßenbeleuchtung")
	if await _next_frame(): return
	_end_region()
	_ground_update(true)  # whatever the start still lacks (normally nothing)
	_queue_near_collision()
	var left := _collision_jobs.size()
	var t := Time.get_ticks_usec()
	while not _collision_jobs.is_empty():
		var t0 := Time.get_ticks_usec()
		while not _collision_jobs.is_empty() and Time.get_ticks_usec() - t0 < FRAME_BUDGET_USEC:
			_build_collision_job()
		_report(TILES_TO + (1.0 - TILES_TO) * (left - _collision_jobs.size()) / maxf(left, 1.0),
			"Kollision rund um den Start")
		if await _next_frame(): return
	print("road/building collision near the start: %d meshes while loading, %d after in %d ms (%d tiles later)"
		% [near_jobs, left, (Time.get_ticks_usec() - t) / 1000, _collision_tiles.size()])
	if not store_start.is_empty():  # the rest of the needed set follows in the background (§6 step 4)
		_start_streaming()
	_end_background(OK)


## Waits for the next loading frame; true if the scene was left meanwhile (stop loading).
func _next_frame() -> bool:
	await _ticker.tick
	return _left


## A region that does not open fails the background load one frame later (listeners connect
## to load_finished after _ready).
func _fail_later(err: Error, dir: String) -> void:
	if await _next_frame(): return
	_end_background(err, "could not load the map from %s (%s)" % [dir, error_string(err)])


## Ends _load_in_background: back to normal processing, the tree unpaused, load_finished.
func _end_background(err: Error, message := "") -> void:
	if err != OK:
		push_error(message)
	load_error = err
	loading = false
	if _ticker:
		_ticker.queue_free()
		_ticker = null
	if err == OK:
		_report(1.0, "Fertig")
		get_tree().paused = _was_paused
	load_finished.emit(err)


## Emits `tick` every frame, also while the tree is paused.
class _Ticker extends Node:
	signal tick

	func _init() -> void:
		name = "LoadTicker"
		process_mode = Node.PROCESS_MODE_ALWAYS

	func _process(_delta: float) -> void:
		tick.emit()


## Progress for the loading screen: `fraction` never goes back.
func _report(fraction: float, text: String) -> void:
	load_fraction = clampf(maxf(fraction, load_fraction), 0.0, 1.0)
	load_text = text
	load_progress.emit(load_fraction, load_text)


func _start_prepare(id: String) -> void:
	_set_worker_step(0.0, "Gelände")
	# What _finish_jobs sees if the task dies on a script error before it assigns its result.
	_prepared = {"error": ERR_BUG, "id": id, "ms": {}}
	var focus := _ground_focus.duplicate(true)  # the worker gets its own copy
	var lamps := _lamp_view
	var join := streaming
	if streaming and DisplayServer.get_name() == "headless":
		# The dummy renderer cannot create resources from two threads at once (the background load
		# takes turns for the same reason) and nobody plays headless: prepare on this thread.
		var p := _prepare_tile(id, focus, lamps, join)
		if p.has("error"):
			_prepared = p
		_task = TASK_INLINE
		return
	_task = WorkerThreadPool.add_task(func() -> void:
		var p := _prepare_tile(id, focus, lamps, join)
		if p.has("error"):  # a function aborted by a script error returns an empty Dictionary
			_prepared = p, false, "prepare tile " + id)


## [fraction of the current tile, step text] the worker reported last.
func _worker_step() -> Array:
	_step_lock.lock()
	var step := [_step_fraction, _step_text]
	_step_lock.unlock()
	return step


func _set_worker_step(fraction: float, text: String) -> void:
	_step_lock.lock()
	_step_fraction = fraction
	_step_text = text
	_step_lock.unlock()


## Every texture below `dir` (res://, also in an exported game).
static func texture_paths(dir: String) -> PackedStringArray:
	var out := PackedStringArray()
	for entry in ResourceLoader.list_directory(dir):
		if entry.ends_with("/"):
			out.append_array(texture_paths(dir.path_join(entry.trim_suffix("/"))))
		elif entry.get_extension() in ["jpg", "png", "webp"]:
			out.append(dir.path_join(entry))
	return out


## Opens the region and sets up what all tiles share (lamps, materials, layers, tree models).
func _begin_region(dir: String, anchor_tile: String) -> Error:
	var err := _open_region(dir, anchor_tile)
	if err == OK:
		_read_lamps()
		_setup_layers()
	return err


## Resolves the store start and downloads its load set (ADR 0019 §6 step 3), reporting progress
## below TILES_FROM. "" or the problem (German, for the loading screen).
func _prepare_store() -> String:
	var sync := get_node("/root/WorldSync")
	_report(0.0, "Kartendaten werden geprüft …")
	store_start = await StoreStart.resolve(store_place, sync)
	if _left or not store_start.error.is_empty():
		return store_start.error
	var left := _left_box  # outlives this node: the static download loop checks it after every frame
	var problem: String = await StoreStart.install(sync, store_start.load, store_start.start_tile,
		func(done: int, total: int, bytes: int, total_bytes: int) -> void:
			if total > 0:
				_report(TILES_FROM * float(done) / total, "Karte wird heruntergeladen … %d/%d Kacheln · %.1f / %.1f MB"
					% [done, total, bytes / 1e6, total_bytes / 1e6]),
		func() -> bool: return left.left)
	return problem


## Opens the region and its view from the anchor tile (the sky clock and the attribution read it
## in their _ready).
func _open_region(dir: String, anchor_tile: String) -> Error:
	_t0 = Time.get_ticks_usec()
	if not store_start.is_empty():
		region = WorldRegion.from_store(get_node("/root/WorldSync").store(), store_start.load, store_start.variant,
			store_start.stops)
		if region != null:  # shown in the world (ODbL / CC BY), from the head's attribution
			region.manifest.attribution = Array(get_node("/root/WorldSync").attribution_texts())
		anchor_tile = store_start.start_tile
	else:
		region = WorldRegion.open(dir)
	if region == null:
		return WorldRegion.last_error
	var ids := region.tile_ids()
	anchor = anchor_tile if anchor_tile in ids else region.spawn_tile()
	if not store_start.is_empty():
		var store: TileStore = get_node("/root/WorldSync").store()
		store.set_scene_set(ids)  # never replaced while loaded (ADR 0019 §4.6)
		store.set_session_tiles(store_start.load + store_start.prefetch + store_start.corridor_rest)
		for id in ids:
			store.used(id)
	tile = region.view(anchor)
	if tile.is_empty():
		return ERR_FILE_CORRUPT
	if not store_start.is_empty() and store_start.kind == "line":
		if tile.routes.is_empty() or tile.routes[0].stops.is_empty():
			load_error_text = "Die Route der Linie %s ist in den Kartendaten nicht zu finden." % store_start.ref
			return ERR_INVALID_DATA
		_route = tile.routes[0]
		_remember_route_stops()
	_ms = {"open": (Time.get_ticks_usec() - _t0) / 1000.0}
	return OK


## The lamps of all tiles in the scene frame. Worker-thread safe.
func _read_lamps() -> void:
	# Lamps of all tiles in the scene frame: one set of street lights, and the glow on a tile's
	# ground also comes from its neighbours' lamps near the edge.
	_tile_lamps = {}
	_tile_lamp_cells = {}
	for id in region.tile_ids():
		var records := _lamp_records(id)
		if records.size() > 0:
			_tile_lamps[id] = transform_lamps(records, region.transform(anchor, id))
			_tile_lamp_cells[id] = lamp_cells(_tile_lamps[id])
	_rebuild_lamps()


## _lamp_view from the per-tile lamps (main thread, or before any worker reads it). Cheap: the
## grids are per tile, made once when the tile's lamps arrive.
func _rebuild_lamps() -> void:
	var view := []
	for id: String in _tile_lamps:
		view.append([_tile_lamps[id], _tile_lamp_cells[id]])
	_lamp_view = view


## What all tiles share and the layers below this node (main thread: textures, the tree).
func _setup_layers() -> void:
	for step in _setup_steps():
		step.call()


## _setup_layers in steps of up to ~150 ms each on the real renderer (materials compile their
## shaders on the main thread); the background load gives each one a frame.
func _setup_steps() -> Array[Callable]:
	return [
		func() -> void:
			_materials = _make_materials()
			_surface_look = SurfaceMap.look_parameters(),
		func() -> void:
			structures = StructureLayer.new()
			add_child(structures)
			rail = RailLayer.new()
			signals = TrafficSignals.new()
			signals.name = "TrafficSignals"
			add_child(signals),
		func() -> void:
			# Built here, not on the worker: they load textures, and every tile shares them.
			_tree_models = []
			for conifer in [false, true]:
				_tree_models.append(range(TREE_LODS.size()).map(func(lod: int) -> ArrayMesh: return _tree_model(conifer, lod)))
			_water_quality = int(Game.settings.get("water_quality", 1))
			Water.materials(_water_quality),  # fills its static cache before the worker reads it
	]


## After the last tile: street lights, stops, the route line; ground masks start next frame.
func _end_region() -> void:
	if not store_start.is_empty():  # per tile: streamed tiles add and drop theirs
		_street_lights = preload("res://world/street_lights.gd").new()
		_street_lights.name = "StreetLights"
		add_child(_street_lights)
		for id: String in _tile_lamps:
			_street_lights.add_tile(id, _tile_lamps[id])
	elif not _tile_lamps.is_empty():
		var all := PackedFloat32Array()
		for id: String in _tile_lamps:
			all.append_array(_tile_lamps[id])
		var lights := preload("res://world/street_lights.gd").new()
		lights.name = "StreetLights"
		add_child(lights)
		lights.setup(all)
	_build_stops()
	_build_route_line()
	_update_ground_masks.call_deferred()  # once the bus stands at its start: masks begin there
	var steps := PackedStringArray()
	for k: String in _ms:
		steps.append("%s %d" % [k, _ms[k]])
	print("region %s (format %s) loaded: %d tiles, %d roads, %d stops, %d routes in %d ms (%s)"
		% [region.id, region.format_version, region.tile_ids().size(), tile.roads, tile.stops.size(), tile.routes.size(),
		(Time.get_ticks_usec() - _t0) / 1000, ", ".join(steps)])
	if structures.stats.decks + structures.stats.tunnels > 0:
		print("structures: %d bridge decks, %d tunnels, %d terrain holes, %d triangles (meshing %d ms, upload %d ms)"
			% [structures.stats.decks, structures.stats.tunnels, structures.stats.holes, structures.stats.triangles,
			structures.stats.mesh_ms, structures.stats.upload_ms])


static func _time(ms: Dictionary, step: String, since: int) -> int:
	var now := Time.get_ticks_usec()
	FrameSteps.add("(tile) " + step, now - since)  # mostly worker steps: shows when their render calls land
	ms[step] = ms.get(step, 0.0) + (now - since) / 1000.0
	return now


## The part of loading one tile that needs neither the scene tree nor the physics server: parts
## read and checked, terrain decoded, render meshes (glTF, terrain, water, structures, trees,
## rail) built below a new tile node outside the tree. Runs on a worker thread in the background
## load, so it must only read shared state (region, materials, layers, lamps). Returns what
## _finish_jobs needs: {error, id, node, meta, built, collision, surface, ms}.
## `focus`: where the ground's LOD 0 is wanted now (_ground_points; empty: nowhere yet).
## `lamps`: the lamp view to use (_lamp_view, the main thread's snapshot for a worker); `join`: the
## tile joins a streaming scene and brings its own lamps (p.tile_lamps, p.tile_lamp_cells,
## p.light_holder for the street lights).
func _prepare_tile(id: String, focus: Array = [], lamps: Variant = null, join := false) -> Dictionary:
	var view: Array = _lamp_view if lamps == null else lamps
	var ms := {}
	var p := {"error": OK, "id": id, "ms": ms, "collision": [], "ground_collision": [], "surface": {}}
	var t := Time.get_ticks_usec()
	var meta := region.meta(id)
	p.meta = meta
	var xf := region.transform(anchor, id)  # the tile in the scene (anchor) frame
	var node := Node3D.new()
	node.name = "Tile_" + id.replace("/", "_")
	node.transform = xf
	node.set_meta("tile_id", id)
	p.node = node
	var parsed := {}
	var built := StructureLayer.open_part(region, id, meta, parsed)
	p.built = built
	if parsed.error != OK:
		p.error = parsed.error
		return p
	var holes: Array = built.get_holes() if built else []
	var heights := PackedFloat32Array()
	p.error = _decode_terrain(meta, region.part(id, "terrain.bin", false), heights)
	if p.error != OK:
		return p
	t = _time(ms, "terrain decode", t)
	_set_worker_step(0.2, "Gebäude und Straßen")
	var bytes := region.part(id, "meshes.glb")
	if bytes.is_empty() or not WorldRegion.gltf_self_contained(bytes):
		push_error("tile %s: meshes missing, damaged or referring to external files" % id)
		p.error = ERR_FILE_CORRUPT
		return p
	var scene: Node = Node3D.new()  # a tile without roads and buildings: terrain only
	if WorldRegion.gltf_has_nodes(bytes):
		scene.free()
		var doc := GLTFDocument.new()
		var state := GLTFState.new()
		p.error = doc.append_from_buffer(bytes, "", state)
		if p.error != OK:
			return p
		_flatten_building_normals(state)  # before the meshes exist (reading them back waits for the renderer)
		scene = doc.generate_scene(state)
		_keep_collision_faces(state, scene)
	scene.name = "Meshes"
	node.add_child(scene)
	t = _time(ms, "meshes", t)
	_set_worker_step(0.45, "Gelände")
	# Lamp heads near this tile (its own and its neighbours' near the edge), in its frame.
	if join:
		var records := _lamp_records(id)
		if records.size() > 0:
			p.tile_lamps = transform_lamps(records, xf)
			p.tile_lamp_cells = lamp_cells(p.tile_lamps)
			view = view + [[p.tile_lamps, p.tile_lamp_cells]]
			if _street_lights:
				p.light_holder = _street_lights.build_tile(id, p.tile_lamps)
		t = _time(ms, "lamps", t)
	var heads := lamp_heads_in_view(view, _scene_rect(meta, xf), xf.affine_inverse())
	var ground := _build_ground(id, meta, heights, heads, scene, ms, focus)
	if ground.is_empty():
		p.collision = terrain_collision_pieces(meta.terrain,
			heights if holes.is_empty() else StructureBuilder.collision_heights(heights, meta.terrain, holes))
		p.error = _build_terrain_meshes(id, meta, heights, heads, scene, holes, ms)
		if p.error != OK:
			return p
		t = _time(ms, "terrain meshes", t)
	else:
		p.ground_collision = ground.collision
		p.ground_state = ground.state
		node.set_meta("ground_mesh", true)
		t = _time(ms, "ground mesh", t)
	if region.has_part(id, "water.bin"):  # format 0.8
		_set_worker_step(0.6, "Wasser")
		var ws := Water.build(id, meta, region.part(id, "water.bin"), heights, node, _water_quality,
			node.get_meta("ground_mesh", false))
		if ws.is_empty():
			p.error = ERR_FILE_CORRUPT
			return p
		t = _time(ms, "water", t)
	if built:
		_set_worker_step(0.65, "Brücken und Tunnel")
		structures.build_meshes(node, built, heights, meta.terrain)
		t = _time(ms, "structures", t)
	_assign_materials(scene)
	t = _time(ms, "materials", t)
	p.surface = _surface_map(id, meta)
	_apply_visibility_ranges(scene)
	if meta.has("trees"):
		_set_worker_step(0.75, "Bäume")
		_load_trees(region.part(id, "trees.bin"), int(meta.trees.get("count", 0)), node)
	t = _time(ms, "trees", t)
	_set_worker_step(0.85, "Schienen")
	rail.load_tile(region, id, node)
	t = _time(ms, "rail", t)
	_set_worker_step(0.95, "Objekte")
	p.objects = _prepare_objects(id, meta, node)
	_time(ms, "objects", t)
	return p


## The rest of loading a tile prepared by _prepare_tile, on the main thread (all its jobs at once).
func _finish_tile(p: Dictionary) -> Error:
	for job: Array in _finish_jobs(p):
		var err: Error = (job[0] as Callable).call()
		if err != OK:
			return err
	return OK


## The main-thread rest of loading a prepared tile as small jobs, each [Callable -> Error, what]
## (plus `true` for a job that takes a frame of its own, up to ~40 ms: the placed objects):
## into the tree with structure collision and the collision/ground-mask bookkeeping, then its
## terrain collision piece by piece, then its placed objects.
func _finish_jobs(p: Dictionary) -> Array:
	var node: Node3D = p.get("node")
	var lights: Node3D = p.get("light_holder")
	if p.get("error", ERR_BUG) != OK:
		if node:
			node.free()
		if lights:
			lights.free()
		return [[func() -> Error: return p.get("error", ERR_BUG), ""]]
	var id: String = p.id
	var meta: Dictionary = p.meta
	_pending_nodes.append(node)
	if lights:
		_pending_nodes.append(lights)
	var jobs := [[func() -> Error:
		var t := Time.get_ticks_usec()
		_pending_nodes.erase(node)
		_pending_nodes.erase(lights)
		add_child(node)
		_scene_tiles[id] = node
		_apply_surface_map(node, p.surface)
		var body := StaticBody3D.new()
		body.name = "TerrainCollision"
		node.add_child(body)
		if p.built:
			structures.register_tile(node, p.built, node.global_transform,
				func(faces: PackedVector3Array, deck_body: StaticBody3D, col_name: String) -> void:
					_queue_faces(faces, deck_body, node, Transform3D.IDENTITY, col_name, COL_STRUCTURE))
		_add_collision_bodies(node)
		if p.has("ground_state"):
			p.ground_state.node = node
			_ground[id] = p.ground_state
		if p.has("tile_lamps"):  # a joining tile's lamps (prepared on the worker)
			_tile_lamps[id] = p.tile_lamps
			_tile_lamp_cells[id] = p.tile_lamp_cells
			_rebuild_lamps()
			if _street_lights and lights:
				_street_lights.add_built(id, p.tile_lamps, lights)
		elif lights:
			lights.free()
		_collision_tiles.append([_scene_rect(meta, node.transform), node.get_node("Meshes"), node])
		if DisplayServer.get_name() != "headless":
			_mask_tiles.append([node, _scene_rect(meta, node.global_transform).grow(GROUND_MASK_MARGIN), null])
		_time(p.ms, "into the tree", t)
		return OK, "Gelände"]]
	for piece: Dictionary in p.collision:
		jobs.append([func() -> Error:
			var t := Time.get_ticks_usec()
			_add_terrain_piece(node.get_node("TerrainCollision"), piece)
			_time(p.ms, "terrain collision", t)
			return OK, "Gelände"])
	if loading:  # around the start: before the drive starts, as jobs of the load
		for piece: Dictionary in p.ground_collision:
			for part: Dictionary in split_piece(piece, COLLISION_PIECE_TRIS):
				jobs.append([func() -> Error:
					var t := Time.get_ticks_usec()
					_ground_add_collision(p.ground_state, Vector2i(part.col, part.row), part)
					_time(p.ms, "ground collision", t)
					return OK, "Gelände"])
	else:  # streaming: queued with the rest, nearest to the bus first (_build_collision_budget)
		jobs.append([func() -> Error:
			for piece: Dictionary in p.ground_collision:
				_queue_ground_piece(p.ground_state, piece)
			return OK, "Gelände"])
	jobs.append([func() -> Error:
		var t := Time.get_ticks_usec()
		_link_objects(id, node, p.get("objects"))
		_time(p.ms, "objects link", t)
		if loading:
			_queue_near_collision()  # the tile is complete: its road/building collision if near the start
		for k: String in p.ms:
			_ms[k] = _ms.get(k, 0.0) + p.ms[k]
		return OK, "Objekte", true])
	return jobs


## Placed objects of a tile (part objects.bin): traffic lights, signs, stop furniture, built
## below `node` (ObjectLayer.create_offline). A broken part is reported and skipped; the tile
## still loads. Returns the decoded objects for _link_objects (null: none). Worker-thread safe.
func _prepare_objects(id: String, meta: Dictionary, node: Node3D) -> PlacedObjects:
	if region.legacy or not region.has_part(id, "objects.bin"):
		return null
	var header: Variant = meta.get("objects")
	var bytes := region.part(id, "objects.bin")
	if bytes.is_empty() or not header is Dictionary or header.get("encoding") != "omniabus-objects-v1":
		push_error("tile %s: objects.bin missing, damaged or without an omniabus-objects-v1 header in tile.json" % id)
		return null
	var objects := PlacedObjects.decode(bytes)
	if objects == null:
		push_error("tile %s: objects.bin refused" % id)
		return null
	if objects.count != int(header.get("count", -1)) or objects.controllers.size() != int(header.get("controllers", 0)):
		push_error("tile %s: objects.bin holds %d objects / %d controllers, tile.json says %s / %s"
			% [id, objects.count, objects.controllers.size(), header.get("count"), header.get("controllers", 0)])
		return null
	var keys: Variant = meta.get("region_keys", [])
	node.add_child(ObjectLayer.create_offline(objects, keys if keys is Array else [], id))
	return objects


## Main-thread rest of the tile's objects (_prepare_objects): its signal controllers, labels and
## lit heads, the stops whose poles it places.
func _link_objects(id: String, node: Node3D, objects: PlacedObjects) -> void:
	var layer := node.get_node_or_null("Objects") as ObjectLayer
	if objects == null or layer == null:
		return
	signals.add_controllers(id, objects.controllers, node.transform)
	layer.finish(signals, not streaming)  # joining a drive: its labels follow over the next frames
	var poles := {}
	for osm: int in layer.linked_stops:
		poles[osm] = layer.linked_stops[osm].map(func(foot: Vector3) -> Vector3: return node.transform * foot)
	_tile_object_stops[id] = poles


## Axis-aligned x/z rectangle of the tile's bounds moved by `xf` (the ground mask needs world x/z).
static func _scene_rect(meta: Dictionary, xf: Transform3D) -> Rect2:
	var b: Dictionary = meta.bounds
	var rect := Rect2()
	for i in 4:
		var p := xf * Vector3(b.min_x if i % 2 == 0 else b.max_x, 0.0, b.min_z if i < 2 else b.max_z)
		rect = Rect2(p.x, p.z, 0.0, 0.0) if i == 0 else rect.expand(Vector2(p.x, p.z))
	return rect


## Ground masks one after the other (each renders in strips over several frames; at once they
## would hold many render targets), only for tiles within MASK_REACH of the focus (bus or ghost),
## nearest first; masks the focus left far behind are freed (a z14 mask is ~8 MB). Every masked
## tile has its own copies of the ground materials, covering the tile plus a margin with the roads
## of all tiles there; the others use the shared materials (no verges, invisible at that distance).
func _update_ground_masks() -> void:
	if _mask_running or _mask_tiles.is_empty():
		return
	var plan := mask_plan(_mask_tiles.map(func(j: Array) -> Rect2: return j[1]),
		_mask_tiles.map(func(j: Array) -> bool: return j[2] != null), _focus_xz(), MASK_REACH)
	for i: int in plan.release:
		_set_ground_materials(_mask_tiles[i][0], [_terrain_material_of(_mask_tiles[i][0]), _materials.roads])
		_mask_tiles[i][2] = null
	if plan.start < 0:
		if not _masks_done:
			_masks_done = true
			ground_masks_done.emit()
		return
	_mask_running = true
	_masks_done = false
	var t := Time.get_ticks_usec()
	var job: Array = _mask_tiles[plan.start]
	var ground: Array[ShaderMaterial] = []
	ground.append(_terrain_material_of(job[0]).duplicate())
	ground.append((_materials.roads as ShaderMaterial).duplicate())
	_set_ground_materials(job[0], ground)
	t = _hitch("ground mask: materials", t)
	var near: Array[Node] = []  # the tiles whose roads can reach into the mask (not every tile's meshes)
	for j: Array in _mask_tiles:
		if (j[1] as Rect2).intersects(job[1]):
			near.append(j[0])
	t = _hitch("ground mask: near tiles", t)
	var mask := GroundMask.new(near, job[1], ground, structures.cover_world())
	t = _hitch("ground mask: scene", t)
	mask.name = "GroundMask"
	mask.finished.connect(func(_tex: ImageTexture) -> void:
		job[2] = ground
		_mask_running = false
		_update_ground_masks.call_deferred(), CONNECT_ONE_SHOT)
	add_child(mask)
	_hitch("ground mask: into the tree", t)


## The tile's terrain material: its own copy if it has a surface raster, else the shared one.
func _terrain_material_of(node: Node3D) -> ShaderMaterial:
	return node.get_meta("terrain_material", _materials.terrain)


## Surface raster of the tile (optional part surface.bin, contract/ground) as a mipmapped coverage
## texture of the hard surface types (SurfaceMap.cover_image): {texture, rect} for
## _apply_surface_map, {} without one. Anything wrong with it: grass, as before. Worker-thread safe.
func _surface_map(id: String, meta: Dictionary) -> Dictionary:
	if not region.has_part(id, "surface.bin") or OS.has_environment("OMNIABUS_DEBUG_NO_SURFACE"):
		return {}
	var s: Variant = meta.get("surface")
	var bytes := region.part(id, "surface.bin")
	var img := SurfaceMap.cover_image(s, bytes, meta.terrain) if s is Dictionary else null
	if img == null:
		push_warning("tile %s: surface raster ignored: %s" % [id, SurfaceMap.problem(s, bytes, meta.terrain)])
		return {}
	var spacing := float(s.spacing)
	return {"texture": ImageTexture.create_from_image(img),
		"rect": Vector4(float(s.min_x), float(s.min_z), 1.0 / (img.get_width() * spacing), 1.0 / (img.get_height() * spacing))}


## The tile's surface raster (_surface_map) on a copy of the terrain material. On the main thread:
## copying a material and setting its parameters ask the renderer, which waits for the main
## thread's next frame when called from a worker.
func _apply_surface_map(node: Node3D, surface: Dictionary) -> void:
	if surface.is_empty():
		return
	var m := (_materials.terrain as ShaderMaterial).duplicate() as ShaderMaterial
	for k: String in _surface_look:
		m.set_shader_parameter(k, _surface_look[k])
	m.set_shader_parameter("surface_cover", surface.texture)
	m.set_shader_parameter("surface_from_world", Projection(node.global_transform.affine_inverse()))
	m.set_shader_parameter("surface_rect", surface.rect)
	node.set_meta("terrain_material", m)
	_set_ground_materials(node, [m, _materials.roads])


static func _set_ground_materials(node: Node3D, mats: Array) -> void:
	for k in 2:
		for mi: Node in node.find_children(["terrain", "roads"][k] + "*", "MeshInstance3D", true, false):
			(mi as MeshInstance3D).material_override = mats[k]


## World x/z of the focus (bus or ghost; neither: null, and every tile counts as near).
func _focus_xz() -> Variant:
	var at := focus_node()
	return Vector2(at.global_position.x, at.global_position.z) if at else null


## The node the ground masks follow: `focus` if set, else the bus (null without either).
func focus_node() -> Node3D:
	if is_instance_valid(focus):
		return focus
	return get_node_or_null(bus_path) as Node3D if not bus_path.is_empty() else null


## Which ground mask to render next and which to free: {start: index of the nearest rect within
## `reach` of `at` without a mask (-1: none), release: indices of masked rects farther than
## 2 * reach}. `at` null: every rect is near.
static func mask_plan(rects: Array, masked: Array, at: Variant, reach: float) -> Dictionary:
	var start := -1
	var best := INF
	var release := []
	for i in rects.size():
		var r: Rect2 = rects[i]
		var d: float = 0.0 if at == null else ((at as Vector2).clamp(r.position, r.end) - at).length()
		if masked[i]:
			if d > 2.0 * reach:
				release.append(i)
		elif d <= reach and d < best:
			start = i
			best = d
	return {"start": start, "release": release}


## Record indices of `lamps` (scene frame) by grid cell (LAMP_CELL) of their head.
static func lamp_cells(lamps: PackedFloat32Array) -> Dictionary:
	var cells := {}
	for i in range(0, lamps.size() - LAMP_RECORD + 1, LAMP_RECORD):
		var key := Vector2i(floori(lamps[i] / LAMP_CELL), floori(lamps[i + 2] / LAMP_CELL))
		if not cells.has(key):
			cells[key] = PackedInt32Array()
		cells[key].append(i)
	return cells


## lamp_heads_near over a lamp view ([[records, cells], …], _lamp_view).
static func lamp_heads_in_view(view: Array, rect: Rect2, xf: Transform3D) -> PackedFloat32Array:
	var heads := PackedFloat32Array()
	for v: Array in view:
		heads.append_array(lamp_heads_near(v[0], v[1], rect, xf))
	return heads


## Heads (x, y, z, moved by `xf`) of the lamps within LAMP_REACH of `rect` (scene x/z).
static func lamp_heads_near(lamps: PackedFloat32Array, cells: Dictionary, rect: Rect2, xf: Transform3D) -> PackedFloat32Array:
	var area := rect.grow(LAMP_REACH)
	var heads := PackedFloat32Array()
	for cx in range(floori(area.position.x / LAMP_CELL), floori(area.end.x / LAMP_CELL) + 1):
		for cz in range(floori(area.position.y / LAMP_CELL), floori(area.end.y / LAMP_CELL) + 1):
			for i: int in cells.get(Vector2i(cx, cz), PackedInt32Array()):
				if area.has_point(Vector2(lamps[i], lamps[i + 2])):
					heads.append_array(_arr3(xf * Vector3(lamps[i], lamps[i + 1], lamps[i + 2])))
	return heads


## Whether a tile near the bus still waits for its ground mask (none on the headless server).
func ground_masks_pending() -> bool:
	if _mask_running:
		return true
	if _mask_tiles.is_empty():
		return false
	return mask_plan(_mask_tiles.map(func(j: Array) -> Rect2: return j[1]),
		_mask_tiles.map(func(j: Array) -> bool: return j[2] != null), _focus_xz(), MASK_REACH).start >= 0


## Lamp records (13 floats each, docs/formats/tile-v0.md) moved by `xf`: head and anchors
## transformed, heading turned by the frame's rotation about the vertical.
static func transform_lamps(records: PackedFloat32Array, xf: Transform3D) -> PackedFloat32Array:
	if xf == Transform3D.IDENTITY:
		return records
	var out := records.duplicate()
	var east := xf.basis * Vector3.RIGHT
	var turn := atan2(-east.z, east.x)  # rotation about +y (counter-clockwise seen from above)
	for i in range(0, out.size() - LAMP_RECORD + 1, LAMP_RECORD):
		for o in [0, 5, 9]:  # head, anchor A, anchor B
			var p := xf * Vector3(out[i + o], out[i + o + 1], out[i + o + 2])
			out[i + o] = p.x
			out[i + o + 1] = p.y
			out[i + o + 2] = p.z
		out[i + 3] += turn
	return out


static func _arr3(v: Vector3) -> PackedFloat32Array:
	return PackedFloat32Array([v.x, v.y, v.z])


## Decodes `terrain.bin` into `heights` (resized in place). Worker-thread safe.
func _decode_terrain(meta: Dictionary, stored: PackedByteArray, heights: PackedFloat32Array) -> Error:
	var t: Dictionary = meta.get("terrain", {})
	var encoding: String = TERRAIN_ENCODINGS.get(region.tile_format(str(meta.get("id", ""))), "")
	if t.get("encoding") != encoding:
		push_error("terrain encoding %s, expected %s" % [t.get("encoding"), encoding])
		return ERR_FILE_UNRECOGNIZED
	if not TerrainBuilder.check_grid(t):  # before decoding or building collision
		return ERR_FILE_CORRUPT
	if not (t.get("offset") is float and t.get("step") is float):
		push_error("terrain: offset and step are required")
		return ERR_FILE_CORRUPT
	var width := int(t.width)
	var depth := int(t.depth)
	var decoded := TerrainBuilder.decode_heights(stored, width, depth, float(t.offset), float(t.step))
	if decoded.size() != width * depth:
		return ERR_FILE_CORRUPT
	heights.append_array(decoded)  # packed arrays are passed by reference
	return OK


## The terrain collision grid cut into pieces of at most COLLISION_PIECE² samples sharing their
## edge rows (Jolt builds a 1025² heightfield in ~110 ms on the main thread, a 257² piece in a few
## ms): [{map, width, depth, position, scale}] in the tile frame.
static func terrain_collision_pieces(t: Dictionary, map: PackedFloat32Array) -> Array:
	var width := int(t.width)
	var depth := int(t.depth)
	var s: float = t.spacing
	var pieces := []
	for z0 in range(0, depth - 1, COLLISION_PIECE - 1):
		for x0 in range(0, width - 1, COLLISION_PIECE - 1):
			var w := mini(COLLISION_PIECE, width - x0)
			var d := mini(COLLISION_PIECE, depth - z0)
			var piece := PackedFloat32Array()
			for r in d:
				var row := (z0 + r) * width + x0
				piece.append_array(map.slice(row, row + w))
			# HeightMapShape3D is centred on its origin with 1 m between samples.
			pieces.append({"map": piece, "width": w, "depth": d, "scale": Vector3(s, 1.0, s),
				"position": Vector3(t.min_x + (x0 + (w - 1) * 0.5) * s, 0.0, t.min_z + (z0 + (d - 1) * 0.5) * s)})
	return pieces


## One piece of terrain collision below `body` (main thread: shapes live in the physics server).
static func _add_terrain_piece(body: Node, piece: Dictionary) -> void:
	var shape := HeightMapShape3D.new()
	shape.map_width = piece.width
	shape.map_depth = piece.depth
	shape.map_data = piece.map
	var col := CollisionShape3D.new()
	col.shape = shape
	col.position = piece.position
	col.scale = piece.scale
	body.add_child(col)


## One chunk of the constrained ground's collision below `body` (main thread, like the terrain
## pieces): the same LOD 0 triangles that are drawn, walls (kerbs) included.
static func _add_ground_piece(body: Node, piece: Dictionary) -> CollisionShape3D:
	var shape := ConcavePolygonShape3D.new()
	shape.set_faces(piece.faces)
	var col := CollisionShape3D.new()
	col.name = piece.name
	col.shape = shape
	col.position = piece.position
	body.add_child(col)
	return col


## The constrained ground of a tile (optional part ground.bin, ADR 0018; C++ GroundBuilder): one
## mesh for terrain, roads, sidewalks and kerbs, added below `parent` as terrain_<row>_<col>_lod<k>,
## roads_ground_…, sidewalks_ground_…, kerbs_ground_… The layer-0 road, sidewalk and kerb meshes of
## meshes.glb are dropped (the `*_elevated_*` ones on bridges and in tunnels stay). LOD 1 and 2 of
## every chunk are built here; LOD 0 and the collision only for the chunks near the start (the rest
## streams in later, _ground_update). Returns {collision (GroundBuilder pieces), state (for _ground)},
## or {} without the part or if it is broken: then the tile keeps today's heightfield terrain and
## road meshes. Worker-thread safe.
func _build_ground(id: String, meta: Dictionary, heights: PackedFloat32Array, heads: PackedFloat32Array,
		parent: Node3D, ms := _ms, focus: Array = []) -> Dictionary:
	if region.legacy or not region.has_part(id, "ground.bin") or OS.has_environment("OMNIABUS_DEBUG_NO_GROUND"):
		return {}
	var g: Variant = meta.get("ground")
	if g is Dictionary and g.get("preview", false):
		return {}  # importer --ground-preview: its meshes.glb already draws the reference mesh over a sunk heightfield
	var builder := _ground_builder(id, meta, heights, heads)
	if builder == null:
		return {}
	var st := builder.get_last_stats()
	var xf := region.transform(anchor, id)
	var size := float(g.get("chunk", 256.0))
	var state := {"id": id, "builder": builder, "centres": {}, "aabb": {}, "lod1": {}, "lod0": {}, "col": {},
		"failed": {}, "gen": {}, "chunk": size}
	var jobs := PackedInt32Array()
	var near: Array[Vector2i] = []
	for key: Vector2i in builder.chunks():
		var c := xf * Vector3((key.x + 0.5) * size, 0.0, (key.y + 0.5) * size)
		state.centres[key] = Vector2(c.x, c.z)
		jobs.append_array([key.x, key.y, 1, key.x, key.y, 2])
		if ground_need(state.centres[key], size, focus) < 0.0:
			near.append(key)
			jobs.append_array([key.x, key.y, 0])
	var ok := builder.mesh(jobs)
	st = builder.get_last_stats()
	if not ok or int(st.get("faces_failed", 0)) > 0 or int(st.get("outlines_failed", 0)) > 0:
		# A face that failed to triangulate would be a hole in the drawn ground and its collision.
		push_warning("tile %s: ground.bin ignored (%d face triangulations, %d chunk outlines failed), the tile keeps its terrain and road meshes"
			% [id, int(st.get("faces_failed", 0)), int(st.get("outlines_failed", 0))])
		return {}
	var built := builder.take()
	for mi: Node in parent.find_children("*", "MeshInstance3D", true, false):
		var n := String(mi.name)
		if (n.begins_with("roads") or n.begins_with("sidewalks") or n.begins_with("kerbs")) and not n.contains("_elevated"):
			mi.get_parent().remove_child(mi)
			mi.free()
	# One AABB per chunk for every kind and LOD (see chunk_aabbs): LOD 2 draws the roads inside
	# the terrain, so roads and terrain must switch at the same distance.
	for c: Dictionary in built.meshes:
		var key := Vector2i(c.col, c.row)
		var box: AABB = (c.mesh as Mesh).get_aabb()
		state.aabb[key] = state.aabb[key].merge(box) if state.aabb.has(key) else box
	for c: Dictionary in built.meshes:
		var key := Vector2i(c.col, c.row)
		var mi := _ground_instance(c, state.aabb[key])
		if int(c.lod) == 1:
			mi.set_meta("ground_lod0", key in near)  # without LOD 0 yet, LOD 1 is drawn from 0 m (_apply_visibility_ranges)
			if not state.lod1.has(key):
				state.lod1[key] = []
			state.lod1[key].append(mi)
		elif int(c.lod) == 0:
			if not state.lod0.has(key):
				state.lod0[key] = []
			state.lod0[key].append(mi)
		parent.add_child(mi)
	for key in near:
		if not state.lod0.has(key):
			state.lod0[key] = []  # meshed (an empty LOD 0 is still done)
	if near.is_empty() and not focus.is_empty():
		builder.release()  # prepared again when the bus comes near (_ground_job); without a focus yet the first update decides
		state.builder = null
	st = builder.get_last_stats()
	ms["ground meshing (C++)"] = ms.get("ground meshing (C++)", 0.0) + float(st.mesh_ms) + float(st.get("prepare_ms", 0.0))
	ms["ground upload"] = ms.get("ground upload", 0.0) + float(st.upload_ms)
	print("tile %s: ground mesh %d faces, %d / %d / %d triangles (LOD 0 near the start / 1 / 2), %d vertices, %d collision triangles, %d of %d chunks with LOD 0, %.0f ms (prepare %.0f, LOD 0/1/2 %.0f/%.0f/%.0f CPU, upload %.0f), %.1f MB prepared"
		% [id, int(st.faces), int(st.triangles_lod0), int(st.triangles_lod1), int(st.triangles_lod2), int(st.vertices),
			int(st.collision_triangles), near.size(), state.centres.size(), float(st.mesh_ms) + float(st.upload_ms) + float(st.get("prepare_ms", 0.0)),
			float(st.get("prepare_ms", 0.0)), float(st.mesh_ms_lod0), float(st.mesh_ms_lod1), float(st.mesh_ms_lod2),
			float(st.upload_ms), float(st.memory) / 1048576.0])
	return {"collision": built.collision, "state": state}


## A GroundBuilder with the tile's ground part prepared (decoded, checked, outlines simplified),
## or null without a usable part. Worker-thread safe.
func _ground_builder(id: String, meta: Dictionary, heights: PackedFloat32Array, heads: PackedFloat32Array) -> GroundBuilder:
	var g: Variant = meta.get("ground")
	var cover: Dictionary = meta.get("groundcover", {})
	if not g is Dictionary or cover.get("encoding") != GROUNDCOVER_ENCODING or not cover.get("palette") is Array:
		push_warning("tile %s: ground.bin without a usable tile.json ground / groundcover entry: ignored" % id)
		return null
	var builder := GroundBuilder.new()
	var options := {"corners": meta.get("corners", []), "seamless": seamless_sides(id, func(n: String) -> bool:
		return region.has_part(n, "ground.bin") and not OS.has_environment("OMNIABUS_DEBUG_NO_GROUND"),
		g.get("shared_edges"))}
	if not builder.prepare(region.part(id, "ground.bin"), g, heights, meta.terrain, region.part(id, "groundcover.bin"),
			cover, GroundCover.palette_colours(cover.palette, region.has_part(id, "water.bin")), heads, options):
		push_warning("tile %s: ground.bin ignored (malformed), the tile keeps its terrain and road meshes" % id)
		return null
	return builder


## Which sides of tile `id` ("z/x/y") meet a neighbour with its own ground: bit k for the quad side
## from corner k to k + 1 (tile.json corners NW, NE, SE, SW: north, east, south, west).
## `shared`: tile.json ground.shared_edges (4 booleans in that order: the importer decided the edge
## together with the tile beyond it); a side it marks false keeps its skirt, and so does every side
## of a tile without a well-formed shared_edges (an older build: not decided with its neighbour).
static func seamless_sides(id: String, has_ground: Callable, shared: Variant = null) -> int:
	var p := id.split("/")
	if p.size() != 3:
		return 0
	var z := p[0]
	var x := int(p[1])
	var y := int(p[2])
	var mask := 0
	var neighbours := [[x, y - 1], [x + 1, y], [x, y + 1], [x - 1, y]]
	var flags: Array = shared if shared is Array and (shared as Array).size() == 4 else [false, false, false, false]
	for k in 4:
		if flags[k] == true and has_ground.call("%s/%d/%d" % [z, neighbours[k][0], neighbours[k][1]]):
			mask |= 1 << k
	return mask


## A MeshInstance3D for a GroundBuilder mesh entry.
static func _ground_instance(c: Dictionary, aabb: AABB) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.name = c.name
	mi.mesh = c.mesh
	mi.position = c.position
	mi.custom_aabb = aabb
	mi.set_meta("ground_lod", int(c.lod))  # visibility and collision tell the ground mesh by this
	return mi


## How far (m) a chunk centred at `centre` (scene x/z, `size` m square) is from being needed by
## `points` ([[x/z, reach], …]): negative = within the reach of one of them.
static func ground_need(centre: Vector2, size: float, points: Array) -> float:
	var need := INF
	for p: Array in points:
		need = minf(need, (centre - (p[0] as Vector2)).length() - size * 0.7072 - float(p[1]))
	return need


## Streaming of the constrained ground (ADR 0018 stage 3): LOD 1 and 2 of every chunk exist from
## the load on; LOD 0 (the finest render mesh) and the collision (its triangles) are built on a
## worker thread for the chunks within reach of the camera (the LOD 0 view distance plus a margin),
## the bus and the fly-mode ghost, and freed again once they are left far behind. Until a chunk
## has its LOD 0, its LOD 1 is drawn from 0 m. A tile's prepared ground (GroundBuilder) is kept
## only while it has chunks near; else it is prepared again on demand.
const GROUND_COLLIDE_REACH := 250.0  # m around the bus and the ghost: LOD 0 with collision
const GROUND_VIEW_MARGIN := 150.0  # m beyond the LOD 0 view distance (camera)
const GROUND_KEEP := 200.0  # m of hysteresis before a chunk's LOD 0 is freed
const GROUND_BATCH := 4  # chunks per worker job
const GROUND_URGENT_REACH := 40.0  # m: a wanted chunk this close to the bus is meshed at once
var _ground := {}  # tile id -> state ({id, node, builder, centres, aabb, lod1, lod0, col, failed, gen, chunk})
var _ground_focus: Array = []  # [[x/z, reach], …] the chunks are wanted for (main thread only; prepare jobs get a copy)
var _ground_task := -1
var _ground_result := {}
var _ground_col_jobs: Array = []  # [state, key, gen, piece] waiting for their collision shape


## [[x/z in this node's frame, reach], …]: the camera (LOD 0 view distance + margin), the bus and
## the ghost (collision reach, at least the camera's).
func _ground_points() -> Array:
	var view := float(Game.terrain_lod_ranges().lod0) + GROUND_VIEW_MARGIN
	var pts := []
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam:
		var c := to_local(cam.global_position)
		pts.append([Vector2(c.x, c.z), view])
	var bus := get_node_or_null(bus_path) as Node3D if not bus_path.is_empty() and is_inside_tree() else null
	for n: Node3D in [bus, focus if is_instance_valid(focus) else null]:
		if n:
			var p := to_local(n.global_position)
			pts.append([Vector2(p.x, p.z), maxf(GROUND_COLLIDE_REACH, view if cam == null else 0.0)])
	return pts


## One streaming step (main thread): collects a finished worker job, frees LOD 0 far behind,
## starts the next job for the nearest wanted chunks. `sync`: everything wanted is meshed now, on
## this thread, collision included (load end, tests).
func _ground_update(sync := false) -> void:
	if _ground.is_empty():
		return
	if _ground_task >= 0:
		if not sync and not WorkerThreadPool.is_task_completed(_ground_task):
			return
		WorkerThreadPool.wait_for_task_completion(_ground_task)
		_ground_task = -1
		_ground_take(_ground_result)
		_ground_result = {}
	_ground_focus = _ground_points()
	var rounds := 0
	while rounds < 10000:  # a script error in a step must not hang the sync loop
		rounds += 1
		var wanted := []  # [need, id, key]
		for id: String in _ground:
			var g: Dictionary = _ground[id]
			var nearest := INF
			for key: Vector2i in g.centres:
				var need := ground_need(g.centres[key], g.chunk, _ground_focus)
				nearest = minf(nearest, need)
				if g.lod0.has(key) or g.failed.has(key):
					if need > GROUND_KEEP:
						_ground_evict(g, key)
				elif need < 0.0:
					wanted.append([need, id, key])
			if g.builder != null and g.lod0.is_empty() and nearest > GROUND_KEEP:
				(g.builder as GroundBuilder).release()  # nothing near: prepared again on demand
				g.builder = null
		if wanted.is_empty():
			break
		if not sync:
			var urgent := _ground_urgent(wanted)
			if not urgent.is_empty():
				# The bus stands on chunks without collision (teleport): those now, the rest later.
				for id: String in urgent:
					var keys: Array[Vector2i] = []
					keys.assign(urgent[id])
					_ground_take(_ground_job(id, _ground[id].builder, keys))
				_build_collision_budget(0)  # only the urgent pieces (near the bus); the rest within the budget
				continue
		wanted.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
		var id: String = wanted[0][1]
		var keys: Array[Vector2i] = []
		for w: Array in wanted:
			if w[1] == id and keys.size() < GROUND_BATCH:
				keys.append(w[2])
		var g: Dictionary = _ground[id]
		var builder: GroundBuilder = g.builder
		if not sync:
			var threads := maxi(1, OS.get_processor_count() / 2)  # beside the renderer and Godot's pool
			var lamps := _lamp_view
			_ground_task = WorkerThreadPool.add_task(func() -> void:
				_ground_result = _ground_job(id, builder, keys, threads, lamps), false, "ground LOD 0 " + id)
			return
		_ground_take(_ground_job(id, builder, keys))
	if sync:
		while not _ground_col_jobs.is_empty():
			_ground_collision_job()


## The wanted chunks ([need, id, key]) under the bus (within GROUND_URGENT_REACH): {id: [key, …]}.
func _ground_urgent(wanted: Array) -> Dictionary:
	var out := {}
	var bus := get_node_or_null(bus_path) as Node3D if not bus_path.is_empty() else null
	if bus == null:
		return out
	var p := to_local(bus.global_position)
	var at := [[Vector2(p.x, p.z), GROUND_URGENT_REACH]]
	for w: Array in wanted:
		var g: Dictionary = _ground[w[1]]
		if ground_need(g.centres[w[2]], g.chunk, at) < 0.0:
			if not out.has(w[1]):
				out[w[1]] = []
			out[w[1]].append(w[2])
	return out


## Worker part of a streaming step: LOD 0 (with collision) of `keys` of tile `id`, the tile's
## ground prepared again first if it was released. Touches no scene state.
func _ground_job(id: String, builder: GroundBuilder, keys: Array[Vector2i], threads := 0, lamps: Variant = null) -> Dictionary:
	var view: Array = _lamp_view if lamps == null else lamps  # a worker gets the main thread's snapshot
	var t := Time.get_ticks_usec()
	if builder == null or not builder.is_prepared():
		var meta := region.meta(id)
		var heights := PackedFloat32Array()
		var xf := region.transform(anchor, id)
		if _decode_terrain(meta, region.part(id, "terrain.bin", false), heights) == OK:
			builder = _ground_builder(id, meta, heights,
				lamp_heads_in_view(view, _scene_rect(meta, xf), xf.affine_inverse()))
	var jobs := PackedInt32Array()
	for key in keys:
		jobs.append_array([key.x, key.y, 0])
	var ok := builder != null and builder.mesh(jobs, threads)
	return {"id": id, "builder": builder, "keys": keys, "ok": ok, "ms": (Time.get_ticks_usec() - t) / 1000.0}


## Main-thread part: the LOD 0 meshes of a finished _ground_job into the tree, their LOD 1 drawn
## from the LOD 0 distance on, collision queued (built within the physics frame budget).
func _ground_take(r: Dictionary) -> void:
	var g: Dictionary = _ground.get(r.get("id", ""), {})
	if g.is_empty() or not is_instance_valid(g.get("node")):
		return
	g.builder = r.builder
	var built: Dictionary = (r.builder as GroundBuilder).take() if r.ok else {"meshes": [], "collision": [], "failed": []}
	var failed := {}
	if not r.ok:
		for key: Vector2i in r.keys:
			failed[key] = true
	for f: Vector3i in built.get("failed", []):
		failed[Vector2i(f.x, f.y)] = true
	var meshes: Node3D = g.node.get_node("Meshes")
	for key: Vector2i in r.keys:
		if failed.has(key):
			# Keep LOD 1 from 0 m and collide with it (a hole in LOD 0 must not drop the bus).
			push_error("tile %s: ground LOD 0 of chunk %s failed to triangulate; LOD 1 stands in" % [r.id, key])
			g.failed[key] = true
			for mi: MeshInstance3D in g.lod1.get(key, []):
				for part: Dictionary in split_piece({"name": "groundcol_lod1_" + mi.name, "position": mi.position,
						"faces": mi.mesh.get_faces()}, COLLISION_PIECE_TRIS):
					_ground_col_jobs.append([g, key, g.gen.get(key, 0), part])
		else:
			g.lod0[key] = []
	for c: Dictionary in built.meshes:
		var key := Vector2i(c.col, c.row)
		var mi := _ground_instance(c, g.aabb.get(key, (c.mesh as Mesh).get_aabb()))
		mi.material_override = _ground_material(meshes, String(c.name))
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if String(c.name).begins_with("terrain") \
			else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if OS.has_environment("OMNIABUS_DEBUG_NO_SHADOWS"):
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.set_meta("terrain_lod", 0)
		mi.visibility_range_end = float(Game.terrain_lod_ranges().lod0)
		meshes.add_child(mi)
		g.lod0[key].append(mi)
	for key: Vector2i in r.keys:
		if not failed.has(key):
			_set_lod0_present(g, key, true)
	for piece: Dictionary in built.collision:
		_queue_ground_piece(g, piece)


## Queues a GroundBuilder collision piece in parts of COLLISION_PIECE_TRIS (_build_collision_budget).
func _queue_ground_piece(g: Dictionary, piece: Dictionary) -> void:
	var key := Vector2i(piece.col, piece.row)
	for part: Dictionary in split_piece(piece, COLLISION_PIECE_TRIS):
		_ground_col_jobs.append([g, key, g.gen.get(key, 0), part])


## A collision piece {name, position, faces, …} cut into pieces of at most `max_tris` triangles
## (names get _1, _2, … from the second on).
static func split_piece(piece: Dictionary, max_tris: int) -> Array:
	var parts := split_faces(piece.faces, max_tris)
	if parts.size() <= 1:
		return [piece]
	var out := []
	for k in parts.size():
		var part := piece.duplicate()
		part.faces = parts[k]
		if k > 0:
			part.name = "%s_%d" % [piece.name, k]
		out.append(part)
	return out


## The material a streamed ground mesh `name` takes: that of a mesh of the same kind already in
## the tile (the tile may have its own copies for the ground mask and the surface raster), else
## the shared one.
func _ground_material(meshes: Node, name: String) -> Material:
	var prefix := name.get_slice("_", 0)
	for mi: Node in meshes.get_children():
		if mi is MeshInstance3D and String(mi.name).begins_with(prefix) and (mi as MeshInstance3D).material_override:
			return (mi as MeshInstance3D).material_override
	return _materials.get(prefix)


## LOD 1 of a chunk starts where LOD 0 ends while LOD 0 is there, else at 0 m.
func _set_lod0_present(g: Dictionary, key: Vector2i, present: bool) -> void:
	for mi: MeshInstance3D in g.lod1.get(key, []):
		mi.set_meta("ground_lod0", present)
		mi.visibility_range_begin = float(Game.terrain_lod_ranges().lod0) if present else 0.0


## Frees a chunk's LOD 0 and collision (queued collision of it is dropped by its generation).
func _ground_evict(g: Dictionary, key: Vector2i) -> void:
	_set_lod0_present(g, key, false)
	for mi: MeshInstance3D in g.lod0.get(key, []):
		if is_instance_valid(mi):
			mi.queue_free()
	for col: Node in g.col.get(key, []):
		if is_instance_valid(col):
			col.queue_free()
	g.lod0.erase(key)
	g.col.erase(key)
	g.failed.erase(key)
	g.gen[key] = int(g.gen.get(key, 0)) + 1


## Builds queued ground collision piece `i` (main thread).
func _ground_collision_job(i := 0) -> void:
	var job: Array = _ground_col_jobs[i]
	_ground_col_jobs.remove_at(i)
	var g: Dictionary = job[0]
	var key: Vector2i = job[1]
	if int(g.gen.get(key, 0)) != int(job[2]) or not is_instance_valid(g.get("node")):
		return  # evicted meanwhile
	_ground_add_collision(g, key, job[3])


func _ground_add_collision(g: Dictionary, key: Vector2i, piece: Dictionary) -> void:
	var col := _add_ground_piece(g.node.get_node("TerrainCollision"), piece)
	if not g.col.has(key):
		g.col[key] = []
	g.col[key].append(col)


## Whether ground streaming still has work for the current focus (wanted chunks without LOD 0, a
## running job, queued collision). Tools wait for false before measuring.
func ground_pending() -> bool:
	if _ground_task >= 0 or not _ground_col_jobs.is_empty():
		return true
	var pts := _ground_points()
	for id: String in _ground:
		var g: Dictionary = _ground[id]
		for key: Vector2i in g.centres:
			if not (g.lod0.has(key) or g.failed.has(key)) and ground_need(g.centres[key], g.chunk, pts) < 0.0:
				return true
	return false


## {chunks: all, lod0: with LOD 0, collision: with collision, prepared: tiles with a prepared builder}.
func ground_stats() -> Dictionary:
	var out := {"chunks": 0, "lod0": 0, "collision": 0, "prepared": 0, "tiles": _ground.size()}
	for id: String in _ground:
		var g: Dictionary = _ground[id]
		out.chunks += g.centres.size()
		out.lod0 += g.lod0.size()
		out.collision += g.col.size()
		out.prepared += 1 if g.builder != null else 0
	return out


## lamps.bin of a tile as floats (13 per lamp), empty if the tile has none.
func _lamp_records(id: String) -> PackedFloat32Array:
	var data := region.part(id, "lamps.bin").to_float32_array()
	var count := int(region.meta(id).get("lamps", {}).get("count", 0))
	if data.size() != count * LAMP_RECORD:
		if data.size() > 0 or count > 0:
			push_error("tile %s: lamps.bin holds %d floats, expected %d lamps" % [id, data.size(), count])
		return PackedFloat32Array()
	return data


## Terrain render meshes from the heightfield (C++ TerrainBuilder): chunks of 256 m, LOD 0-2
## with skirts, ground-cover colours in the vertex RGB, street-light glow in the alpha (LOD 0-1);
## format 0.7 clips them to the tile's corner quad, `holes` cut the tunnel portals out. Added below `parent` as
## terrain_<row>_<col>_lod<lod>. `heads`: lamp heads (x, y, z) in the tile frame.
func _build_terrain_meshes(id: String, meta: Dictionary, heights: PackedFloat32Array, heads: PackedFloat32Array,
		parent: Node3D, holes: Array = [], ms := _ms) -> Error:
	var g: Dictionary = meta.get("groundcover", {})
	if g.get("encoding") != GROUNDCOVER_ENCODING:
		push_error("ground cover encoding %s, expected %s" % [g.get("encoding"), GROUNDCOVER_ENCODING])
		return ERR_FILE_UNRECOGNIZED
	if not g.get("palette") is Array or g.palette.is_empty():
		push_error("ground cover without palette")
		return ERR_FILE_UNRECOGNIZED
	# The raster must cover the terrain exactly (format 0.4): same origin, last sample on the edge.
	var t: Dictionary = meta.terrain
	for axis: Array in [["width", "min_x"], ["depth", "min_z"]]:
		var span: float = (int(t[axis[0]]) - 1) * float(t.spacing)
		var spacing := float(g.get("spacing", 0.0))
		var expected := ceili(span / spacing - 1e-6) + 1 if spacing > 0.0 else -1
		if g.get(axis[1]) != t.get(axis[1]) or int(g.get(axis[0], 0)) != expected:
			push_error("ground cover %s %s / %s %s does not match the terrain (expected %s, %d)"
				% [axis[1], g.get(axis[1]), axis[0], g.get(axis[0]), t.get(axis[1]), expected])
			return ERR_FILE_CORRUPT
	var classes := region.part(id, "groundcover.bin")
	var grid := t.duplicate()
	if meta.has("corners"):
		grid.clip = meta.corners
	if not holes.is_empty():
		grid.holes = holes
	var builder := TerrainBuilder.new()
	var chunks := builder.build(heights, grid, classes, g,
		GroundCover.palette_colours(g.palette, region.has_part(id, "water.bin")), heads)
	if chunks.is_empty():
		return ERR_FILE_CORRUPT
	var union := chunk_aabbs(chunks)
	for c: Dictionary in chunks:
		var mi := MeshInstance3D.new()
		mi.name = c.name
		mi.mesh = c.mesh
		mi.position = c.position
		mi.custom_aabb = union[chunk_key(c.name)]
		parent.add_child(mi)
	var st := builder.get_last_stats()
	ms["meshing (C++)"] = ms.get("meshing (C++)", 0.0) + float(st.mesh_ms)
	ms["mesh upload"] = ms.get("mesh upload", 0.0) + float(st.upload_ms)
	return OK


## `terrain_<row>_<col>` of a chunk name `terrain_<row>_<col>_lod<lod>`.
static func chunk_key(chunk_name: String) -> String:
	return chunk_name.substr(0, chunk_name.rfind("_"))


## Union of the mesh AABBs (in the node frame) of all LODs per chunk key. Godot measures a visibility
## range from the centre of the instance's AABB, which differs per LOD (skirt depth, clipped edges)
## and lies ~700 m above the node origin: with a per-LOD AABB a chunk flipped between LODs at a
## slightly different distance for each of them, leaving the whole chunk empty (or doubled) in
## the band between. One shared AABB makes all LODs of a chunk switch at the same distance.
static func chunk_aabbs(chunks: Array) -> Dictionary:
	var union := {}
	for c: Dictionary in chunks:
		var key := chunk_key(c.name)
		var box: AABB = (c.mesh as Mesh).get_aabb()
		union[key] = union[key].merge(box) if union.has(key) else box
	return union


## Road surfaces get their own collision so wheels ride on them, not on the terrain below.
func _add_collision_bodies(node: Node3D) -> void:
	var body := StaticBody3D.new()
	body.name = "RoadCollision"
	node.add_child(body)
	var building_body := StaticBody3D.new()
	building_body.name = "BuildingCollision"
	node.add_child(building_body)


func _physics_process(_delta: float) -> void:
	_collision_tick += 1
	var t := Time.get_ticks_usec()
	if _collision_tick % 15 == 0:
		_queue_near_collision()
		t = _hitch("queue near collision", t)
		_update_ground_masks()
		t = _hitch("ground masks", t)
	# After a slow frame several physics steps run in a row: the streaming work below runs in the
	# first of them only, so the frame does not grow with each catch-up step.
	_ground_guard()
	if _collision_tick % 5 == 0:
		_ground_due = true  # noted before the gate: at 24 fps every first step of a frame has the same tick % 5
	var frame := Engine.get_process_frames()
	if frame == _collision_frame:
		return
	_collision_frame = frame
	if _ground_due and not loading:
		_ground_due = false
		_ground_update()
		ground_updates += 1
		t = _hitch("ground update", t)
	_build_collision_budget(COLLISION_BUDGET_USEC)


## Seconds the bus has been held because nothing collides below it (0 = not held).
var ground_hold_s := 0.0
var ground_guard := false  ## _ground_guard on (a store start; tests set it)
var no_data_back := false  ## the guard put the bus back: no map data ahead (HUD, until _check_no_data ends it)
var _ground_trail: Array[Transform3D] = []  # recent bus poses with ground below, one per GROUND_TRAIL_STEP m
var _no_data_from := ""  # id of the tile the bus was held over when it was put back ("" = none)
var _no_data_at := Vector3.ZERO  # where it was put back (this node's frame)
const NO_DATA_CLEAR_M := 100.0  # m from the put-back pose: the driver has turned away
const HOLD_BACK_S := 2.0  # s held over a tile that cannot be had before the bus is put back
const GROUND_TRAIL_STEP := 2.0  # m between trail poses
const GROUND_TRAIL_LEN := 20  # poses kept
const PUT_BACK_M := 15.0  # m back along the trail from the last pose with ground (the whole bus on ground)
var _hold_velocity := [Vector3.ZERO, Vector3.ZERO]  # linear, angular velocity when the hold began
const GUARD_RAY_UP := 1.5  # m above the bus origin the guard ray starts (inside the bus: excluded)
const GUARD_RAY_DOWN := 300.0  # m below it: an airborne bus still finds ground


## Streaming safety net: a tile, or the collision below the bus, can be late (slow download,
## offline, the bus far faster than the streaming). If nothing collides below the bus it is held
## where it is (frozen, its velocity kept) until there is ground again, instead of falling
## through the world; stream_status().holding tells the HUD. Only a store start, only a rigid
## bus that nobody else froze.
func _ground_guard() -> void:
	if not ground_guard or loading:
		return
	var bus := get_node_or_null(bus_path) as RigidBody3D if not bus_path.is_empty() else null
	if bus == null or not bus.is_inside_tree() or (bus.freeze and ground_hold_s <= 0.0):
		return
	var from := bus.global_position + Vector3.UP * GUARD_RAY_UP
	var q := PhysicsRayQueryParameters3D.create(from, from + Vector3.DOWN * (GUARD_RAY_UP + GUARD_RAY_DOWN))
	q.exclude = [bus.get_rid()]
	var ground := not bus.get_world_3d().direct_space_state.intersect_ray(q).is_empty()
	if ground and ground_hold_s <= 0.0:
		_remember_ground_pose(bus.global_transform)
		return
	if not ground and ground_hold_s > HOLD_BACK_S and not _ground_trail.is_empty() and _bus_tile_missing(bus):
		# Nothing will come here (edge of the built map, offline, a failed download): back to where
		# there was ground under the whole bus, upright and standing, so the driver can turn away.
		push_warning("streaming: no map data where the bus is, put back %.0f m to ground" % PUT_BACK_M)
		var held := scene_tile(to_local(bus.global_position))
		_no_data_from = NeededSet.id(held) if held != Vector2i(-1, -1) else ""
		bus.global_transform = put_back_pose(_ground_trail, PUT_BACK_M)
		_hold_velocity = [Vector3.ZERO, Vector3.ZERO]
		no_data_back = true
		_no_data_at = to_local(bus.global_position)
		ground = true
	if not ground and ground_hold_s <= 0.0:
		_hold_velocity = [bus.linear_velocity, bus.angular_velocity]
		bus.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
		bus.freeze = true
		ground_hold_s = get_physics_process_delta_time()
		push_warning("streaming: no ground below the bus at %s, holding it until its collision is there" % bus.global_position)
		stream_changed.emit()
	elif not ground:
		ground_hold_s += get_physics_process_delta_time()
	elif ground_hold_s > 0.0:
		print("streaming: ground below the bus again after %.1f s, released" % ground_hold_s)
		ground_hold_s = 0.0
		bus.freeze = false
		bus.linear_velocity = _hold_velocity[0]
		bus.angular_velocity = _hold_velocity[1]
		stream_changed.emit()


func _remember_ground_pose(xf: Transform3D) -> void:
	if _ground_trail.is_empty() or _ground_trail[-1].origin.distance_to(xf.origin) >= GROUND_TRAIL_STEP:
		_ground_trail.append(xf)
		if _ground_trail.size() > GROUND_TRAIL_LEN:
			_ground_trail.pop_front()


## The pose `back_m` back along `trail` (oldest first) from its newest pose (the oldest if the trail
## is shorter), upright (yaw only) and 0.3 m up: the whole bus stands on ground there, not only
## its origin (the front axle is 3.3 m ahead of it).
static func put_back_pose(trail: Array[Transform3D], back_m: float) -> Transform3D:
	var newest: Vector3 = trail[-1].origin
	var pick: Transform3D = trail[0]
	for i in range(trail.size() - 1, -1, -1):
		if trail[i].origin.distance_to(newest) >= back_m:
			pick = trail[i]
			break
	var fwd := -pick.basis.z
	var yaw := atan2(-fwd.x, -fwd.z)
	return Transform3D(Basis(Vector3.UP, yaw), pick.origin + Vector3.UP * 0.3)


## Ends no_data_back once its reason is gone: the tile the bus was held over can be had after all
## (not in `missing` any more), or the bus is NO_DATA_CLEAR_M away from where it was put back.
## `bus` in this node's frame.
func _check_no_data(bus: Vector3) -> void:
	if not no_data_back:
		return
	if (not _no_data_from.is_empty() and not _no_data_from in missing) or bus.distance_to(_no_data_at) > NO_DATA_CLEAR_M:
		no_data_back = false
		stream_changed.emit()


## Whether the tile under the bus is one that cannot be had now (TileWorld.missing) or has no
## frame to speak of (no tile origin).
func _bus_tile_missing(bus: Node3D) -> bool:
	var t := scene_tile(to_local(bus.global_position))
	return t == Vector2i(-1, -1) or NeededSet.id(t) in missing


## Builds queued collision pieces within `budget_usec`: ground first (nearest to the bus first,
## those within COLLISION_URGENT_REACH whatever the budget), then roads and buildings (nearest
## first). A piece is started only while the budget lasts; one piece is a few ms at most.
func _build_collision_budget(budget_usec: int) -> void:
	var t0 := Time.get_ticks_usec()
	var t := t0
	while not _ground_col_jobs.is_empty():
		var i := _nearest_ground_job()
		var urgent: bool = _ground_jobs_d[i] <= COLLISION_URGENT_REACH
		if not urgent and Time.get_ticks_usec() - t0 >= budget_usec:
			break
		_ground_collision_job(i)
		t = _hitch("ground collision job", t)
	while not _collision_jobs.is_empty():
		var over := Time.get_ticks_usec() - t0 >= budget_usec
		var i := _nearest_collision_job(over)  # over the budget: only drivable pieces can be urgent
		if i < 0 or over and _collision_job_d > COLLISION_URGENT_REACH:
			break
		_build_collision_job(i)
		t = _hitch("road/building collision job", t)


var _ground_jobs_d := PackedFloat32Array()  # distance to the bus per ground job (_nearest_ground_job)


## Index of the queued ground collision job nearest to the bus (x/z of its chunk centre); fills
## _ground_jobs_d. 0 without a bus.
func _nearest_ground_job() -> int:
	_ground_jobs_d.resize(_ground_col_jobs.size())
	var at: Variant = _bus_xz()
	var best := 0
	for i in _ground_col_jobs.size():
		var job: Array = _ground_col_jobs[i]
		var g: Dictionary = job[0]
		var c: Variant = g.centres.get(job[1])
		# To the chunk's extent (half diagonal, as ground_need), not its centre: a 256 m chunk under
		# the bus is far more than COLLISION_URGENT_REACH from its centre.
		var d: float = maxf(0.0, (c as Vector2).distance_to(at) - float(g.chunk) * 0.7072) \
			if at != null and c != null else INF
		_ground_jobs_d[i] = d
		if d < _ground_jobs_d[best]:
			best = i
	return best


var _collision_job_d := INF  # distance of the piece _nearest_collision_job returned


## Index of the queued road/building/structure collision piece nearest to the bus (0 without a
## bus; `drivable`: roads and structures only, -1 if there is none); its distance in
## _collision_job_d.
func _nearest_collision_job(drivable := false) -> int:
	var at: Variant = _bus_xz()
	_collision_job_d = INF
	if at == null:
		return -1 if drivable else 0
	var best := -1
	var best_d := INF
	for i in _collision_jobs.size():
		if drivable and _collision_jobs[i][6] == COL_BUILDING:
			continue
		var r: Rect2 = _collision_jobs[i][4]
		var d: float = ((at as Vector2).clamp(r.position, r.end) - at).length_squared()
		if d < best_d:
			best_d = d
			best = i
	_collision_job_d = sqrt(best_d)
	return best


## The bus's x/z in this node's frame (null without a bus).
func _bus_xz() -> Variant:
	var bus := get_node_or_null(bus_path) as Node3D if not bus_path.is_empty() else null
	if bus == null or not bus.is_inside_tree():
		return null
	var p := to_local(bus.global_position)
	return Vector2(p.x, p.z)


## OMNIABUS_HITCH_LOG: prints `what` when it took longer than HITCH_MS since `since` (usec);
## returns now, for the next step.
static func _hitch(what: String, since: int) -> int:
	var now := Time.get_ticks_usec()
	FrameSteps.add(what, now - since)
	if _hitch_log and now - since > HITCH_MS * 1000.0:
		print("hitch: %s %.0f ms" % [what, (now - since) / 1000.0])
	return now


## Queues the road/building meshes of every tile within `collision_reach` of the bus (all tiles
## if there is no bus).
func _queue_near_collision() -> void:
	var bus := get_node_or_null(bus_path) as Node3D if not bus_path.is_empty() else null
	var at := Vector2.ZERO
	if bus:
		var p := to_local(bus.global_position)
		at = Vector2(p.x, p.z)
	var i := 0
	while i < _collision_tiles.size():
		var job: Array = _collision_tiles[i]
		var r: Rect2 = job[0]
		if bus and (at.clamp(r.position, r.end) - at).length() > collision_reach:
			i += 1
			continue
		_collision_tiles.remove_at(i)
		var node: Node3D = job[2]
		for n in (job[1] as Node).find_children("*", "MeshInstance3D", true, false):
			var name := String(n.name)
			var body: Node
			var kind := COL_ROAD
			if name.begins_with("buildings"):
				if not OS.has_environment("OMNIABUS_DEBUG_NO_BUILDING_COLLISION"):
					body = node.get_node("BuildingCollision")
					kind = COL_BUILDING
			elif n.has_meta("ground_lod"):
				continue  # the constrained ground collides through TerrainCollision
			elif name.begins_with("roads") or name.begins_with("sidewalks") or name.begins_with("kerbs"):
				body = node.get_node("RoadCollision")
			if body:
				_queue_mesh_collision(n as MeshInstance3D, body, node, kind)


## Queues the collision of `mi` (below tile `node`) in pieces of COLLISION_PIECE_TRIS. Its faces
## come from the glTF data on the worker (meta collision_faces, _prepare_tile); reading them from
## the mesh would read the vertex buffers back from the GPU on the main thread.
func _queue_mesh_collision(mi: MeshInstance3D, body: Node, node: Node3D, kind: int) -> void:
	var faces: PackedVector3Array = mi.get_meta("collision_faces") if mi.has_meta("collision_faces") else mi.mesh.get_faces()
	mi.remove_meta("collision_faces")
	_queue_faces(faces, body, node, node.global_transform.affine_inverse() * mi.global_transform, "col_" + mi.name, kind)


## Queues `faces` (frame `xf` within tile `node`) as collision below `body`, in pieces of
## COLLISION_PIECE_TRIS; "nearest first" and the urgent reach use each piece's x/z bounds.
func _queue_faces(faces: PackedVector3Array, body: Node, node: Node3D, xf: Transform3D, col_name: String, kind: int) -> void:
	var pieces := split_faces(faces, COLLISION_PIECE_TRIS)
	var to_scene := transform.affine_inverse() * node.global_transform * xf
	for k in pieces.size():
		var box := to_scene * TerrainBuilder.faces_aabb(pieces[k])
		_collision_jobs.append([pieces[k], body, node, xf, Rect2(box.position.x, box.position.z, box.size.x, box.size.z),
			col_name if k == 0 else "%s_%d" % [col_name, k], kind])


## `faces` (3 vertices per triangle) in pieces of at most `max_tris` triangles each, in order.
static func split_faces(faces: PackedVector3Array, max_tris: int) -> Array[PackedVector3Array]:
	var out: Array[PackedVector3Array] = []
	var tris := faces.size() / 3
	if tris <= max_tris:
		if tris > 0:
			out.append(faces)
		return out
	var n := ceili(float(tris) / max_tris)
	var per := ceili(float(tris) / n)  # even pieces
	for k in n:
		out.append(faces.slice(k * per * 3, mini((k + 1) * per, tris) * 3))
	return out


## Triangles (3 vertices each, in the mesh frame) of every triangle surface of `im`. Worker-thread
## safe (the glTF data lives on the CPU; ArrayMesh.get_faces would read the GPU buffers back).
static func importer_faces(im: ImporterMesh) -> PackedVector3Array:
	var out := PackedVector3Array()
	for s in im.get_surface_count():
		if im.get_surface_primitive_type(s) != Mesh.PRIMITIVE_TRIANGLES:
			continue
		var arrays := im.get_surface_arrays(s)
		var v: Variant = arrays[Mesh.ARRAY_VERTEX]
		if v == null:
			continue
		var idx: Variant = arrays[Mesh.ARRAY_INDEX]
		out.append_array(TerrainBuilder.indexed_faces(v, idx if idx != null else PackedInt32Array()))
	return out


## Builds queued road/building collision piece `i` (main thread).
func _build_collision_job(i := 0) -> void:
	var job: Array = _collision_jobs[i]
	_collision_jobs.remove_at(i)
	var node: Node3D = job[2]
	if not is_instance_valid(node) or not is_instance_valid(job[1]):
		return
	var shape := ConcavePolygonShape3D.new()
	shape.backface_collision = job[6] == COL_STRUCTURE  # thin parapets and walls: solid from both sides
	shape.set_faces(job[0])
	var col := CollisionShape3D.new()
	col.name = job[5]
	col.shape = shape
	col.transform = job[3]
	(job[1] as Node).add_child(col)


## Level of detail: terrain chunks come in LODs (`_lod0` near … `_lod2` far); small road
## details fade out with distance. Ranges in metres from the camera.
const LOD_RANGES := {
	"lod0": Vector2(0.0, 220.0),  # finest terrain is the costliest layer: keep it close
	"lod1": Vector2(220.0, 1200.0),
	"lod2": Vector2(1200.0, 0.0),  # 0 = no upper limit
}
const DETAIL_RANGES := {"markings": 300.0, "kerbs": 300.0, "sidewalks": 700.0, "roads": 2500.0,
	"buildings": 1800.0}


func _apply_visibility_ranges(root: Node) -> void:
	for node in root.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		var n := String(mi.name)
		if n.begins_with("terrain") or mi.has_meta("ground_lod"):  # the constrained ground switches LODs with the terrain
			var lod := n.get_slice("_", n.get_slice_count("_") - 1)
			var r: Vector2 = LOD_RANGES.get(lod, Vector2.ZERO)
			if LOD_RANGES.has(lod):
				mi.set_meta("terrain_lod", int(lod.trim_prefix("lod")))  # see Game.apply_terrain_quality
			mi.visibility_range_begin = r.x if mi.get_meta("ground_lod0", true) else 0.0  # ground chunk without LOD 0 yet
			mi.visibility_range_end = r.y
		else:
			for prefix in DETAIL_RANGES:
				if n.begins_with(prefix):
					mi.visibility_range_end = DETAIL_RANGES[prefix]
					mi.visibility_range_end_margin = 20.0


const TREE_CHUNK := 256.0  # m
const TREE_RANGE := 650.0  # m, trees fade out beyond this distance (forests stay dark green on the ground)
const TREE_LODS := [0.0, 100.0, 250.0]  # m, start of each tree LOD (see _tree_model)


## Packed MultiMesh buffer (TRANSFORM_3D + colours: 12 floats of transform rows, then RGBA, per
## instance) for the trees at `idx` (offsets into `data`, 5 floats each: x, y, z, height, kind).
## Built by hand and assigned to every LOD: reading `MultiMesh.buffer` back is empty on the
## headless dummy renderer, which made copying it between LODs fail there.
static func tree_buffer(data: PackedFloat32Array, idx: PackedInt32Array, centre: Vector3) -> PackedFloat32Array:
	var buf := PackedFloat32Array()
	buf.resize(idx.size() * 16)
	for j in idx.size():
		var b := idx[j]
		var h := data[b + 3]
		var rot := fposmod(data[b] * 12.9898 + data[b + 2] * 78.233, TAU)
		var basis := Basis(Vector3.UP, rot).scaled(Vector3(h, h, h))
		var origin := Vector3(data[b], data[b + 1], data[b + 2]) - centre
		var shade := 0.85 + 0.3 * fposmod(data[b] * 0.731 + data[b + 2] * 0.377, 1.0)
		var o := j * 16
		for r in 3:
			buf[o + r * 4] = basis[0][r]
			buf[o + r * 4 + 1] = basis[1][r]
			buf[o + r * 4 + 2] = basis[2][r]
			buf[o + r * 4 + 3] = origin[r]
		buf[o + 12] = shade
		buf[o + 13] = shade
		buf[o + 14] = shade * 0.95
		buf[o + 15] = 1.0
	return buf


## Trees: per chunk and kind (0 broadleaf, 1 conifer) one MultiMesh per LOD, all sharing the
## instances; unit-height models scaled per instance; colours vary slightly per tree (seeded by
## position, deterministic).
func _load_trees(bytes: PackedByteArray, count: int, parent: Node3D) -> void:
	var data := bytes.to_float32_array()
	if data.size() != count * 5:
		push_error("trees.bin has unexpected size")
		return
	var models := _tree_models
	var buckets := {}
	for i in count:
		var b := i * 5
		var key := Vector3i(floori(data[b] / TREE_CHUNK), floori(data[b + 2] / TREE_CHUNK), int(data[b + 4]))
		if not buckets.has(key):
			buckets[key] = PackedInt32Array()
		buckets[key].append(b)
	for key in buckets:
		var idx: PackedInt32Array = buckets[key]
		var centre := Vector3((key.x + 0.5) * TREE_CHUNK, 0.0, (key.y + 0.5) * TREE_CHUNK)
		var buf := tree_buffer(data, idx, centre)
		for lod in TREE_LODS.size():
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_colors = true
			# The mesh before the instances: setting it on a filled MultiMesh makes the renderer
			# read the buffer back from the GPU for the new AABB (a GPU stall per MultiMesh).
			mm.mesh = models[key.z][lod]
			mm.instance_count = idx.size()
			mm.buffer = buf
			var inst := MultiMeshInstance3D.new()
			inst.multimesh = mm
			inst.position = centre
			inst.set_meta("tree_lod", lod)  # Game.apply_tree_quality sets the ranges below per quality level
			inst.visibility_range_begin = TREE_LODS[lod]
			inst.visibility_range_end = TREE_LODS[lod + 1] if lod + 1 < TREE_LODS.size() else TREE_RANGE
			if lod + 1 == TREE_LODS.size():
				# Only the outer edge fades: fading draws the chunk alpha-blended, far too
				# expensive for the switches between LODs.
				inst.visibility_range_end_margin = 50.0
				inst.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
			if lod > 0:
				inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF  # beyond the shadow distance
			parent.add_child(inst)


## A tree one metre high (scaled per instance): a bark-textured trunk (plus a few branches for
## broadleaf trees, visible in winter) and a crown of alpha-tested foliage cards around a dark
## inner volume. LOD 0 has many small cards, LOD 1 a few large ones, LOD 2 only a full-size
## volume (foliage cards are mostly overdraw at that distance).
func _tree_model(conifer: bool, lod: int) -> ArrayMesh:
	var near := lod == 0
	var bark := StandardMaterial3D.new()
	bark.albedo_texture = load("res://assets/textures/bark/color.jpg")
	bark.normal_enabled = near
	bark.normal_texture = load("res://assets/textures/bark/normal.jpg")
	bark.albedo_color = Color(0.62, 0.58, 0.55)
	bark.roughness = 0.95
	bark.uv1_scale = Vector3(2.0, 8.0, 1.0) if conifer else Vector3(2.0, 3.0, 1.0)
	var crown_mat := ShaderMaterial.new()
	crown_mat.shader = preload("res://shaders/tree_crown.gdshader")
	crown_mat.set_shader_parameter("conifer", conifer)
	var tex: Texture2D = load("res://assets/textures/foliage/%s.png" % ("conifer" if conifer else "crown"))
	crown_mat.set_shader_parameter("foliage_tex", tex)
	crown_mat.set_shader_parameter("texture_size", Vector2(tex.get_width(), tex.get_height()))
	var core_mat: ShaderMaterial = crown_mat.duplicate()
	core_mat.shader = preload("res://shaders/tree_crown_core.gdshader")
	core_mat.set_shader_parameter("far", lod == 2)  # the volume is the whole crown: bare twigs in winter

	var rng := RandomNumberGenerator.new()
	rng.seed = 38 + int(conifer) * 3 + lod
	var wood := SurfaceTool.new()
	wood.begin(Mesh.PRIMITIVE_TRIANGLES)
	var cards := SurfaceTool.new()
	cards.begin(Mesh.PRIMITIVE_TRIANGLES)
	var core := SurfaceTool.new()
	core.begin(Mesh.PRIMITIVE_TRIANGLES)
	var sides := 6 if near else 4
	core_mat.set_shader_parameter("u_wrap", sides * 0.5)  # see _core: u = face index * 0.5
	if conifer:
		_limb(wood, Vector3.ZERO, Vector3(0.0, 0.92, 0.0), 0.017, 0.004, sides)
		if lod < 2:
			_conifer_cards(cards, rng, near)
			if not near:  # near sprays are dense enough; a core only showed as a dark cone
				_core(core, Vector3(0.0, 0.12, 0.0), 0.8, Vector2(0.15, 0.0), sides, Vector2(2.0, -8.0))
		else:
			_core(core, Vector3(0.0, 0.1, 0.0), 0.9, Vector2(0.22, 0.0), sides, Vector2(2.0, -6.0))
	else:
		_limb(wood, Vector3.ZERO, Vector3(0.0, 0.42, 0.0), 0.022, 0.015, sides)
		var centre := Vector3(0.0, 0.64, 0.0)
		if near:
			for k in 5:
				var a := TAU * (k + rng.randf_range(-0.2, 0.2)) / 5.0
				var tip := centre + Vector3(cos(a) * 0.2, rng.randf_range(-0.02, 0.18), sin(a) * 0.2)
				_limb(wood, Vector3(0.0, 0.38, 0.0), tip, 0.01, 0.003, 4)
		if lod < 2:
			_broadleaf_cards(cards, rng, centre, near)
			_core(core, centre - Vector3(0.0, 0.1, 0.0), 0.27, Vector2(0.12, 0.12), sides)
		else:
			_core(core, centre - Vector3(0.0, 0.26, 0.0), 0.55, Vector2(0.27, 0.27), sides)
	wood.generate_normals()
	var mesh := ArrayMesh.new()
	wood.commit(mesh)
	mesh.surface_set_material(0, bark)
	if lod < 2:
		cards.commit(mesh)
		mesh.surface_set_material(mesh.get_surface_count() - 1, crown_mat)
	core.commit(mesh)
	mesh.surface_set_material(mesh.get_surface_count() - 1, core_mat)
	return mesh


## A closed, dark inner crown volume from `base` up `height`: a cone or spindle with radius
## `radii.x` at the bottom ring and `radii.y` at the top ring (plus a pointed top). The atlas
## repeats every two faces and ring (times `uv_scale`; conifers: one spray per face, several
## sprays up the cone, pointing down).
func _core(st: SurfaceTool, base: Vector3, height: float, radii: Vector2, sides: int,
		uv_scale := Vector2.ONE) -> void:
	var rings := [[0.0, radii.x * 0.6], [0.25, radii.x], [0.7, lerpf(radii.x, radii.y, 0.6)], [1.0, 0.0]]
	var cone := radii.y < radii.x * 0.5
	if cone:  # conifer: straight cone
		rings = [[0.0, radii.x], [1.0, 0.0]]
	var centre := base + Vector3(0.0, height * 0.45, 0.0)
	for r in rings.size() - 1:
		for i in sides:
			var p := []
			for c in [[r, i], [r + 1, i], [r + 1, i + 1], [r, i + 1]]:
				var ring: Array = rings[c[0]]
				var ang := TAU * float(c[1]) / sides
				p.append(base + Vector3(cos(ang) * ring[1], height * ring[0], sin(ang) * ring[1]))
			var uv := [Vector2(i, r), Vector2(i, r + 1), Vector2(i + 1, r + 1), Vector2(i + 1, r)]
			for t in [0, 2, 1, 0, 3, 2]:
				var v: Vector3 = p[t]
				# Cones shade like their surface, tilted up a little (normals from the centre
				# pointed down on the tall thin cone: it was black below); spindles like a sphere.
				var n := (v - centre).normalized()
				if cone:
					var radial := Vector3(v.x - base.x, 0.0, v.z - base.z)
					n = (radial.normalized() + Vector3(0.0, radii.x / height + 0.3, 0.0)).normalized()
				st.set_normal(n)
				st.set_uv(uv[t] * 0.5 * uv_scale)
				st.set_uv2(Vector2(0.0, 0.5))
				st.add_vertex(p[t])


## A tapered prism from `a` to `b` (trunk or branch); v runs along it, u around it.
func _limb(st: SurfaceTool, a: Vector3, b: Vector3, r0: float, r1: float, sides: int) -> void:
	var axis := (b - a).normalized()
	var side := axis.cross(Vector3.FORWARD if absf(axis.y) > 0.9 else Vector3.UP).normalized()
	var up := side.cross(axis)
	var length := a.distance_to(b)
	for i in sides:
		var quad := []
		for k in [i, i + 1]:
			var ang := TAU * float(k) / sides
			var dir := side * cos(ang) + up * sin(ang)
			quad.append([a + dir * r0, b + dir * r1, float(k) / sides])
		var p := [quad[0][0], quad[0][1], quad[1][1], quad[1][0]]
		var uv := [Vector2(quad[0][2], 0.0), Vector2(quad[0][2], length), Vector2(quad[1][2], length),
			Vector2(quad[1][2], 0.0)]
		for t in [0, 2, 1, 0, 3, 2]:
			st.set_uv(uv[t])
			st.add_vertex(p[t])


## One foliage card: `base` is the bottom centre (where the twigs start in the atlas), the card
## extends along `along` with the given width, `normal_centre` bends its normals outwards (with
## `cone`, each vertex bends away from the trunk axis instead, like the surface of a cone).
## `occlusion` is the ambient light at the base (x) and at the tip (y) of the card; `v_range` the
## atlas V at the base and at the tip (a part of the image for bent sprays made of segments).
func _card(st: SurfaceTool, base: Vector3, along: Vector3, across: Vector3, u0: float, u1: float,
		normal_centre: Vector3, card_rand: float, occlusion: Vector2, cone := false,
		v_range := Vector2(1.0, 0.0)) -> void:
	var p := [base - across * 0.5, base + along - across * 0.5, base + along + across * 0.5, base + across * 0.5]
	var uv := [Vector2(u0, v_range.x), Vector2(u0, v_range.y), Vector2(u1, v_range.y), Vector2(u1, v_range.x)]
	for t in [0, 1, 2, 0, 2, 3]:
		var v: Vector3 = p[t]
		var c := Vector3(0.0, v.y - Vector2(v.x, v.z).length() * 0.6, 0.0) if cone else normal_centre
		st.set_normal((v - c).normalized())
		st.set_uv(uv[t])
		st.set_uv2(Vector2(card_rand, occlusion.y if t == 1 or t == 2 else occlusion.x))
		st.add_vertex(v)


## Broadleaf crown: cards spread over an ellipsoid (Fibonacci sphere, jittered), each with its
## twigs pointing outwards from the crown centre and turned randomly around that direction.
func _broadleaf_cards(st: SurfaceTool, rng: RandomNumberGenerator, centre: Vector3, near: bool) -> void:
	var n := 24 if near else 7
	var size := 0.28 if near else 0.42
	var radii := Vector3(0.27, 0.27, 0.27)
	for i in n:
		var y := 1.0 - 2.0 * (i + 0.5) / n
		var r := sqrt(1.0 - y * y)
		var phi := i * 2.39996 + rng.randf_range(-0.3, 0.3)
		var dir := Vector3(cos(phi) * r, y * 0.85 + 0.1, sin(phi) * r).normalized()
		var depth := rng.randf_range(0.35, 0.8)
		var base := centre + dir * radii * depth - dir * size * 0.35
		var spin := rng.randf_range(0.0, TAU)
		var across := dir.cross(Vector3.UP if absf(dir.y) < 0.95 else Vector3.RIGHT).normalized()
		across = across.rotated(dir, spin) * size
		var along := (dir * 0.75 + across.normalized().cross(dir) * 0.25).normalized() * size
		var occlusion := clampf(0.35 + depth * 0.5 + dir.y * 0.25, 0.0, 1.0)
		# Twigs start inside the crown's shade, the leaves at the tip are in the light.
		_card(st, base, along, across, 0.0, 0.5, centre - Vector3(0.0, 0.1, 0.0), rng.randf(),
			Vector2(occlusion * 0.75, minf(occlusion + 0.15, 1.0)))


## Conifer crown: tiers of drooping sprays around the trunk, shorter towards the top, each
## tier turned randomly, plus a crossed pair of upright cards as the leader. Near trees bend
## every spray (a flatter inner and a hanging outer segment), so the tiers keep their volume
## (an extra upright card per spray cost up to 3 ms in the spruce group: overdraw).
## Normals follow the crown's cone; the sprays are dark at the trunk and light at the tips.
func _conifer_cards(st: SurfaceTool, rng: RandomNumberGenerator, near: bool) -> void:
	var tiers := 10 if near else 6
	for w in tiers:
		var t := (w + rng.randf_range(-0.2, 0.2)) / tiers
		var y := lerpf(0.12, 0.84, t)
		var length := lerpf(0.25, 0.06, t)
		var count := 7 if near else 5
		var offset := rng.randf_range(0.0, TAU)
		for k in count:
			var a := offset + TAU * k / count + rng.randf_range(-0.3, 0.3)
			var out := Vector3(cos(a), 0.0, sin(a))
			var l := length * rng.randf_range(0.8, 1.15)
			# Lower sprays droop more (heavier, older branches).
			var along := (out - Vector3(0.0, rng.randf_range(0.35, 0.6) + (1.0 - t) * 0.25, 0.0)).normalized() * l
			var side := Vector3(-out.z, 0.0, out.x)
			var across := (side + Vector3.UP * rng.randf_range(-0.35, 0.35)).normalized() * l * 0.8
			var start := Vector3(0.0, y, 0.0) - along * 0.1
			var occlusion := Vector2(0.4 + t * 0.25, clampf(0.8 + t * 0.2, 0.0, 1.0))
			if not near:
				_card(st, start, along, across, 0.0, 1.0, Vector3.ZERO, 0.0, occlusion, true)
				continue
			var droop := along.y / l
			var inner := (out + Vector3(0.0, droop * 0.6, 0.0)).normalized() * l * 0.5
			var outer := (out + Vector3(0.0, droop * 1.6, 0.0)).normalized() * l * 0.55
			var mid := (occlusion.x + occlusion.y) * 0.5
			for seg in [[start, inner, Vector2(occlusion.x, mid), Vector2(1.0, 0.5)],
					[start + inner, outer, Vector2(mid, occlusion.y), Vector2(0.5, 0.0)]]:
				_card(st, seg[0], seg[1], across, 0.0, 1.0, Vector3.ZERO, 0.0, seg[2], true, seg[3])
	for a in [0.0, PI * 0.5]:
		var across := Vector3(cos(a), 0.0, sin(a)) * 0.12
		_card(st, Vector3(0.0, 0.78, 0.0), Vector3(0.0, 0.22, 0.0), across, 0.0, 1.0,
			Vector3(0.0, 0.7, 0.0), 0.0, Vector2(0.8, 1.0))


## `roughness`: mean of the texture's roughness map (the shader varies it with the colour).
func _texture(m: ShaderMaterial, name: String, tile_size: float, mean: Vector3, roughness: float,
		normal_strength: float) -> void:
	m.set_shader_parameter("use_texture", not OS.has_environment("OMNIABUS_DEBUG_NO_GROUND_TEXTURES"))
	m.set_shader_parameter("albedo_tex", load("res://assets/textures/%s/color.jpg" % name))
	m.set_shader_parameter("normal_tex", load("res://assets/textures/%s/normal.jpg" % name))
	m.set_shader_parameter("tile_size", tile_size)
	m.set_shader_parameter("texture_mean", mean)
	m.set_shader_parameter("texture_roughness", roughness)
	m.set_shader_parameter("normal_strength", normal_strength)
	m.set_shader_parameter("ground_noise", preload("res://world/ground_noise.tres"))


func _surface(shader: Shader, colour: Color, vertex_rgb: bool, roughness: float) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = shader
	m.render_priority = GROUND_PRIORITY
	m.set_shader_parameter("albedo_color", colour)  # source_color: Godot converts sRGB itself
	m.set_shader_parameter("use_vertex_rgb", vertex_rgb)
	m.set_shader_parameter("roughness_value", roughness)
	return m


## Looks are decided by the game, not the tile: one material per mesh name prefix, shared by all
## tiles (the ground mask gives each tile its own copies of "terrain" and "roads").
func _make_materials() -> Dictionary:
	var surface := preload("res://shaders/lit_surface.gdshader")
	var building_shader := preload("res://shaders/building.gdshader")
	var grass := _surface(surface, Color.WHITE, true, 0.95)
	grass.set_shader_parameter("lamp_strength", 0.3)  # lamps light mainly the street, not the meadows
	_texture(grass, "grass", 3.0, Vector3(0.127, 0.161, 0.034), 0.263, 0.6)
	grass.set_shader_parameter("macro_amount", 0.5)
	grass.set_shader_parameter("macro_hue", 1.0)
	grass.set_shader_parameter("edge_mode", 1)
	grass.set_shader_parameter("wet_response", 0.3)
	grass.set_shader_parameter("snow_mode", 1)
	var asphalt := _surface(surface, Color(0.27, 0.27, 0.28), false, 0.85)
	_texture(asphalt, "asphalt", 5.0, Vector3(0.195, 0.195, 0.195), 0.524, 0.7)
	asphalt.set_shader_parameter("macro_amount", 0.15)
	asphalt.set_shader_parameter("edge_mode", 2)
	asphalt.set_shader_parameter("wet_response", 1.0)
	asphalt.set_shader_parameter("puddle_amount", 1.0)
	asphalt.set_shader_parameter("salted", 1.0)
	asphalt.set_shader_parameter("snow_mode", 2)
	var paving := _surface(surface, Color(0.55, 0.54, 0.52), false, 0.9)
	_texture(paving, "paving", 2.5, Vector3(0.275, 0.268, 0.243), 0.517, 0.6)
	paving.set_shader_parameter("detail_amount", 0.5)
	paving.set_shader_parameter("macro_amount", 0.12)
	paving.set_shader_parameter("rotate_second_scale", false)
	paving.set_shader_parameter("wet_response", 0.9)
	paving.set_shader_parameter("puddle_amount", 0.6)
	paving.set_shader_parameter("salted", 0.6)
	paving.set_shader_parameter("snow_mode", 3)
	var kerb := _surface(surface, Color(0.68, 0.68, 0.66), false, 0.9)
	kerb.set_shader_parameter("wet_response", 0.8)
	kerb.set_shader_parameter("salted", 0.6)
	kerb.set_shader_parameter("snow_from", 0.3)
	var paint := _surface(surface, Color(0.92, 0.92, 0.92), false, 0.6)
	paint.set_shader_parameter("wet_response", 0.6)
	paint.set_shader_parameter("salted", 1.0)
	paint.set_shader_parameter("snow_mode", 4)
	var building := ShaderMaterial.new()
	building.shader = building_shader
	for map in ["color", "normal", "roughness"]:
		building.set_shader_parameter("plaster_" + map, load("res://assets/textures/plaster/%s.jpg" % map))
		building.set_shader_parameter("roof_" + map, load("res://assets/textures/roof_tiles/%s.jpg" % map))
	return {"terrain": grass, "roads": asphalt, "sidewalks": paving, "kerbs": kerb, "markings": paint,
		"buildings": building}


func _assign_materials(root: Node) -> void:
	for node in root.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		for prefix: String in _materials:
			if mi.name.begins_with(prefix):
				mi.material_override = _materials[prefix]
				if prefix != "terrain" and prefix != "buildings":
					mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				if prefix == "buildings":
					# Thin single-sided roofs self-shadow badly (acne) unless both sides
					# are rendered into the shadow map.
					mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED
				if OS.has_environment("OMNIABUS_DEBUG_NO_SHADOWS"):
					mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


## The building shader takes its wall direction from the vertex normal: it must be the flat face
## normal, but the tile has none and the glTF import would smooth generated ones across corners.
## Flattens the building meshes of a parsed glTF before generate_scene() makes ArrayMeshes of
## them (on a worker thread, reading an ArrayMesh back would wait for the renderer each time).
static func _flatten_building_normals(state: GLTFState) -> void:
	var meshes := state.get_meshes()
	var done := {}
	for gn: GLTFNode in state.get_nodes():
		if gn.mesh < 0 or done.has(gn.mesh) or not gn.resource_name.begins_with("buildings"):
			continue
		done[gn.mesh] = true
		var im: ImporterMesh = meshes[gn.mesh].mesh
		var surfaces: Array = []
		for i in im.get_surface_count():
			var arrays := im.get_surface_arrays(i)
			if arrays[Mesh.ARRAY_VERTEX] == null:
				surfaces = []
				break
			var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX] if arrays[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
			arrays[Mesh.ARRAY_NORMAL] = TerrainBuilder.flat_normals(arrays[Mesh.ARRAY_VERTEX], indices)
			arrays[Mesh.ARRAY_TANGENT] = null
			surfaces.append([im.get_surface_primitive_type(i), arrays, im.get_surface_material(i), im.get_surface_name(i)])
		if surfaces.is_empty():
			continue
		im.clear()
		for surface: Array in surfaces:
			im.add_surface(surface[0], surface[1], [], {}, surface[2], surface[3])


## The collision triangles of the road and building meshes of a generated glTF scene, kept on
## their MeshInstance3D as meta collision_faces (taken by _queue_mesh_collision). Matched by node
## name (the scene's nodes are new ones, not those of the state). Worker thread.
static func _keep_collision_faces(state: GLTFState, scene: Node) -> void:
	var meshes := state.get_meshes()
	var by_name := {}  # node name -> mesh index
	for gn: GLTFNode in state.get_nodes():
		var name := gn.resource_name
		if gn.mesh >= 0 and (name.begins_with("buildings") or name.begins_with("roads")
				or name.begins_with("sidewalks") or name.begins_with("kerbs")):
			by_name[name.validate_node_name()] = gn.mesh
	for mi: Node in scene.find_children("*", "MeshInstance3D", true, false):
		var m: Variant = by_name.get(String(mi.name))
		if m != null:
			mi.set_meta("collision_faces", importer_faces(meshes[m].mesh))


## Stop poles stand at the right-hand road edge, next to the stop position on the route.
func _stop_pole_positions() -> Dictionary:
	var result := {}
	for route in tile.routes:
		var pts: Array = route.points
		for stop_ref in route.stops:
			var stop_index := int(stop_ref)  # JSON numbers are floats; the lookup in _build_stops() uses ints
			if result.has(stop_index):
				continue
			var sp: Array = tile.stops[stop_index].position
			var p := Vector3(sp[0], sp[1], sp[2])
			var best := 0
			var best_d := INF
			for i in pts.size():
				var d := Vector2(pts[i][0] - p.x, pts[i][2] - p.z).length_squared()
				if d < best_d:
					best_d = d
					best = i
			var a: Array = pts[maxi(best - 1, 0)]
			var b: Array = pts[mini(best + 1, pts.size() - 1)]
			var forward := Vector3(b[0] - a[0], 0.0, b[2] - a[2]).normalized()
			var right := forward.cross(Vector3.UP)
			result[stop_index] = p + right * 3.8
	return result


var _stop_nodes := {}  # store start: stop key -> {at: pole position, nodes: [pole, sign, name]} (_build_stops)
var _stop_pole_mesh: CylinderMesh
var _stop_pole_mat: StandardMaterial3D


## Debug stop poles ("H" sign + name) where the tiles place no real pole. A store start re-runs
## this after every join or leave: it keeps the poles that stay, adds the new ones and frees
## those that went (rebuilding all ~600 stops with their labels cost ~10 ms per join, freeing
## them as much again).
func _build_stops() -> void:
	if _stop_pole_mesh == null:
		_stop_pole_mesh = CylinderMesh.new()
		_stop_pole_mesh.top_radius = 0.04
		_stop_pole_mesh.bottom_radius = 0.04
		_stop_pole_mesh.height = 2.6
		_stop_pole_mat = StandardMaterial3D.new()
		_stop_pole_mat.albedo_color = Color(0.55, 0.55, 0.55)
	var holder: Node3D = self
	if not store_start.is_empty():
		holder = get_node_or_null("Stops")
		if holder == null:
			holder = Node3D.new()
			holder.name = "Stops"
			add_child(holder)
	var poles := _stop_pole_positions()
	var wanted := {}
	for i in tile.stops.size():
		var stop: Dictionary = tile.stops[i]
		if not stop_poles(int(stop.get("osm_id", -1))).is_empty():
			continue  # the tile places a real stop pole
		if str(stop.get("role", "stop")) == "platform":
			continue  # a platform (way or area) is no pole position
		var p: Vector3 = poles.get(i, Vector3(stop.position[0], stop.position[1], stop.position[2]))
		var key := "%s|%s|%.2f,%.2f,%.2f" % [stop.get("osm_id", ""), stop.name, p.x, p.y, p.z]
		if wanted.has(key):
			continue
		wanted[key] = true
		if holder != self and _stop_nodes.has(key):
			continue  # stays as it is
		var nodes := _stop_pole(stop, p)
		for n: Node3D in nodes:
			holder.add_child(n)
		if holder != self:
			_stop_nodes[key] = nodes
	for key: String in _stop_nodes.keys():
		if not wanted.has(key):
			for n: Node in _stop_nodes[key]:
				n.queue_free()
			_stop_nodes.erase(key)


## Pole, "H" sign and name label of one stop at `p` (scene frame, foot of the pole).
func _stop_pole(stop: Dictionary, p: Vector3) -> Array:
	var pole := MeshInstance3D.new()
	pole.mesh = _stop_pole_mesh
	pole.material_override = _stop_pole_mat
	pole.position = p + Vector3(0, 1.3, 0)
	var sign_label := Label3D.new()
	sign_label.text = "H"
	sign_label.font_size = 140
	sign_label.pixel_size = 0.004
	sign_label.modulate = Color(0.1, 0.55, 0.2)
	sign_label.outline_modulate = Color(1.0, 0.85, 0.1)
	sign_label.outline_size = 36
	sign_label.billboard = BaseMaterial3D.BILLBOARD_FIXED_Y
	sign_label.position = p + Vector3(0, 2.75, 0)
	var name_label := Label3D.new()
	name_label.text = stop.name
	name_label.font_size = 48
	name_label.pixel_size = 0.006
	name_label.outline_size = 10
	name_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	name_label.position = p + Vector3(0, 3.4, 0)
	return [pole, sign_label, name_label]


func _build_route_line() -> void:
	# Debug aid: the bus route as a yellow line slightly above the road.
	if is_instance_valid(_route_line):
		_route_line.queue_free()
	var im := ImmediateMesh.new()
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(1.0, 0.85, 0.1)
	for route in tile.routes:
		im.surface_begin(Mesh.PRIMITIVE_LINE_STRIP, mat)
		for p in route.points:
			im.surface_add_vertex(Vector3(p[0], p[1] + 0.15, p[2]))
		im.surface_end()
	_route_line = MeshInstance3D.new()
	_route_line.mesh = im
	_route_line.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_route_line)


func _place_bus() -> void:
	if bus_path.is_empty():
		return
	var bus := get_node(bus_path) as Node3D
	if not store_start.is_empty():
		_place_bus_from_store(bus)
		return
	# A start place is given in the frame of its tile, which is the anchor (scene) frame.
	if Game.start_place.has("position") and Game.start_place.get("tile_dir", "") != "" \
			and str(Game.start_place.get("tile", anchor)) == anchor:
		bus.global_transform = Transform3D(Basis(Vector3.UP, Game.start_place.heading), Game.start_place.position)
		_set_destination(bus, Game.start_place.get("line", ""), Game.start_place.get("towards", ""))
		return
	if not tile.get("routes", []).is_empty():
		var route: Dictionary = tile.routes[0]
		var name := str(route.get("name", ""))
		var towards := name.get_slice("=>", 1).strip_edges() if name.contains("=>") else ""
		_set_destination(bus, line_of(route), towards)
	if not tile.has("spawn"):
		return
	var sp: Dictionary = tile.spawn
	var xf := Transform3D(Basis(Vector3.UP, deg_to_rad(sp.heading_deg)), Vector3(sp.position[0], sp.position[1], sp.position[2]))
	bus.global_transform = xf


## Store start: the first stop of the chosen direction; a free (tile) start waits at the stop
## nearest the tile centre. Without any stop the bus is frozen where it is (fly mode looks around).
func _place_bus_from_store(bus: Node3D) -> void:
	if store_start.kind == "line" and not tile.get("routes", []).is_empty() and not tile.routes[0].stops.is_empty():
		var route: Dictionary = tile.routes[0]
		var s: Array = tile.stops[route.stops[0]].position
		var size: Variant = bus.get("body_size")
		var pose := StoreStart.pose_at_stop(route, Vector3(s[0], s[1], s[2]), PassengerService.front_door_z(bus),
			size.z * 0.5 if size is Vector3 else StoreStart.HALF_LENGTH)
		_start_pose = pose
		bus.global_transform = Transform3D(Basis(Vector3.UP, pose.heading), pose.position)
		_set_destination(bus, store_start.ref, store_start.towards)
		return
	var best: Variant = null
	for stop: Dictionary in tile.get("stops", []):
		if str(stop.get("role", "stop")) != "stop":
			continue
		var p := Vector3(stop.position[0], stop.position[1], stop.position[2])
		if best == null or Vector2(p.x, p.z).length() < Vector2(best.x, best.z).length():
			best = p
	if best != null:
		bus.global_transform = Transform3D(Basis.IDENTITY, best + Vector3(0.0, 0.4, 0.0))
	elif bus is RigidBody3D:
		(bus as RigidBody3D).freeze = true


static func _set_destination(bus: Node, line: String, towards: String) -> void:
	if bus.has_method("set_destination"):
		bus.set_destination(line, towards)


func attribution_text() -> String:
	return "\n".join(tile.get("attribution", []))


# --- Streaming (ADR 0019 §4.5, §4.6) ----------------------------------------------------------
## A store start keeps loading: when the bus or the fly-mode ghost enters another z14 tile, the
## needed set is recomputed, the download queue re-prioritised, installed tiles of the load set
## are built in the background (worker thread + small main-thread jobs, no pause) and tiles outside
## both 5×5 rings are freed. The route is re-stitched whenever a tile joins or leaves (it stays
## open at a tile that is not loaded yet).

signal route_changed  ## tile.routes / tile.stops were re-stitched (a tile joined or left)
signal stream_changed  ## the corner indicator or the early warning has something new

const STREAM_INTERVAL := 0.5  # s between checks of the bus/ghost tile
const STREAM_BUDGET_USEC := 4000  # main-thread work per frame for joining tiles
## OMNIABUS_HITCH_LOG=1: print main-thread streaming/collision steps over HITCH_MS (tools/spot_probe.sh).
const HITCH_MS := 20.0
static var _hitch_log := OS.has_environment("OMNIABUS_HITCH_LOG")
const KEEP_RING := 2  # tiles stay loaded within the 5×5 around the bus and the ghost

var streaming := false
var _street_lights: Node3D
var _scene_tiles := {}  # tile id -> Tile node: the loaded scene set (§4.6)
var _tile_object_stops := {}  # tile id -> {OSM id of a stop: feet of its poles in objects.bin (scene frame)}
var _stream_t := 0.0
var _bus_tile := Vector2i(-1, -1)
var _focus_tile := Vector2i(-1, -1)
var _route_index := 0
var _last_focus_pos := Vector3.INF
var _needed := {"load": [], "prefetch": [], "corridor_rest": []}  # ids
var _build_queue: Array[String] = []
var _building := ""  # tile on the worker or running its jobs
var _build_jobs: Array = []
var _failed := {}  # tile id -> reason (downloader)
var missing := []  # ids of the load set or corridor that cannot be had (early warning)
var _route := {}  # the session's route (line start): extended as tiles join, never re-based
var _route_stops := {}  # OSM id -> stop dict (scene frame) of every variant stop matched so far
var _start_pose := {}  # StoreStart.pose_at_stop() of a line start
var _progress: DriveProgress  # line starts: counts the drive for LineHistory (ADR 0019 §6)
var _unload_pending := false
var _join_failed := false  # the tile being built had a failing job
var _cleanup: Array[String] = []  # failed joins to take out again once no worker runs
var _failed_joins := {}  # tile id -> true: installed but failed to join (in `missing` until a new version arrives)
var _view_task := -1  # worker computing the view after a join or leave (_compute_view)
var _view_result := {}
var _view_waiting := {}  # ids joined since the last applied view: not in joined_tiles() yet
var _view_wanted := 0  # 0 = no, 1 = after tiles left, 2 = after a join (extend the route)
var _free_queue: Array[Node] = []  # nodes of unloaded tiles, freed over several frames
const FREE_BUDGET_USEC := 1500  # per frame


## The route's line number as shown on the displays ("38"); tolerates numeric refs in the JSON.
static func line_of(route: Dictionary) -> String:
	var ref: Variant = route.get("ref", "")
	if (ref is float or ref is int) and float(ref) == floorf(float(ref)):
		return str(int(ref))
	return str(ref)


## The loaded scene set (ADR 0019 §4.6): ids of the tiles whose nodes exist.
func scene_set() -> Array:
	return _scene_tiles.keys()


## The tiles whose objects, stops and route pieces are all there: the scene set without the one being
## built and without those whose stops and route the view worker has not delivered yet.
func joined_tiles() -> Array:
	return _scene_tiles.keys().filter(func(id: String) -> bool: return id != _building and not _view_waiting.has(id))


func _start_streaming() -> void:
	streaming = true
	ground_guard = true
	var d: TileDownloader = get_node("/root/WorldSync").downloader()
	d.tile_ready.connect(_on_tile_ready)
	d.tile_failed.connect(_on_tile_failed)
	_route_index = store_start.route_index
	if store_start.kind == "line":  # kept current from the menu afterwards (§4.3)
		get_node("/root/WorldSync").remember_line_tiles(NeededSet.ids(store_start.corridor))
		_progress = DriveProgress.new(drive_stop_ids(store_start))
		var bus := get_node_or_null(bus_path) as Node3D if not bus_path.is_empty() else null
		if bus:
			var service := PassengerService.new()
			service.setup(self, bus, _start_pose)
			add_child(service)
			var crowd := PassengerCrowd.new()
			crowd.setup(self, bus, service)
			add_child(crowd)
	_bus_tile = NeededSet.tile(store_start.start_tile)
	_focus_tile = _bus_tile
	_needed = {"load": store_start.load, "prefetch": store_start.prefetch, "corridor_rest": store_start.corridor_rest}
	d.set_wanted([[store_start.load, TileDownloader.PRIO_LOAD], [store_start.prefetch, TileDownloader.PRIO_PREFETCH],
		[store_start.corridor_rest, TileDownloader.PRIO_CORRIDOR]])
	_update_missing()


func _process(delta: float) -> void:
	if not streaming:
		return
	var t := Time.get_ticks_usec()
	_stream_build_step()
	t = _hitch("stream build step", t)
	if not _free_queue.is_empty():
		_free_some(FREE_BUDGET_USEC)
		t = _hitch("free unloaded", t)
	_stream_t += delta
	if _stream_t >= STREAM_INTERVAL or (_unload_pending and _building.is_empty() and _ground_task < 0
			and _view_task < 0 and _view_wanted == 0):
		_stream_check(maxf(_stream_t, 0.001))
		_stream_t = 0.0
		_hitch("stream check", t)  # t = the end of the build step


## The z14 tile under a scene position (the anchor tile's ENU frame, exact on the ellipsoid).
func scene_tile(pos: Vector3) -> Vector2i:
	var o: Dictionary = tile.get("origin", {})
	if o.is_empty():
		return Vector2i(-1, -1)
	var ll := Geo.lonlat_of(o, pos)
	return StoreStart.lonlat_tile(ll.x, ll.y)


## OSM ids of the chosen direction's stops in route order (store start of a line).
static func drive_stop_ids(start: Dictionary) -> Array:
	var ids := []
	for i in start.get("variant", {}).get("stops", []):
		ids.append(int(start.stops[i].get("osm_id", 0)))
	return ids


## Feet of the poles the loaded tiles place for stop `osm_id` (scene frame).
func stop_poles(osm_id: int) -> Array:
	var out := []
	for id: String in _tile_object_stops:
		out.append_array(_tile_object_stops[id].get(osm_id, []))
	return out


## Counts the session as driven for the line page ("schon gefahren", ADR 0019 §6) once
## DriveProgress says so; `bus` in the scene frame.
func check_drive(bus: Vector3) -> void:
	if _progress != null and _progress.update(bus, _route_stops):
		LineHistory.record_drive(store_start.line)


func _stream_check(dt: float) -> void:
	var bus := get_node_or_null(bus_path) as Node3D if not bus_path.is_empty() else null
	var f := focus_node()
	if bus == null or f == null:
		return
	check_drive(to_local(bus.global_position))
	_check_no_data(to_local(bus.global_position))  # every check, not only on a tile change
	var bus_tile := scene_tile(to_local(bus.global_position))
	var fp := to_local(f.global_position)
	var focus_tile := scene_tile(fp)
	var speed := 0.0 if _last_focus_pos == Vector3.INF else Vector2(fp.x - _last_focus_pos.x, fp.z - _last_focus_pos.z).length() / dt
	var heading := 0.0
	if _last_focus_pos != Vector3.INF and speed > 0.5:
		heading = atan2(fp.x - _last_focus_pos.x, -(fp.z - _last_focus_pos.z))
	else:
		var fwd := -f.global_transform.basis.z
		heading = atan2(fwd.x, -fwd.z)
	_last_focus_pos = fp
	if bus_tile == _bus_tile and focus_tile == _focus_tile:
		if _unload_pending:
			_unload_far()
		return
	if bus_tile != _bus_tile:
		_route_index = NeededSet.advance_route_index(store_start.corridor, _route_index, bus_tile)
	_bus_tile = bus_tile
	_focus_tile = focus_tile
	var sets := NeededSet.compute(bus_tile, focus_tile, heading, speed, store_start.corridor, _route_index)
	_needed = {"load": NeededSet.ids(sets.load), "prefetch": NeededSet.ids(sets.prefetch),
		"corridor_rest": NeededSet.ids(sets.corridor_rest)}
	var sync := get_node("/root/WorldSync")
	sync.downloader().set_wanted([[_needed.load, TileDownloader.PRIO_LOAD], [_needed.prefetch, TileDownloader.PRIO_PREFETCH],
		[_needed.corridor_rest, TileDownloader.PRIO_CORRIDOR]])
	sync.store().set_session_tiles(_needed.load + _needed.prefetch + _needed.corridor_rest)
	for id: String in _needed.load:
		_queue_build(id)
	_unload_far()
	_update_missing()


func _queue_build(id: String) -> void:
	var store: TileStore = get_node("/root/WorldSync").store()
	if _scene_tiles.has(id) or id == _building or id in _build_queue or not store.is_local(id):
		return
	_build_queue.append(id)


func _on_tile_ready(id: String) -> void:
	_failed.erase(id)
	_failed_joins.erase(id)  # a new version: may join now
	if id in _needed.load:
		_queue_build(id)
	_update_missing()
	stream_changed.emit()


func _on_tile_failed(id: String, reason: String) -> void:
	_failed[id] = reason
	_update_missing()


## One frame of joining tiles: start the next prepare, collect a finished one, run its jobs within
## STREAM_BUDGET_USEC. Unloading waits until no tile is being built.
func _stream_build_step() -> void:
	var t0 := Time.get_ticks_usec()
	if not _building.is_empty() and _build_jobs.is_empty():
		if _task == -1 or (_task >= 0 and not WorkerThreadPool.is_task_completed(_task)):
			return
		if _task >= 0:
			WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
		_build_jobs = _finish_jobs(_prepared)
		_prepared = {}
		if _hitch_log or FrameSteps.enabled:
			_hitch("finish jobs " + _building, t0)
	while not _build_jobs.is_empty() and Time.get_ticks_usec() - t0 < STREAM_BUDGET_USEC:
		var job: Array = _build_jobs.pop_front()
		var tj := Time.get_ticks_usec()
		var err: Error = (job[0] as Callable).call()
		if _hitch_log or FrameSteps.enabled:
			_hitch("join job '%s' %s" % [job[1], _building], tj)
		if err != OK:
			push_error("streaming: tile %s failed to load (%s)" % [_building, error_string(err)])
			_build_jobs.clear()
			_join_failed = true
	if not _building.is_empty() and _build_jobs.is_empty():
		var joined := _building
		_building = ""
		if _join_failed or not _scene_tiles.has(joined):
			_join_failed = false
			_cleanup.append(joined)  # taken out once no worker reads the region
			_failed_joins[joined] = true  # installed but unusable: counts as missing until a new version
			_update_missing()
		else:
			var tj := Time.get_ticks_usec()
			_tile_joined(joined)
			if _hitch_log or FrameSteps.enabled:
				_hitch("tile joined " + joined, tj)
		return
	# Failed joins are taken out again only while no worker reads the region (tile list, lamps).
	if not _cleanup.is_empty() and _task < 0 and _ground_task < 0 and _view_task < 0:
		for id: String in _cleanup:
			if _scene_tiles.has(id):
				_unload_tile(id)
			else:
				region.remove_tiles([id])
				_drop_tile_lamps(id)
		_cleanup.clear()
		# A new version that arrived (into pending/) while the damaged one was joining: promote it now
		# and try it, instead of waiting until some other tile is unloaded.
		_promote_pending()
		return
	# The view of the scene set after a join or leave, on a worker: nothing joins or leaves meanwhile.
	if _view_task >= 0:
		if not WorkerThreadPool.is_task_completed(_view_task):
			return
		WorkerThreadPool.wait_for_task_completion(_view_task)
		_view_task = -1
		var r := _view_result
		_view_result = {}
		_view_waiting.clear()  # nothing joined while the task ran; before route_changed (Service reads joined_tiles)
		_apply_view(r)
		_update_missing()
		if _hitch_log or FrameSteps.enabled:
			_hitch("view applied", t0)
		return
	if _view_wanted > 0 and _building.is_empty() and _task < 0:
		var joined := _view_wanted == 2
		_view_wanted = 0
		var route := _route
		_view_task = WorkerThreadPool.add_task(func() -> void:
			_view_result = _compute_view(joined, route.duplicate(true)), false, "tile world view")
		return
	# A ground job on the worker reads the region (meta, parts), which add_tiles changes: wait.
	if _building.is_empty() and not _build_queue.is_empty() and _task < 0 and _ground_task < 0:
		var id: String = _build_queue.pop_front()
		if not id in _needed.load:
			return
		var sync := get_node("/root/WorldSync")
		var store: TileStore = sync.store()
		var ta := Time.get_ticks_usec()
		if region.add_tiles(store, [id]).is_empty():
			_failed_joins[id] = true
			_update_missing()
			return
		if _hitch_log or FrameSteps.enabled:
			ta = _hitch("region add tile " + id, ta)
		store.set_scene_set(_scene_tiles.keys() + [id])
		store.used(id)
		_building = id  # its lamps come from the worker (_prepare_tile, join)
		_ground_focus = _ground_points()
		_start_prepare(id)


func _tile_joined(id: String) -> void:
	_failed_joins.erase(id)
	_view_waiting[id] = true
	_request_view(true)  # route and stops on a worker (_stream_build_step)
	_update_missing()


## Frees one tile outside both 5×5 rings (bus and ghost) per call (the frame budget), then
## promotes waiting versions; _unload_pending makes the stream timer come back for the rest, also
## while a tile is being built or a ground job runs.
func _unload_far() -> void:
	_unload_pending = false
	var far: Array[String] = []
	for id: String in _scene_tiles.keys():
		var t := NeededSet.tile(id)
		var near_bus := absi(t.x - _bus_tile.x) <= KEEP_RING and absi(t.y - _bus_tile.y) <= KEEP_RING
		var near_focus := absi(t.x - _focus_tile.x) <= KEEP_RING and absi(t.y - _focus_tile.y) <= KEEP_RING
		if not near_bus and not near_focus:
			far.append(id)
	if far.is_empty():
		return
	_unload_pending = true
	if not _building.is_empty() or _ground_task >= 0 or _view_task >= 0 or _view_wanted > 0:
		return  # the next timer tick
	var t := Time.get_ticks_usec()
	_unload_tile(far[0])
	if _hitch_log or FrameSteps.enabled:
		_hitch("unload " + far[0], t)
	_unload_pending = far.size() > 1
	_promote_pending()
	if not _unload_pending:  # stops and route line once the backlog is gone, not per tile
		_request_view(false)


func _unload_tile(id: String) -> void:
	var t := Time.get_ticks_usec()
	var node: Node3D = _scene_tiles[id]
	_scene_tiles.erase(id)
	_view_waiting.erase(id)
	if _ground.has(id):
		var g: Dictionary = _ground[id]
		if g.get("builder") != null:
			(g.builder as GroundBuilder).release()
		_ground.erase(id)
		_ground_col_jobs = _ground_col_jobs.filter(func(j: Array) -> bool: return j[0] != g)
	_collision_tiles = _collision_tiles.filter(func(j: Array) -> bool: return j[2] != node)
	_collision_jobs = _collision_jobs.filter(func(j: Array) -> bool: return j[2] != node)
	_mask_tiles = _mask_tiles.filter(func(j: Array) -> bool: return j[0] != node)
	t = _hitch("unload: ground + queues", t)
	if structures:
		structures.unregister_tile(node)
	t = _hitch("unload: structures", t)
	if signals:
		signals.remove_tile(id)
	t = _hitch("unload: signals", t)
	_tile_object_stops.erase(id)
	_drop_tile_lamps(id)
	t = _hitch("unload: lamps", t)
	# Freed a few nodes per frame (_free_some): a tile has ~1000-2000 nodes, freeing them at once
	# took 20-40 ms. Hidden and renamed now (a returning tile gets its name).
	node.visible = false
	node.name = "Unloading_%s_%d" % [node.name, node.get_instance_id()]
	t = _hitch("unload: hide", t)
	_free_queue.append(node)
	region.remove_tiles([id])
	_hitch("unload: region", t)


## Frees nodes of unloaded tiles (_free_queue), leaves first, for up to `budget_usec`.
func _free_some(budget_usec: int) -> void:
	var t0 := Time.get_ticks_usec()
	while not _free_queue.is_empty() and Time.get_ticks_usec() - t0 < budget_usec:
		var root: Node = _free_queue[0]
		if not is_instance_valid(root):
			_free_queue.pop_front()
			continue
		var n := root
		while n.get_child_count() > 0:
			n = n.get_child(n.get_child_count() - 1)
		if n == root:
			_free_queue.pop_front()
		n.free()


func _drop_tile_lamps(id: String) -> void:
	_tile_lamp_cells.erase(id)
	if _tile_lamps.erase(id):
		_rebuild_lamps()
	if _street_lights:
		_street_lights.remove_tile(id)


## Updates the view after the scene set changed. The session route is never stitched anew: it
## grows into joined tiles from its open end (extend_variant), so its start and the distance
## driven stay valid after the start tile is unloaded. Stops of the route that left stay listed.
func _refresh_view(joined: bool) -> void:
	_apply_view(_compute_view(joined, _route))


## Asks for _refresh_view on a worker (_stream_build_step); a join (extend the route) wins.
func _request_view(joined: bool) -> void:
	_view_wanted = maxi(_view_wanted, 2 if joined else 1)


## The stitched view of the loaded tiles and the session route grown into joined tiles, with its
## stops matched: {view, route} ({} if the region has no view now). `route` is changed (the
## worker gets a copy). Reads only the region and _route_stops: worker-thread safe while no tile
## joins or leaves (TileWorld starts neither while a view task runs).
func _compute_view(joined: bool, route: Dictionary) -> Dictionary:
	var t := Time.get_ticks_usec()
	var view := region.view(anchor, route.is_empty())
	t = _hitch("view: stitch", t)
	if view.is_empty():
		return {}
	if not route.is_empty():
		if joined:
			region.extend_variant(route, anchor)
		var loaded := {}
		for st: Dictionary in view.stops:
			loaded[int(st.osm_id)] = true
		for osm: int in _route_stops:
			if not loaded.has(osm):
				view.stops.append(_route_stops[osm])
		route.stops = region.match_variant_stops(anchor, view.stops)
		view.routes = [route]
	_hitch("view: route", t)
	return {"view": view, "route": route}


## Main-thread part of the view refresh: the new view and route, stop poles, route line.
func _apply_view(r: Dictionary) -> void:
	if r.is_empty():
		return
	var t := Time.get_ticks_usec()
	if not _route.is_empty():
		if not is_same(r.route, _route):
			_route.merge(r.route, true)  # the same dict: tile.routes[0] stays the session route
		r.view.routes = [_route]
		tile = r.view
		_remember_route_stops()
	else:
		tile = r.view
	_build_stops()
	t = _hitch("view: stops", t)
	_build_route_line()
	_hitch("view: route line", t)
	if route_inconsistent():  # neighbours from different snapshots: their updates first (§4.8)
		var rt: Dictionary = tile.routes[0]
		var store: TileStore = get_node("/root/WorldSync").store()
		var ids := [rt.end_tile, rt.next_tile].filter(func(id: String) -> bool:
			return store.status(id) == TileStore.Status.OUTDATED)
		get_node("/root/WorldSync").downloader().want(ids, TileDownloader.PRIO_LOAD)
	route_changed.emit()
	stream_changed.emit()


func _remember_route_stops() -> void:
	for i: int in _route.get("stops", []):
		var st: Dictionary = tile.stops[i]
		_route_stops[int(st.osm_id)] = st


## Whether the route ends at a loaded tile without a matching piece ("Route data inconsistent").
func route_inconsistent() -> bool:
	return not tile.get("routes", []).is_empty() and tile.routes[0].get("end", "") == "inconsistent"


## Tiles of the load set (and of the corridor) that cannot be had right now: not built, too new,
## or missing while offline / after a failed download (ADR 0019 §4.5 early warning). Free driving
## and fly mode warn only for the load set.
func _update_missing() -> void:
	var sync := get_node("/root/WorldSync")
	var store: TileStore = sync.store()
	var check: Array = _needed.load.duplicate()
	if store_start.kind == "line":
		for t: Vector2i in store_start.corridor:
			check.append(NeededSet.id(t))
	var out := []
	for id: String in check:
		if id in out or usable_local(id, store, _failed_joins):
			continue
		if _failed_joins.has(id):  # installed, but it failed to join (damaged part, refused by the region)
			out.append(id)
			continue
		var st := store.status(id)
		if st in [TileStore.Status.UNAVAILABLE, TileStore.Status.TOO_NEW] \
				or (st == TileStore.Status.MISSING and (_failed.has(id) or sync.is_offline() or sync.downloader().offline)):
			out.append(id)
	if out != missing:
		missing = out
		stream_changed.emit()


## Promotes the waiting versions of tiles outside the scene set and tries each one (a failed
## join of the old version is forgotten; a load-set tile is queued to join).
func _promote_pending() -> void:
	for id: String in get_node("/root/WorldSync").store().promote_pending(_scene_tiles.keys()):
		_on_tile_ready(id)


## Whether tile `id` is installed (`store.is_local`) and did not fail to join (`failed_joins`).
static func usable_local(id: String, store: Object, failed_joins: Dictionary) -> bool:
	return not failed_joins.has(id) and store.is_local(id)


## True while streamed tiles are being built, joined or taken out (tools wait for it to settle).
func stream_busy() -> bool:
	return streaming and (not _building.is_empty() or not _build_queue.is_empty() or _ground_task >= 0 or _unload_pending
		or not _free_queue.is_empty() or _view_task >= 0 or _view_wanted > 0)


## For the HUD (ADR 0019 §4.5): {downloading: bool, tiles, bytes, total_bytes, missing: int,
## missing_m: distance from the bus to the nearest missing tile (m, INF if none), inconsistent}.
func stream_status() -> Dictionary:
	var out := {"downloading": false, "tiles": 0, "bytes": 0, "total_bytes": 0, "missing": missing.size(), "missing_m": INF,
		"inconsistent": route_inconsistent(), "holding": ground_hold_s > 0.0, "no_data": no_data_back}
	if not streaming:
		return out
	var p: Dictionary = get_node("/root/WorldSync").downloader().progress()
	out.downloading = p.tiles > 0
	out.tiles = p.tiles
	out.bytes = p.bytes
	out.total_bytes = p.total_bytes
	var size := NeededSet.tile_size_m(_bus_tile.y)
	for id: String in missing:
		var t := NeededSet.tile(id)
		out.missing_m = minf(out.missing_m, maxf(0.0, (Vector2(t - _bus_tile).length() - 0.5) * size))
	return out
