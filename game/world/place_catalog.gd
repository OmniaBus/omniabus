class_name PlaceCatalog
## Start places from all tiles available locally (later: from the online tile index).
## Today: named bus stops per direction; every place knows its tile, position and heading.


## Directory suffixes of unfinished or backup copies that are never listed.
const SKIPPED_SUFFIXES := [".new", ".prev", ".bak", ".old"]

static var _warned := {}  # directories of ignored copies already reported (once per run)


## Tile directories in scan order: OMNIABUS_TILE first, then ~/OmniaBus/data/tiles and
## user://tiles. Several copies of one tile (same tile.json "id") are listed once, the first wins.
static func tile_dirs() -> PackedStringArray:
	var dirs := PackedStringArray()
	var ids := {}  # tile id -> first directory
	var roots := [OS.get_environment("HOME").path_join("OmniaBus/data/tiles"), "user://tiles"]
	var candidates := PackedStringArray()
	if OS.has_environment("OMNIABUS_TILE"):
		candidates.append(OS.get_environment("OMNIABUS_TILE"))
	for root in roots:
		var d := DirAccess.open(root)
		if d == null:
			continue
		var subs := d.get_directories()
		subs.sort()
		for sub in subs:
			if SKIPPED_SUFFIXES.any(func(suffix: String) -> bool: return sub.ends_with(suffix)):
				continue
			candidates.append(root.path_join(sub))
	for path in candidates:
		if dirs.has(path) or not FileAccess.file_exists(path.path_join("tile.json")):
			continue
		var id := _tile_id(path)
		if id != "" and ids.has(id):
			if not _warned.has(path):
				_warned[path] = true
				push_warning("PlaceCatalog: tile '%s' in %s is a copy of %s, ignored" % [id, path, ids[id]])
			continue
		if id != "":
			ids[id] = path
		dirs.append(path)
	return dirs


## The "id" of the tile.json in `dir`, or "" (missing, not valid JSON: places() reports that).
static func _tile_id(dir: String) -> String:
	var json := JSON.new()
	if json.parse(FileAccess.get_file_as_string(dir.path_join("tile.json"))) != OK or not json.data is Dictionary:
		return ""
	var id = json.data.get("id", "")
	return id if id is String else ""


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
					"line": line_of(route),
					"towards": towards if str(route.name).contains("=>") else "",
				})
	out.append({"name": "Teststrecke", "region": "Entwicklung", "detail": "Physik- und Funktionstests", "test_track": true})
	return out


## The route's line number as shown on the displays ("38"); tolerates numeric refs in the JSON.
static func line_of(route: Dictionary) -> String:
	var ref: Variant = route.get("ref", "")
	if (ref is float or ref is int) and float(ref) == floorf(float(ref)):
		return str(int(ref))
	return str(ref)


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
