class_name ServicePanel
extends PanelContainer
## HUD panel of a line drive (ADR 0020 §1): line, next stop, distance to its pole, scheduled time
## and deviation; at the stop what the driver waits for. Hidden while the scene has no `Service`.
## How many people wait is not shown: the driver has to look.

signal missed(stop: String)

const REFRESH := 0.2  # s
const WIDTH := 320.0
const EARLY := UiStyle.WARN
const LATE := UiStyle.AMBER

var bus: Node
var hidden_by_fly_mode := false
var _service: PassengerService
var _t := 0.0
var _line: Label
var _caption: Label
var _stop: Label
var _where: Label
var _deviation: Label
var _hint: Label


func _init() -> void:
	theme = UiStyle.theme()
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	var style := StyleBoxFlat.new()
	style.bg_color = Color(UiStyle.ASPHALT, 0.82)
	style.set_corner_radius_all(UiStyle.RADIUS)
	style.border_color = UiStyle.AMBER
	style.border_width_left = 3
	style.set_content_margin_all(UiStyle.GAP)
	add_theme_stylebox_override("panel", style)
	var box := VBoxContainer.new()
	box.custom_minimum_size = Vector2(WIDTH, 0)
	box.add_theme_constant_override("separation", 2)
	add_child(box)
	_line = _label(box, "SmallLabel")
	_caption = _label(box, "MutedLabel")
	_stop = _label(box, "HeadingLabel")
	_stop.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	var row := HBoxContainer.new()
	box.add_child(row)
	_where = _label(row, "")
	_where.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_deviation = _label(row, "")
	_hint = _label(box, "")
	_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint.add_theme_color_override("font_color", UiStyle.AMBER)
	visible = false


func _process(delta: float) -> void:
	_t -= delta
	if _t > 0.0:
		return
	_t = REFRESH
	if _service == null:
		_service = get_tree().get_first_node_in_group("service") as PassengerService
		if _service:
			_service.stop_missed.connect(func(i: int) -> void: missed.emit(_service.stop_name(i)))
	visible = _service != null and _service.flow != null and not hidden_by_fly_mode
	if visible:
		refresh(_service)


func refresh(s: PassengerService) -> void:
	_line.text = ("%s  %s" % [s.report.ref, s.report.towards]).strip_edges()
	_hint.text = _hint_text(s)
	_hint.visible = not _hint.text.is_empty()
	reset_size.call_deferred()  # a container does not shrink by itself
	_where.get_parent().visible = not s.finished
	_stop.visible = not s.finished
	if s.finished:
		_caption.text = "Fahrt beendet"
		return
	var at := s.at_stop
	var i := at if at >= 0 else s.next_stop
	_caption.text = "Haltestelle" if at >= 0 else ("Endstation" if s.stops.is_last(i) else "Nächste Haltestelle")
	_stop.text = s.stop_name(i)
	_where.text = where_text(NAN if at >= 0 else s.stops.distance_to_next(), s.scheduled(i), at >= 0 and not s.stops.is_last(i))
	var dev := s.deviation()
	_deviation.text = Timetable.deviation_text(dev) if s.timetable.available() else "ohne Fahrplan"
	_deviation.add_theme_color_override("font_color", shown_color(dev, at >= 0))


## "350 m · 14:07"; at a stop "Abfahrt 14:07".
static func where_text(distance: float, scheduled: float, departing: bool) -> String:
	var parts := PackedStringArray()
	if is_finite(distance):
		parts.append(distance_text(distance))
	if not is_nan(scheduled):
		parts.append(("Abfahrt %s" if departing else "%s") % Timetable.clock_text(scheduled))
	return " · ".join(parts)


## Steps the driver can use: 1 m close to the pole, 10 m, then 50 m. Past the pole negative.
static func distance_text(m: float) -> String:
	if m >= 995.0:
		return ("%.1f km" % (m / 1000.0)).replace(".", ",")
	var step := 1.0 if absf(m) < 30.0 else (10.0 if absf(m) < 200.0 else 50.0)
	return ("%d m" % roundi(snappedf(m, step))).replace("-", "−")


static func deviation_color(dev: float) -> Color:
	if is_nan(dev):
		return UiStyle.MUTED
	var beyond := Timetable.beyond_band(dev)
	return LATE if beyond > 0.0 else (EARLY if beyond < 0.0 else UiStyle.STOP_GREEN)


## At a stop there is still time until the departure: no warning for being early.
static func shown_color(dev: float, at_stop: bool) -> Color:
	return UiStyle.MUTED if at_stop and dev < 0.0 else deviation_color(dev)


func _hint_text(s: PassengerService) -> String:
	if s.finished:
		return ""
	if not s.door_hint.is_empty():
		return _door_text(s.door_hint == "open")
	if s.at_stop < 0:
		return ""
	if not s.exchange_finished():
		if s.doors_shut() and not s.auto_doors():  # closed too soon
			return _door_text(true)
		return "Fahrgäste steigen ein und aus …"
	if s.timetable.available() and s.now < s.timetable.scheduled(s.at_stop):
		return "Abfahrt abwarten"
	return "Bereit zur Abfahrt"


func _door_text(open: bool) -> String:
	var key := door_key(bus)
	return "Türen %s%s" % ["öffnen" if open else "schließen", ": Taste " + key if not key.is_empty() else ""]


## The key of the bus package's door switch, "" if it has none.
static func door_key(b: Node) -> String:
	if b == null or not b.has_method("switch_key_help"):
		return ""
	for entry: Array in b.switch_key_help():
		if str(entry[1]).begins_with("door"):
			return entry[0]
	return ""


func _label(parent: Control, variation: String) -> Label:
	var l := Label.new()
	l.theme_type_variation = variation
	parent.add_child(l)
	return l
