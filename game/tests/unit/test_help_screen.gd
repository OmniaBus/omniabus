extends "res://tests/framework/test_case.gd"
## The help screen: F1 opens and closes it while driving, Esc closes it without the pause menu, and it
## is an entry of the pause menu.

const PAUSE := preload("res://menu/pause_menu.gd")
const HelpScreen := preload("res://menu/help_screen.gd")


class KeyBus:
	extends Node

	func switch_key_help() -> Array:
		return [["O", "doors"], ["B", "stop_request"], ["X", "sun_blind"]]


func after_each() -> void:
	tree.paused = false


func _pause() -> CanvasLayer:
	var bus := KeyBus.new()
	bus.add_to_group("bus")
	add_to_tree(bus)
	return add_to_tree(PAUSE.new())


func _press(code: Key) -> void:
	for down in [true, false]:
		var e := InputEventKey.new()
		e.keycode = code
		e.physical_keycode = code
		e.pressed = down
		Input.parse_input_event(e)
	Input.flush_buffered_events()
	await tree.process_frame


func _texts(node: Node) -> Array:
	return node.find_children("*", "Label", true, false).map(func(l: Label) -> String: return l.text)


func test_f1_opens_and_closes() -> void:
	var p := _pause()
	await _press(KEY_F1)
	assert_true(p.visible and p.stack.top_screen() is HelpScreen)
	assert_true(tree.paused, "the bus does not roll on meanwhile")
	await _press(KEY_F1)
	assert_false(p.visible, "back to driving, not to the pause menu")
	assert_false(tree.paused)


func test_esc_closes_the_help_only() -> void:
	var p := _pause()
	await _press(KEY_F1)
	await _press(KEY_ESCAPE)
	assert_false(p.visible)
	assert_false(tree.paused)
	assert_eq(p.stack.depth(), 1)
	await _press(KEY_ESCAPE)
	assert_true(p.visible and p.stack.top_screen() == p.pause_screen, "the next Esc pauses as ever")


func test_from_the_pause_menu_back_leads_there() -> void:
	var p := _pause()
	await _press(KEY_ESCAPE)
	var entry: Button = p.pause_screen.entries.get_children().filter(func(b: Button) -> bool: return b.text == "Hilfe")[0]
	entry.pressed.emit()
	assert_true(p.stack.top_screen() is HelpScreen)
	await _press(KEY_ESCAPE)
	assert_true(p.visible and p.stack.top_screen() == p.pause_screen)


func test_shows_every_key_and_the_bus_switches() -> void:
	var p := _pause()
	await _press(KEY_F1)
	var texts := _texts(p.stack.top_screen().content)
	for t in ["Fahren", "Türen und Haltestelle", "Kamera", "Flugmodus", "Zeit", "Anzeige", "Türen", "Haltewunsch", "Sun Blind",
			"F1", "F2", "F3", "F4", "F6  F7", "F8", "Kreuz oben"]:
		assert_true(t in texts, t)
	assert_eq(HelpScreen.switch_rows(null).size(), 1, "a bus without switches says so")


func _shown(size: Vector2i) -> Array:
	var view := SubViewport.new()
	view.size = size
	var stack := MenuStack.new()
	view.add_child(stack)
	add_to_tree(view)
	var s := HelpScreen.new()
	var bus := KeyBus.new()
	s.bus = bus
	stack.push(s)
	bus.free()
	for i in 3:
		await tree.process_frame
	return [view, s.scroll]


func test_it_fits_without_scrolling() -> void:
	var scroll: ScrollContainer = (await _shown(Vector2i(1280, 720)))[1]
	assert_true(scroll.get_child(0).size.y <= scroll.size.y, "%s in %s" % [scroll.get_child(0).size, scroll.size])
	assert_true(scroll.get_child(0).size.x <= scroll.size.x)


func test_down_scrolls_to_the_end_in_a_small_window() -> void:
	var shown: Array = await _shown(Vector2i(1152, 648))
	var scroll: ScrollContainer = shown[1]
	assert_true(scroll.get_child(0).size.x <= scroll.size.x, "nothing is cut off at the side")
	var rest: float = scroll.get_child(0).size.y - scroll.size.y
	for i in ceili(rest / HelpScreen.SCROLL_STEP):
		var e := InputEventAction.new()
		e.action = "ui_down"
		e.pressed = true
		shown[0].push_input(e)
	await tree.process_frame
	assert_true(scroll.scroll_vertical >= rest - 1.0, "%d of %.0f px" % [scroll.scroll_vertical, rest])
