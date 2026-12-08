extends MenuScreen
## Einstellungen → "Diagnose" (ADR 0019 §5.6): where the map data comes from, whether the CDN
## answers (one head request, "Jetzt prüfen"), the head generation and time, the last successful
## sync and the last error, disk use per kind against the cache limit, and "Cache leeren"
## (keeps offline lines; a second confirmation offers to delete them too). Main menu only: the
## cache must not be cleared while a world scene runs.

const ConfirmScreen := preload("res://menu/confirm_screen.gd")

var data: WorldData
var rows := {}  # key -> value Label
var check_button: Button  # = primary_button
var clear_button: Button
var _checking := false


func _build() -> void:
	title = "Diagnose"
	if data == null:
		data = WorldData.current()
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 24)
	grid.add_theme_constant_override("v_separation", 8)
	content.add_child(grid)
	for spec in [["source", "Datenquelle"], ["reachable", "CDN erreichbar"], ["generation", "Index-Generation"],
			["last_sync", "Letzte Aktualisierung"], ["error", "Letzter Fehler"], ["", ""],
			["tiles", "Kacheln"], ["pending", "Wartende Updates"], ["index", "Kachelindex"],
			["catalogue", "Linienkatalog"], ["overview", "Übersichtskarte"], ["total", "Kacheln gesamt"]]:
		var caption := Label.new()
		caption.text = spec[1]
		caption.custom_minimum_size = Vector2(260, 0)
		grid.add_child(caption)
		var value := Label.new()
		value.theme_type_variation = "MutedLabel"
		value.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		value.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		grid.add_child(value)
		if not spec[0].is_empty():
			rows[spec[0]] = value
	clear_button = add_action("Cache leeren …", ask_clear)
	check_button = set_primary("Jetzt prüfen", check_now)
	data.synced.connect(refresh)
	data.changed.connect(refresh)
	data.failed.connect(_on_failed)
	refresh()


func default_focus() -> Control:
	return check_button


func on_shown() -> void:
	refresh()


## Fills every row from the data layer (no network).
func refresh() -> void:
	var st := data.state()
	var source := str(st.source)
	rows.source.text = "—" if source.is_empty() else ("Entwicklerquelle  " if st.dev else "CDN  ") + source
	if not _checking and rows.reachable.text.is_empty():
		rows.reachable.text = "noch nicht geprüft"
	rows.generation.text = ("%d  (erstellt %s)" % [st.generation, _local_time(str(st.generated))]) if int(st.generation) > 0 else "—"
	rows.last_sync.text = _local_unix(int(st.last_sync)) if int(st.last_sync) > 0 else "noch nie"
	if st.syncing:
		rows.last_sync.text += "  · wird gerade aktualisiert …"
	rows.error.text = str(st.error) if not str(st.error).is_empty() else "keiner"
	var u := data.disk_usage()
	for key in ["tiles", "pending", "index", "catalogue", "overview"]:
		rows[key].text = WorldData.size_text(int(u.get(key, 0)))
	var limit: float = Game.settings.world_cache_gb
	rows.total.text = preload("res://menu/map_screen.gd").cache_text(data, limit).trim_prefix("Speicher: ")
	set_status("Werte vom Datenverwalter; „Jetzt prüfen“ fragt das CDN einmal.")


func _on_failed(_reason: String) -> void:
	refresh()


## One head request: result and latency.
func check_now() -> void:
	if _checking:
		return
	_checking = true
	check_button.disabled = true
	rows.reachable.text = "wird geprüft …"
	var r: Dictionary = await data.check_reachable()
	if not is_instance_valid(self):
		return
	_checking = false
	check_button.disabled = false
	rows.reachable.text = ("ja, %d ms" % int(r.ms)) if r.ok else "nein — %s" % r.error
	rows.reachable.theme_type_variation = "MutedLabel" if r.ok else "WarnLabel"
	refresh()


## "Cache leeren": confirm (keeps offline lines); the confirmation offers deleting those too,
## which asks once more.
func ask_clear() -> MenuScreen:
	var c: MenuScreen = ConfirmScreen.new()
	c.question = "Cache leeren?"
	c.text = "Alle heruntergeladenen Kacheln, wartenden Updates und abgebrochenen Downloads werden gelöscht. " \
			+ "Offline-Linien bleiben erhalten. Index, Linienkatalog und Übersichtskarte bleiben. " \
			+ "Gelöschte Kacheln werden beim nächsten Fahren wieder heruntergeladen."
	c.action_text = "Cache leeren"
	c.secondary_text = "Inklusive Offline-Linien …"
	c.confirmed.connect(_clear.bind(true))
	c.confirmed_secondary.connect(_ask_clear_pins)
	return stack.push(c)


func _ask_clear_pins() -> void:
	var c: MenuScreen = ConfirmScreen.new()
	c.question = "Auch Offline-Linien löschen?"
	c.text = "Auch die Kacheln der offline verfügbaren Linien werden gelöscht, und die Linien sind danach nicht mehr offline verfügbar."
	c.action_text = "Alles löschen"
	c.confirmed.connect(_clear.bind(false))
	stack.push.call_deferred(c)  # the first confirmation pops itself first


func _clear(keep_pins: bool) -> void:
	data.clear_cache(keep_pins)
	refresh()
	set_status("Cache geleert%s." % ("" if keep_pins else " (inklusive Offline-Linien)"), "ok")


static func _local_unix(unix: int) -> String:
	var local := unix + int(Time.get_time_zone_from_system().get("bias", 0)) * 60
	return Time.get_datetime_string_from_unix_time(local, true)


static func _local_time(iso: String) -> String:
	if iso.is_empty():
		return "?"
	var unix := Time.get_unix_time_from_datetime_string(iso.trim_suffix("Z"))
	return _local_unix(int(unix)) if unix > 0 else iso
