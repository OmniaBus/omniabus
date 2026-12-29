class_name RouteLine
extends MeshInstance3D
## The route as a line floating HEIGHT above what the bus drives on (setting `route_guidance` = "line"):
## a band with arrowheads from a few metres ahead of the bus to VISIBLE m ahead. Its height comes from
## rays onto the collision of roads, bridges and tunnel floors near the route's own height, a few per
## physics step; where nothing collides yet it follows the route. Houses and crests hide it.

const HEIGHT := 1.0  # m above the road
const WIDTH := 0.4
const STEP := 3.0  # m between height samples
const VISIBLE := 400.0
const START := 5.0  # m ahead of the bus's front where the line begins to show
const SHIFT := 24.0  # m driven before the mesh moves on
const RAYS := 12  # per physics step
const RAY_UP := 3.0  # m above the route: below the next deck or the tunnel's ceiling
const RAY_DOWN := 3.0  # a road further below is another one: the deck's collision is still to come
const NEAR := 40.0  # m ahead of the bus where all collision is there: looked up again every time
const RAY_TRIES := 4  # bodies skipped per ray
const RETRY := 1.0  # s between look-ups (new places ahead, and those without collision so far)
const UNSETTLED := 30.0  # m at an open end where the route may still bend a little when it grows
const SMOOTH := 2  # samples on either side averaged: no kerbs and joints, no zigzag where the lane jumps aside

var track: RouteTrack
var front := 0.0  # m of the bus's front along the route
var _world: Node3D  # TileWorld
var _bus: CollisionObject3D
var _service: PassengerService  # follows the bus on the route; without one the line does it itself
var _ground := PackedFloat32Array()  # per STEP m of the route: height of the road, NAN = not known yet
var _spots := PackedVector3Array()  # the same places on the route, INF = not looked up yet
var _cursor := -1  # sample the running look-up is at, -1 = none is running
var _wait := 0.0  # s until the next look-up
var _new := false  # heights the mesh does not show yet
var _from := NAN  # m where the mesh starts
var _length := 0.0  # of the route the mesh was built on
var _query := PhysicsRayQueryParameters3D.new()
var _skip: Array[RID] = []


func _init() -> void:
	name = "RouteLine"
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var mat := ShaderMaterial.new()
	mat.shader = preload("res://shaders/route_line.gdshader")
	mat.set_shader_parameter("tint", UiStyle.AMBER)
	mat.set_shader_parameter("visible_m", VISIBLE)
	material_override = mat
	mesh = ArrayMesh.new()


## `world`: the TileWorld whose first route is shown, `bus`: whose front the line starts at.
func setup(world: Node3D, bus: Node3D) -> void:
	_world = world
	_bus = bus as CollisionObject3D
	Game.settings_changed.connect(_apply_setting)
	_apply_setting()


func _apply_setting() -> void:
	visible = Game.settings.route_guidance == "line"


## The route was stitched again. It only ever grows at its end: what is known stays.
func route_changed() -> void:
	if track and _service == null:
		track.set_route(_world.tile.routes[0])


func _physics_process(delta: float) -> void:
	if not visible:
		return
	if not _follow():
		if not is_nan(_from):  # the run is over
			_from = NAN
			(mesh as ArrayMesh).clear_surfaces()
		return
	(material_override as ShaderMaterial).set_shader_parameter("start_m", front + START)
	_wait -= delta
	if _wait <= 0.0:
		_sample()
	if is_nan(_from) or absf(front - _from) > SHIFT or _cursor < 0 and (_new or track.length != _length):
		_build()


## Where the bus is on the route. False while there is nothing to show.
func _follow() -> bool:
	if _service == null:
		_service = get_tree().get_first_node_in_group("service") as PassengerService
		if _service:
			track = _service.track
			_from = NAN
	if _service:
		front = _service.route_m
		return not is_nan(front) and not _service.finished
	if _bus == null or _world.tile.get("routes", []).is_empty():
		return false
	if track == null:
		track = RouteTrack.new()
		route_changed()
	if Engine.get_physics_frames() % 4 == 0:
		front = track.track(_world.to_local(_bus.global_position), _world.global_basis.inverse() * -_bus.global_basis.z).m \
			- PassengerService.front_door_z(_bus)
	return not track.is_empty()


