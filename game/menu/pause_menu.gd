extends CanvasLayer
## Pause menu in the world: Esc (or gamepad Start) pauses; a MenuStack with the pause screen
## (continue / settings / main menu / quit) at its root. Back on the root — the "Weiterfahren"
## button top left, Esc, gamepad B or Start — resumes.

const SettingsScreen := preload("res://menu/settings_screen.gd")

var stack: MenuStack
var pause_screen: MenuScreen


class PauseScreen:
	extends MenuScreen

	var entries: VBoxContainer

	func _init() -> void:
		back_text = "Weiterfahren"
		background_alpha = 0.88  # the paused world shows through, the HUD text does not

	func _build() -> void:
		title = "Pause"
		entries = VBoxContainer.new()
		entries.custom_minimum_size = Vector2(420, 0)
		entries.add_theme_constant_override("separation", 4)
		content.add_child(entries)
		set_status("Esc oder B: weiterfahren")

	func add_entry(text: String, action: Callable) -> Button:
		var b := Button.new()
		b.text = text
		b.theme_type_variation = "MenuEntry"
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.custom_minimum_size = Vector2(0, 52)
		b.pressed.connect(action)
		entries.add_child(b)
		return b


func _ready() -> void:
	layer = 50
	process_mode = Node.PROCESS_MODE_ALWAYS
	stack = MenuStack.new()
	add_child(stack)
	pause_screen = PauseScreen.new()
	stack.push(pause_screen)
	pause_screen.add_entry("Weiterfahren", resume)
	pause_screen.add_entry("Einstellungen", open_settings)
	pause_screen.add_entry("Hauptmenü", func(): Game.to_menu())
	pause_screen.add_entry("Beenden", func(): get_tree().quit())
	stack.root_back.connect(resume)
	visible = false


func _unhandled_input(event: InputEvent) -> void:
	if not event.is_pressed() or event.is_echo():
		return
	var esc: bool = event is InputEventKey and event.physical_keycode == KEY_ESCAPE
	var start: bool = event is InputEventJoypadButton and event.button_index == JOY_BUTTON_START
	if not visible and (esc or start):
		if Game.loading_screen_shown():  # the world is not complete yet (or failed to load)
			get_viewport().set_input_as_handled()
			return
		open()
		get_viewport().set_input_as_handled()


## Start toggles: MenuStack only handles ui_cancel, so close on Start here (before _unhandled_input).
func _input(event: InputEvent) -> void:
	if visible and event is InputEventJoypadButton and event.pressed and event.button_index == JOY_BUTTON_START:
		resume()
		get_viewport().set_input_as_handled()


func open() -> void:
	stack.pop_to_root()
	visible = true
	get_tree().paused = true
	pause_screen.entries.get_child(0).grab_focus.call_deferred()


func resume() -> void:
	stack.pop_to_root()
	visible = false
	get_tree().paused = false


func open_settings() -> MenuScreen:
	var s := SettingsScreen.new()
	s.show_mods = false
	return stack.push(s)
