class_name WorldRegion
extends RefCounted
## A region of map tiles on disk (format 0.7/0.8, docs/formats/tile-v0.md): `manifest.json` plus one
## zstd-compressed file per tile part in `<z>/<x>/<y>/<part>.zst`. Every part is checked against
## the manifest's sha256 before use; each tile has its own East-North-Up frame (`enu-v1`) and
## the region is shown in the frame of one anchor tile (Geo.frame_transform).
## A format 0.4 tile directory (`tile.json` + plain part files) opens as a one-tile region; that
## fallback stays for one release.

const FORMAT := "0.9"  # newest tile format
## 0.8 = 0.7 + optional part water.bin; 0.9 = per-tile route pieces (routes[].seq, stops[].role,
## ADR 0019 §4.8) for tiles delivered by the tile index (from_store)
const FORMATS := ["0.7", "0.8", "0.9"]
const LEGACY_FORMAT := "0.4"
const MESHER_VERSION := 1  # manifest `min_mesher` above this: the tile needs a newer game
## Largest decompressed size per part (bytes), checked before anything is allocated: generous
## for real tiles (Linz z14: tile.json < 0.1 MiB, terrain 2 MiB, meshes < 20 MiB), small enough
## that a hostile manifest cannot make the game reserve gigabytes.
const MAX_RAW_SIZE := {"tile.json": 16 * 1024 * 1024, "terrain.bin": 32 * 1024 * 1024,
	"groundcover.bin": 16 * 1024 * 1024, "meshes.glb": 256 * 1024 * 1024,
	"lamps.bin": 16 * 1024 * 1024, "trees.bin": 64 * 1024 * 1024, "water.bin": 32 * 1024 * 1024,
	"structures.bin": 32 * 1024 * 1024,
	"surface.bin": 16 * 1024 * 1024, "rail.bin": 32 * 1024 * 1024, "objects.bin": 64 * 1024 * 1024,
	"ground.bin": 64 * 1024 * 1024}
## Tiles per region: the game loads a whole region at once (Linz: 24) until tiles stream
## (ADR 0017); also bounds what a hostile manifest makes the game validate and load.
const MAX_TILES := 1024
const MAX_EXTENT := 50000.0  # m from a tile's origin: bounds and corners beyond that are no tile
const PARTS := ["tile.json", "terrain.bin", "groundcover.bin", "meshes.glb", "lamps.bin", "trees.bin", "water.bin",
	"structures.bin", "surface.bin", "rail.bin", "objects.bin", "ground.bin"]
const OPTIONAL_PARTS := ["lamps.bin", "trees.bin", "water.bin", "structures.bin", "surface.bin", "rail.bin", "objects.bin",
	"ground.bin"]
## Newest `part_version` this game reads per optional feature part (manifest parts entry; missing
## = 1). A tile with a newer one still loads, without that part (has_part() is false).
const PART_VERSIONS := {"water.bin": 1, "structures.bin": 1, "surface.bin": 1, "rail.bin": 1, "objects.bin": 1,
	"ground.bin": 1}
## 0.4: tile.json keys of the parts, by part name.
const LEGACY_KEYS := {"terrain.bin": "terrain", "groundcover.bin": "groundcover", "meshes.glb": "meshes",
	"lamps.bin": "lamps", "trees.bin": "trees", "surface.bin": "surface"}

var dir := ""
var id := ""
var name := ""
var format_version := ""
var legacy := false  # format 0.4 single tile
## Tiles installed in a TileStore (from_store, ADR 0019 §4.1): each tile keeps its own format;
## routes come from the per-tile pieces of the chosen catalogue variant, not from manifest lines.
var from_store_ := false
var variant := {}  # catalogue variant (LineCatalogue._parse_variant) or {}
var catalogue_stops: Array = []  # the variant's country stop table ({name, lat, lon, osm_id})
var manifest: Dictionary  # 0.4: the tile.json
var _metas := {}  # tile id -> tile.json (parsed, checked)
var _verify_legacy := true
var _unknown_parts: Array = []  # part names already logged as unknown or too new
## Guards the caches above: TileWorld prepares tiles on a worker thread (part(), meta(), has_part()
## are otherwise read-only and safe there).
var _lock := Mutex.new()


## Whether `path` holds a region (manifest.json) or a format 0.4 tile (tile.json).
static func is_region_dir(path: String) -> bool:
	return FileAccess.file_exists(path.path_join("manifest.json")) or FileAccess.file_exists(path.path_join("tile.json"))


## Why the last open() failed (OK if it did not).
static var last_error := OK


## The region in `path`, or null (with an error; `last_error` tells why). `verify_legacy`
## false skips hashing a 0.4 tile's big part files (enough to list its places; 0.7 parts are
## checked whenever they are read).
static func open(path: String, verify_legacy := true) -> WorldRegion:
	var r := WorldRegion.new()
	r._verify_legacy = verify_legacy
	last_error = r._open(path)
	return r if last_error == OK else null


## The `id` of the region in `path` without checking anything else ("" if unreadable); used to
## spot copies of one region.
static func peek_id(path: String) -> String:
	var file := "manifest.json" if FileAccess.file_exists(path.path_join("manifest.json")) else "tile.json"
	var json := JSON.new()
	if json.parse(FileAccess.get_file_as_string(path.path_join(file))) != OK or not json.data is Dictionary:
		return ""
	var value: Variant = json.data.get("id", "")
	return value if value is String else ""


