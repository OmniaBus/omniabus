class_name LineStart
## Turns a stop picked in the line browser into a start place (PlaceCatalog) if the map around it
## is available locally. Matching is by OpenStreetMap ids — the variant's route relation and the
## stop's node/way id, which both the catalogue and the tiles carry — so names that differ in
## spelling don't matter. If no place on the relation has the stop's id (no id, or the tile chose
## another member of the stop), the stop's name on the same relation decides.
## Not available locally → {} (on-demand building, ADR 0017 §3, comes later).


## The start place for stop number `pos` (position in the variant's stop list) of `variant`,
## or {} if no local place matches. `places` = PlaceCatalog.places().
static func resolve(country: Dictionary, variant: Dictionary, pos: int, places: Array) -> Dictionary:
	if pos < 0 or pos >= variant.stops.size():
		return {}
	var on_route := _places_on_route(variant, places)
	var stop: Dictionary = country.stops[variant.stops[pos]]
	# A loop route can serve a stop twice: take the same occurrence.
	var occurrence := 0
	for k in pos:
		if _same_stop(country.stops[variant.stops[k]], stop):
			occurrence += 1
	var found := _candidates(on_route, stop)
	return found[occurrence] if occurrence < found.size() else {}


## For every stop of `variant`: true if it can be started from locally.
static func available(country: Dictionary, variant: Dictionary, places: Array) -> Array[bool]:
	var out: Array[bool] = []
	var on_route := _places_on_route(variant, places)
	for s: int in variant.stops:
		var stop: Dictionary = country.stops[s]
		out.append(not _candidates(on_route, stop).is_empty())
	return out


static func _places_on_route(variant: Dictionary, places: Array) -> Array:
	return places.filter(func(p: Dictionary) -> bool: return int(p.get("osm_relation", 0)) == variant.relation)


## Places on the route that are `stop`, in route order: by OSM id (the catalogue writes way ids
## negative, a tile may not), else by name.
static func _candidates(on_route: Array, stop: Dictionary) -> Array:
	var by_id := on_route.filter(func(p: Dictionary) -> bool:
		return stop.osm_id != 0 and absi(int(p.get("osm_stop", 0))) == absi(stop.osm_id))
	if not by_id.is_empty():
		return by_id
	var name := LineQuery.fold(stop.name)
	return on_route.filter(func(p: Dictionary) -> bool:
		return not name.is_empty() and LineQuery.fold(str(p.get("name", ""))) == name)


static func _same_stop(a: Dictionary, b: Dictionary) -> bool:
	return a.osm_id == b.osm_id and (a.osm_id != 0 or a.name == b.name)
