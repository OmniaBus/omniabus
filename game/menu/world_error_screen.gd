extends MenuScreen
## No map data on this computer and the first download failed (ADR 0019 §4.2): says that an
## internet connection is needed once, with "Erneut versuchen". It closes itself once a sync
## succeeds; back returns to the home screen, where Fahren and Karte stay disabled.

var data: WorldData
var reason := ""
var retry_button: Button  # = primary_button
var _text: Label


func _build() -> void:
	title = "Kartendaten fehlen"
	if data == null:
		data = WorldData.current()
	_text = Label.new()
	_text.text = "Die Kartendaten konnten nicht heruntergeladen werden. Einmal ist eine Internetverbindung nötig, " \
			+ "danach lässt sich alles Heruntergeladene auch offline fahren."
	_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_text.custom_minimum_size = Vector2(320, 0)
	content.add_child(_text)
	retry_button = set_primary("Erneut versuchen", retry)
	data.synced.connect(_on_synced)
	data.failed.connect(_on_failed)
	if not reason.is_empty():
		set_status("Fehler: " + reason, "error")


func default_focus() -> Control:
	return retry_button


func retry() -> void:
	retry_button.disabled = true
	set_status("Kartendaten werden heruntergeladen …")
	data.sync()


func _on_synced() -> void:
	if stack != null and stack.top_screen() == self:
		stack.pop()


func _on_failed(why: String) -> void:
	retry_button.disabled = false
	set_status("Fehler: " + why, "error")
