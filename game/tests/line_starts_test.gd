# Every line of the world source whose first stop lies in a built tile: people must get in where the game
# puts the bus. No physics and no scene: the pose of StoreStart, the zone of StopService (a real drive of
# one line does not show what the start of another looks like: line 33 starts in a turning loop).
# Needs OMNIABUS_WORLD_SOURCE; run by tools/run_tests.sh --local-gpu if it is set.
extends SceneTree


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var sync := root.get_node("WorldSync")
	await sync.sync()
	if sync.index() == null or sync.catalogue() == null:
		_end("no index or catalogue: %s" % sync.state().error)
		return
	var ids: Array = sync.index().ids()
	var error: String = await StoreStart.install(sync, ids, ids[0])
	if not error.is_empty():
		_end(error)
		return
	var catalogue := LineCatalogue.new(sync.catalogue())
	await catalogue.load_index()
	var starts := 0
	var bad := 0
	for c: Dictionary in catalogue.countries():
		var country: Dictionary = await catalogue.country(c.cc)
		for line: Dictionary in country.get("lines", []):
			for variant: Dictionary in line.variants:
				var problem: Variant = _check(sync, ids, country.stops, variant)
				if problem == null:
					continue
				starts += 1
				if problem != "":
					bad += 1
					print("  line %s to %s (%d): %s" % [line.ref, variant.to, variant.relation, problem])
	_end("" if starts > 0 and bad == 0 else "%d of %d starts" % [bad, starts], starts)


## "" = fine, null = not a start that is built.
func _check(sync: Node, ids: Array, stops: Array, variant: Dictionary) -> Variant:
	if variant.stops.is_empty():
		return null
	var first: Dictionary = stops[variant.stops[0]]
	var anchor := NeededSet.id(StoreStart.lonlat_tile(first.lon, first.lat))
	var tiles := NeededSet.ids(LineCatalogue.tiles_of(variant)).filter(func(id: String) -> bool: return id in ids)
	if not anchor in ids or not anchor in tiles:
		return null
	var region := WorldRegion.from_store(sync.store(), tiles, variant, stops)
	var view := region.view(anchor)
	if view.routes.is_empty() or view.routes[0].stops.is_empty():
		return null
	var at: Array = view.stops[view.routes[0].stops[0]].position
	var pose := StoreStart.pose_at_stop(view.routes[0], Vector3(at[0], at[1], at[2]))
	if is_nan(pose.stop_m):
		return "the first stop is not near the route"
	var track := RouteTrack.new()
	track.set_route(view.routes[0])
	track.start_at(pose.stop_m)
	var basis := Basis(Vector3.UP, pose.heading)
	var q := track.track(pose.position + basis * Vector3(0.0, 0.0, -5.2), -basis.z)
	# Without StopService.placed: the bus shall really stand well, not only be counted.
	var service := StopService.new(1)
	service.start_zone_end = pose.zone_end
	service.stop_m[0] = pose.stop_m
	service.update(q.m, q.lateral, 0.0, ["right"], ["right"])
	return "" if service.at_stop == 0 else "front door at %.1f m, %.2f m beside the lane, zone %s" % [q.m, q.lateral, service.zone_of(0)]


func _end(error: String, starts := 0) -> void:
	print("LINE STARTS TEST ", "PASSED (%d starts)" % starts if error.is_empty() else "FAILED: " + error)
	quit(0 if error.is_empty() else 1)
