class_name StoreStart
## Starting a session from the tile store (ADR 0019 §6): a start place from the menus or from
## OMNIABUS_START is resolved against the catalogue and the index, its load set is downloaded
## (promoting waiting versions first), and the bus is placed at the first stop of the chosen
## direction (or, for a free start, at the tile centre in fly mode).
##   {kind: "line", line: "<catalogue line id>", variant: <relation>, cc?: "AT"}
##   {kind: "tile", tile: "14/x/y", fly: true}
## OMNIABUS_START=line:<line id>/<variant relation> | tile:14/<x>/<y> (tools; replaces OMNIABUS_TILE
## for real data, with OMNIABUS_WORLD_SOURCE).

const ENV := "OMNIABUS_START"


## The start place named by OMNIABUS_START ({} if unset or malformed, with a warning).
static func from_env() -> Dictionary:
	return parse(OS.get_environment(ENV).strip_edges())


static func parse(text: String) -> Dictionary:
	if text.is_empty():
		return {}
	if text.begins_with("line:"):
		var rest := text.substr(5)
		var slash := rest.rfind("/")
		if slash > 0 and rest.substr(slash + 1).is_valid_int():
			return {"kind": "line", "line": rest.substr(0, slash), "variant": rest.substr(slash + 1).to_int()}
	elif text.begins_with("tile:"):
		var id := text.substr(5)
		if not NeededSet.tile(id).x < 0:
			return {"kind": "tile", "tile": id, "fly": true}
	push_warning("%s: expected line:<line id>/<relation> or tile:14/<x>/<y>, got '%s'" % [ENV, text])
	return {}


## Whether `place` is a start from the tile store.
static func is_store_place(place: Dictionary) -> bool:
	return place.get("kind", "") in ["line", "tile"]


## Resolves `place` with `sync` (the WorldSync autoload; syncs first if it has no index yet):
## {kind, start_tile (id), load, prefetch, corridor_rest (ids), corridor (Array[Vector2i]),
## route_index, heading_rad, variant, stops (the country's stop table), ref, towards, line, cc,
## error ("" or German text for the player)}.
static func resolve(place: Dictionary, sync: Node) -> Dictionary:
	var out := {"kind": place.get("kind", ""), "error": "", "variant": {}, "stops": [], "corridor": [] as Array[Vector2i],
		"route_index": 0, "heading_rad": 0.0, "ref": "", "towards": "", "line": str(place.get("line", "")), "cc": ""}
	if sync.index() == null:
		await sync.sync()
	if sync.index() == null:
		out.error = "Kartendaten konnten nicht geladen werden: %s" % sync.state().error
		return out
	var start := Vector2i(-1, -1)
	if out.kind == "tile":
		start = NeededSet.tile(str(place.get("tile", "")))
		if start.x < 0:
			out.error = "Ungültige Kachel: %s" % place.get("tile", "")
			return out
	else:
		var src: CatalogueSource = sync.catalogue()
		if src == null:
			out.error = "Linien noch nicht verfügbar."
			return out
		var cat := LineCatalogue.new(src)
		if not (await cat.load_index()).is_empty():
			out.error = "Linienkatalog nicht lesbar: " + cat.last_error
			return out
		var ccs: Array = [place.cc] if place.has("cc") else cat.countries().map(func(c: Dictionary) -> String: return c.cc)
		for cc: String in ccs:
			if not out.variant.is_empty():
				break  # found: the other countries' catalogues are not needed
			var country: Dictionary = await cat.country(cc)
			for l: Dictionary in country.get("lines", []):
				if l.id != out.line:
					continue
				for v: Dictionary in l.variants:
					if v.relation == int(place.get("variant", 0)) and out.variant.is_empty():
						out.variant = v
						out.stops = country.stops
						out.ref = l.ref
						out.towards = v.to
						out.cc = cc
		if out.variant.is_empty() or out.variant.stops.is_empty():
			out.error = "Linie %s (Richtung %s) nicht im Katalog." % [out.line, place.get("variant", "?")]
			return out
		var first: Dictionary = out.stops[out.variant.stops[0]]
		start = lonlat_tile(first.lon, first.lat)
		if out.variant.stops.size() > 1:
			var second: Dictionary = out.stops[out.variant.stops[1]]
			out.heading_rad = bearing(first.lon, first.lat, second.lon, second.lat)
		out.corridor = LineCatalogue.tiles_of(out.variant)
		out.route_index = NeededSet.start_route_index(out.corridor, start)
	out.start_tile = NeededSet.id(start)
	var sets := NeededSet.compute(start, start, out.heading_rad, 0.0, out.corridor, out.route_index)
	out.load = NeededSet.ids(sets.load)
	out.prefetch = NeededSet.ids(sets.prefetch)
	out.corridor_rest = NeededSet.ids(sets.corridor_rest)
	return out


