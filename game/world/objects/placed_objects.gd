class_name PlacedObjects
extends RefCounted
## The placed objects of one tile: part `objects.bin` (encoding `omniabus-objects-v1`,
## docs/formats/tile-v0.md, ADR 0014 §2). Column-wise records {class, position, heading, scale,
## params} plus the tile's signal controllers. Everything is checked when decoding: a damaged or
## hostile part is refused as a whole (null + push_error), never half loaded.

const MAGIC := "OBOB"
const VERSION := 1
const HEADER := 32
const NO_PARAMS := 0xFFFFFFFF
## Decoding and building run on the main thread at load (~27 µs per object): 200 000 objects
## (~5 s) is far above a real z14 tile (Linz: <= 1 300) and bounds a hostile part.
const MAX_COUNT := 200000
const MAX_STRINGS := 65535
const MAX_STRING_BYTES := 1024
const MAX_PARAMS_BYTES := 32 * 1024 * 1024
const MAX_CONTROLLERS_BYTES := 4 * 1024 * 1024
const MAX_CONTROLLERS := 10000
const MAX_GROUPS := 32  # per controller
const MAX_TOTAL_GROUPS := 4000  # per part (Linz: <= 250 per tile)
const MAX_PROGRAMS := 8
const MAX_PHASES := 64
const MAX_SCHEDULE := 48
const MAX_DURATION_S := 3600.0
const MAX_EXTENT := 50000.0  # m from the tile origin (horizontal)
const MAX_HEIGHT := 10000.0  # m
## Param value types in the params blob.
enum Type { F32 = 1, I32 = 2, STRING = 3, LINK = 4, I64 = 5 }
const TYPE_SIZE := {Type.F32: 4, Type.I32: 4, Type.STRING: 2, Type.LINK: 4, Type.I64: 8}

var count := 0
var strings := PackedStringArray()
var classes := PackedInt32Array()  # string index per record
var positions := PackedVector3Array()  # m, tile frame (the foot of the object)
var headings := PackedFloat32Array()  # rad about +y, 0 = front faces -z
var scales := PackedFloat32Array()
var param_offsets := PackedInt64Array()  # into the params blob, -1 = none
var controllers: Array = []  # parsed JSON, checked (see _check_controllers)
var _params := {}  # params offset -> Dictionary {key: value}; links are ints (record index)
var _param_entries := 0  # param entries decoded so far (bounds overlapping offsets)

## Why the last decode() failed ("" if it did not).
static var last_error := ""


## The objects in `bytes` (a decompressed objects.bin), or null with an error.
static func decode(bytes: PackedByteArray) -> PlacedObjects:
	var o := PlacedObjects.new()
	last_error = o._decode(bytes)
	if not last_error.is_empty():
		push_error("objects.bin: " + last_error)
		return null
	return o


## Class name of record `i`.
func class_of(i: int) -> String:
	return strings[classes[i]]


## Params (and links) of record `i` as {key: value}; empty if it has none. Shared between
## records that share a params entry: do not modify.
func params(i: int) -> Dictionary:
	return _params.get(param_offsets[i], {})


func transform(i: int) -> Transform3D:
	var s := scales[i]
	return Transform3D(Basis(Vector3.UP, headings[i]).scaled(Vector3(s, s, s)), positions[i])


