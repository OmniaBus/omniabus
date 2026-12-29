class_name DriverPanel
extends PanelContainer
## HUD panel of the bus: speed, gear and clock, a row of lamps that are dim until they are lit, and a
## thin line for the pedals (accelerator to the right, brake to the left). Engine speed and wheel data are in
## the F3 table (hud.gd).

const REFRESH := 0.1  # s for everything but the speed
const UNLIT := Color(UiStyle.MUTED, 0.45)

## Lamps: [key, text]. "parking" is the game's, the others are lamps of the bus package.
const LAMPS := [["parking", "P"], ["stop_request", "HALT"], ["door_open", "TÜR"], ["kneel", "ABGESENKT"]]


class Pedals:
	extends Control
	var throttle := 0.0
	var brake := 0.0

	func _init() -> void:
		custom_minimum_size = Vector2(0, 4)
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func set_pedals(t: float, b: float) -> void:
		if absf(t - throttle) > 0.01 or absf(b - brake) > 0.01:
			throttle = t
			brake = b
			queue_redraw()

	func _draw() -> void:
		var mid := size.x * 0.5
		draw_rect(Rect2(Vector2.ZERO, size), UiStyle.RULE)
		draw_rect(Rect2(mid, 0.0, mid * throttle, size.y), UiStyle.STOP_GREEN)
		draw_rect(Rect2(mid * (1.0 - brake), 0.0, mid * brake, size.y), UiStyle.WARN)


var bus: BusVehicle
var _t := 0.0
var _kmh := -1
var _speed: Label
var _gear: Label
var _clock: Label
var _lamps := {}
var _pedals := Pedals.new()


func _init() -> void:
	theme = UiStyle.theme()
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_theme_stylebox_override("panel", UiStyle.hud_panel())
	var box := VBoxContainer.new()
	box.custom_minimum_size = Vector2(ServicePanel.WIDTH, 0)
	box.add_theme_constant_override("separation", 6)
	add_child(box)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	box.add_child(row)
	_speed = _label(row, "HudSpeedLabel")
	_speed.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_speed.custom_minimum_size = Vector2(78, 0)  # three digits: nothing moves
	_label(row, "MutedLabel").text = "km/h"
	_gear = _label(row, "TitleLabel")
	_gear.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_gear.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_clock = _label(row, "")
	var lamps := HBoxContainer.new()
	lamps.add_theme_constant_override("separation", 14)
	box.add_child(lamps)
	for lamp: Array in LAMPS:
		var l := _label(lamps, "SmallLabel")
		l.text = lamp[1]
		_lamps[lamp[0]] = l
	box.add_child(_pedals)


func _process(delta: float) -> void:
	if not visible:
		return
	var kmh := roundi(absf(bus.get_speed()) * 3.6)
	if kmh != _kmh:
		_kmh = kmh
		_speed.text = str(kmh)
	_pedals.set_pedals(bus.throttle, bus.brake)
	_t -= delta
	if _t > 0.0:
		return
	_t = REFRESH
	_set_text(_gear, gear_text(bus.get_gear()))
	var clock := get_tree().get_first_node_in_group("game_clock")
	_set_text(_clock, clock.local_time_text() if clock else "")
	_light("parking", UiStyle.AMBER if bus.parking_brake else UNLIT)
	if bus.has_method("lamp"):
		_light("stop_request", UiStyle.AMBER if bus.lamp("stop_request") > 0.5 else UNLIT)
		_light("kneel", UiStyle.AMBER if bus.lamp("kneel") > 0.5 else UNLIT)
		_light("door_open", UiStyle.WARN if bus.lamp("door_warning") > 0.5
			else (UiStyle.AMBER if bus.lamp("door_open") > 0.5 else UNLIT))


static func gear_text(gear: int) -> String:
	return "R" if gear < 0 else ("N" if gear == 0 else "D%d" % gear)


func lamp_color(key: String) -> Color:
	return _lamps[key].get_theme_color("font_color")


func _light(key: String, color: Color) -> void:
	if lamp_color(key) != color:
		_lamps[key].add_theme_color_override("font_color", color)


static func _set_text(l: Label, text: String) -> void:
	if l.text != text:
		l.text = text


func _label(parent: Control, variation: String) -> Label:
	var l := Label.new()
	l.theme_type_variation = variation
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	parent.add_child(l)
	return l
