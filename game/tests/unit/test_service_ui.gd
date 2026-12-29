extends "res://tests/framework/test_case.gd"
## The service panel of the HUD, the summary screen and leaving a run from the pause menu
## (ADR 0020 §1).

const PAUSE := preload("res://menu/pause_menu.gd")
const RunSummaryScreen := preload("res://menu/run_summary_screen.gd")
const S := StopService.State


class KeyBus:
	extends Node3D
	var keys := []
	var door := 0.0

	func door_position(_name: String) -> float:
		return door

	func switch_key_help() -> Array:
		return keys

	func get_speed() -> float:
		return 0.0


func after_each() -> void:
	tree.paused = false
	game().settings.service_realism = "normal"


func _report(level := "normal", timetable := true) -> RunReport:
	var r := RunReport.new()
	r.ref = "38"
	r.towards = "Jäger im Tal"
	r.level = level
	r.timetable = timetable
	r.complete = true
	var at := 7.0 * 3600.0
	for spec in [["Rudolfstraße", S.SERVED, 10.0], ["Biegung", S.MISSED, NAN], ["Karlhof", S.PASSED, NAN], ["Jäger im Tal", S.SERVED, 300.0]]:
		r.add_stop(spec[0], at if timetable else NAN)
		var s: Dictionary = r.stops[-1]
		s.state = spec[1]
		if spec[1] == S.SERVED:
			s.arrival = at - 20.0
			s.departure = at + spec[2]
			s.deviation = spec[2] if timetable else NAN
			s.boarded = 3
			s.alighted = 1
		at += 120.0
	r.comfort_events = 2
	return r


func _service() -> PassengerService:
	var s := PassengerService.new()
	s.stops = StopService.new(4)
	s.flow = PassengerFlow.new(1, [1, 2, 3, 4], PackedFloat32Array(), "2026-12-29", 7)
	s.report = _report()
	s.stops.states.assign(s.report.stops.map(func(e: Dictionary) -> int: return e.state))
	s._bus = KeyBus.new()
	s._exchange = PassengerExchange.new(s.flow)
	s.add_child(s._bus)
	return s


func test_panel_texts() -> void:
	assert_eq(ServicePanel.where_text("350 m", 7.0 * 3600.0, false), "350 m · 07:00")
	assert_eq(ServicePanel.where_text("", 7.0 * 3600.0, true), "Abfahrt 07:00")
	assert_eq(ServicePanel.where_text("12 m", NAN, false), "12 m", "no timetable")
	assert_eq(ServicePanel.where_text("", NAN, true), "")
	assert_eq(ServicePanel.distance_text(347.0), "350 m")
	assert_eq(ServicePanel.distance_text(12.4), "12 m")
	assert_eq(ServicePanel.place_text(12.4, false), "12 m")
	assert_eq(ServicePanel.place_text(3.0, true), "erreicht")
	assert_eq(ServicePanel.place_text(-11.3, true), "erreicht", "never a negative distance")
	assert_eq(ServicePanel.place_text(-11.3, false), "schon vorbei")
	assert_eq(ServicePanel.place_text(NAN, false), "")
	assert_eq(ServicePanel.distance_text(1240.0), "1,2 km")
	assert_eq(ServicePanel.deviation_color(NAN), UiStyle.MUTED)
	assert_eq(ServicePanel.deviation_color(60.0), UiStyle.STOP_GREEN)
	assert_eq(ServicePanel.deviation_color(-60.0), UiStyle.WARN, "early is worse than late")
	assert_eq(ServicePanel.deviation_color(400.0), UiStyle.AMBER)


func test_waiting_for_the_departure_is_not_early() -> void:
	assert_eq(ServicePanel.shown_color(-40.0, true), UiStyle.MUTED, "at the stop there is still time")
	assert_eq(ServicePanel.shown_color(-40.0, false), UiStyle.WARN)
	assert_eq(ServicePanel.shown_color(400.0, true), UiStyle.AMBER, "late is late")


