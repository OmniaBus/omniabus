# Renders free camera views anywhere in a region (bridges, tunnels, …), without HUD.
# Needs a display. Run via tools/structure_views.sh <out_dir> "<view>;<view>;…", each view
# "<name>|<tile z/x/y>|<camera x,y,z>|<target x,y,z>[|<fov deg>]" in that tile's frame.
# The bus is parked out of sight below the camera (it keeps collision and masks near the view).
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
		var f := v.split("|")
		if f.size() < 4:
			push_error("view needs name|tile|camera x,y,z|target x,y,z[|fov]: " + v)
			quit(2)
			return
		_views.append(f)
	if _out.is_empty() or _views.is_empty():
		push_error("usage: -- --out=<dir> --views=<view>;…")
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


static func _vec(s: String) -> Vector3:
	var c := s.split(",")
	return Vector3(float(c[0]), float(c[1]), float(c[2]))


func _place() -> void:
	_frame = 0
	var v: PackedStringArray = _views[0]
	var world: Node3D = _scene.get_node("TileWorld")
	if not v[1] in world.region.tile_ids():
		push_error("view %s: tile %s is not in the region" % [v[0], v[1]])
		quit(2)
		return
	var xf: Transform3D = world.global_transform * world.region.transform(world.anchor, v[1])
	var eye := xf * _vec(v[2])
	var target := xf * _vec(v[3])
	var cam: Camera3D = _scene.get_node("Camera")
	cam.global_transform = Transform3D(Basis.IDENTITY, eye).looking_at(target, Vector3.UP)
	if v.size() > 4:
		cam.fov = float(v[4])
	var bus: RigidBody3D = _scene.get_node("Bus")
	bus.global_position = eye + Vector3.DOWN * 30.0
	bus.freeze = true
	bus.visible = false
