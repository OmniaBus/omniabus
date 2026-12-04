class_name MenuStack
extends Control
## Navigation controller of the menus (docs/ui/menu-guidelines.md): a stack of MenuScreens of
## which only the top one is shown. push() opens a screen, pop() returns to the one below and
## gives the focus back to the control that had it. Esc and gamepad B (action ui_cancel) go back
## everywhere; an open dropdown or popup closes first (it gets the event before us).
##
## On the root screen "back" emits `root_back` instead (the pause menu resumes the drive; the main
## menu ignores it).

signal screen_changed(screen: MenuScreen)
## Back on the root screen (nothing to pop).
signal root_back

var _screens: Array[MenuScreen] = []
var _focus: Array = []  # per covered screen: the control that had the focus (or null)
var _show_pending := false  # the top screen changed while the stack was out of the tree
var _active: MenuScreen  # the screen that got on_shown() and not yet on_hidden()


func _init() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	theme = UiStyle.theme()
	focus_mode = Control.FOCUS_NONE


## Shows `screen` on top. Returns it (for chaining).
func push(screen: MenuScreen) -> MenuScreen:
	var top := top_screen()
	if top != null:
		var owner_ := get_viewport().gui_get_focus_owner() if is_inside_tree() else null
		_focus.append(owner_ if owner_ != null and top.is_ancestor_of(owner_) else null)
		top.visible = false
		if top == _active:
			_hide_active()
	screen.stack = self
	if not screen.back_requested.is_connected(_on_back_requested):
		screen.back_requested.connect(_on_back_requested)
	_screens.append(screen)
	if screen.get_parent() == null:
		add_child(screen)
	screen.visible = true
	_shown(screen, null)
	return screen


## Closes the top screen and returns to the one below. The root screen is never popped.
func pop() -> void:
	if _screens.size() < 2:
		return
	var screen: MenuScreen = _screens.pop_back()
	screen.visible = false
	if screen == _active:
		_hide_active()
	remove_child(screen)
	screen.back_requested.disconnect(_on_back_requested)
	if screen.free_on_pop:
		screen.queue_free()
	var top := top_screen()
	top.visible = true
	_shown(top, _focus.pop_back())


## Pops until `screen` is on top (it must be on the stack).
func pop_to(screen: MenuScreen) -> void:
	while _screens.size() > 1 and top_screen() != screen:
		pop()


## Pops everything above the root screen.
func pop_to_root() -> void:
	while _screens.size() > 1:
		pop()


## Back as if the player pressed Esc: asks the top screen (it may refuse while busy).
func go_back() -> void:
	var top := top_screen()
	if top != null:
		top.go_back()


func top_screen() -> MenuScreen:
	return _screens.back() if not _screens.is_empty() else null


func depth() -> int:
	return _screens.size()


func screens() -> Array[MenuScreen]:
	return _screens.duplicate()


## Screens pushed while the stack was out of the tree are built only when it enters (their
## _ready): show the top one after that, so on_shown() never runs before _build(). Every time the
## stack (re-)enters the tree, not only on the first _ready.
func _show_pending_screen() -> void:
	if _show_pending and is_inside_tree() and top_screen() != null:
		_show_pending = false
		_shown(top_screen(), null)


## Shown again (e.g. the pause menu opens): focus the top screen.
func _notification(what: int) -> void:
	if what == NOTIFICATION_ENTER_TREE and _show_pending:
		_show_pending_screen.call_deferred()  # after the children's _ready
	elif what == NOTIFICATION_VISIBILITY_CHANGED and is_inside_tree() and is_visible_in_tree() and top_screen() != null:
		_focus_later.call_deferred(top_screen(), null)


## Only the top screen's back button is visible, so a request always means the top screen.
func _on_back_requested() -> void:
	if _screens.size() == 1:
		root_back.emit()
	else:
		pop()


## on_shown() pairs with on_hidden(): only a screen that was shown gets hidden, whether the stack
## is in the tree or not. Out of the tree the show waits for NOTIFICATION_ENTER_TREE.
func _shown(screen: MenuScreen, focus: Variant) -> void:
	if not is_inside_tree():
		_show_pending = true
		return
	_show_pending = false
	if _active != screen:
		if _active != null:
			_hide_active()
		_active = screen
		screen.on_shown()
		if _active != screen:
			return  # on_shown() pushed or popped: that call announced and focused the new top
		screen_changed.emit(screen)
	_focus_later.call_deferred(screen, focus)


func _hide_active() -> void:
	var screen := _active
	_active = null
	screen.on_hidden()


## Deferred: the screen's controls are laid out and visible only after this frame's changes.
func _focus_later(screen: MenuScreen, focus: Variant) -> void:
	if screen != top_screen() or not is_visible_in_tree():
		return
	var target: Control = focus if is_instance_valid(focus) and (focus as Control).is_visible_in_tree() else null
	if target == null:
		target = screen.default_focus()
	if target != null:
		target.grab_focus()


func _input(event: InputEvent) -> void:
	if not is_visible_in_tree() or _screens.is_empty():
		return
	if event.is_echo() or not event.is_pressed():
		return
	# In _input rather than _unhandled_input: a focused LineEdit would swallow Esc otherwise.
	if event.is_action("ui_cancel", true):
		get_viewport().set_input_as_handled()
		go_back()


## Makes the menus usable with a gamepad: A confirms (ui_accept), B goes back (ui_cancel).
## Godot maps neither by default. Called once by the Game autoload.
static func ensure_gamepad_actions() -> void:
	for spec in [["ui_accept", JOY_BUTTON_A], ["ui_cancel", JOY_BUTTON_B]]:
		var has := false
		for e in InputMap.action_get_events(spec[0]):
			if e is InputEventJoypadButton and e.button_index == spec[1]:
				has = true
		if not has:
			var ev := InputEventJoypadButton.new()
			ev.button_index = spec[1]
			ev.device = -1  # all devices
			InputMap.action_add_event(spec[0], ev)