func test_panel_shrinks_without_its_hint() -> void:
	var service := _service()
	service.stops.states.fill(S.AHEAD)
	service._variant = {"stops": [0, 1, 2, 3]}
	for name in ["Rudolfstraße", "Biegung", "Karlhof", "Jäger im Tal"]:
		service._stop_table.append({"name": name})
	service.timetable = Timetable.new(PackedInt32Array(), 4, 0.0)
	var panel: ServicePanel = add_to_tree(ServicePanel.new())
	panel.set_process(false)
	panel.visible = true
	service.door_hint = "open"
	panel.refresh(service)
	await tree.process_frame
	var tall := panel.size.y
	panel.position = Vector2(16, 200)  # the HUD does this every frame; it pins the size
	service.door_hint = ""
	panel.refresh(service)
	await tree.process_frame
	await tree.process_frame
	assert_true(panel.size.y < tall, "%.0f < %.0f" % [panel.size.y, tall])
	service.free()


func test_door_key() -> void:
	var bus: KeyBus = add_to_tree(KeyBus.new())
	assert_eq(ServicePanel.door_key(bus), "")
	bus.keys = [["K", "kneel"], ["O", "door_front"], ["P", "door_rear"]]
	assert_eq(ServicePanel.door_key(bus), "O")
	assert_eq(ServicePanel.door_key(null), "")


func test_summary_of_a_scored_run() -> void:
	var r := _report()
	var screen := RunSummaryScreen.new()
	screen.report = r
	screen.action_text = "Hauptmenü"
	var resumed := [false]
	screen.drive_on = func() -> void: resumed[0] = true
	var stack: MenuStack = add_to_tree(MenuStack.new())
	stack.push(MenuScreen.new())
	stack.push(screen)
	assert_eq(screen.score_label.text, "%d von 100 Punkten" % r.score())
	assert_true(["Ausgelassene Haltestellen", "−10 Punkte"] in RunSummaryScreen.total_rows(r))
	assert_true(["Verspätung", "−4 Punkte"] in RunSummaryScreen.total_rows(r), "2 minutes beyond the band")
	assert_eq(screen.table.columns, 8)
	r.comfort_events = 1
	assert_true(["Fahrkomfort", "−1 Punkt"] in RunSummaryScreen.total_rows(r))
	var row := screen.table.get_root().get_first_child()
	assert_eq(range(8).map(func(c: int) -> String: return row.get_text(c)),
		["Rudolfstraße", "07:00", "06:59", "07:00", "+0:10", "3", "1", "bedient"])
	row = row.get_next()
	assert_eq([row.get_text(3), row.get_text(5), row.get_text(7)], ["", "", "ausgelassen"])
	screen.go_back()
	assert_true(resumed[0], "back = drive on")


func test_summary_without_points() -> void:
	var screen := RunSummaryScreen.new()
	screen.report = _report("normal", false)
	screen.action_text = "Hauptmenü"
	var stack: MenuStack = add_to_tree(MenuStack.new())
	stack.push(screen)
	assert_eq(screen.score_label.text, "Ohne Wertung")
	assert_eq(screen.table.columns, 6, "no scheduled times, no deviation")
	assert_true(screen.status_label.text.contains("keinen Fahrplan"))
	assert_true(RunSummaryScreen.status_text(_report("easy"), true).contains("Einfach"))
	assert_false(RunSummaryScreen.total_rows(_report("easy")).any(func(row: Array) -> bool: return row[0] == "Unsanft gefahren"))


func test_leaving_a_run_shows_its_report_first() -> void:
	var pause: CanvasLayer = add_to_tree(PAUSE.new())
	var service := _service()
	pause._service = service
	var left := [0]
	var go := func() -> void: left[0] += 1
	pause.open()
	pause.leave("Beenden", go)
	assert_eq(left[0], 0)
	var screen: MenuScreen = pause.stack.top_screen()
	assert_eq(screen.primary_button.text, "Beenden")
	screen.go_back()
	assert_true(pause.stack.top_screen() == pause.pause_screen)
	assert_false(service.finished, "back: the run goes on")
	DirAccess.remove_absolute(RunReport.PATH)  # other tests may have filled it to its limit
	pause.leave("Beenden", go)
	pause.stack.top_screen().primary_button.pressed.emit()
	assert_eq([left[0], service.finished, service.report.complete], [1, true, false])
	assert_eq(RunReport.load_runs().size(), 1)
	assert_false(RunReport.load_runs()[-1].complete)
	pause.leave("Hauptmenü", go)
	assert_eq(left[0], 2, "the run is over: no second report")
	service.free()


