# Pictures of the passengers in the real world; run via tools/passenger_views.sh.
#   VIEWS_DIR=<dir>  PEOPLE="body:x:z:turn[:clip];…" in the bus frame (m, degrees; 0 = facing ahead), on the ground
#   INSIDE=<n>  people at the first n places inside (default 0)
#   VIEWS="name:x:y:z:tx:ty:tz[:fov];…" camera and look-at, bus frame
extends SceneTree

var _scene: Node
var _frame := 0
var _views: PackedStringArray
var _camera := Camera3D.new()


func _initialize() -> void:
	_views = OS.get_environment("VIEWS").split(";", false)
	change_scene_to_file("res://linz.tscn")


func _process(_d: float) -> bool:
	if _scene == null:
		var s := current_scene
		if s != null and s.has_node("TileWorld") and not s.get_node("TileWorld").loading:
			_scene = s
			s.get_node("Bus").external_control = true
			s.get_node("Bus").brake = 1.0
		return false
	_frame += 1
	var world := _scene.get_node("TileWorld")
	if _frame < 90 or world.ground_masks_pending() or world.stream_status().downloading or world.stream_busy() or world.ground_pending():
		_frame = mini(_frame, 90)
		return false
	if _frame == 91:
		_scene.add_child(_camera)
		_people()
		for layer in root.find_children("*", "CanvasLayer", true, false):
			layer.visible = false
	var step := (_frame - 91) % 40
	var view := (_frame - 91) / 40
	if view >= _views.size():
		quit()
		return false
	var v := _views[view].split(":")
	if step == 0:
		var bus: Node3D = _scene.get_node("Bus")
		_camera.fov = float(v[7]) if v.size() > 7 else 60.0
		_camera.look_at_from_position(bus.global_transform * Vector3(float(v[1]), float(v[2]), float(v[3])),
				bus.global_transform * Vector3(float(v[4]), float(v[5]), float(v[6])))
		_camera.make_current()
	elif step == 39:
		root.get_texture().get_image().save_png(OS.get_environment("VIEWS_DIR").path_join(v[0] + ".png"))
	return false


func _people() -> void:
	var bus: Node3D = _scene.get_node("Bus")
	var r := PassengerRenderer.new()
	_scene.add_child(r)
	r.setup(PassengerBody.load_all())
	var space := bus.get_world_3d().direct_space_state
	var i := 0
	for p in OS.get_environment("PEOPLE").split(";", false):
		var f := p.split(":")
		var at := bus.global_transform * Vector3(float(f[1]), 0.0, float(f[2]))
		var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(at + Vector3.UP * 2.0, at + Vector3.DOWN * 3.0,
				0xFFFFFFFF, [bus.get_rid()]))
		if not hit.is_empty():
			at = hit.position
		var yaw := bus.global_rotation.y - deg_to_rad(float(f[3]))
		r.add(int(f[0]), Transform3D(Basis(Vector3.UP, yaw), at), PassengerBody.DYES[i * 5 % PassengerBody.DYES.size()],
				f[4] if f.size() > 4 else "idle", 1.0 if p.ends_with("walk") else 0.35, fmod(i * 0.37, 1.0))
		i += 1
	var inside := PassengerRenderer.new()
	bus.add_child(inside)
	inside.setup(PassengerBody.load_all())
	var taken: Array[Array] = []
	for place: RefCounted in load("res://service/passenger_crowd.gd").places_of(bus).slice(0, int(OS.get_environment("INSIDE"))):
		var body := i * 5 % 6
		for other: Array in taken:  # as PassengerCrowd does it: nobody next to their double
			if other[1] == body and other[0].distance_to(place.at.origin) < 1.8:
				body = (body + 1) % 6
		taken.append([place.at.origin, body])
		inside.add(body, place.at, PassengerBody.DYES[i * 5 % PassengerBody.DYES.size()],
				("sit_talk" if i % 6 == 0 else "sit") if place.sit else ["idle", "wait", "phone"][i % 3], 0.35, fmod(i * 0.37, 1.0))
		i += 1
