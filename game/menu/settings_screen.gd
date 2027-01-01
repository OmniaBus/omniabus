extends MenuScreen
## Settings: display, graphics quality and details, time of day and weather, map data, audio, mods. Changes
## apply immediately and are saved by the Game service (no "save" button). Categories are toggle
## buttons in a left column; the rows of the chosen one scroll on the right. A needed restart
## (renderer) shows in the footer with "Jetzt neu starten" as the primary action.

const DateTimeScreen := preload("res://menu/date_time_screen.gd")
const DateTimePicker := preload("res://menu/date_time_picker.gd")
const DiagnosticsScreen := preload("res://menu/diagnostics_screen.gd")
const MapScreen := preload("res://menu/map_screen.gd")
const UpdateScreen := preload("res://menu/update_screen.gd")

## Categories: [key, caption]. "mods" and "updates" only in the main menu; updates only in a package.
const CATEGORIES := [["display", "Anzeige"], ["graphics", "Grafik"], ["time", "Zeit und Wetter"],
	["service", "Fahrgastbetrieb"], ["world", "Karte"], ["audio", "Audio"], ["mods", "Mods"],
	["updates", "Updates"]]
## Cache limits offered (GB, 0 = unlimited; Game.CHOICES.world_cache_gb).
const CACHE_CHOICES := [[0.5, "0,5 GB"], [1.0, "1 GB"], [2.0, "2 GB"], [5.0, "5 GB (Standard)"], [10.0, "10 GB"],
	[20.0, "20 GB"], [50.0, "50 GB"], [0.0, "Unbegrenzt"]]

const SERVICE_HINTS := {
	ServiceLevel.EASY: "Die Türen öffnen und schließen an der Haltestelle von selbst, die Haltezone ist groß. Der Fahrplan wird angezeigt, es gibt keine Punkte.",
	ServiceLevel.NORMAL: "Du bedienst die Türen selbst. Pünktlichkeit, ausgelassene Haltestellen und Fahrkomfort zählen.",
	ServiceLevel.REALISTIC: "Wie Normal, aber strenger: Zu früh abfahren, Haltestellen auslassen und Türen außerhalb der Haltestelle öffnen zählen doppelt."}

## False hides the "Mods" category and the diagnostics page (pause menu: main menu only).
var show_mods := true
## The map data the "Karte" category reports on (WorldData.current() if unset).
var data: WorldData

var _rows := {}
var _pages := {}  # category key -> VBoxContainer
var _tabs := {}  # category key -> Button
var _scroll: ScrollContainer
var _category := ""


func _build() -> void:
	title = "Einstellungen"
	var split := HBoxContainer.new()
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	split.add_theme_constant_override("separation", 24)
	content.add_child(split)
	var tabs := VBoxContainer.new()
	tabs.custom_minimum_size = Vector2(220, 0)
	tabs.add_theme_constant_override("separation", 4)
	split.add_child(tabs)
	_scroll = ScrollContainer.new()
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.follow_focus = true
	split.add_child(_scroll)
	var pages := VBoxContainer.new()
	pages.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.add_child(pages)

	var group := ButtonGroup.new()
	for spec in CATEGORIES:
		if spec[0] in ["mods", "updates"] and not show_mods:
			continue
		if spec[0] == "updates" and not Game.updates.enabled():
			continue
		var tab := Button.new()
		tab.text = spec[1]
		tab.theme_type_variation = "CategoryButton"
		tab.toggle_mode = true
		tab.button_group = group
		tab.alignment = HORIZONTAL_ALIGNMENT_LEFT
		tab.custom_minimum_size = Vector2(0, UiStyle.ROW_HEIGHT)
		tab.pressed.connect(show_category.bind(spec[0]))
		# Gamepad / keyboard: moving onto a category shows it, like a tab bar.
		tab.focus_entered.connect(show_category.bind(spec[0]))
		tabs.add_child(tab)
		_tabs[spec[0]] = tab
		var page := VBoxContainer.new()
		page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		page.add_theme_constant_override("separation", 6)
		pages.add_child(page)
		_pages[spec[0]] = page

	_build_display(_pages.display)
	_build_graphics(_pages.graphics)
	_build_time(_pages.time)
	_build_service(_pages.service)
	_build_world(_pages.world)
	var percent := func(v): return "%d %%" % roundi(v * 100)
	_slider(_pages.audio, "master_volume", "Gesamtlautstärke", 0.0, 1.0, 0.05, percent)
	_slider(_pages.audio, "engine_volume", "Motor", 0.0, 1.0, 0.05, percent)
	_slider(_pages.audio, "surroundings_volume", "Umgebung", 0.0, 1.0, 0.05, percent)
	_slider(_pages.audio, "signals_volume", "Signale", 0.0, 1.0, 0.05, percent)
	if _pages.has("mods"):
		_build_mods(_pages.mods)
	if _pages.has("updates"):
		_build_updates(_pages.updates)

	var restart := set_primary("Jetzt neu starten", Game.restart)
	restart.visible = false
	_rows["restart_row"] = restart
	show_category("display")
	Game.settings_changed.connect(_refresh)
	_refresh()


