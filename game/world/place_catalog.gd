class_name PlaceCatalog
## Start places from all regions available locally (later: from the online tile index).
## Today: named bus stops per direction; every place knows its region, tile, position and heading.


## Directory suffixes of unfinished or backup copies that are never listed.
const SKIPPED_SUFFIXES := [".new", ".prev", ".bak", ".old"]

static var _warned := {}  # directories of ignored copies already reported (once per run)


## Region directories in scan order: OMNIABUS_TILE first, then ~/OmniaBus/data/tiles and
## user://tiles. A directory is a region if it holds manifest.json (format 0.7) or tile.json
## (a format 0.4 tile). Several copies of one region (same "id") are listed once, the first wins.
static func tile_dirs() -> PackedStringArray:
	var dirs := PackedStringArray()
	var ids := {}  # region id -> first directory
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
		if dirs.has(path) or not WorldRegion.is_region_dir(path):
			continue
		var id := WorldRegion.peek_id(path)
		if id != "" and ids.has(id):
			if not _warned.has(path):
				_warned[path] = true
				push_warning("PlaceCatalog: region '%s' in %s is a copy of %s, ignored" % [id, path, ids[id]])
			continue
		if id != "":
			ids[id] = path
		dirs.append(path)
	return dirs


## Start places: one per stop and direction of every route, in the frame of the tile holding
## the stop ({name, region, detail, tile_dir, tile, position, heading, line, towards, and
## osm_relation + osm_stop where the data has them}), then the
## test track. A stop of a route offered by several regions (a 0.4 tile next to the 0.7 region
## that replaces it, or two regions covering the same line) is listed once: from the newest
## format, and among equal formats from the first region in scan order (OMNIABUS_TILE first).
static func places() -> Array:
	var regions := []
	for dir in tile_dirs():
		var r := WorldRegion.open(dir, false)
		if r != null:
			regions.append(r)
	# Newest format first; equal formats keep the scan order.
	var order := range(regions.size())
	order.sort_custom(func(a: int, b: int) -> bool:
		var fa: String = regions[a].format_version
		var fb: String = regions[b].format_version
		return newer_format(fa, fb) or (not newer_format(fb, fa) and a < b))
	var seen := {}  # "relation/stop osm id" -> true
	var by_region := {}  # region index -> its places
	for i: int in order:
		by_region[i] = _region_places(regions[i], seen)
	var out := []
	for i in regions.size():
		out.append_array(by_region[i])
	out.append({"name": "Teststrecke", "region": "Entwicklung", "detail": "Physik- und Funktionstests", "test_track": true})
	return out


## Whether format version `a` ("major.minor") is newer than `b`, comparing the numbers
## ("0.10" is newer than "0.4").
static func newer_format(a: String, b: String) -> bool:
	var pa := a.split(".")
	var pb := b.split(".")
	for i in maxi(pa.size(), pb.size()):
		var x := pa[i].to_int() if i < pa.size() else 0
		var y := pb[i].to_int() if i < pb.size() else 0
		if x != y:
			return x > y
	return false


static func _region_places(r: WorldRegion, seen: Dictionary) -> Array:
	var out := []
	var anchor := r.spawn_tile()
	var view := r.view(anchor)
	if view.is_empty():
		return out
	var region_name: String = view.name if not str(view.name).is_empty() else view.id
	var to_tile := {}  # tile id -> transform from the anchor frame into that tile's frame
	for route: Dictionary in view.routes:
		var towards := String(route.name).get_slice("=>", 1).strip_edges()
		var pts: Array = route.points
		var offs: Array = route.get("lane_offsets", [])
		for stop_ref: Variant in route.stops:
			var stop: Dictionary = view.stops[int(stop_ref)]
			if route.has("osm_relation") and stop.has("osm_id"):
				var key := "%d/%d" % [int(route.osm_relation), int(stop.osm_id)]
				if seen.has(key):
					continue
				seen[key] = true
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
			var tile_id: String = stop.get("tile", anchor)
			if not to_tile.has(tile_id):
				to_tile[tile_id] = r.transform(anchor, tile_id).affine_inverse()
			var xf: Transform3D = to_tile[tile_id]
			pos = xf * pos
			fwd = xf.basis * fwd
			var place := {
				"name": stop.name, "region": region_name, "detail": "Haltestelle, Richtung " + towards,
				"tile_dir": r.dir, "tile": tile_id, "position": pos, "heading": atan2(-fwd.x, -fwd.z),
				"line": line_of(route),
				"towards": towards if str(route.name).contains("=>") else "",
			}
			if route.has("osm_relation") and stop.has("osm_id"):  # the line browser matches by these
				place.osm_relation = int(route.osm_relation)
				place.osm_stop = int(stop.osm_id)
			out.append(place)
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
