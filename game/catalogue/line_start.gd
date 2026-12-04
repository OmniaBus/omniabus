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
	return _resolve(country, variant, pos, _places_on_route(variant, places))


## For every stop of `variant`: true if resolve() finds a start place for it.
static func available(country: Dictionary, variant: Dictionary, places: Array) -> Array[bool]:
	var out: Array[bool] = []
	var on_route := _places_on_route(variant, places)
	for k in variant.stops.size():
		out.append(not _resolve(country, variant, k, on_route).is_empty())
	return out


static func _resolve(country: Dictionary, variant: Dictionary, pos: int, on_route: Array) -> Dictionary:
	var stop: Dictionary = country.stops[variant.stops[pos]]
	# Places on the route that are this stop, in route order: by OSM id (the catalogue writes
	# way ids negative, a tile may not), else by name.
	var by_id: bool = stop.osm_id != 0
	var found := on_route.filter(func(p: Dictionary) -> bool:
		return absi(int(p.get("osm_stop", 0))) == absi(stop.osm_id)) if by_id else []
	var name := LineQuery.fold(stop.name)
	if found.is_empty():
		by_id = false
		found = on_route.filter(func(p: Dictionary) -> bool:
			return not name.is_empty() and LineQuery.fold(str(p.get("name", ""))) == name)
	if found.is_empty():
		return {}
	# A loop route can serve a stop twice: take the same occurrence, counted the way it matched.
	# PlaceCatalog lists a stop only once per route relation, so a later visit falls back to
	# the last place found for that stop (same platform, same direction of travel).
	var occurrence := 0
	for k in pos:
		var other: Dictionary = country.stops[variant.stops[k]]
		if (absi(other.osm_id) == absi(stop.osm_id)) if by_id else (LineQuery.fold(other.name) == name):
			occurrence += 1
	return found[mini(occurrence, found.size() - 1)]


static func _places_on_route(variant: Dictionary, places: Array) -> Array:
	return places.filter(func(p: Dictionary) -> bool: return int(p.get("osm_relation", 0)) == variant.relation)
