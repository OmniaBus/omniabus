extends CanvasLayer
## Pause menu in the world: Esc (or gamepad Start) pauses; a MenuStack with the pause screen
## (continue / settings / help / main menu / quit) at its root. F1 opens and closes the help directly. Back on the root — the "Weiterfahren"
## button top left, Esc, gamepad B or Start — resumes.

const SUMMARY_WAIT := 5.0  # s: the summary comes at the latest this long after the run's end

const RunSummaryScreen := preload("res://menu/run_summary_screen.gd")
const HelpScreen := preload("res://menu/help_screen.gd")
const SettingsScreen := preload("res://menu/settings_screen.gd")

var stack: MenuStack
var pause_screen: MenuScreen
var _service: PassengerService
var _finished: RunReport  # its summary waits for the bus to stand
var _finished_t := 0.0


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
	pause_screen.add_entry("Hilfe", func() -> void: open_help())
	pause_screen.add_entry("Hauptmenü", leave.bind("Hauptmenü", Game.to_menu))
	pause_screen.add_entry("Beenden", leave.bind("Beenden", func() -> void: get_tree().quit()))
	stack.root_back.connect(resume)
	visible = false


func _unhandled_input(event: InputEvent) -> void:
	if not event.is_pressed() or event.is_echo():
		return
	var esc: bool = event is InputEventKey and event.physical_keycode == KEY_ESCAPE
	var start: bool = event is InputEventJoypadButton and event.button_index == JOY_BUTTON_START
	var help := _is_help_key(event)
	if not visible and (esc or start or help):
		if Game.loading_screen_shown():  # the world is not complete yet (or failed to load)
			get_viewport().set_input_as_handled()
			return
		open()
		if help:
			open_help(resume)
		get_viewport().set_input_as_handled()


static func _is_help_key(event: InputEvent) -> bool:
	return event is InputEventKey and event.pressed and not event.echo and event.physical_keycode == KEY_F1


## Start toggles: MenuStack only handles ui_cancel, so close on Start here (before _unhandled_input).
func _input(event: InputEvent) -> void:
	if visible and _is_help_key(event):
		if stack.top_screen() is HelpScreen:
			stack.go_back()
		elif stack.depth() == 1:
			open_help()
		get_viewport().set_input_as_handled()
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


func open_help(drive_on := Callable()) -> MenuScreen:
	var s := HelpScreen.new()
	s.drive_on = drive_on
	s.bus = get_tree().get_first_node_in_group("bus")
	return stack.push(s)


## Leaves the world. A run under way shows its report first: "Zurück" goes on driving, the primary
## action ends the run as incomplete and leaves.
func leave(action: String, go: Callable) -> void:
	if _finished:  # the run has just ended, its summary was still to come
		_show_summary(action, go)
		return
	if _service == null or _service.finished or not RunSummaryScreen.worth_showing(_service.current_report()):
		go.call()
		return
	var s := RunSummaryScreen.new()
	s.report = _service.current_report()
	s.action_text = action
	s.action = func() -> void:
		_service.abort()
		_save(_service.report)
		go.call()
	stack.push(s)


## The summary of the finished run (once); back drives on without a timetable.
func _show_summary(action: String, go: Callable) -> MenuScreen:
	var s := RunSummaryScreen.new()
	s.report = _finished
	s.action_text = action
	s.action = go
	s.drive_on = resume
	_finished = null
	return stack.push(s)


func _process(delta: float) -> void:
	if _service == null:
		_service = get_tree().get_first_node_in_group("service") as PassengerService
		if _service:
			_service.run_finished.connect(_on_run_finished)
	elif _finished and not get_tree().paused:
		_finished_t += delta
		var bus: Node = _service.bus()
		if _finished_t > SUMMARY_WAIT or (_finished_t > 1.0 and absf(bus.get_speed()) < StopService.STANDSTILL):
			open()
			_show_summary("Hauptmenü", Game.to_menu)


func _on_run_finished(report: RunReport) -> void:
	if report.complete and not Game.tool_run():
		_save(report)
		_finished = report
		_finished_t = 0.0


func _save(report: RunReport) -> void:
	report.save(int(Time.get_unix_time_from_system()))
