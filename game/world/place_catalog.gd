class_name PlaceCatalog
## Start places from all tiles available locally (later: from the online tile index).
## Today: named bus stops per direction; every place knows its tile, position and heading.


static func tile_dirs() -> PackedStringArray:
	var dirs := PackedStringArray()
	var roots := [OS.get_environment("HOME").path_join("OmniaBus/data/tiles"), "user://tiles"]
	if OS.has_environment("OMNIABUS_TILE"):
		dirs.append(OS.get_environment("OMNIABUS_TILE"))
	for root in roots:
		var d := DirAccess.open(root)
		if d == null:
			continue
		for sub in d.get_directories():
			if sub.ends_with(".new"):
				continue
			var path: String = root.path_join(sub)
			if FileAccess.file_exists(path.path_join("tile.json")) and not dirs.has(path):
				dirs.append(path)
	return dirs


static func places() -> Array:
	var out := []
	for dir in tile_dirs():
		var tile = JSON.parse_string(FileAccess.get_file_as_string(dir.path_join("tile.json")))
		if tile == null:
			continue
		var region: String = tile.get("name", tile.get("id", "?"))
		for route in tile.get("routes", []):
			var towards := String(route.name).get_slice("=>", 1).strip_edges()
			var pts: Array = route.points
			var offs: Array = route.get("lane_offsets", [])
			for stop_ref in route.stops:
				var stop: Dictionary = tile.stops[int(stop_ref)]
				var p := Vector3(stop.position[0], stop.position[1], stop.position[2])
				var i := _nearest(pts, p)
				var at: Array = pts[i]
				# Heading from the neighbouring points; at a terminus look backwards.
				var a: Array = at
				var b: Array = pts[mini(i + 3, pts.size() - 1)]
				if b == a:
					a = pts[maxi(i - 3, 0)]
					b = at
				var fwd := Vector3(b[0] - a[0], 0.0, b[2] - a[2]).normalized()
				var lane: float = offs[i] if i < offs.size() else 0.0
				var pos := Vector3(at[0], at[1] + 0.4, at[2]) + fwd.cross(Vector3.UP) * lane
				out.append({
					"name": stop.name, "region": region, "detail": "Haltestelle, Richtung " + towards,
					"tile_dir": dir, "position": pos, "heading": atan2(-fwd.x, -fwd.z),
				})
	out.append({"name": "Teststrecke", "region": "Entwicklung", "detail": "Physik- und Funktionstests", "test_track": true})
	return out


static func search(all: Array, query: String) -> Array:
	var q := query.strip_edges().to_lower()
	if q.is_empty():
		return all
	return all.filter(func(p): return (p.name + " " + p.region + " " + p.detail).to_lower().contains(q))


static func _nearest(pts: Array, p: Vector3) -> int:
	var best := 0
	var best_d := INF
	for i in pts.size():
		var d := Vector2(pts[i][0] - p.x, pts[i][2] - p.z).length_squared()
		if d < best_d:
			best_d = d
			best = i
	return best
