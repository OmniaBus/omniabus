extends MenuScreen
## Fixed start date and time: calendar + clock (menu/date_time_picker.gd). "Übernehmen" emits
## `accepted` and goes back; back alone cancels.

signal accepted(iso: String)

## Local ISO time "YYYY-MM-DDTHH:MM:00" shown when the screen opens.
var value := "2026-06-21T08:00:00"
var picker: Control


func _build() -> void:
	title = "Datum und Uhrzeit"
	var center := CenterContainer.new()
	center.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content.add_child(center)
	var panel := PanelContainer.new()
	center.add_child(panel)
	picker = preload("res://menu/date_time_picker.gd").new()
	picker.set_iso(value)
	panel.add_child(picker)
	picker.changed.connect(func(_iso): _show())
	set_primary("Übernehmen", accept)
	_show()


func default_focus() -> Control:
	return picker.day_button()


func _show() -> void:
	set_status("Start am %s" % picker.format_when(picker.get_iso()))


func accept() -> void:
	accepted.emit(picker.get_iso())
	if stack != null:
		stack.pop()