func test_leaving_before_the_first_stop() -> void:
	var pause: CanvasLayer = add_to_tree(PAUSE.new())
	var service := _service()
	service.stops.states.fill(S.AHEAD)
	pause._service = service
	var left := [0]
	pause.leave("Beenden", func() -> void: left[0] += 1)
	assert_eq(left[0], 1, "nothing to report")
	service.free()


func test_summary_opens_once_the_bus_stands() -> void:
	var pause: CanvasLayer = add_to_tree(PAUSE.new())
	pause._service = _service()
	pause._finished = _report()
	pause._process(0.5)
	assert_false(pause.visible, "a moment to see the doors close")
	pause._process(0.6)
	assert_true(pause.visible and tree.paused)
	assert_eq(pause.stack.top_screen().title, "Fahrt beendet")
	pause.stack.top_screen().go_back()
	assert_false(pause.visible or tree.paused, "drives on, not into the pause menu")
	pause._service.free()


func test_the_end_of_a_run_saves_it_and_leaving_at_once_still_shows_it() -> void:
	var pause: CanvasLayer = add_to_tree(PAUSE.new())
	var service := _service()
	pause._service = service
	service.finished = true
	DirAccess.remove_absolute(RunReport.PATH)
	pause._on_run_finished(_report())
	assert_eq([RunReport.load_runs().size(), pause._finished], [0, null], "a tool run saves and shows nothing")
	game()._tool_run = false
	pause._on_run_finished(_report())
	game()._tool_run = true
	assert_eq(RunReport.load_runs().size(), 1)
	var left := [0]
	pause.open()
	pause.leave("Beenden", func() -> void: left[0] += 1)
	assert_eq(left[0], 0, "the summary first")
	var screen: MenuScreen = pause.stack.top_screen()
	assert_eq([screen.title, screen.primary_button.text], ["Fahrt beendet", "Beenden"])
	screen.primary_button.pressed.emit()
	assert_eq([left[0], RunReport.load_runs().size()], [1, 1], "not saved twice")
	screen.go_back()
	assert_false(pause.visible)
	pause._process(10.0)
	assert_false(pause.visible, "shown once")
	service.free()


func _key(code: Key) -> void:
	for down in [true, false]:
		var e := InputEventKey.new()
		e.keycode = code
		e.physical_keycode = code
		e.pressed = down
		tree.root.push_input(e)


func _press(action: String) -> void:
	for down in [true, false]:
		var e := InputEventAction.new()
		e.action = action
		e.pressed = down
		tree.root.push_input(e)
	await tree.process_frame


## The summary opens by itself while the driver still works the bus: Space is the parking brake there.
func test_a_drive_key_does_not_leave_the_summary() -> void:
	var pause: CanvasLayer = add_to_tree(PAUSE.new())
	pause._finished = _report()
	var left := [0]
	pause.open()
	pause._show_summary("Hauptmenü", func() -> void: left[0] += 1)
	await tree.process_frame
	await tree.process_frame
	_key(KEY_SPACE)
	await _press("ui_accept")
	assert_eq(left[0], 0)
	assert_eq(pause.stack.top_screen().title, "Fahrt beendet", "still there")
	for k in 6:  # past the last row the focus goes on to the button (keyboard and gamepad)
		await _press("ui_down")
	assert_true(tree.root.gui_get_focus_owner() == pause.stack.top_screen().primary_button)
	_key(KEY_SPACE)  # the arrows are drive keys too and may have brought the focus here
	await tree.process_frame
	assert_eq(left[0], 0, "Space never leaves")
	_key(KEY_ENTER)
	await tree.process_frame
	assert_eq(left[0], 1)