func default_focus() -> Control:
	return _tabs.get(_category)


## Shows the rows of one category.
func show_category(key: String) -> void:
	if not _pages.has(key):
		return
	var changed := _category != key
	_category = key
	if changed and key == "world" and _rows.has("world_usage"):
		(_rows["world_usage"] as Label).text = MapScreen.cache_text(data, Game.settings.world_cache_gb)
	for k in _pages:
		_pages[k].visible = k == key
	for k in _tabs:
		_tabs[k].set_pressed_no_signal(k == key)  # no_signal skips the ButtonGroup
	_scroll.scroll_vertical = 0


func _build_display(box: VBoxContainer) -> void:
	_option(box, "window_mode", "Anzeigemodus", [["windowed", "Fenster"], ["fullscreen", "Vollbild"], ["borderless", "Randloses Vollbild"]])
	_check(box, "vsync", "VSync")
	_option(box, "fps_limit", "Bildrate begrenzen", [[0, "Unbegrenzt"], [30, "30 fps"], [60, "60 fps"], [90, "90 fps"], [120, "120 fps"], [144, "144 fps"], [240, "240 fps"]])
	_option(box, "renderer", "Renderer", [["forward_plus", "Forward+ (Standard)"], ["mobile", "Mobile (schneller)"]])
	_check(box, "perf_overlay", "Leistungsanzeige (F2)")


func _build_graphics(box: VBoxContainer) -> void:
	var preset := _option(box, "", "Qualitätsstufe", [["low", "Niedrig"], ["medium", "Mittel"], ["high", "Hoch"], ["ultra", "Ultra"], ["custom", "Benutzerdefiniert"]])
	preset.item_selected.connect(func(i):
		var key: String = preset.get_item_metadata(i)
		if key != "custom":
			Game.apply_preset(key)
			_refresh())
	_check(box, "auto_quality", "Automatisch anpassen (senkt die Stufe, wenn die Grafikkarte nicht mitkommt)")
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


func _build_time(box: VBoxContainer) -> void:
	box.add_child(_section("Zeit"))
	_option(box, "time_mode", "Startzeit", [["real", "Aktuelle Uhrzeit"], ["fixed", "Fest"]])
	# The calendar and clock open as their own screen.
	var when := Button.new()
	when.custom_minimum_size = Vector2(260, 0)
	when.text = DateTimePicker.format_when(Game.settings.fixed_time)
	when.pressed.connect(open_date_time)
	_row(box, "Datum und Uhrzeit (fest)").add_child(when)
	_rows["fixed_time_button"] = when
	box.add_child(_section("Wetter"))
	var weather_items := [["random", "Zufällig (passend zur Jahreszeit)"]]
	for i in Weather.NAMES.size():
		weather_items.append([Weather.NAMES[i], Weather.LABELS[i]])
	_option(box, "weather_mode", "Wetter", weather_items)
	_check(box, "lightning", "Blitze bei Gewitter")


