extends CanvasLayer
## The driving screen (docs/ui/menu-guidelines.md, HUD): the bus (DriverPanel) and the line drive
## (ServicePanel) top left, notices in the middle, map data bottom right. F3 toggles a table of engine and wheel
## data. In fly mode (world/fly_mode.gd) it shows the ghost's speed and height instead. The keys are on
## the F1 screen (menu/help_screen.gd).

@export var bus_path: NodePath

const GearSelector := preload("res://bus/gear_selector.gd")
const NOTICE_WIDTH := 480.0  # px at most; less where the panels leave less room in the middle
const NOTICE_TIME := 2.5  # s
const HINT_TIME := 10.0  # s of driving the "F1 Hilfe" shows
const MARGIN := 16.0  # px from the edges of the screen
const MAP_REFRESH := 0.5  # s

var _bus: BusVehicle
var _panel := DriverPanel.new()
var _hint: Label  # "F1 Hilfe" at the start of a drive
var _hint_left := HINT_TIME
var _fly: Node  # world/fly_mode.gd, null in scenes without it
var _fly_panel: PanelContainer
var _fly_status: Label
var _debug: Label
var _notice: Label  # transient message, e.g. a refused gear selection
var _notice_left := 0.0
var _service_panel: ServicePanel  # next stop, timetable, doors (line drives)
var _map_status: Label  # corner indicator: tiles downloading (ADR 0019 §4.5)
var _map_warning: Label  # early warning: map data ahead missing
var _map_t := 0.0


func _ready() -> void:
	_bus = get_node(bus_path)
	_panel.bus = _bus
	_panel.position = Vector2(MARGIN, MARGIN)
	add_child(_panel)

	_hint = _outlined(16)
	_hint.text = "F1  Hilfe"
	_hint.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	_hint.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_hint.offset_left = MARGIN
	_hint.offset_bottom = -8.0

	_notice = _outlined(28, UiStyle.AMBER)
	_notice.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	_notice.offset_top = 90.0
	_notice.offset_bottom = 90.0
	_notice.visible = false
	if _bus.has_signal("selector_refused"):
		_bus.selector_refused.connect(_on_selector_refused)
	if _bus.has_signal("driver_notice"):
		_bus.driver_notice.connect(show_notice)

	_fly_panel = PanelContainer.new()
	_fly_panel.theme = UiStyle.theme()
	_fly_panel.add_theme_stylebox_override("panel", UiStyle.hud_panel())
	_fly_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_fly_panel.position = Vector2(MARGIN, MARGIN)
	_fly_panel.visible = false
	add_child(_fly_panel)
	_fly_status = Label.new()
	_fly_status.custom_minimum_size = Vector2(ServicePanel.WIDTH, 0)
	_fly_panel.add_child(_fly_status)
	_fly = get_tree().get_first_node_in_group("fly_mode")
	if _fly:
		_fly.toggled.connect(_on_fly_toggled)

	_service_panel = ServicePanel.new()
	_service_panel.bus = _bus
	_service_panel.missed.connect(func(stop: String) -> void: show_notice("Haltestelle %s ausgelassen" % stop))
	add_child(_service_panel)

	_map_status = _outlined(16)
	_map_status.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_RIGHT)
	_map_status.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_map_status.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_map_status.offset_right = -16
	_map_status.offset_bottom = -40.0
	_map_status.visible = false
	_map_warning = _outlined(22, UiStyle.AMBER)
	_map_warning.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	_map_warning.offset_top = MARGIN
	_map_warning.offset_bottom = MARGIN
	_map_warning.visible = false
	for l: Label in [_notice, _map_warning]:
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	get_viewport().size_changed.connect(_fit_notices)
	_fit_notices()

	_debug = _outlined(14)
	_debug.visible = false


## The texts in the middle top stay between the panels and, in a small window, wrap.
func _fit_notices() -> void:
	var beside := MARGIN + _panel.get_combined_minimum_size().x + UiStyle.GAP
	var half := clampf(_panel.get_viewport_rect().size.x * 0.5 - beside, 100.0, NOTICE_WIDTH * 0.5)
	for l: Label in [_notice, _map_warning]:
		l.offset_left = -half
		l.offset_right = half


## A label over the world, readable on any background.
func _outlined(font_size: int, color := UiStyle.TEXT) -> Label:
	var l := Label.new()
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_color_override("font_color", color)
	l.add_theme_color_override("font_outline_color", Color.BLACK)
	l.add_theme_constant_override("outline_size", 6)
	add_child(l)
	return l


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.physical_keycode == KEY_F3:
		_debug.visible = not _debug.visible