func test_doors_closed_too_soon_ask_for_the_doors() -> void:
	var service := _service()
	service.timetable = Timetable.new(PackedInt32Array(), 4, 0.0)
	service.stops.at_stop = 0
	service.flow._waiting[0] = [1]
	service._exchange.begin(0)
	service._rules = ServiceLevel.rules("normal")
	var panel: ServicePanel = add_to_tree(ServicePanel.new())
	panel.set_process(false)
	panel.bus = service._bus
	service._bus.keys = [["O", "doors"]]
	assert_false(service.exchange_finished())
	assert_eq(panel._hint_text(service), "Türen öffnen: Taste O")
	service._doors = [{"name": "door.1"}]
	service._bus.door = 0.5
	assert_eq(panel._hint_text(service), "Fahrgäste steigen ein und aus …")
	service.free()


func test_level_in_the_settings() -> void:
	var stack: MenuStack = add_to_tree(MenuStack.new())
	var screen: MenuScreen = preload("res://menu/settings_screen.gd").new()
	screen.show_mods = false
	stack.push(screen)
	screen.show_category("service")
	var level: OptionButton = screen._rows.service_realism
	assert_eq(level.text, "Normal", "the default")
	level.select(0)
	level.item_selected.emit(0)
	assert_eq(game().settings.service_realism, "easy")
	assert_true(screen._rows.service_hint.text.contains("keine Punkte"))


func test_arrow_directions() -> void:
	var K := RouteGuide.Kind
	assert_near(TurnArrow.shown_angle(K.TURN, deg_to_rad(97.0)), PI / 2.0, 0.001)
	assert_near(TurnArrow.shown_angle(K.TURN, deg_to_rad(-58.0)), -PI / 4.0, 0.001)
	assert_near(TurnArrow.shown_angle(K.TURN, deg_to_rad(20.0)), PI / 4.0, 0.001, "a turn never looks like straight on")
	assert_near(TurnArrow.shown_angle(K.TURN, deg_to_rad(159.0)), PI, 0.001, "a loop to the right")
	assert_near(TurnArrow.shown_angle(K.TURN, deg_to_rad(-250.0)), -PI, 0.001, "a loop to the left")
	assert_near(TurnArrow.shown_angle(K.ROUNDABOUT, deg_to_rad(175.0)), -PI, 0.001, "around a roundabout: to the left")
	assert_near(TurnArrow.shown_angle(K.ROUNDABOUT, 0.0), 0.0, 0.001)
	assert_near(TurnArrow.shown_angle(K.OFF_ROUTE, deg_to_rad(33.0)), deg_to_rad(30.0), 0.001)


## Where the run starts the panel shows that stop, its departure and what to do, not the way to it.
func test_panel_at_the_start() -> void:
	var service := _service()
	service.stops.states.fill(S.AHEAD)
	service.stops.stop_m = PackedFloat32Array([0.0, 300.0, 600.0, 900.0])
	service.stops.placed = Vector2(11.0, 1.4)
	service._variant = {"stops": [0, 1, 2, 3]}
	for name in ["Pleschinger See", "Plesching", "Karlhof", "Riesenhof"]:
		service._stop_table.append({"name": name})
	service.timetable = Timetable.new(PackedInt32Array([0, 60, 120, 180]), 4, 36000.0)
	service.now = 36000.0
	service.flow._waiting[0] = [1]
	service.stops.demanded = service.flow.demanded
	service.stops.update(11.0, 1.4, 0.0, [], ["right"])
	var panel: ServicePanel = add_to_tree(ServicePanel.new())
	panel.set_process(false)
	panel.bus = service._bus
	service._bus.keys = [["O", "doors"]]
	panel.refresh(service)
	assert_eq([panel._caption.text, panel._stop.text], ["Haltestelle", "Pleschinger See"])
	assert_true(panel._where.text.begins_with("Abfahrt "), panel._where.text)
	assert_eq(panel._hint.text, "Türen öffnen: Taste O")
	service.stops.update(40.0, 0.0, 5.0, [], ["right"])
	assert_eq(service.next_stop, 1)
	panel.refresh(service)
	assert_eq([panel._caption.text, panel._stop.text, panel._hint.visible], ["Nächste Haltestelle", "Plesching", false])
	service.free()