func _open(path: String) -> Error:
	dir = path
	if FileAccess.file_exists(path.path_join("manifest.json")):
		return _open_manifest(path.path_join("manifest.json"))
	if FileAccess.file_exists(path.path_join("tile.json")):
		return _open_legacy(path.path_join("tile.json"))
	return ERR_FILE_NOT_FOUND


func _open_manifest(path: String) -> Error:
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not parsed is Dictionary or parsed.get("format") != "omniabus-tile-manifest":
		push_error("%s: not an OmniaBus tile manifest" % path)
		return ERR_FILE_UNRECOGNIZED
	manifest = parsed
	format_version = str(manifest.get("format_version", ""))
	if not format_version in FORMATS:
		push_error("region format %s, expected one of %s (%s)" % [format_version, FORMATS, path])
		return ERR_FILE_UNRECOGNIZED
	id = str(manifest.get("id", ""))
	name = str(manifest.get("name", id))
	if manifest.get("frame") != "enu-v1" or not manifest.get("tiles") is Dictionary or manifest.tiles.is_empty():
		push_error("%s: frame must be enu-v1 and tiles a non-empty object" % path)
		return ERR_FILE_CORRUPT
	if manifest.tiles.size() > MAX_TILES:
		push_error("%s: more than %d tiles (%d)" % [path, MAX_TILES, manifest.tiles.size()])
		return ERR_FILE_CORRUPT
	for key: Variant in manifest.tiles:
		var err := _check_tile_entry(str(key), manifest.tiles[key])
		if err != OK:
			return err
	if manifest.has("lines") and not manifest.lines is Array:
		push_error("%s: lines must be a list" % path)
		return ERR_FILE_CORRUPT
	return OK


func _check_tile_entry(key: String, entry: Variant) -> Error:
	if parse_tile_id(key).is_empty():
		push_error("region %s: invalid tile id '%s'" % [id, key])
		return ERR_FILE_CORRUPT
	if not entry is Dictionary or not entry.get("parts") is Dictionary:
		push_error("region %s: tile %s has no parts" % [id, key])
		return ERR_FILE_CORRUPT
	var fmt := str(entry.get("format_version", ""))
	if (fmt != format_version and not from_store_) or not fmt in FORMATS:
		push_error("region %s: tile %s has format %s, expected %s" % [id, key, fmt, format_version if not from_store_ else FORMATS])
		return ERR_FILE_UNRECOGNIZED
	var mesher: Variant = entry.get("min_mesher", 1)
	if not (mesher is float or mesher is int) or int(mesher) > MESHER_VERSION:
		push_error("region %s: tile %s needs mesher %s, this game has %d" % [id, key, mesher, MESHER_VERSION])
		return ERR_FILE_UNRECOGNIZED
	for part in PARTS:
		if not entry.parts.has(part):
			if part in OPTIONAL_PARTS:
				continue
			push_error("region %s: tile %s lacks part '%s'" % [id, key, part])
			return ERR_FILE_CORRUPT
		var p: Variant = entry.parts[part]
		if not p is Dictionary or not p.get("sha256") is String or not _is_count(p.get("raw_size")):
			push_error("region %s: tile %s part '%s' needs sha256 and raw_size" % [id, key, part])
			return ERR_FILE_CORRUPT
		if p.has("part_version") and not (_is_count(p.part_version) and int(p.part_version) >= 1):
			push_error("region %s: tile %s part '%s' has an invalid part_version" % [id, key, part])
			return ERR_FILE_CORRUPT
		# Only feature parts with their own version may be newer (has_part() then skips them); a
		# newer core part would be read wrongly, so the region is refused.
		if not PART_VERSIONS.has(part) and int(p.get("part_version", 1)) > 1:
			push_error("region %s: tile %s part '%s' has part_version %s, this game reads 1"
				% [id, key, part, p.part_version])
			return ERR_FILE_UNRECOGNIZED
		if int(p.get("part_version", 1)) > int(PART_VERSIONS.get(part, 1)):
			continue  # newer than this game reads: has_part() skips it, so its limits do not apply
		if float(p.raw_size) > MAX_RAW_SIZE[part]:
			push_error("region %s: tile %s part '%s' raw_size above %d" % [id, key, part, MAX_RAW_SIZE[part]])
			return ERR_FILE_CORRUPT
		if p.has("file") and p.file != part + ".zst":
			push_error("region %s: tile %s part '%s' names file '%s', expected '%s.zst'" % [id, key, part, p.file, part])
			return ERR_FILE_CORRUPT
	for part: Variant in entry.parts:
		if not part in PARTS and not part in _unknown_parts:
			_unknown_parts.append(part)
			print("region %s: ignoring unknown part '%s' (newer format)" % [id, part])
	return OK


