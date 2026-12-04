# Fly-over of the Linz region in fly mode (world/fly_mode.gd): the ghost follows route 0 at a
# height, looking ahead and down, and saves a frame every few hundred metres (HUD on, it shows
# the fly mode). Tile streaming is the game's own: the ghost is the TileWorld focus.
# Needs a display. Run via tools/fly_views.sh <out_dir> [shots] [step_m] [height_m]
# User args (after "--"): --out=<dir> [--shots=12] [--step=300] [--height=80]
extends SceneTree

const SETTLE := 45  # frames per shot (masks and collision near the ghost catch up meanwhile)
const LOOK_AHEAD := 250.0  # m along the route

var _out := ""
var _shots := 12
var _step := 300.0
var _height := 80.0
var _scene: Node
var _fly: Node
var _route: PackedVector3Array
var _shot := 0
var _frame := 0


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--out="):
			_out = a.substr(6)
		elif a.begins_with("--shots="):
			_shots = int(a.substr(8))
		elif a.begins_with("--step="):
			_step = float(a.substr(7))
		elif a.begins_with("--height="):
			_height = float(a.substr(9))
	if _out.is_empty():
		push_error("usage: -- --out=<dir> [--shots=n] [--step=m] [--height=m]")
		quit(2)
		return
	change_scene_to_file("res://linz.tscn")


func _process(_d: float) -> bool:
	if _scene == null:
		if current_scene == null or not current_scene.has_node("FlyMode"):
			return false
		_scene = current_scene
		for p: Array in _scene.get_node("TileWorld").tile.routes[0].points:
			_route.append(Vector3(p[0], p[1], p[2]))
		_fly = _scene.get_node("FlyMode")
		_fly.enter()
		_place()
		return false
	_frame += 1
	if _frame >= SETTLE:
		var file := "%s/fly_%02d.png" % [_out, _shot]
		if root.get_viewport().get_texture().get_image().save_png(file) != OK:
			push_error("cannot save " + file)
			quit(1)
			return false
		print("view %s  %.0f m above ground" % [file, _fly.height_above_ground()])
		_shot += 1
		if _shot >= _shots:
			quit(0)
			return false
		_place()
	return false


func _place() -> void:
	_frame = 0
	var at := _along(_shot * _step)
	var eye := at + Vector3.UP * _height
	_fly._set_view(_fly.clamped_move(eye + Vector3.UP * 1000.0, eye), _along(_shot * _step + LOOK_AHEAD) - eye)


## The point `d` metres along route 0 (clamped to its ends).
func _along(d: float) -> Vector3:
	for i in _route.size() - 1:
		var step := _route[i].distance_to(_route[i + 1])
		if d <= step:
			return _route[i].lerp(_route[i + 1], d / step if step > 0.0 else 0.0)
		d -= step
	return _route[_route.size() - 1]
