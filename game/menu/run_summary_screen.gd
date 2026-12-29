extends MenuScreen
## The report of one run (ADR 0020 §1): totals and score on the left, one row per stop on the right.
## After the last stop back means driving on (`drive_on`); from the pause menu of a run under way
## it is the usual "Zurück" and the primary action leaves.

const COLUMNS := ["Haltestelle", "Planm.", "An", "Ab", "Abw.", "Ein", "Aus", ""]
const WIDTHS := [200, 64, 64, 64, 72, 48, 48, 130]
const TIMETABLE_COLUMNS := [1, 4]
const STATES := {StopService.State.SERVED: "bedient", StopService.State.MISSED: "ausgelassen",
	StopService.State.PASSED: "kein Bedarf", StopService.State.UNAVAILABLE: "keine Kartendaten"}
const PENALTIES := {"late": "Verspätung", "early": "Zu frühe Abfahrten", "missed": "Ausgelassene Haltestellen",
	"doors": "Türen außerhalb der Haltestelle", "comfort": "Fahrkomfort"}

var report: RunReport
var action_text := ""
var action: Callable
var drive_on: Callable
var score_label: Label
var totals: GridContainer
var table: Tree


func _build() -> void:
	title = "Fahrt beendet" if drive_on.is_valid() else "Fahrt beenden?"
	if drive_on.is_valid():
		back_text = "Weiterfahren"
	var line := Label.new()
	line.theme_type_variation = "HeadingLabel"
	line.text = ("Linie %s  %s" % [report.ref, report.towards]).strip_edges()
	content.add_child(line)
	var split := HBoxContainer.new()
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	split.add_theme_constant_override("separation", 24)
	content.add_child(split)
	var left := VBoxContainer.new()
	left.custom_minimum_size = Vector2(340, 0)
	left.add_theme_constant_override("separation", UiStyle.GAP)
	split.add_child(left)
	score_label = Label.new()
	score_label.theme_type_variation = "TitleLabel"
	score_label.text = "%d von 100 Punkten" % report.score() if report.scored() else "Ohne Wertung"
	left.add_child(score_label)
	totals = GridContainer.new()
	totals.columns = 2
	totals.add_theme_constant_override("h_separation", 24)
	totals.add_theme_constant_override("v_separation", 6)
	left.add_child(totals)
	for row in total_rows(report):
		for k in 2:
			var l := Label.new()
			l.text = row[k]
			if k == 1:
				l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
				l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			totals.add_child(l)
	table = _table()
	split.add_child(table)
	set_status(status_text(report, drive_on.is_valid()))
	set_primary(action_text, action)


## After the last stop the screen opens by itself, maybe under the driver's keys: the focus is on the
## table then, where they do nothing …
func default_focus() -> Control:
	return table if drive_on.is_valid() else primary_button


## … and Space (parking brake, but also ui_accept) never presses a button: the arrows are drive keys
## too and may have moved the focus. Enter, gamepad A and the mouse work.
func _input(event: InputEvent) -> void:
	if drive_on.is_valid() and is_visible_in_tree() and event is InputEventKey and event.physical_keycode == KEY_SPACE:
		get_viewport().set_input_as_handled()


func go_back() -> void:
	if drive_on.is_valid():
		drive_on.call()
	else:
		super()


## Whether anything happened yet that is worth a report.
static func worth_showing(r: RunReport) -> bool:
	return r.count(StopService.State.SERVED) + r.count(StopService.State.MISSED) > 0


## [caption, value] per line of the totals: the facts, then what cost points.
static func total_rows(r: RunReport) -> Array:
	var rows := [["Fahrgäste", str(r.passengers())],
		["Haltestellen bedient", str(r.count(StopService.State.SERVED))],
		["Haltestellen ausgelassen", str(r.count(StopService.State.MISSED))],
		["Türen außerhalb geöffnet", str(r.doors_outside)]]
	if ServiceLevel.rules(r.level).comfort_long > 0.0:
		rows.append(["Unsanft gefahren", "%d×" % r.comfort_events])
	rows.append(["Realismus", ServiceLevel.LABELS[r.level]])
	if r.scored():
		var lost := r.penalties()
		for key: String in PENALTIES:
			var points := roundi(lost[key])
			if points > 0:
				rows.append([PENALTIES[key], "−%d %s" % [points, "Punkt" if points == 1 else "Punkte"]])
	return rows


static func status_text(r: RunReport, ended: bool) -> String:
	if not r.timetable:
		return "Diese Linie hat noch keinen Fahrplan, deshalb gibt es keine Punkte."
	if not r.scored():
		return "Auf „%s“ gibt es keine Punkte." % ServiceLevel.LABELS[r.level]
	return "" if ended else "Die Fahrt zählt als unvollständig."


## The cells of stop `s` (RunReport.stops entry).
static func stop_cells(r: RunReport, s: Dictionary) -> Array:
	var clock := func(t: float) -> String: return Timetable.clock_text(t + r.clock_offset)
	var served: bool = s.state == StopService.State.SERVED
	return [s.name, clock.call(s.scheduled), clock.call(s.arrival), clock.call(s.departure),
		Timetable.deviation_text(s.deviation), str(s.boarded) if served else "", str(s.alighted) if served else "",
		"nicht bedient" if s.state == StopService.State.PASSED and s.demanded else STATES.get(s.state, "nicht erreicht")]


func _table() -> Tree:
	var t := Tree.new()
	t.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	t.hide_root = true
	t.select_mode = Tree.SELECT_ROW
	t.add_theme_constant_override("inner_item_margin_right", 8)
	t.add_theme_constant_override("inner_item_margin_left", 8)
	var shown := range(COLUMNS.size()).filter(func(c: int) -> bool: return report.timetable or not c in TIMETABLE_COLUMNS)
	t.columns = shown.size()
	t.column_titles_visible = true
	for k in shown.size():
		t.set_column_title(k, COLUMNS[shown[k]])
		t.set_column_title_alignment(k, _alignment(shown[k]))
		t.set_column_custom_minimum_width(k, WIDTHS[shown[k]])
		t.set_column_expand(k, shown[k] == 0)
	var root := t.create_item()
	for s in report.stops:
		var item := t.create_item(root)
		var cells := stop_cells(report, s)
		for k in shown.size():
			item.set_text(k, cells[shown[k]])
			item.set_text_alignment(k, _alignment(shown[k]))
			if shown[k] == 4 and not is_nan(s.deviation):
				item.set_custom_color(k, ServicePanel.deviation_color(s.deviation))
		if s.state == StopService.State.MISSED:
			item.set_custom_color(shown.size() - 1, UiStyle.WARN)
	return t


static func _alignment(column: int) -> HorizontalAlignment:
	return HORIZONTAL_ALIGNMENT_LEFT if column in [0, COLUMNS.size() - 1] else HORIZONTAL_ALIGNMENT_RIGHT