## Whether tile `tile_id` has the optional part `part_name` in a version this game reads (a
## newer `part_version` is skipped with a warning, once per part).
func has_part(tile_id: String, part_name: String) -> bool:
	if legacy:
		return manifest.has(LEGACY_KEYS.get(part_name, ""))
	var p: Variant = manifest.tiles.get(tile_id, {}).get("parts", {}).get(part_name)
	if not p is Dictionary:
		return false
	if int(p.get("part_version", 1)) > int(PART_VERSIONS.get(part_name, 1)):
		_lock.lock()
		var first := not part_name in _unknown_parts
		if first:
			_unknown_parts.append(part_name)
		_lock.unlock()
		if first:
			push_warning("region %s: part '%s' version %s is newer than this game reads (%d): skipped"
				% [id, part_name, int(p.part_version), PART_VERSIONS.get(part_name, 1)])
		return false
	return true


static func _is_count(v: Variant) -> bool:
	return (v is float or v is int) and float(v) >= 0.0 and float(v) == floorf(float(v))


func _open_legacy(path: String) -> Error:
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not parsed is Dictionary or parsed.get("format") != "omniabus-tile":
		return ERR_FILE_UNRECOGNIZED
	manifest = parsed
	format_version = str(manifest.get("format_version", ""))
	if format_version != LEGACY_FORMAT:
		push_error("tile format %s, expected %s or a region of %s" % [format_version, LEGACY_FORMAT, FORMATS])
		return ERR_FILE_UNRECOGNIZED
	legacy = true
	id = str(manifest.get("id", ""))
	name = str(manifest.get("name", id))
	if _verify_legacy:
		var err := verify_legacy_parts(dir, manifest)
		if err != OK:
			return err
	_metas[id] = manifest
	return OK


## The format version of tile `tile_id` (a store region mixes formats; else the region's).
func tile_format(tile_id: String) -> String:
	if legacy or not from_store_:
		return format_version
	return str(manifest.tiles.get(tile_id, {}).get("format_version", ""))


## A region of the tiles `tile_ids` installed in `store` (ADR 0019 §4.1), optionally with the
## catalogue `variant` whose route view() stitches from the tiles' route pieces (§4.8) and the
## country's stop table `stops`. Tiles that are not installed or whose entry this game cannot read
## are left out (with an error); null if none is left.
static func from_store(store: TileStore, tile_ids: Array, v := {}, stops: Array = []) -> WorldRegion:
	var r := WorldRegion.new()
	r.from_store_ = true
	r.dir = ProjectSettings.globalize_path(store.root.path_join("tiles"))
	r.id = "world"
	r.name = "Welt"
	r.format_version = FORMAT
	r.variant = v
	r.catalogue_stops = stops
	r.manifest = {"format": "omniabus-tile-manifest", "format_version": FORMAT, "frame": "enu-v1", "tiles": {},
		"attribution": []}
	r.add_tiles(store, tile_ids)
	last_error = OK if not r.manifest.tiles.is_empty() else ERR_FILE_NOT_FOUND
	return r if last_error == OK else null


## Adds installed tiles of `store` to a store region (streaming); returns the ids added.
func add_tiles(store: TileStore, tile_ids: Array) -> Array[String]:
	var added: Array[String] = []
	for tid: String in tile_ids:
		if manifest.tiles.has(tid) or not store.is_local(tid):
			continue
		var e := store.installed_entry(tid)
		var parts := {}
		for part_name: String in e.get("parts", {}):
			var p: Dictionary = e.parts[part_name].duplicate()
			p.file = part_name + ".zst"
			parts[part_name] = p
		var entry := {"format_version": str(e.get("fmt", "")), "min_mesher": 1, "parts": parts}
		if _check_tile_entry(tid, entry) != OK:
			continue
		_lock.lock()
		manifest.tiles[tid] = entry
		_lock.unlock()
		added.append(tid)
	return added


## Drops tiles from a store region (streaming, after their nodes are freed).
func remove_tiles(tile_ids: Array) -> void:
	_lock.lock()
	for tid: String in tile_ids:
		manifest.tiles.erase(tid)
		_metas.erase(tid)
	_lock.unlock()


## Tile ids in a stable order ("z/x/y" sorted by x, then y; 0.4: the single tile id).
func tile_ids() -> Array[String]:
	var ids: Array[String] = []
	if legacy:
		ids.append(id)
		return ids
	for key: Variant in manifest.tiles:
		ids.append(str(key))
	ids.sort_custom(func(a: String, b: String) -> bool:
		var pa := parse_tile_id(a)
		var pb := parse_tile_id(b)
		return pa[1] < pb[1] or (pa[1] == pb[1] and pa[2] < pb[2]) or (pa[1] == pb[1] and pa[2] == pb[2] and pa[0] < pb[0]))
	return ids


## [z, x, y] of a tile id "z/x/y", or [] if it is not one.
static func parse_tile_id(key: String) -> Array[int]:
	var parts := key.split("/")
	if parts.size() != 3 or not parts[0].is_valid_int() or not parts[1].is_valid_int() or not parts[2].is_valid_int():
		return []
	var z := parts[0].to_int()
	var x := parts[1].to_int()
	var y := parts[2].to_int()
	if z < 0 or z > 24 or x < 0 or y < 0 or x >= (1 << z) or y >= (1 << z) or key != "%d/%d/%d" % [z, x, y]:
		return []
	return [z, x, y]


