extends MenuScreen
## "Neue Version": what is new and the way to the download page (ADR 0021 §7, step 1). Opened by
## the hint on the home screen and from the settings.

var updates: UpdateCheck


func _build() -> void:
	set_primary("Zur Download-Seite", open_page)
	set_status("Die Seite öffnet sich im Browser. Einstellungen, Mods und Kartendaten bleiben beim Wechsel erhalten.")
	updates.changed.connect(_fill)
	_fill()


## Again after every check: one may end while the screen is open.
func _fill() -> void:
	for c in content.get_children():
		content.remove_child(c)
		c.queue_free()
	var known := updates.shown() == UpdateCheck.AVAILABLE
	title = "Version %s" % updates.latest.version if known else "Update"
	var info := Label.new()
	info.text = "Du spielst Version %s." % InstallInfo.version_text() if known else updates.describe().text
	info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	info.theme_type_variation = "MutedLabel"
	content.add_child(info)
	if known:
		var heading := Label.new()
		heading.text = "Was ist neu?"
		heading.theme_type_variation = "SectionLabel"
		content.add_child(heading)
		var scroll := ScrollContainer.new()
		scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
		scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		scroll.focus_mode = Control.FOCUS_ALL  # keyboard and gamepad scroll it
		content.add_child(scroll)
		var notes := Label.new()
		notes.name = "Notes"
		notes.text = updates.latest.notes
		notes.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		notes.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		scroll.add_child(notes)


func default_focus() -> Control:
	return primary_button


func open_page() -> void:
	if OS.shell_open(updates.page()) != OK:
		set_status("Der Browser lässt sich nicht öffnen. Adresse: %s" % updates.page(), "warn")
