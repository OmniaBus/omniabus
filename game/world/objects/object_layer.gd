class_name ObjectLayer
extends Node3D
## The placed objects of one tile (part objects.bin, world/objects/placed_objects.gd), drawn in
## the tile's frame: every class resolves to a built-in model through the regional styles
## (object_styles.gd); the parts of all models are instanced per mesh and 256 m chunk
## (MultiMesh, one draw call per mesh and chunk), fade out by distance (visibility ranges) and
## poles/bollards/shelters get static collision (one physics body per tile, no nodes per object).
## Traffic-light heads register with TrafficSignals, which lights them.

## Chunk edge (m) of meshes drawn up to 300 m; farther-reaching meshes use 2x (fewer draw calls).
const CHUNK := 256.0
const SAME_POLE := 0.05  # m: objects this close share one pole
## Mesh -> visibility range (m), whether it casts shadows, whether it carries custom data.
const MESHES := {
	"pole": [500.0, false, false], "arm": [600.0, false, false],
	"head_vehicle": [600.0, false, true], "head_pedestrian": [350.0, false, true],
	"sign_plate": [300.0, false, true], "timetable_box": [150.0, false, false], "name_panel": [150.0, false, false],
	"bench": [150.0, false, false], "waste_basket": [120.0, false, false], "bollard": [150.0, false, false],
	"post_box": [150.0, false, false], "bicycle_parking": [150.0, false, false],
}
## Pole kinds that collide (bollards and shelters always do). Sign and traffic-light poles do
## not for now: they stand right at the kerb (sign nodes are often even mapped on the road), and
## the line 38 autopilot, which follows the route polyline and cuts junction corners, got stuck on
## them. Add "signal" back once the autopilot keeps to its lane (backlog).
const SOLID_POLES := ["stop"]
const SHELTER_RANGE := 500.0
const LABEL_RANGE := 60.0
const STOP_POLE_HEIGHT := 3.0
const MAST_HEIGHT := 6.2
const ARM_Y := 5.9

## Objects per model id, for logs and tests.
var counts := {}
## Stops whose pole comes from the objects (tile_world skips its own pole there): OSM id -> the
## feet of its poles (Vector3, tile frame).
var linked_stops := {}
## [model mesh name, Transform3D, custom Color] of every built instance (transforms in the tile
## frame), kept only while `record_instances` is on (tests).
var instances: Array = []
static var record_instances := false
## Per tile: name labels (stop poles, street names) and collision shapes beyond these are dropped
## (Linz: <= ~300 labels, ~200 shapes per tile); bounds what a hostile part can make the game build.
const MAX_LABELS := 2000
const MAX_SHAPES := 20000
const MAX_REPORTED_CLASSES := 50
var _labels := 0
var _parts := {}  # while building: mesh -> [[Transform3D, custom Color], …]
var _shapes: Array = []  # [shape key (_pole_shape / _box_shape), Transform3D] collision in the tile frame
var _offline := false  # built on a worker thread (create_offline): labels and heads wait for finish()
var _pending_labels: Array = []  # [text, position, basis, size, colour] (offline)
var _pending_heads: Array = []  # [group key, MultiMesh, index] to link in finish()
var _body := RID()
static var _unknown := {}  # classes already reported as unknown


## Builds the layer for `objects` (tile `tile_id` with `region_keys`); heads link to groups of
## `signals` (controllers already added). The layer must then be added under the tile node.
static func create(objects: PlacedObjects, region_keys: Array, tile_id: String, signals: TrafficSignals) -> ObjectLayer:
	var layer := ObjectLayer.new()
	layer.name = "Objects"
	layer._build(objects, region_keys, tile_id)
	layer.finish(signals)
	return layer


## The worker-thread part of create(): the models' MultiMeshes and the collision layout, no
## labels, no physics shapes, no link to the signals. Call finish() on the main thread (before
## or after the layer enters the tree; its collision body is made when it enters).
static func create_offline(objects: PlacedObjects, region_keys: Array, tile_id: String) -> ObjectLayer:
	var layer := ObjectLayer.new()
	layer.name = "Objects"
	layer._offline = true
	layer._build(objects, region_keys, tile_id)
	return layer


