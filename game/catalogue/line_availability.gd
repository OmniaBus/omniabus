class_name LineAvailability
## Whether a catalogue variant can be driven (ADR 0019 §2): every tile of its `tiles` list (route
## + 1 ring) installed in a version this game loads → LOCAL; else every tile local or in the index
## with min_game <= the game → DOWNLOADABLE (offline: still DOWNLOADABLE, with offline = true:
## "needs download — offline"); else UNAVAILABLE ("not built yet"). Outdated and retired local
## tiles count as local ("old tiles are OK").
## Download size: bytes_total = the stored part sizes of the version each tile would have after a
## download (the index version of MISSING/OUTDATED tiles, else the installed one); bytes_local =
## the part of it already on disk (unchanged parts of an outdated tile are copied locally).

enum State { LOCAL, DOWNLOADABLE, UNAVAILABLE }


## {state: State, missing: Array[String] (tile ids not local), bytes_total, bytes_local, offline}.
## Without `store` the WorldSync autoload's store and online state are used.
static func variant_status(variant: Dictionary, store: TileStore = null, online := true) -> Dictionary:
	if store == null:
		var sync := (Engine.get_main_loop() as SceneTree).root.get_node_or_null("WorldSync")
		if sync != null:
			store = sync.store()
			online = not sync.is_offline()
	var out := {"state": State.UNAVAILABLE, "missing": [] as Array[String], "bytes_total": 0, "bytes_local": 0,
		"offline": not online}
	var tiles := LineCatalogue.tiles_of(variant)
	if tiles.is_empty() or store == null:
		return out
	var unavailable := false
	for t in tiles:
		var id := NeededSet.id(t)
		var st := store.status(id)
		match st:
			TileStore.Status.CURRENT, TileStore.Status.RETIRED:
				var b := store.bytes_of(id) - _bytes(store.pending_entry(id))
				out.bytes_total += b
				out.bytes_local += b
			TileStore.Status.PENDING:
				var b := _bytes(store.pending_entry(id))
				out.bytes_total += b
				out.bytes_local += b
			TileStore.Status.OUTDATED:
				var e := store.index.entry(id)
				out.bytes_total += _bytes(e)
				for name: String in e.parts:
					if not store.local_part(id, name, e.parts[name].sha256).is_empty():
						out.bytes_local += int(e.parts[name].size)
			TileStore.Status.MISSING:
				out.bytes_total += _bytes(store.index.entry(id))
				out.missing.append(id)
			_:
				out.missing.append(id)
				unavailable = true
	if unavailable:
		out.state = State.UNAVAILABLE
	elif out.missing.is_empty():
		out.state = State.LOCAL
	else:
		out.state = State.DOWNLOADABLE
	return out


static func _bytes(entry: Dictionary) -> int:
	var total := 0
	for p: Dictionary in entry.get("parts", {}).values():
		total += int(p.get("size", 0))
	return total