## Promotes waiting versions (nothing is loaded at a session start), then downloads what of
## `ids` is missing or outdated, reporting progress(done_tiles, total_tiles, bytes, total_bytes).
## Returns "" or the problem. Tiles not in the index (not built) are skipped: the start works
## without them (soft edge, ADR 0019 §4.5) unless it is the start tile.
static func install(sync: Node, ids: Array, start_tile: String, progress := Callable(), cancelled := Callable()) -> String:
	var store: TileStore = sync.store()
	var d: TileDownloader = sync.downloader()
	store.promote_pending([])
	d.parallel = TileDownloader.SESSION_PARALLEL
	var failed := {}
	var on_failed := func(id: String, reason: String): failed[id] = reason
	d.tile_failed.connect(on_failed)
	var need: Array = ids.filter(func(id: String) -> bool:
		return store.status(id) in [TileStore.Status.MISSING, TileStore.Status.OUTDATED])
	d.want(need, TileDownloader.PRIO_LOAD)
	var tree := Engine.get_main_loop() as SceneTree
	while true:
		var pending := need.filter(func(id: String) -> bool:
			return not failed.has(id) and store.status(id) in [TileStore.Status.MISSING, TileStore.Status.OUTDATED] \
				and d.is_wanted(id))
		if progress.is_valid() and not (cancelled.is_valid() and cancelled.call()):
			var p := d.progress()
			progress.call(need.size() - pending.size(), need.size(), p.bytes, p.total_bytes)
		if pending.is_empty():
			break
		await tree.process_frame
		if cancelled.is_valid() and cancelled.call():  # the scene was left: stop waiting
			d.tile_failed.disconnect(on_failed)
			return "abgebrochen"
	d.tile_failed.disconnect(on_failed)
	if not store.is_local(start_tile):
		var why: String = failed.get(start_tile, "nicht gebaut" if store.status(start_tile) == TileStore.Status.UNAVAILABLE \
			else "nicht verfügbar")
		return "Die Kartendaten am Start fehlen (%s): %s" % [start_tile, why]
	var missing := ids.filter(func(id: String) -> bool: return failed.has(id) and not store.is_local(id))
	if not missing.is_empty() and sync.is_offline():
		return "Offline — %d Kacheln rund um den Start fehlen." % missing.size()
	return ""


const HALF_LENGTH := 6.07  # m, a 12 m bus


## The bus pose for serving the first stop `stop_position` (anchor frame) of `route` (ADR 0020 §1):
## its front door (`door_z` in the vehicle frame) at the stop point, in the lane, heading along the
## route. Without route behind the stop the bus stands with its rear (`half_length` behind the
## origin) at the route start and is past the stop point.
## {position: Vector3, heading: float (rad about +Y, Godot forward = -Z), zone_end: m past the stop
## point its zone must reach for the bus to stand in it, 0 = the normal zone does, stop_m: the stop
## point along the route, NAN if it is not near it}.
static func pose_at_stop(route: Dictionary, stop_position: Vector3, door_z := -5.2, half_length := HALF_LENGTH) -> Dictionary:
	var track := RouteTrack.new()
	track.set_route(route)
	var stop_m := track.project_stops([stop_position])[0]
	var near_m := 0.0 if is_nan(stop_m) else stop_m
	var origin_m := maxf(near_m + door_z, half_length)
	# In a bend the door, not the middle of the bus, belongs into the lane: the stop's zone is measured there.
	var origin: Vector3 = track.at(origin_m).position
	var door: Vector3 = track.at(origin_m - door_z).position
	var fwd := Vector3(door.x - origin.x, 0.0, door.z - origin.z) * -signf(door_z)  # a door behind the origin: from it to the origin
	if fwd.length() < 0.1:
		fwd = track.at(origin_m).forward
	fwd = fwd.normalized()
	var past := origin_m - door_z - near_m
	return {"position": Vector3(door.x, origin.y + 0.4, door.z) + fwd * door_z, "heading": atan2(-fwd.x, -fwd.z),
		"zone_end": past + 1.0 if past > 0.01 else 0.0, "stop_m": stop_m}


## The z14 tile of a WGS84 point.
static func lonlat_tile(lon: float, lat: float) -> Vector2i:
	var n := 1 << NeededSet.Z
	var r := deg_to_rad(lat)
	return Vector2i(clampi(int(floor((lon + 180.0) / 360.0 * n)), 0, n - 1),
		clampi(int(floor((1.0 - log(tan(r) + 1.0 / cos(r)) / PI) / 2.0 * n)), 0, n - 1))


## Compass bearing (rad, 0 = north, clockwise) from one point to another.
static func bearing(lon1: float, lat1: float, lon2: float, lat2: float) -> float:
	var p1 := deg_to_rad(lat1)
	var p2 := deg_to_rad(lat2)
	var dl := deg_to_rad(lon2 - lon1)
	return atan2(sin(dl) * cos(p2), cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl))