## Main-thread rest of the layer: name labels, and the traffic-light heads linked to the groups
## of `signals` (controllers of the tile added first; null = no signals). `labels_now` false: the
## labels are made over the next frames, LABELS_PER_FRAME each (a Label3D shapes its text in the
## frame it is made; a tile's ~300 cost ~15-30 ms at once).
func finish(signals: TrafficSignals, labels_now := true) -> void:
	_offline = false
	if labels_now:
		_make_labels(_pending_labels.size())
	set_process(not _pending_labels.is_empty())
	for hd: Array in _pending_heads:
		if signals and signals.has_group(hd[0]):
			signals.register_head(hd[0], hd[1], hd[2])
	_pending_heads = []


func _build(o: PlacedObjects, region_keys: Array, tile_id: String) -> void:
	_parts = {}
	var heads: Array = []  # [mesh, index in parts[mesh], group key]
	var poles := {}  # pole key -> [kind, foot Vector3, height, solid]
	var sign_stacks := {}  # pole key -> [[stack, cell, heading, foot, base height, params], …]
	var models := {}  # class -> model id (resolved once per class)
	for i in o.count:
		var cls := o.class_of(i)
		var model: String = models.get(cls, "")
		if not models.has(cls):
			model = ObjectStyles.resolve(cls, region_keys)
			models[cls] = model
			if model.is_empty() and not _unknown.has(cls) and _unknown.size() < MAX_REPORTED_CLASSES:
				_unknown[cls] = true
				print("placed objects: no model for class '%s' (ignored)" % cls)
		if model.is_empty():
			continue
		counts[model] = counts.get(model, 0) + 1
		var p := o.params(i)
		var foot := o.positions[i]
		var h := o.headings[i]
		var basis := Basis(Vector3.UP, h)
		# `scale` sizes free-standing furniture; poles, signs, lights and shelters keep their
		# standard dimensions (heights and sizes come from their params).
		var scaled := basis.scaled_local(Vector3.ONE * clampf(o.scales[i], 0.25, 4.0))
		match model:
			"signal_vehicle", "signal_pedestrian":
				var ped := model == "signal_pedestrian"
				var head_h := ObjectModels.PEDESTRIAN_HEAD_HEIGHT if ped else ObjectModels.VEHICLE_HEAD_HEIGHT
				var bottom := clampf(_num(p, "height", 2.2 if ped else 3.0), 0.5, 8.0)
				var head_at := foot + Vector3(0.0, bottom, 0.0)
				if str(p.get("mounting", "pole")) == "mast_arm" and not ped:
					var arm := clampf(_num(p, "arm_length", 4.0), 0.5, 15.0)
					var dir := basis * Vector3.RIGHT
					head_at = foot + dir * arm + Vector3(0.0, ARM_Y - 0.05 - head_h, 0.0)
					_add("arm", Transform3D(basis.scaled_local(Vector3(arm, 1, 1)), foot + Vector3(0.0, ARM_Y, 0.0)))
					_pole(poles, "signal", foot, MAST_HEIGHT)
				else:
					_pole(poles, "signal", foot, bottom + head_h + 0.1)
				var idx := _add("head_pedestrian" if ped else "head_vehicle", Transform3D(basis, head_at))
				var group := str(p.get("signal_group", ""))
				var key := tile_id + ":" + group
				if not group.is_empty():
					heads.append(["head_pedestrian" if ped else "head_vehicle", idx, key])
			"sign":
				var cell := ObjectStyles.sign_cell_name(cls, int(_num(p, "value", 0)))
				var k := _pole_key(foot)
				var stack: Array = sign_stacks.get_or_add(k, [])
				stack.append([clampi(int(_num(p, "stack", 0)), 0, 16), cell, h, foot,
					clampf(_num(p, "height", 2.2), 0.3, 8.0), p])
			"stop_pole", "stop_pole_linz_ag":
				# The H disc sits on top of the pole across the road direction (seen by approaching
				# buses), back to back so it shows to both directions; panels face the road.
				var disc := ObjectStyles.cell_index("bus_stop")
				var top := foot + Vector3(0.0, STOP_POLE_HEIGHT - 0.25, 0.0)
				_pole(poles, "stop", foot, STOP_POLE_HEIGHT - 0.25 - 0.2)
				for side in [0.0, PI]:
					var b := Basis(Vector3.UP, h + PI / 2.0 + side)
					_add("sign_plate", Transform3D(b.scaled_local(Vector3(0.45, 0.45, 1.0)), top + b * Vector3(0, 0, -0.005)), Color(disc, 0, 0, 0))
				_add("timetable_box", Transform3D(basis, foot + Vector3(0.0, 1.5, 0.0)))
				if model == "stop_pole_linz_ag":
					_add("name_panel", Transform3D(basis, foot + Vector3(0.0, 2.3, 0.0) + basis * Vector3(0, 0, -0.07)))
					_label(str(p.get("name", "")), foot + Vector3(0.0, 2.3, 0.0) + basis * Vector3(0, 0, -0.09), basis, 32, Color.BLACK)
					var lines := str(p.get("lines", "")).replace(";", " ")
					if not lines.is_empty():
						_label(lines, foot + Vector3(0.0, 2.05, 0.0) + basis * Vector3(0, 0, -0.09), basis, 40, Color(0.0, 0.25, 0.55))
				if p.has("stop"):
					_link_stop(int(p.stop), foot)
				# A pole several lines' stops share lists them all (no fallback pole for any).
				for id in str(p.get("stops", "")).split(";", false):
					if id.is_valid_int():
						_link_stop(id.to_int(), foot)
			"shelter":
				var length := snappedf(clampf(_num(p, "length", 3.0), 1.5, 12.0), 0.5)
				var depth := snappedf(clampf(_num(p, "depth", 1.4), 1.0, 4.0), 0.5)
				_add("shelter:%s:%s" % [length, depth], Transform3D(basis, foot))
				_add_shape(_box_shape(Vector3(length, 2.45, depth)), Transform3D(basis, foot + Vector3(0, 1.225, 0)))
			"bench":
				var s := clampf(_num(p, "length", 1.8), 0.6, 6.0) / 1.8
				_add("bench", Transform3D(scaled.scaled_local(Vector3(s, 1, 1)), foot))
			"bollard":
				_add("bollard", Transform3D(scaled, foot))
				var size := scaled.get_scale().y
				_add_shape(_pole_shape(ObjectModels.POLE_RADIUS.bollard * size, 0.9 * size),
					Transform3D(Basis(), foot + Vector3(0, 0.45 * size, 0)))
			_:
				_add(model, Transform3D(scaled, foot))
	_layout_signs(sign_stacks, poles)
	for k: Variant in poles:
		var pole: Array = poles[k]
		var height: float = pole[2]
		var r: float = ObjectModels.POLE_RADIUS[pole[0]]
		_add("pole", Transform3D(Basis().scaled(Vector3(r, height, r)), pole[1]))
		if pole[3]:
			_add_shape(_pole_shape(r + 0.01, height), Transform3D(Basis(), pole[1] + Vector3(0, height * 0.5, 0)))
	var built := _instance(_parts)
	_parts = {}
	for hd: Array in heads:
		var at: Array = built[hd[0]][hd[1]]
		_pending_heads.append([hd[2], at[0], at[1]])