## Part `part` of tile `tile_id`, checked against its sha256 and decompressed (with `decompress`
## false: the stored zstd frame, e.g. terrain.bin for TerrainBuilder.decode_heights). Empty with
## an error if it is missing or damaged; an optional part the tile lacks is empty without error.
func part(tile_id: String, part_name: String, decompress := true) -> PackedByteArray:
	if legacy:
		var key: String = LEGACY_KEYS.get(part_name, "")
		if key.is_empty() or not manifest.has(key):
			return PackedByteArray()
		return FileAccess.get_file_as_bytes(dir.path_join(manifest[key].file))
	var entry: Dictionary = manifest.tiles.get(tile_id, {})
	if not entry.get("parts", {}).has(part_name):
		if not part_name in OPTIONAL_PARTS:
			push_error("region %s: tile %s has no part '%s'" % [id, tile_id, part_name])
		return PackedByteArray()
	var p: Dictionary = entry.parts[part_name]
	var path := dir.path_join(tile_id).path_join(part_name + ".zst")
	if not FileAccess.file_exists(path):
		push_error("region %s: %s not found" % [id, path])
		return PackedByteArray()
	var stored := FileAccess.get_file_as_bytes(path)
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(stored)
	var actual := ctx.finish().hex_encode()
	var expected := str(p.sha256).to_lower()
	if actual != expected:
		push_error("region %s: sha256 mismatch for %s (manifest %s, file %s)" % [id, path, expected, actual])
		return PackedByteArray()
	if not decompress:
		return stored
	var raw_size := int(p.raw_size)
	if raw_size == 0:
		return PackedByteArray()
	var raw := stored.decompress(raw_size, FileAccess.COMPRESSION_ZSTD)
	if raw.size() != raw_size:
		push_error("region %s: %s decompresses to %d bytes, manifest says %d" % [id, path, raw.size(), raw_size])
		return PackedByteArray()
	return raw


## The tile's tile.json (format 0.7: checked id, frame and origin). Empty with an error if broken.
func meta(tile_id: String) -> Dictionary:
	_lock.lock()
	var known: Dictionary = _metas.get(tile_id, {})
	_lock.unlock()
	if not known.is_empty():
		return known
	var bytes := part(tile_id, "tile.json")
	if bytes.is_empty():
		return {}
	var parsed: Variant = JSON.parse_string(bytes.get_string_from_utf8())
	if not parsed is Dictionary or parsed.get("format") != "omniabus-tile" or parsed.get("format_version") != tile_format(tile_id):
		push_error("region %s: tile %s: tile.json is not an OmniaBus tile %s" % [id, tile_id, tile_format(tile_id)])
		return {}
	var t: Dictionary = parsed
	var origin: Variant = t.get("origin")
	if t.get("id") != tile_id or t.get("frame") != "enu-v1" or not origin is Dictionary \
			or not _finite(origin.get("lon")) or not _finite(origin.get("lat")) or not _corners_ok(t.get("corners")):
		push_error("region %s: tile %s: tile.json needs id %s, frame enu-v1, origin lon/lat and four corners"
			% [id, tile_id, tile_id])
		return {}
	if not _bounds_ok(t.get("bounds")):
		push_error("region %s: tile %s: tile.json bounds must be finite, min < max and within %d m"
			% [id, tile_id, MAX_EXTENT])
		return {}
	_lock.lock()
	_metas[tile_id] = t
	_origins[tile_id] = t.origin
	_lock.unlock()
	return t


static func _finite(v: Variant) -> bool:
	return (v is float or v is int) and is_finite(float(v))


## A tile's bounds {min_x, max_x, min_z, max_z} in metres: finite, min < max, within MAX_EXTENT.
static func _bounds_ok(v: Variant) -> bool:
	if not v is Dictionary:
		return false
	for k in ["min_x", "max_x", "min_z", "max_z"]:
		if not _finite(v.get(k)) or absf(float(v[k])) > MAX_EXTENT:
			return false
	return float(v.min_x) < float(v.max_x) and float(v.min_z) < float(v.max_z)


static func _corners_ok(v: Variant) -> bool:
	if not v is Array or v.size() != 4:
		return false
	for c: Variant in v:
		if not c is Array or c.size() != 2 or not _finite(c[0]) or not _finite(c[1]) \
				or absf(float(c[0])) > MAX_EXTENT or absf(float(c[1])) > MAX_EXTENT:
			return false
	return true


## Transform from tile `tile_id`'s frame to the frame of tile `anchor` (identity for 0.4).
func transform(anchor: String, tile_id: String) -> Transform3D:
	if legacy or anchor == tile_id:
		return Transform3D.IDENTITY
	var a := origin_of(anchor)
	var t := origin_of(tile_id)
	if a.is_empty() or t.is_empty():
		return Transform3D.IDENTITY
	return Geo.frame_transform(t, a)


## The frame origin of a tile (also of one unloaded from a store region), {} if never read.
func origin_of(tile_id: String) -> Dictionary:
	_lock.lock()
	var known: Variant = _origins.get(tile_id)
	_lock.unlock()
	if known is Dictionary:
		return known
	return meta(tile_id).get("origin", {})


## The tile the region's spawn point lies in (0.4: the tile), else the first tile.
func spawn_tile() -> String:
	var ids := tile_ids()
	var sp: Variant = manifest.get("spawn")
	if not legacy and sp is Dictionary and str(sp.get("tile", "")) in ids:
		return str(sp.tile)
	return ids[0]