## Looks up the road below the coming part of the line, RAYS places per call.
func _sample() -> void:
	var n := int(track.length / STEP) + 2
	if _ground.size() < n:
		var old := _ground.size()
		_ground.resize(n)
		_spots.resize(n)
		for i in range(old, n):
			_ground[i] = NAN
			_spots[i] = Vector3.INF
	var last := mini(int((front + VISIBLE + SHIFT) / STEP) + SMOOTH + 1, n - 1)
	_cursor = maxi(_cursor, maxi(int(front / STEP) - SMOOTH, 0))
	var near := int((front + NEAR) / STEP)
	var rays := 0
	while _cursor <= last:
		if _cursor <= near or is_nan(_ground[_cursor]):
			if rays == RAYS:
				return  # goes on in the next step
			rays += 1
			var y := _road_height(_spot(_cursor))
			if not is_nan(y) and y != _ground[_cursor]:
				_ground[_cursor] = y
				_new = true
		_cursor += 1
	_cursor = -1
	_wait = RETRY


## Height of the road (parent's frame) at the route place `p`; NAN without collision there.
func _road_height(p: Vector3) -> float:
	var frame := get_parent_node_3d()
	_query.from = frame.to_global(p + Vector3.UP * RAY_UP)
	_query.to = frame.to_global(p + Vector3.DOWN * RAY_DOWN)
	_skip.clear()
	if _bus:
		_skip.append(_bus.get_rid())
	var space := get_world_3d().direct_space_state
	for i in RAY_TRIES:
		_query.exclude = _skip
		var hit := space.intersect_ray(_query)
		if hit.is_empty():
			return NAN
		# Not houses, nor small placed objects (bodies without a node).
		if hit.collider is Node and (hit.collider as Node).name != &"BuildingCollision":
			return frame.to_local(hit.position).y
		_skip.append(hit.rid)
	return NAN


## The route at sample `i`, at the height of the road if that is known.
func _spot(i: int) -> Vector3:
	var known := i >= 0 and i < _spots.size()
	if known and _spots[i].is_finite():
		var p := _spots[i]
		if not is_nan(_ground[i]):
			p.y = _ground[i]
		return p
	var at: Vector3 = track.at(i * STEP).position
	if known and i * STEP < track.length - (UNSETTLED if track.open_end else 0.0):
		_spots[i] = at
	if known and not is_nan(_ground[i]):
		at.y = _ground[i]
	return at


func _build() -> void:
	_new = false
	_from = front
	_length = track.length
	var am := mesh as ArrayMesh
	am.clear_surfaces()
	var first := maxi(int(front / STEP), 0)
	var last := mini(int((front + VISIBLE + SHIFT) / STEP) + 1, int(track.length / STEP))
	if last <= first:
		return
	# HEIGHT above the mean of each sample's neighbours; one more at either end, for the direction.
	var line := PackedVector3Array()
	var sum := Vector3.ZERO
	var spots := PackedVector3Array()
	for i in range(first - 1 - SMOOTH, last + 2 + SMOOTH):
		spots.append(_spot(i))
		sum += spots[-1]
		if spots.size() > 2 * SMOOTH:
			line.append(sum / (2 * SMOOTH + 1) + Vector3.UP * HEIGHT)
			sum -= spots[-1 - 2 * SMOOTH]
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	for i in range(1, line.size() - 1):
		var along := line[i + 1] - line[i - 1]
		var side := Vector3(-along.z, 0.0, along.x).normalized() * WIDTH * 0.5
		var m := (first + i - 1) * STEP
		verts.append(line[i] - side)
		verts.append(line[i] + side)
		uvs.append(Vector2(-1.0, m))
		uvs.append(Vector2(1.0, m))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLE_STRIP, arrays)
