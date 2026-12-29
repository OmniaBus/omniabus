extends CanvasLayer
## Driver display: speed, engine speed, gear, pedals. F3 toggles wheel debug data. In fly mode
## (world/fly_mode.gd) it shows the ghost's speed and height and the fly keys instead.

@export var bus_path: NodePath

const GearSelector := preload("res://bus/gear_selector.gd")
const NOTICE_TIME := 2.5  # s
const FLY_HELP := "WASD fliegen  E/Leertaste hoch  Q/Strg runter  rechte Maustaste umsehen (Klick: bleibt an)  Mausrad Tempo  Umschalt schnell  Alt langsam  H zum Bus  T nächste Haltestelle  G zurück in den Bus\nF2 FPS  F3 Debug  F4 Kantenglättung  F6/F7 Uhrzeit  F8 Zeitraffer  L Licht  Esc Menü\nPad: Sticks fliegen/umsehen, RT/LT hoch/runter, LB/RB Tempo, Y Bus, X Haltestelle, Back zurück"

const DRIVE_HELP := "W/S Gas/Bremse  A/D Lenken  1/F D  2 N  3/R R (Pad: Kreuz oben/links/unten)  Leertaste Feststellbremse  L Licht  Esc Menü\nC Kamera  rechte Maustaste umsehen (Klick: bleibt an)  mittlere Maustaste zentrieren  Mausrad Abstand  G Flugmodus  F2 FPS  F3 Debug  F4 Kantenglättung  F6/F7 Uhrzeit  F8 Zeitraffer"

const SWITCH_LABELS := { "doors": "Türen", "door_front": "Vordertür", "stop_request": "Halt", "kneel": "Absenken",
	"destination": "Ziel" }

var _bus: BusVehicle
var _panel: PanelContainer
var _help: Label
var _drive_help := ""
var _fly: Node  # world/fly_mode.gd, null in scenes without it
var _fly_status: Label
var _speed: Label
var _status: Label
var _debug: Label
var _rpm_bar: ProgressBar
var _throttle_bar: ProgressBar
var _brake_bar: ProgressBar
var _notice: Label  # transient message, e.g. a refused gear selection
var _notice_left := 0.0
var _service_panel: ServicePanel  # next stop, timetable, doors (line drives)
var _map_status: Label  # corner indicator: tiles downloading (ADR 0019 §4.5)
var _map_warning: Label  # early warning: map data ahead missing
var _map_t := 0.0


func _ready() -> void:
	_bus = get_node(bus_path)
	_panel = PanelContainer.new()
	_panel.position = Vector2(16, 16)
	add_child(_panel)
	var box := VBoxContainer.new()
	box.custom_minimum_size = Vector2(260, 0)
	_panel.add_child(box)

	_speed = Label.new()
	_speed.add_theme_font_size_override("font_size", 44)
	box.add_child(_speed)
	_status = Label.new()
	_status.add_theme_font_size_override("font_size", 20)
	box.add_child(_status)
	_rpm_bar = _bar(box, "rpm", 2500.0, Color(0.3, 0.7, 1.0))
	_throttle_bar = _bar(box, "Gas", 1.0, Color(0.3, 0.85, 0.3))
	_brake_bar = _bar(box, "Bremse", 1.0, Color(0.95, 0.3, 0.2))

	var help := Label.new()
	_help = help
	_drive_help = DRIVE_HELP
	help.text = _drive_help
	# The bus may load its package after the HUD is ready.
	(func() -> void:
		_drive_help = _drive_help.replace("L Licht", "L Licht" + _switch_help())
		_on_fly_toggled(_fly != null and _fly.active)).call_deferred()
	help.add_theme_font_size_override("font_size", 16)
	help.add_theme_color_override("font_outline_color", Color.BLACK)
	help.add_theme_constant_override("outline_size", 6)
	help.anchor_top = 1.0
	help.anchor_bottom = 1.0
	help.offset_left = 16
	help.offset_top = -36
	add_child(help)

	_notice = Label.new()
	_notice.add_theme_font_size_override("font_size", 28)
	_notice.add_theme_color_override("font_color", Color(1.0, 0.75, 0.3))
	_notice.add_theme_color_override("font_outline_color", Color.BLACK)
	_notice.add_theme_constant_override("outline_size", 8)
	_notice.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_notice.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_notice.offset_top = 90
	_notice.visible = false
	add_child(_notice)
	if _bus.has_signal("selector_refused"):
		_bus.selector_refused.connect(_on_selector_refused)
	if _bus.has_signal("driver_notice"):
		_bus.driver_notice.connect(show_notice)

	_fly_status = Label.new()
	_fly_status.position = Vector2(16, 16)
	_fly_status.add_theme_font_size_override("font_size", 22)
	_fly_status.add_theme_color_override("font_outline_color", Color.BLACK)
	_fly_status.add_theme_constant_override("outline_size", 6)
	_fly_status.visible = false
	add_child(_fly_status)
	_fly = get_tree().get_first_node_in_group("fly_mode")
	if _fly:
		_fly.toggled.connect(_on_fly_toggled)

	_service_panel = ServicePanel.new()
	_service_panel.bus = _bus
	_service_panel.missed.connect(func(stop: String) -> void: show_notice("Haltestelle %s ausgelassen" % stop))
	add_child(_service_panel)

	_map_status = Label.new()
	_map_status.add_theme_font_size_override("font_size", 16)
	_map_status.add_theme_color_override("font_outline_color", Color.BLACK)
	_map_status.add_theme_constant_override("outline_size", 6)
	_map_status.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	_map_status.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_map_status.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_map_status.offset_right = -16
	_map_status.offset_bottom = -40
	_map_status.visible = false
	add_child(_map_status)
	_map_warning = Label.new()
	_map_warning.add_theme_font_size_override("font_size", 22)
	_map_warning.add_theme_color_override("font_color", Color(1.0, 0.75, 0.3))
	_map_warning.add_theme_color_override("font_outline_color", Color.BLACK)
	_map_warning.add_theme_constant_override("outline_size", 8)
	_map_warning.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_map_warning.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_map_warning.offset_top = 130
	_map_warning.visible = false
	add_child(_map_warning)

	_debug = Label.new()
	_debug.position = Vector2(16, 260)
	_debug.add_theme_font_size_override("font_size", 14)
	_debug.add_theme_color_override("font_outline_color", Color.BLACK)
	_debug.add_theme_constant_override("outline_size", 6)
	_debug.visible = false
	add_child(_debug)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.physical_keycode == KEY_F3:
		_debug.visible = not _debug.visible