func _decode(b: PackedByteArray) -> String:
	if b.size() < HEADER or b.slice(0, 4).get_string_from_ascii() != MAGIC:
		return "not an objects.bin (magic)"
	if b.decode_u32(4) != VERSION:
		return "version %d, this game reads %d" % [b.decode_u32(4), VERSION]
	count = b.decode_u32(8)
	var string_count := b.decode_u32(12)
	var strings_bytes := b.decode_u32(16)
	var params_bytes := b.decode_u32(20)
	var controllers_bytes := b.decode_u32(24)
	if count > MAX_COUNT or string_count > MAX_STRINGS or params_bytes > MAX_PARAMS_BYTES \
			or controllers_bytes > MAX_CONTROLLERS_BYTES:
		return "count %d, strings %d, params %d B or controllers %d B above the limits" \
			% [count, string_count, params_bytes, controllers_bytes]
	var columns := count * (2 + 12 + 2 + 2 + 4)
	if b.size() != HEADER + strings_bytes + columns + params_bytes + controllers_bytes:
		return "size %d does not match the header (%d)" \
			% [b.size(), HEADER + strings_bytes + columns + params_bytes + controllers_bytes]
	# String table.
	var at := HEADER
	var end := HEADER + strings_bytes
	for i in string_count:
		if at + 2 > end:
			return "string table too short"
		var n := b.decode_u16(at)
		if n > MAX_STRING_BYTES or at + 2 + n > end:
			return "string %d too long or past the table" % i
		strings.append(b.slice(at + 2, at + 2 + n).get_string_from_utf8())
		at += 2 + n
	if at != end:
		return "string table has %d trailing bytes" % (end - at)
	# Columns (little-endian, read in bulk).
	classes = _u16(b.slice(at, at + 2 * count))
	at += 2 * count
	var xs := b.slice(at, at + 4 * count).to_int32_array()
	var ys := b.slice(at + 4 * count, at + 8 * count).to_int32_array()
	var zs := b.slice(at + 8 * count, at + 12 * count).to_int32_array()
	at += 12 * count
	var hs := b.slice(at, at + 2 * count)
	at += 2 * count
	var ss := _u16(b.slice(at, at + 2 * count))
	at += 2 * count
	var ps := b.slice(at, at + 4 * count)
	at += 4 * count
	var blob := b.slice(at, at + params_bytes)
	at += params_bytes
	positions.resize(count)
	headings.resize(count)
	scales.resize(count)
	param_offsets.resize(count)
	for i in count:
		if classes[i] >= strings.size():
			return "record %d: class index %d out of range" % [i, classes[i]]
		var p := Vector3(xs[i], ys[i], zs[i]) * 0.01
		if absf(p.x) > MAX_EXTENT or absf(p.z) > MAX_EXTENT or absf(p.y) > MAX_HEIGHT:
			return "record %d: position %s out of range" % [i, p]
		positions[i] = p
		headings[i] = hs.decode_s16(2 * i) * 1e-4
		scales[i] = ss[i] * 1e-3 if ss[i] > 0 else 1.0
		var off := ps.decode_u32(4 * i)
		if off == NO_PARAMS:
			param_offsets[i] = -1
			continue
		param_offsets[i] = off
		if not _params.has(off):
			var err := _decode_params(blob, off)
			if not err.is_empty():
				return "record %d: %s" % [i, err]
	var json := b.slice(at, at + controllers_bytes).get_string_from_utf8() if controllers_bytes > 0 else "[]"
	var parser := JSON.new()
	if parser.parse(json) != OK or not parser.data is Array:
		return "controllers are not a JSON array"
	controllers = parser.data
	return _check_controllers()


static func _u16(bytes: PackedByteArray) -> PackedInt32Array:
	var out := PackedInt32Array()
	out.resize(bytes.size() / 2)
	for i in out.size():
		out[i] = bytes.decode_u16(2 * i)
	return out


func _decode_params(blob: PackedByteArray, off: int) -> String:
	if off >= blob.size():
		return "params offset %d past the blob (%d B)" % [off, blob.size()]
	var n := blob[off]
	# Offsets may overlap (one entry decoded from many offsets): without a budget a hostile part
	# could make the decoder walk ~N x 255 entries. Valid parts decode each entry at most once
	# (>= 4 B per entry, shared entries are decoded once per distinct offset).
	_param_entries += n
	if _param_entries > blob.size() / 4 + count:
		return "params entries overlap (more decoded than the blob holds)"
	var at := off + 1
	var out := {}
	for k in n:
		if at + 3 > blob.size():
			return "params at %d run past the blob" % off
		var key_index := blob.decode_u16(at)
		var type := blob[at + 2]
		at += 3
		if key_index >= strings.size():
			return "param key index %d out of range" % key_index
		if not TYPE_SIZE.has(type):
			return "param '%s' has unknown type %d" % [strings[key_index], type]
		if at + TYPE_SIZE[type] > blob.size():
			return "param '%s' runs past the blob" % strings[key_index]
		var value: Variant
		match type:
			Type.F32:
				value = blob.decode_float(at)
				if not is_finite(value):
					return "param '%s' is not finite" % strings[key_index]
			Type.I32:
				value = blob.decode_s32(at)
			Type.STRING:
				var s := blob.decode_u16(at)
				if s >= strings.size():
					return "param '%s': string index %d out of range" % [strings[key_index], s]
				value = strings[s]
			Type.LINK:
				value = int(blob.decode_u32(at))
				if value >= count:
					return "link '%s' to record %d of %d" % [strings[key_index], value, count]
			Type.I64:
				value = blob.decode_s64(at)
		out[strings[key_index]] = value
		at += TYPE_SIZE[type]
	_params[off] = out
	return ""