## Stacks the signs that share a pole: stack 0 on top, each sign's §54 panel below it; the
## lowest plate's bottom at the `height` of the record (2.2 m by default).
func _layout_signs(stacks: Dictionary, poles: Dictionary) -> void:
	for k: Variant in stacks:
		var list: Array = stacks[k]
		list.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])  # bottom (highest stack) first
		var foot: Vector3 = list[0][3]
		var y: float = list[0][4]
		for s: Array in list:
			var cell: String = s[1]
			var b := Basis(Vector3.UP, s[2])
			var front := b * Vector3(0, 0, -(ObjectModels.POLE_RADIUS.sign + 0.012))
			var params: Dictionary = s[5]
			var plates: Array = [[cell, ""]]
			if params.has("panel"):
				plates.push_front(["panel", str(params.panel)])
			for pl: Array in plates:
				var size: Array = ObjectStyles.plate(pl[0])
				var visible: float = size[0] * size[1]
				var centre := foot + Vector3(0, y + visible * 0.5, 0) + front
				_add("sign_plate", Transform3D(b.scaled_local(Vector3(size[0], size[0], 1.0)), centre),
					Color(ObjectStyles.cell_index(pl[0]), 0, 0, 0))
				var text: String = pl[1]
				if pl[0] in ["city_limit", "city_limit_end", "street_name"]:
					text = str(params.get("name", ""))
				if not text.is_empty():
					var white: bool = pl[0] == "street_name"
					_label(text, centre + b * Vector3(0, 0, -0.01), b, 64 if pl[0].begins_with("city_limit") else 36,
						Color.WHITE if white else Color.BLACK)
				if pl[0] == "city_limit_end":  # §53 17b: the red bar crosses the name
					_add("sign_plate", Transform3D(b.scaled_local(Vector3(size[0], size[0], 1.0)),
						centre + b * Vector3(0, 0, -0.015)), Color(ObjectStyles.cell_index("city_limit_bar"), 0, 0, 0))
				y += visible + 0.05
		_pole(poles, "sign", foot, y)


