# Renders views of the parked bus without HUD (model screenshots). Needs a display.
# Run via tools/bus_views.sh <out_dir> [views]. Time of day via OMNIABUS_TIME.
# User args (after "--"): --out=<dir> [--scene=res://main.tscn] [--route-m=<m>] [--lights=on]
#   [--doors=open] (presses the package's "doors" switch: all doors open before the first view)
#   [--views=<v>;<v>;…], each view "<name>:<distance m>:<height m>:<azimuth deg>[:<fov deg>
#   [:<x>:<y>:<z>]]" (camera on a circle around the look-at point — default the bus centre,
#   else x/y/z in the bus frame; azimuth 0 = straight ahead of the bus, 90 = its right side). The names "chase" and "driver" use the camera rig.
# --route-m (Linz scene) parks the bus on route 0 at that distance, otherwise it stays at the
# scene's start position.
extends SceneTree

const DEFAULT_VIEWS := "front34:16:3.5:35:50;side:18:2.2:90:50;rear34:16:3.5:215:50;chase"
var _out := ""
var _scene_path := "res://main.tscn"
var _route_m := -1.0
var _lights := false
var _doors_open := false
var _door_wait := 0
var _views: Array = []
var _frame := 0
var _scene: Node
var _bus: RigidBody3D


func _initialize() -> void:
	var spec := DEFAULT_VIEWS
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--out="):
			_out = a.substr(6)
		elif a.begins_with("--views="):
			spec = a.substr(8)
		elif a.begins_with("--scene="):
			_scene_path = a.substr(8)
		elif a.begins_with("--route-m="):
			_route_m = float(a.substr(10))
		elif a == "--lights=on":
			_lights = true
		elif a == "--doors=open":
			_doors_open = true
	if _out.is_empty():
		push_error("usage: -- --out=<dir> [--scene=…] [--route-m=…] [--lights=on] [--doors=open] [--views=…]")
		quit(2)
		return
	for v in spec.split(";", false):
		var fields := v.split(":")
		if fields[0] != "chase" and fields[0] != "driver" and fields.size() < 4:
			push_error("view needs name:distance:height:azimuth[:fov] (or chase/driver): " + v)
			quit(2)
			return
		_views.append(fields)
	if _views.is_empty():
		push_error("no views given")
		quit(2)
		return
	change_scene_to_file(_scene_path)


func _process(_d: float) -> bool:
	if _scene == null:
		if current_scene == null or not current_scene.has_node("Bus"):
			return false
		_scene = current_scene
		_bus = _scene.get_node("Bus")
		_bus.external_control = true
		_bus.brake = 1.0
		if _lights:
			_bus.get_node("Lights").mode = 1  # ON
		for n in ["HUD", "PerfOverlay"]:
			var layer := _scene.get_node_or_null(n) as CanvasLayer
			if layer:
				layer.visible = false
		if _doors_open:
			if _bus.scripts == null or _bus.package == null or _bus.package.get_doors().is_empty():
				push_error("--doors=open: the bus has no scripted doors")
				quit(1)
				return false
			_bus.press_switch("doors", true)
			_bus.press_switch("doors", false)
		if _route_m >= 0.0 and _scene.has_node("TileWorld"):
			_park_on_route()
		_place()
		return false
	_frame += 1
	if _doors_open and _frame >= 120 and not _doors_fully_open():
		_door_wait += 1
		if _door_wait > 600:  # 10 s: the "doors" switch does not open them
			push_error("--doors=open: the doors did not open (no \"doors\" switch?)")
			quit(1)
		return false
	if _frame >= 120:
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


func _doors_fully_open() -> bool:
	for d: Dictionary in _bus.package.get_doors():
		if _bus.door_position(d.name) < 0.99:
			return false
	return true


func _place() -> void:
	_frame = 0
	var v: PackedStringArray = _views[0]
	var cam: Camera3D = _scene.get_node("Camera")
	var free := v[0] != "chase" and v[0] != "driver"
	cam.set_process(not free)
	if not free:
		cam.mode = 1 if v[0] == "driver" else 0
		cam.snap()
		return
	var xf := _bus.global_transform
	var az := deg_to_rad(float(v[3]))
	# Azimuth 0 = ahead of the bus (-z), 90 = right (+x).
	var dir := Vector3(sin(az), 0.0, -cos(az))
	# Optional look-at point in the bus frame (x, y, z), e.g. a wheel; default the body centre.
	var target := Vector3(0.0, 1.5, 0.0)
	if v.size() > 7:
		target = Vector3(float(v[5]), float(v[6]), float(v[7]))
	var centre := xf * target
	cam.global_position = xf * (Vector3(target.x, 0.0, target.z) + dir * float(v[1]) + Vector3(0.0, float(v[2]), 0.0))
	cam.look_at(centre, Vector3.UP)
	cam.fov = float(v[4]) if v.size() > 4 else 70.0


func _park_on_route() -> void:
	var route: Array = _scene.get_node("TileWorld").tile.routes[0].points
	var i := 0
	var left := _route_m
	while i < route.size() - 2:
		var step := Vector3(route[i][0], route[i][1], route[i][2]).distance_to(
			Vector3(route[i + 1][0], route[i + 1][1], route[i + 1][2]))
		if left < step:
			break
		left -= step
		i += 1
	var p := Vector3(route[i][0], route[i][1], route[i][2])
	var q := Vector3(route[i + 1][0], route[i + 1][1], route[i + 1][2])
	var heading := atan2(-(q.x - p.x), -(q.z - p.z))
	var at := p.lerp(q, clampf(left / maxf(p.distance_to(q), 0.01), 0.0, 1.0))
	_bus.global_transform = Transform3D(Basis(Vector3.UP, heading), at + Vector3.UP * 0.6)
	_bus.linear_velocity = Vector3.ZERO
