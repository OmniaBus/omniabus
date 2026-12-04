# Renders free camera views at scene coordinates (tracks, crossings, wires), without HUD.
# Needs a display. Run via tools/rail_views.sh <out_dir> <views> (region from OMNIABUS_TILE).
# User args (after "--"): --out=<dir> --views=<v>;<v>;…, each view
# "<name>:<x>:<z>:<height above ground m>:<yaw deg>:<pitch deg>[:<fov deg>]" in the scene frame
# (anchor tile; yaw 0 = looking north (-z), positive = left/west). VIEW_HIDE_BUS=1 hides the bus.
extends SceneTree

var _out := ""
var _views: Array = []
var _frame := 0
var _scene: Node


func _initialize() -> void:
	var spec := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--out="):
			_out = a.substr(6)
		elif a.begins_with("--views="):
			spec = a.substr(8)
	for v in spec.split(";", false):
		var fields := v.split(":")
		if fields.size() < 6:
			push_error("view needs name:x:z:height:yaw:pitch[:fov]: " + v)
			quit(2)
			return
		_views.append(fields)
	if _out.is_empty() or _views.is_empty():
		push_error("usage: -- --out=<dir> --views=<name:x:z:height:yaw:pitch[:fov]>;…")
		quit(2)
		return
	change_scene_to_file("res://linz.tscn")


func _process(_d: float) -> bool:
	if _scene == null:
		if current_scene == null or not current_scene.has_node("TileWorld"):
			return false
		_scene = current_scene
		var bus: Node = _scene.get_node("Bus")
		bus.external_control = true
		bus.brake = 1.0
		for n in ["HUD", "PerfOverlay"]:
			var layer := _scene.get_node_or_null(n) as CanvasLayer
			if layer:
				layer.visible = false
		var cam: Camera3D = _scene.get_node("Camera")
		cam.set_process(false)
		cam.set_physics_process(false)
		_frame = -1
		return false
	_frame += 1
	if _frame == 0:
		_place()
	if _frame >= 90:
		var v: PackedStringArray = _views.pop_front()
		var file := "%s/%s.png" % [_out, v[0]]
		if root.get_viewport().get_texture().get_image().save_png(file) != OK:
			push_error("cannot save " + file)
			quit(1)
			return false
		print("view ", file)
		if _views.is_empty():
			quit(0)
			return false
		_frame = -1
	return false


func _place() -> void:
	var v: PackedStringArray = _views[0]
	var x := float(v[1])
	var z := float(v[2])
	var world: Node3D = _scene.get_node("TileWorld")
	var q := PhysicsRayQueryParameters3D.create(Vector3(x, 5000.0, z), Vector3(x, -5000.0, z))
	var hit := world.get_world_3d().direct_space_state.intersect_ray(q)
	var ground: float = hit.position.y if hit.has("position") else 0.0
	var cam: Camera3D = _scene.get_node("Camera")
	cam.global_position = Vector3(x, ground + float(v[3]), z)
	cam.global_basis = Basis.from_euler(Vector3(deg_to_rad(float(v[5])), deg_to_rad(float(v[4])), 0.0))
	if v.size() > 6:
		cam.fov = float(v[6])
	# Keep the bus (and the near collision) close to the camera, out of the picture.
	var bus: RigidBody3D = _scene.get_node("Bus")
	bus.global_transform = Transform3D(Basis(), Vector3(x, ground + 0.5, z) + cam.global_basis.z * 30.0)
	bus.linear_velocity = Vector3.ZERO
	bus.visible = not OS.has_environment("VIEW_HIDE_BUS")