## How strict the passenger service of a line drive is (ADR 0020 §4).
func _build_service(box: VBoxContainer) -> void:
	_option(box, "service_realism", "Realismus", ServiceLevel.NAMES.map(func(l: String) -> Array: return [l, ServiceLevel.LABELS[l]]))
	var hint := Label.new()
	hint.theme_type_variation = "MutedLabel"
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(hint)
	_rows["service_hint"] = hint
	_option(box, "route_guidance", "Routenhilfe", [["off", "Aus"], ["arrow", "Pfeil"], ["line", "Pfeil und Linie"]])
	var guidance := Label.new()
	guidance.theme_type_variation = "MutedLabel"
	guidance.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	guidance.text = "Der Pfeil zeigt das nächste Abbiegen bis zur Haltestelle, die Linie schwebt über der Fahrbahn. Eine nahe Haltestelle ist markiert."
	box.add_child(guidance)


## Map data: the tile cache limit (with the offline-pins warning), the catalogue countries and,
## in the main menu, the diagnostics page.
func _build_world(box: VBoxContainer) -> void:
	if data == null:
		data = WorldData.current()
	_option(box, "world_cache_gb", "Speicher für Kartenkacheln", CACHE_CHOICES)
	var usage := Label.new()
	usage.theme_type_variation = "MutedLabel"
	usage.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(usage)
	_rows["world_usage"] = usage
	box.add_child(_section("Länder im Linienkatalog"))
	var ccs := data.countries()
	if ccs.is_empty():
		var none := Label.new()
		none.text = "Die Länder erscheinen nach der ersten Aktualisierung der Kartendaten."
		none.theme_type_variation = "MutedLabel"
		none.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		box.add_child(none)
	var boxes := {}
	for cc in ccs:
		var cb := CheckButton.new()
		cb.toggled.connect(func(_on): _set_countries(boxes, cb))
		_row(box, cc).add_child(cb)
		boxes[cc] = cb
	_rows["world_country_boxes"] = boxes
	if show_mods:
		box.add_child(_section("Fehlersuche"))
		var diag := Button.new()
		diag.text = "Diagnose öffnen"
		diag.custom_minimum_size = Vector2(260, 0)
		diag.pressed.connect(open_diagnostics)
		_row(box, "Datenquelle, Erreichbarkeit, Speicher").add_child(diag)


## The countries chosen in the "Karte" category; all of them = [] (follow the index). The last
## one can't be switched off (no country would mean every country again).
func _set_countries(boxes: Dictionary, toggled: CheckButton) -> void:
	var chosen := []
	for cc in boxes:
		if boxes[cc].button_pressed:
			chosen.append(cc)
	if chosen.is_empty():
		toggled.set_pressed_no_signal(true)
		set_status("Mindestens ein Land bleibt gewählt.", "warn")
		return
	Game.set_setting("world_countries", [] if chosen.size() == boxes.size() else chosen)


func open_diagnostics() -> MenuScreen:
	var s: MenuScreen = DiagnosticsScreen.new()
	s.data = data
	return stack.push(s)


func _build_mods(box: VBoxContainer) -> void:
	_check(box, "mods_allow_network", "Netzwerkzugriff für Mods erlauben")
	_check(box, "mods_prerelease", "Vorabversionen anbieten")
	var url := LineEdit.new()
	url.placeholder_text = ModIndex.DEFAULT_URL
	url.text = Game.settings.mods_index_url
	url.custom_minimum_size = Vector2(260, 0)
	url.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	# Only on a real change: set_setting re-applies the display and saves the file.
	var commit := func(t: String):
		if t.strip_edges() != Game.settings.mods_index_url:
			Game.set_setting("mods_index_url", t.strip_edges())
	url.text_submitted.connect(commit)
	url.focus_exited.connect(func(): commit.call(url.text))
	_row(box, "Index-URL (Entwicklung)").add_child(url)
	_rows["mods_index_url"] = url


