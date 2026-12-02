# Renders a scene for a number of frames and saves a PNG of the viewport.
# Needs a real display (not --headless). Run via tools/screenshot.sh.
# User args (after "--"): <scene> <output.png> [frames]
extends SceneTree

var _out := ""
var _frames := 60
var _count := 0


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 2:
		push_error("usage: -- <scene> <output.png> [frames]")
		quit(2)
		return
	_out = args[1]
	if args.size() >= 3:
		_frames = int(args[2])
	change_scene_to_file(args[0])


func _process(_delta: float) -> bool:
	_count += 1
	if _count == _frames:
		var img := root.get_viewport().get_texture().get_image()
		var err := img.save_png(_out)
		print("screenshot ", _out, " ", img.get_size(), " err=", err)
		quit(0 if err == OK else 1)
	return false