## Everything the game needs across tiles, in the frame of tile `anchor`:
## {id, name, origin {lon, lat}, attribution, stops, routes, spawn, roads}.
## stops: [{osm_id, name, position: [x, y, z], tile}]; routes: whole routes stitched from their
## pieces, {osm_relation, ref, name, points, lane_offsets, stops: [indices into stops]};
## spawn: {position, heading_deg} or absent. Empty with an error if a tile or route is broken.
func view(anchor: String, with_routes := true) -> Dictionary:
	var anchor_origin := origin_of(anchor)  # a streamed region may have unloaded its anchor tile
	if anchor_origin.is_empty() and meta(anchor).is_empty():  # a 0.4 tile has no origin: fine
		return {}
	var out := {"id": id, "name": name, "origin": anchor_origin,
		"attribution": manifest.get("attribution", []), "stops": [], "routes": [], "roads": 0}
	if legacy:
		for s: Dictionary in manifest.get("stops", []):
			var stop := s.duplicate()
			stop.tile = id
			out.stops.append(stop)
		out.routes = manifest.get("routes", [])
		out.roads = manifest.get("roads", []).size()
		if manifest.has("spawn"):
			out.spawn = manifest.spawn
		return out
	var stop_index := {}  # osm id -> index in out.stops
	var xforms := {}
	for tile_id in tile_ids():
		var t := meta(tile_id)
		if t.is_empty():
			return {}
		var xf := transform(anchor, tile_id)
		xforms[tile_id] = xf
		out.roads += t.get("roads", []).size()
		for s: Variant in t.get("stops", []):
			if not s is Dictionary or not _point_ok(s.get("position")) or not _finite(s.get("osm_id")):
				push_error("region %s: tile %s has a malformed stop %s" % [id, tile_id, s])
				return {}
			var key := int(s.osm_id)
			if stop_index.has(key):
				if from_store_:
					continue  # neighbours built from different snapshots may both list it
				push_error("region %s: stop %d is listed twice (tile %s)" % [id, key, tile_id])
				return {}
			stop_index[key] = out.stops.size()
			var stop := {"osm_id": key, "name": str(s.get("name", "")), "tile": tile_id,
				"position": _arr(xf * _vec(s.position))}
			if s.get("role") is String:
				stop.role = s.role
			out.stops.append(stop)
	if from_store_:
		if with_routes and not variant.is_empty():
			var route := stitch_variant(anchor, out.stops)
			if not route.is_empty():
				out.routes.append(route)
		return out
	for line: Variant in manifest.get("lines", []):
		var route := _stitch(line, xforms, stop_index)
		if route.is_empty():
			return {}
		out.routes.append(route)
	var sp: Variant = manifest.get("spawn")
	if sp is Dictionary and xforms.has(str(sp.get("tile", ""))) and _point_ok(sp.get("position")):
		var xf: Transform3D = xforms[str(sp.tile)]
		var b := xf.basis * Basis(Vector3.UP, deg_to_rad(float(sp.get("heading_deg", 0.0))))
		var fwd := b * Vector3.FORWARD
		out.spawn = {"position": _arr(xf * _vec(sp.position)), "heading_deg": rad_to_deg(atan2(-fwd.x, -fwd.z))}
	return out


## One line of the manifest as a whole route in the anchor frame (see view()).
func _stitch(line: Variant, xforms: Dictionary, stop_index: Dictionary) -> Dictionary:
	if not line is Dictionary or not line.get("tiles") is Array or not line.get("stops") is Array \
			or not _finite(line.get("osm_relation")):
		push_error("region %s: malformed line %s" % [id, str(line).left(200)])
		return {}
	var rel := int(line.osm_relation)
	var route := {"osm_relation": rel, "ref": line.get("ref", ""), "name": str(line.get("name", "")),
		"points": [], "lane_offsets": [], "stops": []}
	for i in line.tiles.size():
		var tile_id := str(line.tiles[i])
		if not xforms.has(tile_id):
			push_error("region %s: line %d piece %d lies in tile %s, which the region lacks" % [id, rel, i, tile_id])
			return {}
		var piece := {}
		for r: Variant in meta(tile_id).get("routes", []):
			if r is Dictionary and _finite(r.get("osm_relation")) and int(r.osm_relation) == rel \
					and _finite(r.get("piece")) and int(r.piece) == i:
				piece = r
				break
		var pts: Variant = piece.get("points")
		var offs: Variant = piece.get("lane_offsets", [])
		if not pts is Array or pts.is_empty() or not offs is Array or (not offs.is_empty() and offs.size() != pts.size()):
			push_error("region %s: line %d piece %d missing or malformed in tile %s" % [id, rel, i, tile_id])
			return {}
		var xf: Transform3D = xforms[tile_id]
		# The first point of every later piece repeats the last point of the one before.
		var first := 1 if i > 0 else 0
		for k in range(first, pts.size()):
			if not _point_ok(pts[k]):
				push_error("region %s: line %d piece %d has a malformed point" % [id, rel, i])
				return {}
			route.points.append(_arr(xf * _vec(pts[k])))
			route.lane_offsets.append(float(offs[k]) if not offs.is_empty() else 0.0)
	for s: Variant in line.stops:
		if not _finite(s) or not stop_index.has(int(s)):
			push_error("region %s: line %d serves stop %s, which no tile lists" % [id, rel, s])
			return {}
		route.stops.append(stop_index[int(s)])
	return route


