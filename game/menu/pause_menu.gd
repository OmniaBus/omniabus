extends CanvasLayer
## Esc in the world: pause with continue / settings / main menu / quit.

var _panel: PanelContainer
var _settings: Control


func _ready() -> void:
	layer = 50
	process_mode = Node.PROCESS_MODE_ALWAYS
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.55)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	_panel = PanelContainer.new()
	var box := VBoxContainer.new()
	box.custom_minimum_size = Vector2(320, 0)
	box.add_theme_constant_override("separation", 10)
	_panel.add_child(box)
	var t := Label.new()
	t.text = "Pause"
	t.add_theme_font_size_override("font_size", 30)
	t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(t)
	for spec in [["Weiterfahren", _resume], ["Einstellungen", _open_settings],
			["Hauptmenü", func(): Game.to_menu()], ["Beenden", func(): get_tree().quit()]]:
		var b := Button.new()
		b.text = spec[0]
		b.custom_minimum_size = Vector2(0, 40)
		b.pressed.connect(spec[1])
		box.add_child(b)
	_settings = preload("res://menu/settings_panel.gd").new()
	_settings.visible = false
	_settings.closed.connect(func():
		_settings.visible = false
		_panel.visible = true)
	center.add_child(_panel)
	center.add_child(_settings)
	dim.add_child(center)
	add_child(dim)
	visible = false


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.physical_keycode == KEY_ESCAPE:
		if Game.loading_screen_shown():  # the world is not complete yet (or failed to load)
			get_viewport().set_input_as_handled()
			return
		if visible:
			_resume()
		else:
			visible = true
			_panel.visible = true
			_settings.visible = false
			get_tree().paused = true
		get_viewport().set_input_as_handled()


func _resume() -> void:
	visible = false
	get_tree().paused = false


func _open_settings() -> void:
	_panel.visible = false
	_settings.visible = true