func _check_controllers() -> String:
	if controllers.size() > MAX_CONTROLLERS:
		return "%d controllers, at most %d" % [controllers.size(), MAX_CONTROLLERS]
	var ids := {}
	var total_groups := 0
	for c: Variant in controllers:
		if not c is Dictionary or not _id_ok(c.get("id")) or ids.has(c.id):
			return "controller without a unique id (no '.' or ':'): %s" % str(c).left(120)
		ids[c.id] = true
		var pos: Variant = c.get("position")
		if not pos is Array or pos.size() != 3 or not _finite3(pos):
			return "controller %s: position must be [x, y, z]" % c.id
		var groups: Variant = c.get("groups")
		if not groups is Dictionary or groups.is_empty() or groups.size() > MAX_GROUPS:
			return "controller %s: groups must be an object with 1..%d entries" % [c.id, MAX_GROUPS]
		total_groups += groups.size()
		if total_groups > MAX_TOTAL_GROUPS:
			return "more than %d signal groups" % MAX_TOTAL_GROUPS
		for g: Variant in groups:
			var group: Variant = groups[g]
			if not _id_ok(g) or not group is Dictionary or not group.get("kind") in ["vehicle", "pedestrian"] \
					or not _finite(group.get("heading")):
				return "controller %s group %s: needs an id without '.'/':', kind vehicle|pedestrian and a heading" % [c.id, g]
		if c.has("offset_s") and not _finite(c.offset_s):
			return "controller %s: offset_s must be a number" % c.id
		var err := _check_programs(c)
		if not err.is_empty():
			return "controller %s: %s" % [c.id, err]
	return ""


## The optional programs and schedule of a controller (ADR 0014 §3 shape): lists of the right
## types and sizes, durations finite and within 0..MAX_DURATION_S. SignalController relies on it.
static func _check_programs(c: Dictionary) -> String:
	var programs: Variant = c.get("programs", [])
	if not programs is Array or programs.size() > MAX_PROGRAMS:
		return "programs must be a list of at most %d" % MAX_PROGRAMS
	for p: Variant in programs:
		if not p is Dictionary or not p.get("id", "day") is String:
			return "a program must be an object with a string id"
		if p.has("offset_s") and not _finite(p.offset_s):
			return "program offset_s must be a number"
		if p.has("flashing_amber"):
			if not _strings_ok(p.flashing_amber, MAX_GROUPS):
				return "flashing_amber must be a list of group ids"
			continue
		var phases: Variant = p.get("phases")
		if not phases is Array or phases.is_empty() or phases.size() > MAX_PHASES:
			return "phases must be a list of 1..%d" % MAX_PHASES
		for ph: Variant in phases:
			if not ph is Dictionary or not _strings_ok(ph.get("green", []), MAX_GROUPS) \
					or not _finite(ph.get("duration_s")) or float(ph.duration_s) < 0.0 \
					or float(ph.duration_s) > MAX_DURATION_S:
				return "a phase needs green (group ids) and duration_s in 0..%d" % MAX_DURATION_S
	var schedule: Variant = c.get("schedule", [])
	if not schedule is Array or schedule.size() > MAX_SCHEDULE:
		return "schedule must be a list of at most %d" % MAX_SCHEDULE
	for e: Variant in schedule:
		if not e is Dictionary or not e.get("from") is String or not e.get("program") is String:
			return "a schedule entry needs from (HH:MM) and program"
	return ""