static func _point_ok(p: Variant) -> bool:
	return p is Array and p.size() == 3 and _finite(p[0]) and _finite(p[1]) and _finite(p[2])


static func _vec(p: Array) -> Vector3:
	return Vector3(p[0], p[1], p[2])


static func _arr(v: Vector3) -> Array:
	return [v.x, v.y, v.z]


## 0.4: checks that every part named in `t` (tile.json) is a plain file name in `path` whose
## sha256 matches. Fails loudly: a tile with a missing, renamed or damaged part must not load.
static func verify_legacy_parts(path: String, t: Dictionary) -> Error:
	for part_name in PARTS:
		if not LEGACY_KEYS.has(part_name):  # tile.json itself, parts newer than 0.4
			continue
		var key: String = LEGACY_KEYS[part_name]
		if not t.has(key):
			if part_name in OPTIONAL_PARTS:
				continue
			push_error("tile part '%s' missing in tile.json" % key)
			return ERR_FILE_CORRUPT
		var p: Variant = t[key]
		var file: String = str(p.get("file", "")) if p is Dictionary else ""
		if file.is_empty() or file != file.get_file() or file.begins_with(".") or file.contains("\\"):
			push_error("tile part '%s': invalid file name '%s'" % [key, file])
			return ERR_FILE_CORRUPT
		var file_path := path.path_join(file)
		if not FileAccess.file_exists(file_path):
			push_error("tile part '%s': %s not found" % [key, file_path])
			return ERR_FILE_NOT_FOUND
		var expected := str(p.get("sha256", "")).to_lower()
		var actual := FileAccess.get_sha256(file_path)
		if expected != actual:
			push_error("tile part '%s': sha256 mismatch for %s (tile.json %s, file %s)"
				% [key, file_path, expected if not expected.is_empty() else "<none>", actual])
			return ERR_FILE_CORRUPT
		if key == "meshes" and not gltf_self_contained(FileAccess.get_file_as_bytes(file_path)):
			push_error("tile part '%s': %s refers to external files (only data: URIs are covered by its sha256)"
				% [key, file_path])
			return ERR_FILE_CORRUPT
	return OK


## Whether a glTF (text, or binary GLB — detected by content like GLTFDocument does, not by the
## file name) refers to no external files: every buffer/image `uri` must be a data: URI
## (a GLB's own BIN chunk has none). External files would bypass the part's sha256.
static func gltf_self_contained(bytes: PackedByteArray) -> bool:
	var doc := _gltf_json(bytes)
	if doc.is_empty():
		return false
	for list in [doc.get("buffers", []), doc.get("images", [])]:
		if not list is Array:
			return false
		for item: Variant in list:
			if item is Dictionary and item.has("uri") and not str(item.uri).begins_with("data:"):
				return false
	return true


## Whether a glTF (text or GLB) has any nodes. A tile without roads or buildings has none (its GLB
## then lacks the BIN chunk, which Godot's importer warns about).
static func gltf_has_nodes(bytes: PackedByteArray) -> bool:
	var nodes: Variant = _gltf_json(bytes).get("nodes", [])
	return nodes is Array and not nodes.is_empty()


## The JSON of a glTF or of a GLB's JSON chunk, or {} if it is neither.
static func _gltf_json(bytes: PackedByteArray) -> Dictionary:
	if bytes.is_empty():
		return {}
	var json_text := ""
	if bytes.size() >= 20 and bytes.decode_u32(0) == 0x46546C67:  # "glTF": GLB header, then the JSON chunk
		var chunk_length := bytes.decode_u32(12)
		if bytes.decode_u32(16) != 0x4E4F534A or chunk_length > bytes.size() - 20:  # "JSON"
			return {}
		json_text = bytes.slice(20, 20 + chunk_length).get_string_from_utf8()
	else:
		json_text = bytes.get_string_from_utf8()
	var doc: Variant = JSON.parse_string(json_text)
	return doc if doc is Dictionary else {}


# --- Per-tile route pieces (ADR 0019 §4.8) -------------------------------------------------------

const MATCH_TOLERANCE := 0.05  # m, horizontal, between the end of a piece and the start of the next
## m, vertical: the importer cuts pieces in lon/lat, so ends meet exactly in plan; heights can differ
## by centimetres where neighbours do not share their ground edge (z11 cell borders: skirts).
const MATCH_HEIGHT_TOLERANCE := 0.25
const NAME_MATCH_RADIUS := 50.0  # m: a stop without a known OSM id matches by name this close
var _route_end_neighbour := ""  # set by _route_end
## Tile id -> origin of every tile ever read: kept after remove_tiles(), so a streamed region keeps
## its anchor frame (the anchor tile may be unloaded long before the session ends).
var _origins := {}
const EDGE_TOLERANCE := 0.5  # m: a route end this close to the tile outline leaves the tile
const EDGE_STEP: Array[Vector2i] = [Vector2i(0, -1), Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 0)]  # N, E, S, W


