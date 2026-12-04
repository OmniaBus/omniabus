# Renders free camera views on the Linz tile (for tree/vegetation screenshots), without HUD.
# Needs a display. Set OMNIABUS_TIME for the season. Run via tools/tree_views.sh <out_dir> [views]
# User args (after "--"): --out=<dir> [--views=<v>;<v>;…], each view
# "<name>:<route distance m>:<height m>:<side m>:<yaw deg>:<pitch deg>[:<fov deg>]"
# (camera placed on route 0 at that distance, raised and shifted sideways to the right,
# yaw relative to the driving direction, positive = left). VIEW_HIDE_BUS=1 hides the bus.
# A route distance "@<x>,<z>" places the camera at that scene position instead (height above the
# ground there, yaw from north, positive = towards west), e.g. on a river bank.
extends SceneTree

const DEFAULT_VIEWS := "far_park:1450:30:0:0:-8;far_valley:3300:40:0:0:-10;alley:2400:5:0:25:12:50"
var _out := ""
var _views: Array = []
var _frame := 0
var _scene: Node


func _initialize() -> void:
	var spec := DEFAULT_VIEWS
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--out="):
			_out = a.substr(6)
		elif a.begins_with("--views="):
			spec = a.substr(8)
	if _out.is_empty():
		push_error("usage: -- --out=<dir> [--views=…]")
		quit(2)
		return
	for v in spec.split(";", false):
		var fields := v.split(":")
		if fields.size() < 6:
			push_error("view needs name:route_m:height:side:yaw:pitch[:fov]: " + v)
			quit(2)
			return
		_views.append(fields)
	if _views.is_empty():
		push_error("no views given")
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
		_place()
		return false
	_frame += 1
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
		_place()
	return false


func _place() -> void:
	_frame = 0
	var v: PackedStringArray = _views[0]
	if v[1].begins_with("@"):
		_place_at(v)
		return
	var route: Array = _scene.get_node("TileWorld").tile.routes[0].points
	var i := 0
	var left := float(v[1])
	while i < route.size() - 2:
		var step := Vector3(route[i][0], route[i][1], route[i][2]).distance_to(
			Vector3(route[i + 1][0], route[i + 1][1], route[i + 1][2]))
		if left < step:
			break
		left -= step
		i += 1
	var last := Vector3(route[i][0], route[i][1], route[i][2]).distance_to(
		Vector3(route[i + 1][0], route[i + 1][1], route[i + 1][2]))
	if left > last:
		push_warning("view %s: %s m is past the route end, using the last point" % [v[0], v[1]])
	var p := Vector3(route[i][0], route[i][1], route[i][2])
	var q := Vector3(route[i + 1][0], route[i + 1][1], route[i + 1][2])
	var heading := atan2(-(q.x - p.x), -(q.z - p.z))
	var right := Basis(Vector3.UP, heading) * Vector3.RIGHT
	var cam: Camera3D = _scene.get_node("Camera")
	cam.global_position = p + Vector3.UP * float(v[2]) + right * float(v[3])
	cam.global_basis = Basis.from_euler(Vector3(deg_to_rad(float(v[5])), heading + deg_to_rad(float(v[4])), 0.0))
	if v.size() > 6:
		cam.fov = float(v[6])
	# Keep the bus (and the tile streaming around it) near the camera.
	var bus: RigidBody3D = _scene.get_node("Bus")
	bus.global_transform = Transform3D(Basis(Vector3.UP, heading), p + Vector3.UP * 0.5)
	bus.linear_velocity = Vector3.ZERO
	bus.visible = not OS.has_environment("VIEW_HIDE_BUS")  # street views from the bus position


func _place_at(v: PackedStringArray) -> void:
	var xz := v[1].substr(1).split(",")
	var p := Vector3(float(xz[0]), 0.0, float(xz[1]))
	var space: PhysicsDirectSpaceState3D = (_scene as Node3D).get_world_3d().direct_space_state
	var hit: Dictionary = space.intersect_ray(PhysicsRayQueryParameters3D.create(p + Vector3.UP * 5000.0, p + Vector3.DOWN * 5000.0))
	p.y = hit.position.y if hit.has("position") else 0.0
	var cam: Camera3D = _scene.get_node("Camera")
	cam.global_position = p + Vector3.UP * float(v[2]) + Vector3.RIGHT * float(v[3])
	cam.global_basis = Basis.from_euler(Vector3(deg_to_rad(float(v[5])), deg_to_rad(float(v[4])), 0.0))
	if v.size() > 6:
		cam.fov = float(v[6])
	var bus: RigidBody3D = _scene.get_node("Bus")
	bus.global_transform = Transform3D(Basis.IDENTITY, p + Vector3.UP * 0.5)
	bus.linear_velocity = Vector3.ZERO
	bus.visible = not OS.has_environment("VIEW_HIDE_BUS")