func _build_updates(box: VBoxContainer) -> void:
	var updates: UpdateCheck = Game.updates
	var version := Label.new()
	version.text = InstallInfo.version_text()
	_row(box, "Installierte Version").add_child(version)
	var channel := _option(box, "update_channel", "Kanal", [["stable", "Stabil (fertige Versionen)"], ["test", "Test (jede Nacht, kann Fehler haben)"]])
	# Until the player chooses, the setting is "": the channel of the package.
	channel.select(0 if updates.channel() == "stable" else 1)
	channel.item_selected.connect(func(_i: int): updates.channel_changed())
	_check(box, "update_check", "Automatisch nachsehen")
	var row := _row(box, "")
	var now := Button.new()
	now.text = "Jetzt nachsehen"
	now.pressed.connect(updates.check)
	row.add_child(now)
	_rows["update_now"] = now
	var show := Button.new()
	show.text = "Ansehen"
	show.pressed.connect(open_update)
	row.add_child(show)
	_rows["update_show"] = show
	var state := Label.new()
	state.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(state)
	_rows["update_state"] = state
	updates.changed.connect(_refresh_updates)
	_refresh_updates()


func _refresh_updates() -> void:
	var updates: UpdateCheck = Game.updates
	var d := updates.describe()
	(_rows["update_state"] as Label).text = d.text
	(_rows["update_state"] as Label).theme_type_variation = "WarnLabel" if d.tone == "warn" else "MutedLabel"
	(_rows["update_now"] as Button).disabled = updates.status == UpdateCheck.CHECKING
	(_rows["update_show"] as Button).visible = updates.status in [UpdateCheck.AVAILABLE, UpdateCheck.UNVERIFIABLE]


func open_update() -> MenuScreen:
	var s: MenuScreen = UpdateScreen.new()
	s.updates = Game.updates
	return stack.push(s)


## Opens the date and time screen; "Übernehmen" there sets a fixed start time.
func open_date_time() -> MenuScreen:
	var s := DateTimeScreen.new()
	s.value = Game.settings.fixed_time
	s.accepted.connect(func(iso: String):
		Game.set_setting("fixed_time", iso)
		Game.set_setting("time_mode", "fixed")
		_refresh())
	return stack.push(s)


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
		elif ctl is LineEdit and not ctl.has_focus():
			ctl.text = value
	(_rows["service_hint"] as Label).text = SERVICE_HINTS[Game.settings.service_realism]
	if _category == "world":  # disk use is not cheap: only while the page shows
		(_rows["world_usage"] as Label).text = MapScreen.cache_text(data, Game.settings.world_cache_gb)
	var chosen: Array = Game.settings.world_countries
	for cc in _rows["world_country_boxes"]:
		_rows["world_country_boxes"][cc].set_pressed_no_signal(chosen.is_empty() or chosen.has(cc))
	(_rows["fixed_time_button"] as Button).text = DateTimePicker.format_when(Game.settings.fixed_time)
	# Options the running renderer lacks are greyed out; a changed renderer needs a restart.
	var advanced := Game.supports_advanced_effects()
	(_rows["ssao"] as CheckButton).disabled = not advanced
	for key in ["aa_post", "upscaler"]:
		var ob: OptionButton = _rows[key]
		for i in ob.item_count:
			ob.set_item_disabled(i, not advanced and ob.get_item_metadata(i) in ["taa", "fsr2"])
	var restart := Game.needs_restart()
	(_rows["restart_row"] as Control).visible = restart
	set_status("Der neue Renderer gilt nach einem Neustart." if restart else "Änderungen gelten sofort und werden gespeichert.",
		"warn" if restart else "normal")


func _section(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.theme_type_variation = "SectionLabel"
	return l


func _row(parent: Control, caption: String) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.custom_minimum_size = Vector2(0, UiStyle.ROW_HEIGHT)
	var l := Label.new()
	l.text = caption
	l.custom_minimum_size = Vector2(320, 0)
	l.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(l)
	parent.add_child(row)
	return row


func _option(parent: Control, key: String, caption: String, items: Array) -> OptionButton:
	var ob := OptionButton.new()
	ob.custom_minimum_size = Vector2(260, 0)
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
	s.custom_minimum_size = Vector2(200, 0)
	s.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var v := Label.new()
	v.text = fmt.call(s.value)
	v.custom_minimum_size = Vector2(70, 0)
	s.value_changed.connect(func(x):
		v.text = fmt.call(x)
		Game.set_setting(key, x, false))
	row.add_child(s)
	row.add_child(v)
	_rows[key] = s
