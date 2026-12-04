extends PanelContainer
## Settings: display, graphics quality and details, time of day, weather, audio. Changes apply
## immediately and are saved by the Game service.

signal closed

var _rows := {}


func _ready() -> void:
	custom_minimum_size = Vector2(660, 0)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.custom_minimum_size = Vector2(640, mini(760, int(get_viewport().get_visible_rect().size.y) - 80))
	add_child(scroll)
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 10)
	scroll.add_child(box)
	box.add_child(_title("Einstellungen"))

	box.add_child(_section("Anzeige"))
	_option(box, "window_mode", "Anzeigemodus", [["windowed", "Fenster"], ["fullscreen", "Vollbild"], ["borderless", "Randloses Vollbild"]])
	_check(box, "vsync", "VSync")
	_option(box, "fps_limit", "Bildrate begrenzen", [[0, "Unbegrenzt"], [30, "30 fps"], [60, "60 fps"], [90, "90 fps"], [120, "120 fps"], [144, "144 fps"], [240, "240 fps"]])
	_option(box, "renderer", "Renderer", [["forward_plus", "Forward+ (Standard)"], ["mobile", "Mobile (schneller)"]])
	var restart_row := _row(box, "")
	var restart_note := Label.new()
	restart_note.text = "Neustart erforderlich"
	restart_note.add_theme_color_override("font_color", Color(1.0, 0.8, 0.35))
	restart_row.add_child(restart_note)
	var restart := Button.new()
	restart.text = "Jetzt neu starten"
	restart.pressed.connect(Game.restart)
	restart_row.add_child(restart)
	restart_row.visible = false
	_rows["restart_row"] = restart_row

	box.add_child(_section("Grafik"))
	var preset := _option(box, "", "Qualitätsstufe", [["low", "Niedrig"], ["medium", "Mittel"], ["high", "Hoch"], ["ultra", "Ultra"], ["custom", "Benutzerdefiniert"]])
	preset.item_selected.connect(func(i):
		var key: String = preset.get_item_metadata(i)
		if key != "custom":
			Game.apply_preset(key)
			_refresh())
	_slider(box, "render_scale", "Auflösungsskalierung", 0.5, 1.0, 0.05, func(v): return "%d %%" % roundi(v * 100))
	_option(box, "upscaler", "Hochskalierung", [["bilinear", "Bilinear"], ["fsr1", "FSR 1"], ["fsr2", "FSR 2 (nur Forward+)"]])
	_option(box, "msaa", "Kantenglättung (MSAA)", [[0, "Aus"], [2, "MSAA 2×"], [4, "MSAA 4×"]])
	_option(box, "aa_post", "Nachglättung", [["off", "Aus"], ["fxaa", "FXAA"], ["taa", "TAA (nur Forward+)"]])
	_option(box, "shadows", "Schatten", [[0, "Aus"], [1, "Niedrig"], [2, "Hoch"]])
	_slider(box, "shadow_distance", "Schattenweite", 30.0, 300.0, 10.0, func(v): return "%d m" % roundi(v))
	_check(box, "ssao", "Umgebungsverdeckung (SSAO, nur Forward+)")
	_slider(box, "view_distance", "Sichtweite", 800.0, 5000.0, 100.0, func(v): return "%d m" % roundi(v))
	_option(box, "tree_quality", "Baumqualität", [[0, "Niedrig"], [1, "Mittel"], [2, "Hoch"], [3, "Sehr hoch"]])
	_option(box, "terrain_quality", "Geländedetail", [[0, "Niedrig"], [1, "Mittel"], [2, "Hoch"], [3, "Sehr hoch"]])
	_option(box, "water_quality", "Wasser", [[0, "Einfach"], [1, "Spiegelungen"], [2, "Spiegelungen, weit"]])

	box.add_child(_section("Zeit"))
	_option(box, "time_mode", "Startzeit", [["real", "Aktuelle Uhrzeit"], ["fixed", "Fest"]])
	# Compact date/time button; the calendar and clock open in a popup.
	var when_row := _row(box, "Datum und Uhrzeit (fest)")
	var when := Button.new()
	when.custom_minimum_size = Vector2(240, 0)
	when.text = _format_when(Game.settings.fixed_time)
	when_row.add_child(when)
	var popup := PopupPanel.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.11, 0.13, 0.16)
	sb.border_color = Color(1.0, 0.8, 0.35)
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(6)
	sb.set_content_margin_all(14)
	popup.add_theme_stylebox_override("panel", sb)
	var pbox := VBoxContainer.new()
	pbox.add_theme_constant_override("separation", 8)
	popup.add_child(pbox)
	var picker := preload("res://menu/date_time_picker.gd").new()
	picker.set_iso(Game.settings.fixed_time)
	pbox.add_child(picker)
	var ok := Button.new()
	ok.text = "Übernehmen"
	ok.custom_minimum_size = Vector2(0, 36)
	pbox.add_child(ok)
	add_child(popup)
	when.pressed.connect(func():
		picker.set_iso(Game.settings.fixed_time)
		popup.reset_size()
		popup.popup_centered(popup.get_contents_minimum_size()))
	ok.pressed.connect(func():
		Game.set_setting("fixed_time", picker.get_iso())
		Game.set_setting("time_mode", "fixed")
		when.text = _format_when(picker.get_iso())
		popup.hide()
		_refresh())
	_rows["fixed_time_button"] = when

	box.add_child(_section("Wetter"))
	var weather_items := [["random", "Zufällig (passend zur Jahreszeit)"]]
	for i in Weather.NAMES.size():
		weather_items.append([Weather.NAMES[i], Weather.LABELS[i]])
	_option(box, "weather_mode", "Wetter", weather_items)
	_check(box, "lightning", "Blitze bei Gewitter")

	box.add_child(_section("Audio"))
	_slider(box, "master_volume", "Lautstärke (noch ohne Sound)", 0.0, 1.0, 0.05, func(v): return "%d %%" % roundi(v * 100))

	var back := Button.new()
	back.text = "Zurück"
	back.custom_minimum_size = Vector2(0, 40)
	back.pressed.connect(func(): closed.emit())
	box.add_child(back)
	Game.settings_changed.connect(_refresh)
	_refresh()