func _on_fly_toggled(flying: bool) -> void:
	_panel.visible = not flying
	_service_panel.hidden_by_fly_mode = flying
	_fly_panel.visible = flying


func _on_selector_refused(target: int, reason: int) -> void:
	show_notice(GearSelector.refusal_text(target, reason))


## Shows `text` in the middle top of the screen for a few seconds.
func show_notice(text: String) -> void:
	_notice.text = text
	_notice.visible = true
	_notice_left = NOTICE_TIME


func _process(delta: float) -> void:
	if _notice_left > 0.0:
		_notice_left -= delta
		_notice.visible = _notice_left > 0.0
	if _hint.visible and not Game.loading:
		_hint_left -= delta
		_hint.visible = _hint_left > 0.0
	if _fly_panel.visible:
		_fly_status.text = _fly_text()
	# Below each other: the bus, the service panel of a line drive, the debug table.
	_service_panel.position = Vector2(MARGIN, _panel.position.y + _panel.size.y + UiStyle.GAP)
	if _debug.visible:
		_debug.text = _debug_text()
		var above: Control = _service_panel if _service_panel.visible else (_fly_panel if _fly_panel.visible else _panel)
		_debug.position = Vector2(MARGIN, above.position.y + above.size.y + UiStyle.GAP)
	_map_t -= delta
	if _map_t <= 0.0:
		_map_t = MAP_REFRESH
		_update_map()


func _update_map() -> void:
	var world := get_tree().get_first_node_in_group("tile_world")
	var texts := map_texts(world.stream_status() if world and world.get("streaming") else {})
	_map_status.text = texts[0]
	_map_status.visible = not texts[0].is_empty()
	_map_warning.text = texts[1]
	_map_warning.visible = not texts[1].is_empty()
	# Nothing covers the attribution of the map data (ODbL, CC BY).
	var attribution := get_tree().get_first_node_in_group("attribution") as Label
	if attribution and not attribution.text.is_empty():
		_map_status.offset_bottom = -8.0 - attribution.size.y


## [corner indicator, early warning] for TileWorld.stream_status() ("" = hidden).
static func map_texts(st: Dictionary) -> Array[String]:
	var corner := ""
	var warning := ""
	if st.get("downloading", false):
		corner = "Karte ↓ %d %s · %s" % [st.tiles, "Kachel" if st.tiles == 1 else "Kacheln",
			WorldData.size_text(maxi(0, int(st.total_bytes) - int(st.bytes)))]
	if st.get("holding", false):  # TileWorld._ground_guard: no collision below the bus yet
		warning = "Gelände wird geladen – der Bus wartet"
	elif st.get("no_data", false):  # the guard put the bus back: nothing to drive on ahead
		warning = "Hier gibt es keine Kartendaten – bitte umkehren"
	elif st.get("inconsistent", false):
		warning = "Routendaten voraus inkonsistent"
	elif int(st.get("missing", 0)) > 0:
		var m: float = st.get("missing_m", INF)
		var r := roundf(m / 100.0) * 100.0 if is_finite(m) else INF
		warning = "Kartendaten voraus fehlen"
		if is_finite(r) and r >= 100.0:  # right next to the bus: no distance
			warning += " (~%s)" % ("%.0f m" % r if r < 1000.0 else "%.0f km" % (m / 1000.0))
	return [corner, warning]


func _fly_text() -> String:
	var h: float = _fly.height_above_ground()
	var v: float = _fly.current_speed()
	var text := "Flugmodus   %s m/s   %s" % ["%.1f" % v if v < 10.0 else str(roundi(v)),
		"%d m über Grund" % roundi(h) if is_finite(h) else "kein Boden"]
	var clock := get_tree().get_first_node_in_group("game_clock")
	if clock:
		text += "\n" + clock.local_time_text()
	return text


func _debug_text() -> String:
	var names := ["VL", "VR", "HL", "HR"]
	var lines := ["%d rpm   %s" % [roundi(_bus.get_engine_rpm()), DriverPanel.gear_text(_bus.get_gear())],
		"Rad   Last kN  Schlupf  Winkel   Fx kN   Fy kN"]
	for i in _bus.get_wheel_count():
		var w: Dictionary = _bus.get_wheel_info(i)
		lines.append("%s   %7.1f  %6.1f%%  %5.1f°  %6.1f  %6.1f" % [
			names[i], w.load / 1000.0, w.slip_ratio * 100.0, rad_to_deg(w.slip_angle),
			w.force_long / 1000.0, w.force_lat / 1000.0,
		])
	lines.append("Lenkung %.0f%%   Wandler-Überbrückung: %s" % [
		_bus.steering * 100.0, "zu" if _bus.is_lockup_engaged() else "offen"])
	return "\n".join(lines)