func _on_fly_toggled(flying: bool) -> void:
	_panel.visible = not flying
	_service_panel.hidden_by_fly_mode = flying
	_fly_status.visible = flying
	_help.text = FLY_HELP if flying else _drive_help
	_help.offset_top = -36 - 22 * _help.text.count("\n")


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
	if _fly_status.visible:
		_fly_status.text = _fly_text()
	_speed.text = "%3d km/h" % roundi(absf(_bus.get_speed()) * 3.6)
	var rpm := _bus.get_engine_rpm()
	_status.text = "%s   %4d rpm%s%s" % [
		_gear_text(), roundi(rpm),
		"   WÜ" if _bus.is_lockup_engaged() else "",
		"   (P)" if _bus.parking_brake else "",
	]
	var telltales := _telltales()
	if not telltales.is_empty():
		_status.text += "\n" + telltales
	var clock := get_tree().get_first_node_in_group("game_clock")
	if clock:
		_status.text += "\n" + clock.local_time_text()
	_rpm_bar.value = rpm
	_throttle_bar.value = _bus.throttle
	_brake_bar.value = _bus.brake
	# Below each other: the bus, the service panel of a line drive, the debug table.
	_service_panel.position = Vector2(16, _panel.position.y + _panel.size.y + 12)
	if _debug.visible:
		_debug.text = _debug_text()
		_debug.position.y = maxf(260.0, _service_panel.position.y + (_service_panel.size.y + 12 if _service_panel.visible else 0.0))
	_map_t -= delta
	if _map_t <= 0.0:
		_map_t = 0.5
		var world := get_tree().get_first_node_in_group("tile_world")
		var texts := map_texts(world.stream_status() if world and world.get("streaming") else {})
		_map_status.text = texts[0]
		_map_status.visible = not texts[0].is_empty()
		_map_warning.text = texts[1]
		_map_warning.visible = not texts[1].is_empty()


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


## Keys of the bus package's switches, e.g. "  O Doors  B Stop request".
func _switch_help() -> String:
	if not _bus.has_method("switch_key_help"):
		return ""
	var text := ""
	for entry in _bus.switch_key_help():  # only keys the bus accepted
		text += "  %s %s" % [entry[0], SWITCH_LABELS.get(entry[1], entry[1].capitalize())]
	return text


## Dashboard lamps switched by the bus package's scripts.
func _telltales() -> String:
	if not _bus.has_method("lamp"):
		return ""
	var lit := PackedStringArray()
	if _bus.lamp("stop_request") > 0.5:
		lit.append("HALT")
	if _bus.lamp("door_open") > 0.5:
		lit.append("TÜR")
	if _bus.lamp("door_warning") > 0.5:
		lit.append("⚠")
	if _bus.lamp("kneel") > 0.5:
		lit.append("ABGESENKT")
	return "   ".join(lit)


func _gear_text() -> String:
	var gear := _bus.get_gear()
	if gear < 0:
		return "R"
	if gear == 0:
		return "N"
	return "D%d" % gear


func _debug_text() -> String:
	var names := ["VL", "VR", "HL", "HR"]
	var lines := ["Rad   Last kN  Schlupf  Winkel   Fx kN   Fy kN"]
	for i in _bus.get_wheel_count():
		var w: Dictionary = _bus.get_wheel_info(i)
		lines.append("%s   %7.1f  %6.1f%%  %5.1f°  %6.1f  %6.1f" % [
			names[i], w.load / 1000.0, w.slip_ratio * 100.0, rad_to_deg(w.slip_angle),
			w.force_long / 1000.0, w.force_lat / 1000.0,
		])
	lines.append("Lenkung %.0f%%   Wandler-Überbrückung: %s" % [
		_bus.steering * 100.0, "zu" if _bus.is_lockup_engaged() else "offen"])
	return "\n".join(lines)


func _bar(parent: Control, caption: String, max_value: float, color: Color) -> ProgressBar:
	var row := HBoxContainer.new()
	parent.add_child(row)
	var l := Label.new()
	l.text = caption
	l.custom_minimum_size = Vector2(70, 0)
	row.add_child(l)
	var bar := ProgressBar.new()
	bar.max_value = max_value
	bar.show_percentage = false
	bar.custom_minimum_size = Vector2(170, 14)
	bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var fill := StyleBoxFlat.new()
	fill.bg_color = color
	bar.add_theme_stylebox_override("fill", fill)
	row.add_child(bar)
	return bar