static func _strings_ok(v: Variant, limit: int) -> bool:
	if not v is Array or v.size() > limit:
		return false
	for x: Variant in v:
		if not x is String:
			return false
	return true


## Controller and group ids: non-empty strings without the separators of group keys.
static func _id_ok(v: Variant) -> bool:
	return v is String and not v.is_empty() and not v.contains(".") and not v.contains(":") and v.length() <= 64


static func _finite(v: Variant) -> bool:
	return (v is float or v is int) and is_finite(float(v))


static func _finite3(a: Array) -> bool:
	return _finite(a[0]) and _finite(a[1]) and _finite(a[2])


## Encodes objects (for tests and tools; the importer writes the same layout):
## records [{class, pos: Vector3, heading, scale?, params?: {key: value}}] where a param value is
## a float (f32), int (i32, or i64 if it does not fit), String, or {"link": record index};
## controllers as JSON-able Array.
static func encode(records: Array, controllers_json: Array = []) -> PackedByteArray:
	var table := PackedStringArray()
	var index := {}
	var intern := func(s: String) -> int:
		if not index.has(s):
			index[s] = table.size()
			table.append(s)
		return index[s]
	var blob := PackedByteArray()
	var offsets := PackedInt64Array()
	for r: Dictionary in records:
		intern.call(r["class"])
		var params: Dictionary = r.get("params", {})
		if params.is_empty():
			offsets.append(NO_PARAMS)
			continue
		offsets.append(blob.size())
		blob.append(params.size())
		for key: String in params:
			var v: Variant = params[key]
			var e := PackedByteArray()
			e.resize(3)
			e.encode_u16(0, intern.call(key))
			if v is Dictionary:
				e[2] = Type.LINK
				e.resize(7)
				e.encode_u32(3, int(v.link))
			elif v is float:
				e[2] = Type.F32
				e.resize(7)
				e.encode_float(3, v)
			elif v is int and v >= -2147483648 and v <= 2147483647:
				e[2] = Type.I32
				e.resize(7)
				e.encode_s32(3, v)
			elif v is int:
				e[2] = Type.I64
				e.resize(11)
				e.encode_s64(3, v)
			else:
				e[2] = Type.STRING
				e.resize(5)
				e.encode_u16(3, intern.call(str(v)))
			blob.append_array(e)
	var strings_blob := PackedByteArray()
	for s in table:
		var u := s.to_utf8_buffer()
		var n := PackedByteArray()
		n.resize(2)
		n.encode_u16(0, u.size())
		strings_blob.append_array(n)
		strings_blob.append_array(u)
	var n := records.size()
	var cols := PackedByteArray()
	cols.resize(n * 22)
	for i in n:
		var r: Dictionary = records[i]
		var p: Vector3 = r.pos
		cols.encode_u16(2 * i, index[r["class"]])
		cols.encode_s32(2 * n + 4 * i, roundi(p.x * 100.0))
		cols.encode_s32(6 * n + 4 * i, roundi(p.y * 100.0))
		cols.encode_s32(10 * n + 4 * i, roundi(p.z * 100.0))
		cols.encode_s16(14 * n + 2 * i, roundi(float(r.get("heading", 0.0)) * 1e4))
		cols.encode_u16(16 * n + 2 * i, roundi(float(r.get("scale", 1.0)) * 1e3))
		cols.encode_u32(18 * n + 4 * i, offsets[i])
	var ctrl := JSON.stringify(controllers_json).to_utf8_buffer() if not controllers_json.is_empty() else PackedByteArray()
	var out := PackedByteArray()
	out.resize(HEADER)
	out.encode_u32(0, 0x424F424F)  # "OBOB"
	out.encode_u32(4, VERSION)
	out.encode_u32(8, n)
	out.encode_u32(12, table.size())
	out.encode_u32(16, strings_blob.size())
	out.encode_u32(20, blob.size())
	out.encode_u32(24, ctrl.size())
	out.append_array(strings_blob)
	out.append_array(cols)
	out.append_array(blob)
	out.append_array(ctrl)
	return out