## Queues an instance of `mesh`; returns its index among that mesh's instances.
func _add(mesh: String, xf: Transform3D, custom := Color(0, 0, 0, 0)) -> int:
	var list: Array = _parts.get_or_add(mesh, [])
	list.append([xf, custom])
	return list.size() - 1


static func _pole_key(p: Vector3) -> Vector3i:
	return Vector3i(roundi(p.x / SAME_POLE), roundi(p.y / SAME_POLE), roundi(p.z / SAME_POLE))


## One pole per position (the highest object on it decides its height; the thickest kind gives
## the look; it collides if any object on it is of a SOLID_POLES kind). `kind`: a key of
## ObjectModels.POLE_RADIUS.
static func _pole(poles: Dictionary, kind: String, foot: Vector3, height: float) -> void:
	var k := _pole_key(foot)
	var solid: bool = kind in SOLID_POLES
	if poles.has(k):
		var old: Array = poles[k]
		old[2] = maxf(old[2], height)
		old[3] = old[3] or solid
		if ObjectModels.POLE_RADIUS[kind] > ObjectModels.POLE_RADIUS[old[0]]:
			old[0] = kind
		return
	poles[k] = [kind, foot, height, solid]


func _add_shape(key: Variant, xf: Transform3D) -> void:
	if _shapes.size() < MAX_SHAPES:
		_shapes.append([key, xf])


const LABELS_PER_FRAME := 30


func _ready() -> void:
	set_process(not _offline and not _pending_labels.is_empty())


func _process(_delta: float) -> void:
	_make_labels(LABELS_PER_FRAME)
	if _pending_labels.is_empty():
		set_process(false)


func _make_labels(count: int) -> void:
	var n := mini(count, _pending_labels.size())
	for l: Array in _pending_labels.slice(0, n):
		_label(l[0], l[1], l[2], l[3], l[4])
	_pending_labels = _pending_labels.slice(n)


static func _num(p: Dictionary, key: String, default: float) -> float:
	var v: Variant = p.get(key, default)
	return float(v) if (v is float or v is int) and is_finite(float(v)) else default


func _label(text: String, pos: Vector3, basis: Basis, size: int, colour: Color) -> void:
	if text.is_empty() or _labels >= MAX_LABELS:
		return
	if _offline:
		_pending_labels.append([text, pos, basis, size, colour])
		return
	_labels += 1
	var l := Label3D.new()
	l.text = text.left(64)
	l.font_size = size
	l.pixel_size = 0.0022
	l.modulate = colour
	l.outline_size = 0
	l.double_sided = false
	# Label3D faces +z; the plate's front faces -z.
	l.transform = Transform3D(basis * Basis(Vector3.UP, PI), pos)
	l.visibility_range_end = LABEL_RANGE
	l.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(l)


