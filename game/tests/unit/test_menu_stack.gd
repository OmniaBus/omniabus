extends "res://tests/framework/test_case.gd"
## Menu navigation framework (menu/ui/menu_stack.gd, menu_screen.gd): push/pop, Esc and gamepad
## B go back, focus comes back, busy screens refuse to leave, the scaffold is the same everywhere.


class Probe:
	extends MenuScreen
	var shows := 0
	var hides := 0
	var busy := false
	var field: LineEdit
	var button: Button

	func _build() -> void:
		field = LineEdit.new()
		content.add_child(field)
		button = Button.new()
		button.text = "Weiter"
		content.add_child(button)
		set_primary("Los", func(): pass)

	func can_go_back() -> bool:
		return not busy

	func on_shown() -> void:
		shows += 1

	func on_hidden() -> void:
		hides += 1


func _stack() -> MenuStack:
	var s := MenuStack.new()
	add_to_tree(s)
	return s


func _screen(title := "A") -> Probe:
	var p := Probe.new()
	p.title = title
	return p


func _press(event: InputEvent) -> void:
	tree.root.push_input(event)
	await tree.process_frame


func _esc() -> InputEventKey:
	var e := InputEventKey.new()
	e.keycode = KEY_ESCAPE
	e.physical_keycode = KEY_ESCAPE
	e.pressed = true
	return e


func test_push_shows_only_the_top_screen() -> void:
	var s := _stack()
	var a := _screen("A")
	var b := _screen("B")
	s.push(a)
	s.push(b)
	assert_eq(s.depth(), 2)
	assert_false(a.visible, "covered screen hides")
	assert_true(b.visible)
	assert_eq(a.hides, 1)
	assert_eq(b.title_label.text, "B")
	s.pop()
	assert_eq(s.depth(), 1)
	assert_true(a.visible)
	assert_eq(a.shows, 2, "on_shown again after the pop")
	assert_true(b.is_queued_for_deletion(), "popped screen freed")


func test_root_is_never_popped_and_reports_back() -> void:
	var s := _stack()
	var a := _screen()
	s.push(a)
	var backs := [0]
	s.root_back.connect(func(): backs[0] += 1)
	s.pop()
	assert_eq(s.depth(), 1)
	a.back_button.pressed.emit()
	assert_eq(backs[0], 1, "back on the root emits root_back")
	assert_eq(s.depth(), 1)


func test_esc_goes_back_even_from_a_text_field() -> void:
	var s := _stack()
	s.push(_screen("A"))
	var b := s.push(_screen("B")) as Probe
	await tree.process_frame
	b.field.grab_focus()
	await _press(_esc())
	assert_eq(s.depth(), 1, "Esc popped B")


func test_gamepad_b_goes_back() -> void:
	MenuStack.ensure_gamepad_actions()
	var s := _stack()
	s.push(_screen("A"))
	s.push(_screen("B"))
	var e := InputEventJoypadButton.new()
	e.button_index = JOY_BUTTON_B
	e.pressed = true
	await _press(e)
	assert_eq(s.depth(), 1)
	assert_true(InputMap.action_get_events("ui_accept").any(func(x): return x is InputEventJoypadButton and x.button_index == JOY_BUTTON_A), "A confirms")


func test_busy_screen_refuses_to_leave() -> void:
	var s := _stack()
	s.push(_screen("A"))
	var b := s.push(_screen("B")) as Probe
	b.busy = true
	await _press(_esc())
	assert_eq(s.depth(), 2, "Esc refused while busy")
	b.back_button.pressed.emit()
	assert_eq(s.depth(), 2, "back button refused while busy")
	b.busy = false
	b.back_button.pressed.emit()
	assert_eq(s.depth(), 1)


func test_focus_returns_to_the_control_that_opened_the_screen() -> void:
	var s := _stack()
	var a := s.push(_screen("A")) as Probe
	await tree.process_frame
	assert_true(tree.root.gui_get_focus_owner() == a.field, "first focusable control focused")
	a.button.grab_focus()
	var b := s.push(_screen("B")) as Probe
	await tree.process_frame
	assert_true(tree.root.gui_get_focus_owner() == b.field)
	s.pop()
	await tree.process_frame
	assert_true(tree.root.gui_get_focus_owner() == a.button, "focus back on the opener")


func test_kept_screen_survives_the_pop() -> void:
	var s := _stack()
	s.push(_screen("A"))
	var b := _screen("B")
	b.free_on_pop = false
	s.push(b)
	s.pop()
	assert_false(b.is_queued_for_deletion())
	assert_true(b.get_parent() == null)
	s.push(b)
	assert_true(s.top_screen() == b, "pushed again")
	assert_eq(b.shows, 2)


func test_scaffold_back_top_left_primary_bottom_right() -> void:
	var s := _stack()
	s.set_anchors_preset(Control.PRESET_TOP_LEFT)
	s.size = Vector2(1152, 648)  # the default window; the headless root is only 64×64
	s.push(_screen("A"))
	var b := s.push(_screen("B")) as Probe
	await tree.process_frame
	var back := b.back_button.get_global_rect()
	var primary := b.primary_button.get_global_rect()
	var view := s.get_global_rect()
	assert_true(back.position.x < view.size.x * 0.2 and back.position.y < view.size.y * 0.2, "back top left: %s in %s" % [back, view])
	assert_true(primary.end.x > view.size.x * 0.8 and primary.end.y > view.size.y * 0.8, "primary bottom right: %s in %s" % [primary, view])
	assert_eq(b.back_button.text, "‹  Zurück")


