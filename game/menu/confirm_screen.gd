extends MenuScreen
## A confirmation as its own screen (docs/ui/menu-guidelines.md: no popups): a question, an
## explanation and the action as the primary button; back cancels. An optional secondary action
## (e.g. "inklusive Offline-Linien") sits left of it. The screen pops itself after an action.

signal confirmed
signal confirmed_secondary

var question := ""
var text := ""
var action_text := "OK"
var secondary_text := ""


func _build() -> void:
	title = question
	var label := Label.new()
	label.name = "Text"
	label.text = text
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.custom_minimum_size = Vector2(320, 0)
	content.add_child(label)
	if not secondary_text.is_empty():
		add_action(secondary_text, _secondary)
	set_primary(action_text, _primary)


func default_focus() -> Control:
	return primary_button


func _primary() -> void:
	_close()
	confirmed.emit()


func _secondary() -> void:
	_close()
	confirmed_secondary.emit()


func _close() -> void:
	if stack != null and stack.top_screen() == self:
		stack.pop()