## The catalogue variant as one route in the frame of `anchor`, stitched from the tiles' pieces of
## its relation: it starts at the piece nearest the variant's first stop and follows piece ends to
## piece starts within MATCH_TOLERANCE across neighbouring tiles. `stops` = view()'s stop list.
## {osm_relation, ref, name, points, lane_offsets, stops (indices into `stops`, variant order),
## tiles (tile of each piece), end: "open" (the next tile is not loaded yet), "inconsistent" (it
## is loaded and has no matching piece) or "end", end_tile, next_tile (the neighbour beyond an
## open or inconsistent end, else "")}; {} if the start cannot be found.
func stitch_variant(anchor: String, stops: Array) -> Dictionary:
	var rel := int(variant.get("relation", 0))
	var matched := _match_variant_stops(anchor, stops)
	if matched.is_empty():
		push_warning("region: no stop of variant %d found in the loaded tiles" % rel)
		return {}
	var first: Dictionary = stops[matched[0]]
	var start_tile: String = first.tile
	var at := transform(start_tile, anchor) * _vec(first.position)
	var best := {}
	var best_d := INF
	for r: Variant in meta(start_tile).get("routes", []):
		if r is Dictionary and _finite(r.get("osm_relation")) and int(r.osm_relation) == rel and r.get("points") is Array:
			for p: Variant in r.points:
				if _point_ok(p) and _vec(p).distance_to(at) < best_d:
					best_d = _vec(p).distance_to(at)
					best = r
	if best.is_empty():
		push_warning("region: tile %s has no piece of relation %d" % [start_tile, rel])
		return {}
	var route := {"osm_relation": rel, "ref": str(best.get("ref", "")), "name": str(best.get("name", "")),
		"points": [], "lane_offsets": [], "stops": matched, "stop_links": {}, "tiles": [], "end": "end", "end_tile": "", "next_tile": "",
		"used": {}}
	_follow(route, anchor, start_tile, best)
	return route


## Continues a route from stitch_variant() at its open (or inconsistent) end with the pieces of
## tiles that joined since (streaming): the points so far, and so the distance driven, stay as
## they are, even after the start tile was unloaded. True if the route grew or its end changed.
func extend_variant(route: Dictionary, anchor: String) -> bool:
	if not route.get("end", "") in ["open", "inconsistent"] or not manifest.tiles.has(str(route.get("end_tile", ""))) \
			or route.points.is_empty():
		return false
	var tile_id: String = route.end_tile
	var last: Array = route.points[route.points.size() - 1]
	var end := transform(tile_id, anchor) * _vec(last)
	var next := _next_piece(tile_id, end, int(route.osm_relation), route.used)
	if next.is_empty():
		var was: String = route.end
		route.end = _route_end(tile_id, end)
		route.next_tile = _route_end_neighbour if route.end != "end" else ""
		return route.end != was
	_follow(route, anchor, next.tile, next.piece)
	return true


## Appends `piece` (in `tile_id`) and every following piece of the relation (end-point matching,
## see stitch_variant) to `route`, then records why it stops.
func _follow(route: Dictionary, anchor: String, tile_id: String, piece: Dictionary) -> void:
	var rel := int(route.osm_relation)
	var cur_tile := tile_id
	var cur := piece
	while true:
		route.used[_piece_key(cur_tile, cur)] = true
		if not _append_piece(route, cur, transform(anchor, cur_tile)):
			route.end = "inconsistent"  # a broken piece: guidance stops before it
			route.end_tile = cur_tile
			route.next_tile = ""
			return
		route.tiles.append(cur_tile)
		var end := _vec(cur.points[cur.points.size() - 1])
		var next := _next_piece(cur_tile, end, rel, route.used)
		if next.is_empty():
			# A piece that matches but was already used: the relation is a closed loop.
			route.end = "end" if not _next_piece(cur_tile, end, rel, {}).is_empty() else _route_end(cur_tile, end)
			route.end_tile = cur_tile
			route.next_tile = _route_end_neighbour if route.end != "end" else ""
			return
		cur_tile = next.tile
		cur = next.piece


## Indices into `stops` of the variant's stops (variant order), see _match_variant_stops.
func match_variant_stops(anchor: String, stops: Array) -> Array:
	return _match_variant_stops(anchor, stops)


func _piece_key(tile_id: String, piece: Dictionary) -> String:
	return "%s#%s" % [tile_id, str(piece.get("seq", piece.get("piece", -1)))]


## Appends a piece's points (its first point repeats the previous piece's last one).
func _append_piece(route: Dictionary, piece: Dictionary, xf: Transform3D) -> bool:
	var pts: Variant = piece.get("points")
	var offs: Variant = piece.get("lane_offsets", [])
	if not pts is Array or pts.is_empty() or not offs is Array or (not offs.is_empty() and offs.size() != pts.size()):
		push_warning("region: malformed route piece %s" % str(piece).left(120))
		return false
	for k in pts.size():  # check all of it first: a broken piece never leaves the route half appended
		if not _point_ok(pts[k]) or (not offs.is_empty() and not _finite(offs[k])):
			push_warning("region: malformed route piece %s" % str(piece).left(120))
			return false
	var from := 1 if not route.points.is_empty() else 0
	for k in range(from, pts.size()):
		route.points.append(_arr(xf * _vec(pts[k])))
		route.lane_offsets.append(float(offs[k]) if not offs.is_empty() else 0.0)
	_append_stop_links(route, piece.get("stops"))
	return true


