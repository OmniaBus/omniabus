class_name ServicePanel
extends PanelContainer
## HUD panel of a line drive (ADR 0020 §1): line, next stop, distance to its pole, scheduled time
## and deviation; at the stop what the driver waits for; on the left the next manoeuvre on the way there. Hidden while the scene has no `Service`.
## How many people wait is not shown: the driver has to look.

signal missed(stop: String)

const REFRESH := 0.2  # s
const WIDTH := 340.0
const GUIDANCE_WIDTH := 64.0
const WAY_HINTS := {RouteGuide.Kind.OFF_ROUTE: "Zurück zur Route", RouteGuide.Kind.WRONG_WAY: "Falsche Richtung: bitte wenden"}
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
var _guidance: VBoxContainer  # the way to the stop (setting `route_guidance`)
var _arrow := TurnArrow.new()
var _arrow_text: Label


func _init() -> void:
	theme = UiStyle.theme()
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_theme_stylebox_override("panel", UiStyle.hud_panel())
	var split := HBoxContainer.new()
	split.custom_minimum_size = Vector2(WIDTH, 0)
	split.add_theme_constant_override("separation", UiStyle.GAP)
	add_child(split)
	_guidance = VBoxContainer.new()
	_guidance.custom_minimum_size = Vector2(GUIDANCE_WIDTH, 0)
	_guidance.alignment = BoxContainer.ALIGNMENT_CENTER
	split.add_child(_guidance)
	_arrow.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_guidance.add_child(_arrow)
	_arrow_text = _label(_guidance, "")
	_arrow_text.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 2)
	split.add_child(box)
	_line = _label(box, "SmallLabel")
	_line.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_caption = _label(box, "MutedLabel")
	_stop = _label(box, "HeadingLabel")
	_stop.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	var row := HBoxContainer.new()
	box.add_child(row)
	_where = _label(row, "")
	_where.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_where.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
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
	var way: Dictionary = s.guidance() if Game.settings.route_guidance != "off" else {}
	_guidance.visible = not way.is_empty()
	if not way.is_empty():
		_arrow.show_guidance(way)
		_arrow_text.visible = is_finite(way.distance)
		if _arrow_text.visible:
			_arrow_text.text = distance_text(way.distance)
	_hint.text = _hint_text(s)
	if _hint.text.is_empty():
		_hint.text = WAY_HINTS.get(way.get("kind"), "")
	_hint.visible = not _hint.text.is_empty()
	reset_size.call_deferred()  # a container does not shrink by itself
	_where.get_parent().visible = not s.finished
	_stop.visible = not s.finished
	if s.finished:
		_caption.text = "Fahrt beendet"
		return
	var at := s.at_stop
	var i := at if at >= 0 else s.next_stop
	var here := at >= 0 or s.stops.at_start()
	_caption.text = "Haltestelle" if here else ("Endstation" if s.stops.is_last(i) else "Nächste Haltestelle")
	_stop.text = s.stop_name(i)
	var where := "" if here else place_text(s.stops.distance_to_next(), s.stops.in_zone(i))
	_where.text = where_text(where, s.scheduled(i), here and not s.stops.is_last(i))
	var dev := s.deviation()
	_deviation.text = Timetable.deviation_text(dev) if s.timetable.available() else "ohne Fahrplan"
	_deviation.add_theme_color_override("font_color", shown_color(dev, here))


## "350 m · 14:07"; at a stop "Abfahrt 14:07".
static func where_text(place: String, scheduled: float, departing: bool) -> String:
	var parts := PackedStringArray()
	if not place.is_empty():
		parts.append(place)
	if not is_nan(scheduled):
		parts.append(("Abfahrt %s" if departing else "%s") % Timetable.clock_text(scheduled))
	return " · ".join(parts)


## Where the next stop is: "" (unknown), the metres to its pole, at it (the doors may open here), or passed.
static func place_text(distance: float, in_zone: bool) -> String:
	if in_zone:
		return "erreicht"
	if not is_finite(distance):
		return ""
	return distance_text(distance) if distance >= 0.0 else "schon vorbei"


## Steps the driver can use: 1 m close to the pole, 10 m, then 50 m.
static func distance_text(m: float) -> String:
	if m >= 995.0:
		return ("%.1f km" % (m / 1000.0)).replace(".", ",")
	var step := 1.0 if m < 30.0 else (10.0 if m < 200.0 else 50.0)
	return "%d m" % roundi(snappedf(m, step))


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
		return _door_text(true) if s.stops.at_start() and s.flow.demanded(s.next_stop) and s.doors_shut() else ""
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
