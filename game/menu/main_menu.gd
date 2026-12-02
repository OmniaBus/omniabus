extends Control
## Main menu: choose a start place (search over all available tiles), settings, quit.

var _places := []
var _shown := []
var _list: ItemList
var _search: LineEdit
var _start: Button
var _main: VBoxContainer
var _settings: Control


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	var bg := ColorRect.new()
	bg.color = Color(0.07, 0.09, 0.12)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(bg)

	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	_main = VBoxContainer.new()
	_main.custom_minimum_size = Vector2(640, 0)
	_main.add_theme_constant_override("separation", 12)
	center.add_child(_main)

	var title := Label.new()
	title.text = "OmniaBus"
	title.add_theme_font_size_override("font_size", 56)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_main.add_child(title)
	var sub := Label.new()
	sub.text = "Wo möchtest du starten?"
	sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sub.add_theme_color_override("font_color", Color(0.75, 0.8, 0.85))
	_main.add_child(sub)

	_search = LineEdit.new()
	_search.placeholder_text = "Ort, Haltestelle oder Region suchen …"
	_search.clear_button_enabled = true
	_search.text_changed.connect(func(_t): _filter())
	_search.text_submitted.connect(func(_t): _go())
	_main.add_child(_search)

	_list = ItemList.new()
	_list.custom_minimum_size = Vector2(0, 320)
	_list.item_selected.connect(func(_i): _start.disabled = false)
	_list.item_activated.connect(func(_i): _go())
	_main.add_child(_list)

	_start = Button.new()
	_start.text = "Losfahren"
	_start.custom_minimum_size = Vector2(0, 44)
	_start.disabled = true
	_start.pressed.connect(_go)
	_main.add_child(_start)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	_main.add_child(row)
	for spec in [["Einstellungen", _open_settings], ["Beenden", func(): get_tree().quit()]]:
		var b := Button.new()
		b.text = spec[0]
		b.custom_minimum_size = Vector2(0, 40)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.pressed.connect(spec[1])
		row.add_child(b)

	_settings = preload("res://menu/settings_panel.gd").new()
	_settings.visible = false
	_settings.closed.connect(func():
		_settings.visible = false
		_main.visible = true)
	center.add_child(_settings)

	_places = PlaceCatalog.places()
	_filter()
	_search.grab_focus()


func _filter() -> void:
	_list.clear()
	_shown = PlaceCatalog.search(_places, _search.text)
	for p in _shown:
		_list.add_item("%s  ·  %s  —  %s" % [p.name, p.region, p.detail])
	_start.disabled = true
	if _shown.size() > 0 and not _search.text.is_empty():
		_list.select(0)
		_start.disabled = false


func _go() -> void:
	var sel := _list.get_selected_items()
	if sel.is_empty():
		return
	Game.start_at(_shown[sel[0]])


func _open_settings() -> void:
	_main.visible = false
	_settings.visible = true