## Optional `stops` of a route piece (ADR 0020, WP-S1): [[stop key, platform OSM id or 0, side]] of
## this relation, collected as route.stop_links {stop key: [platform, side]}. Broken entries are skipped.
static func _append_stop_links(route: Dictionary, entries: Variant) -> void:
	if not entries is Array or not route.has("stop_links"):
		return
	for e: Variant in entries:
		if e is Array and e.size() == 3 and _finite(e[0]) and _finite(e[1]) and e[2] in ["right", "left"]:
			route.stop_links[int(e[0])] = [int(e[1]), str(e[2])]


## {tile, piece}: the unused piece of `rel` in `tile_id` or a neighbour whose first point lies
## within MATCH_TOLERANCE of `end` horizontally and MATCH_HEIGHT_TOLERANCE vertically (in
## `tile_id`'s frame); {} if none.
func _next_piece(tile_id: String, end: Vector3, rel: int, used: Dictionary) -> Dictionary:
	var t := parse_tile_id(tile_id)
	var best := {}
	var best_d := MATCH_TOLERANCE
	for dy in [-1, 0, 1]:
		for dx in [-1, 0, 1]:
			var nid := "%d/%d/%d" % [t[0], t[1] + dx, t[2] + dy]
			if not manifest.tiles.has(nid):
				continue
			var e := transform(nid, tile_id) * end
			for r: Variant in meta(nid).get("routes", []):
				if not r is Dictionary or not _finite(r.get("osm_relation")) or int(r.osm_relation) != rel \
						or not r.get("points") is Array or r.points.is_empty() or not _point_ok(r.points[0]) \
						or used.has(_piece_key(nid, r)):
					continue
				var s0 := _vec(r.points[0])
				var d := Vector2(s0.x - e.x, s0.z - e.z).length()
				if d <= best_d and absf(s0.y - e.y) <= MATCH_HEIGHT_TOLERANCE:
					best_d = d
					best = {"tile": nid, "piece": r}
	return best


## Why a route stops at `end` (tile `tile_id`'s frame): "open" if it lies on the tile outline
## next to a tile that is not loaded, "inconsistent" if that neighbour is loaded, else "end".
func _route_end(tile_id: String, end: Vector3) -> String:
	var corners: Variant = meta(tile_id).get("corners")
	if not _corners_ok(corners):
		return "end"
	var p := Vector2(end.x, end.z)
	# corners = NW, NE, SE, SW: edge k leads to the neighbour in direction EDGE_STEP[k].
	var step := Vector2i.ZERO
	for k in 4:
		var a := Vector2(corners[k][0], corners[k][1])
		var b := Vector2(corners[(k + 1) % 4][0], corners[(k + 1) % 4][1])
		if Geometry2D.get_closest_point_to_segment(p, a, b).distance_to(p) <= EDGE_TOLERANCE:
			step += EDGE_STEP[k]  # near a corner: the diagonal neighbour
	if step == Vector2i.ZERO:
		return "end"
	var t := parse_tile_id(tile_id)
	var nid := "%d/%d/%d" % [t[0], t[1] + step.x, t[2] + step.y]
	_route_end_neighbour = nid
	return "inconsistent" if manifest.tiles.has(nid) else "open"


## Indices into `stops` of the variant's stops in variant order: by OSM id (exact, then ignoring
## the sign: ways are negative in the catalogue), else by folded name within NAME_MATCH_RADIUS of
## the catalogue position. Stops not found (tile not loaded yet) are skipped.
func _match_variant_stops(anchor: String, stops: Array) -> Array:
	return variant_stop_indices(anchor, stops).filter(func(i: int) -> bool: return i >= 0)


## The same with one entry per stop of the variant, -1 for a stop not found.
func variant_stop_indices(anchor: String, stops: Array) -> Array:
	var out := []
	var anchor_origin := origin_of(anchor)
	var by_id := {}  # OSM id -> index (the last stop with it, as the matching always took)
	var by_abs := {}  # |OSM id| -> index
	for i in stops.size():
		by_id[int(stops[i].osm_id)] = i
		by_abs[absi(int(stops[i].osm_id))] = i
	for k: int in variant.get("stops", []):
		if k < 0 or k >= catalogue_stops.size():
			out.append(-1)
			continue
		var c: Dictionary = catalogue_stops[k]
		var found := -1
		var cid := int(c.get("osm_id", 0))
		if cid != 0:
			found = int(by_id.get(cid, by_abs.get(absi(cid), -1)))
		if found < 0 and not anchor_origin.is_empty():
			var at := Geo.frame_transform({"lon": c.lon, "lat": c.lat}, anchor_origin) * Vector3.ZERO
			var name_folded := LineQuery.fold(str(c.get("name", "")))
			var best_d := NAME_MATCH_RADIUS
			for i in stops.size():
				var sp := _vec(stops[i].position)
				var d := Vector2(sp.x - at.x, sp.z - at.z).length()
				if d <= best_d and not name_folded.is_empty() and LineQuery.fold(str(stops[i].name)) == name_folded:
					best_d = d
					found = i
		out.append(found)  # -1: its tile is not loaded yet (or it is not in the tiles: guidance skips it)
	return out