## Builds the MultiMeshes: mesh -> list of [MultiMesh, index] in the order of `parts[mesh]`.
func _instance(parts: Dictionary) -> Dictionary:
	var built := {}
	for mesh_name: String in parts:
		var list: Array = parts[mesh_name]
		var mesh: Mesh
		var spec: Array
		if mesh_name.begins_with("shelter:"):
			var dims := mesh_name.split(":")
			mesh = ObjectModels.shelter(float(dims[1]), float(dims[2]))
			spec = [SHELTER_RANGE, true, false]
		else:
			mesh = ObjectModels.mesh(mesh_name)
			spec = MESHES[mesh_name]
		var chunk := CHUNK if spec[0] <= 300.0 else 2.0 * CHUNK
		var chunks := {}  # chunk -> indices into list
		for j in list.size():
			var o: Vector3 = list[j][0].origin
			var key := Vector2i(floori(o.x / chunk), floori(o.z / chunk))
			(chunks.get_or_add(key, []) as Array).append(j)
		var refs: Array = []
		refs.resize(list.size())
		for key: Vector2i in chunks:
			var idx: Array = chunks[key]
			var centre := Vector3((key.x + 0.5) * chunk, 0.0, (key.y + 0.5) * chunk)
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_custom_data = spec[2]
			mm.mesh = mesh
			var xfs := []
			var customs := []
			for n in idx.size():
				var entry: Array = list[idx[n]]
				var xf: Transform3D = entry[0]
				if record_instances:
					instances.append([mesh_name, xf, entry[1]])
				xf.origin -= centre
				xfs.append(xf)
				customs.append(entry[1])
				refs[idx[n]] = [mm, n]
			MultiMeshBuffer.fill(mm, xfs, customs if spec[2] else [])
			var inst := MultiMeshInstance3D.new()
			inst.name = ("%s_%d_%d" % [mesh_name, key.x, key.y]).validate_node_name()
			inst.multimesh = mm
			inst.position = centre
			inst.visibility_range_end = spec[0]
			inst.visibility_range_end_margin = spec[0] * 0.05
			inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if spec[1] else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			add_child(inst)
		built[mesh_name] = refs
	return built


static var _pole_shapes := {}
static var _box_shapes := {}


## Shape keys: Vector2i = pole (radius cm, height dm), Vector3i = box (dm). The shapes are made
## (and shared) on the main thread when the layer enters the tree (_shape_of).
static func _pole_shape(radius: float, height: float) -> Vector2i:
	return Vector2i(roundi(radius * 100.0), roundi(height * 10.0))


static func _box_shape(size: Vector3) -> Vector3i:
	return Vector3i(roundi(size.x * 10.0), roundi(size.y * 10.0), roundi(size.z * 10.0))


static func _shape_of(key: Variant) -> Shape3D:
	return _pole_shape_of(key) if key is Vector2i else _box_shape_of(key)


static func _pole_shape_of(key: Vector2i) -> Shape3D:
	if not _pole_shapes.has(key):
		var s := CylinderShape3D.new()
		s.radius = key.x / 100.0
		s.height = maxf(key.y / 10.0, 0.2)
		_pole_shapes[key] = s
	return _pole_shapes[key]


static func _box_shape_of(key: Vector3i) -> Shape3D:
	if not _box_shapes.has(key):
		var s := BoxShape3D.new()
		s.size = Vector3(key) / 10.0
		_box_shapes[key] = s
	return _box_shapes[key]


## Number of collision shapes (for tests and logs).
func shape_count() -> int:
	return _shapes.size()


func _enter_tree() -> void:
	if _shapes.is_empty() or _body.is_valid():
		return
	# One static body for all of the tile's objects, shapes added on the server: thousands of
	# poles without thousands of nodes.
	_body = PhysicsServer3D.body_create()
	PhysicsServer3D.body_set_mode(_body, PhysicsServer3D.BODY_MODE_STATIC)
	PhysicsServer3D.body_set_collision_layer(_body, 1)
	PhysicsServer3D.body_set_collision_mask(_body, 1)
	for s: Array in _shapes:
		PhysicsServer3D.body_add_shape(_body, _shape_of(s[0]).get_rid(), s[1])
	PhysicsServer3D.body_set_state(_body, PhysicsServer3D.BODY_STATE_TRANSFORM, global_transform)
	PhysicsServer3D.body_set_space(_body, get_world_3d().space)


func _exit_tree() -> void:
	if _body.is_valid():
		PhysicsServer3D.free_rid(_body)
		_body = RID()


func _link_stop(osm_id: int, foot: Vector3) -> void:
	var feet: Array = linked_stops.get_or_add(osm_id, [])
	if not foot in feet:
		feet.append(foot)
