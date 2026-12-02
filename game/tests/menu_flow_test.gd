# Menu flow: search a place, start there, open the pause menu. On a display it saves
# screenshots to /tmp/ob_menu_*.png. Run: godot --path game --script res://tests/menu_flow_test.gd
extends SceneTree

var _step := 0
var _t := 0
var _fail := 0
var _target := {}


func _initialize() -> void:
	change_scene_to_file("res://menu/main_menu.tscn")


func _process(_d: float) -> bool:
	_t += 1
	match _step:
		0:
			if _t == 30:
				var menu := current_scene
				var places := PlaceCatalog.places()
				_ok(places.size() >= 20, "catalog has the Linz stops and the test track (%d places)" % places.size())
				var search: LineEdit = menu._search
				search.text = "Gründberg"
				search.text_changed.emit(search.text)
				_ok(menu._shown.size() == 2, "search 'Gründberg' finds both directions")
				_target = menu._shown[0]
				_shot("1_menu")
				menu._go()
				_next()
		1:
			if _t == 120:
				var bus: Node3D = current_scene.get_node("Bus")
				var d := Vector2(bus.global_position.x - _target.position.x, bus.global_position.z - _target.position.z).length()
				_ok(d < 3.0, "bus starts at Gründberg (%.1f m)" % d)
				_ok(current_scene.has_node("PauseMenu"), "pause menu installed")
				_shot("2_world")
				var esc := InputEventKey.new()
				esc.physical_keycode = KEY_ESCAPE
				esc.pressed = true
				root.push_input(esc)
				_next()
		2:
			if _t == 20:
				_ok(paused, "Esc pauses the game")
				_shot("3_pause")
				print("MENU FLOW TEST ", "PASSED" if _fail == 0 else "FAILED")
				quit(_fail)
	return false


func _next() -> void:
	_step += 1
	_t = 0


func _ok(c: bool, what: String) -> void:
	print("  [%s] %s" % [" ok " if c else "FAIL", what])
	if not c:
		_fail += 1


func _shot(name: String) -> void:
	if DisplayServer.get_name() != "headless":
		root.get_viewport().get_texture().get_image().save_png("/tmp/ob_menu_%s.png" % name)