func _refresh() -> void:
	for key in _rows:
		if not Game.settings.has(key) and key != "preset":
			continue
		var ctl: Control = _rows[key]
		var value = Game.current_preset() if key == "preset" else Game.settings[key]
		if ctl is OptionButton:
			for i in ctl.item_count:
				if ctl.get_item_metadata(i) == value:
					ctl.select(i)
		elif ctl is CheckButton:
			ctl.set_pressed_no_signal(value)
		elif ctl is HSlider:
			ctl.set_value_no_signal(value)
	# Options the running renderer lacks are greyed out; a changed renderer needs a restart.
	var advanced := Game.supports_advanced_effects()
	(_rows["ssao"] as CheckButton).disabled = not advanced
	for key in ["aa_post", "upscaler"]:
		var ob: OptionButton = _rows[key]
		for i in ob.item_count:
			ob.set_item_disabled(i, not advanced and ob.get_item_metadata(i) in ["taa", "fsr2"])
	(_rows["restart_row"] as Control).visible = Game.needs_restart()


func _format_when(iso: String) -> String:
	var unix := Time.get_unix_time_from_datetime_string(iso)
	var d := Time.get_datetime_dict_from_unix_time(int(unix))
	var days := ["So", "Mo", "Di", "Mi", "Do", "Fr", "Sa"]
	return "%s, %02d.%02d.%d · %02d:%02d" % [days[d.weekday], d.day, d.month, d.year, d.hour, d.minute]


func _title(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", 28)
	return l


func _section(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", 18)
	l.add_theme_color_override("font_color", Color(1.0, 0.8, 0.35))
	return l


func _row(parent: Control, caption: String) -> HBoxContainer:
	var row := HBoxContainer.new()
	var l := Label.new()
	l.text = caption
	l.custom_minimum_size = Vector2(300, 0)
	row.add_child(l)
	parent.add_child(row)
	return row


func _option(parent: Control, key: String, caption: String, items: Array) -> OptionButton:
	var ob := OptionButton.new()
	ob.custom_minimum_size = Vector2(240, 0)
	for it in items:
		ob.add_item(it[1])
		ob.set_item_metadata(ob.item_count - 1, it[0])
		var current = Game.settings[key] if key != "" else Game.current_preset()
		if current == it[0]:
			ob.select(ob.item_count - 1)
	if key != "":
		ob.item_selected.connect(func(i): Game.set_setting(key, ob.get_item_metadata(i)))
	_row(parent, caption).add_child(ob)
	_rows[key if key != "" else "preset"] = ob
	return ob


func _check(parent: Control, key: String, caption: String) -> void:
	var cb := CheckButton.new()
	cb.button_pressed = Game.settings[key]
	cb.toggled.connect(func(on): Game.set_setting(key, on))
	_row(parent, caption).add_child(cb)
	_rows[key] = cb


func _slider(parent: Control, key: String, caption: String, lo: float, hi: float, step: float, fmt: Callable) -> void:
	var row := _row(parent, caption)
	var s := HSlider.new()
	s.min_value = lo
	s.max_value = hi
	s.step = step
	s.value = Game.settings[key]
	s.custom_minimum_size = Vector2(180, 0)
	s.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var v := Label.new()
	v.text = fmt.call(s.value)
	v.custom_minimum_size = Vector2(60, 0)
	s.value_changed.connect(func(x):
		v.text = fmt.call(x)
		Game.set_setting(key, x, false))
	row.add_child(s)
	row.add_child(v)
	_rows[key] = s