func test_pop_to_root() -> void:
	var s := _stack()
	var a := _screen("A")
	s.push(a)
	s.push(_screen("B"))
	s.push(_screen("C"))
	s.pop_to_root()
	assert_true(s.top_screen() == a)
	assert_true(a.visible)


func test_esc_closes_an_open_dropdown_first() -> void:
	var s := _stack()
	s.push(_screen("A"))
	var b := s.push(_screen("B")) as Probe
	var ob := OptionButton.new()
	ob.add_item("eins")
	ob.add_item("zwei")
	b.content.add_child(ob)
	await tree.process_frame
	ob.show_popup()
	await tree.process_frame
	assert_true(ob.get_popup().visible, "dropdown open")
	await _press(_esc())
	assert_false(ob.get_popup().visible, "Esc closed the dropdown")
	assert_eq(s.depth(), 2, "and stayed on the screen")
	await _press(_esc())
	assert_eq(s.depth(), 1, "the next Esc goes back")


func test_disabled_back_blocks_esc_and_labels_update_live() -> void:
	var s := _stack()
	s.push(_screen("A"))
	var b := s.push(_screen("B")) as Probe
	b.set_back_enabled(false)
	await _press(_esc())
	assert_eq(s.depth(), 2, "Esc refused while the back button is disabled")
	b.set_back_enabled(true)
	b.back_text = "Abbrechen"
	assert_eq(b.back_button.text, "‹  Abbrechen", "back_text applies after the build")
	b.show_back = false
	assert_false(b.back_button.visible)
	await _press(_esc())
	assert_eq(s.depth(), 2, "no back button, no Esc back")
	b.show_back = true
	await _press(_esc())
	assert_eq(s.depth(), 1)


func test_push_before_the_stack_is_in_the_tree() -> void:
	var s := MenuStack.new()
	var a := _screen("A")
	s.push(a)
	assert_eq(a.shows, 0, "not shown before it is built")
	add_to_tree(s)
	await tree.process_frame
	assert_eq(a.shows, 1, "shown once the stack is in the tree")
	assert_true(a.field != null, "built before on_shown")
	await tree.process_frame
	assert_true(tree.root.gui_get_focus_owner() == a.field, "focused")


func test_focus_when_the_stack_becomes_visible() -> void:
	var s := _stack()
	var a := s.push(_screen("A")) as Probe
	await tree.process_frame
	s.visible = false
	a.field.release_focus()
	s.visible = true
	await tree.process_frame
	assert_true(tree.root.gui_get_focus_owner() == a.field)


func test_covered_screen_cannot_go_back() -> void:
	var s := _stack()
	var a := s.push(_screen("A")) as Probe
	s.push(_screen("B"))
	s.push(_screen("C"))
	a.go_back()
	assert_eq(s.depth(), 3, "covered screen's go_back ignored")


func test_two_pushes_out_of_the_tree_and_re_entering() -> void:
	var s := MenuStack.new()
	var a := _screen("A")
	var b := _screen("B")
	s.push(a)
	s.push(b)
	assert_eq(a.hides, 0, "A was never shown, so never hidden")
	add_to_tree(s)
	await tree.process_frame
	assert_eq(a.shows, 0, "covered A not shown")
	assert_eq(b.shows, 1)
	assert_eq(b.hides, 0)
	assert_true(b.field != null, "B built before on_shown")
	tree.root.remove_child(s)
	var c := _screen("C")
	s.push(c)
	assert_eq(b.hides, 1, "shown B is hidden even out of the tree")
	tree.root.add_child(s)
	await tree.process_frame
	assert_eq(c.shows, 1, "shown after re-entering the tree")
	assert_true(tree.root.gui_get_focus_owner() == c.field, "and focused")


func test_push_right_after_entering_the_tree_shows_once() -> void:
	var s := MenuStack.new()
	var a := _screen("A")
	s.push(a)
	add_to_tree(s)
	var b := _screen("B")
	s.push(b)  # same frame: the deferred show of A must not run any more
	var changes := [0]
	s.screen_changed.connect(func(_x): changes[0] += 1)
	await tree.process_frame
	assert_eq(a.shows, 0)
	assert_eq(a.hides, 0, "never shown, never hidden")
	assert_eq(b.shows, 1, "B shown once")
	assert_eq(changes[0], 0, "no second screen_changed")


func test_pop_out_of_the_tree_hides_the_shown_screen() -> void:
	var s := _stack()
	var a := s.push(_screen("A")) as Probe
	var b := s.push(_screen("B")) as Probe
	tree.root.remove_child(s)
	s.pop()
	assert_eq(b.hides, 1, "popped B hidden")
	assert_eq(a.shows, 1, "A waits for the tree")
	tree.root.add_child(s)
	await tree.process_frame
	assert_eq(a.shows, 2, "A shown again after re-entering")
	assert_eq(a.hides, 1)


class SelfPopping:
	extends MenuScreen

	func on_shown() -> void:
		stack.pop()  # e.g. a screen that finds nothing to show


func test_screen_that_pops_itself_in_on_shown() -> void:
	var s := _stack()
	var a := s.push(_screen("A")) as Probe
	var changes: Array = []
	s.screen_changed.connect(func(x): changes.append(x))
	s.push(SelfPopping.new())
	assert_true(s.top_screen() == a, "back on A")
	assert_eq(changes.size(), 1, "one screen_changed: %d" % changes.size())
	assert_true(changes.back() == a, "the last screen_changed names the top screen")
