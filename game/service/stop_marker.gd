class_name StopMarker
extends Sprite3D
## A small amber arrowhead over the pole of the next stop while it is near (setting `route_guidance`, not
## "off"). It keeps its size on the screen; the bus and houses hide it like anything else out there.

const NEAR := 150.0  # m
const ABOVE := 4.4  # m above the foot of the pole: over its name label
const REFRESH := 0.2  # s

var service: PassengerService
var _fly: Node
var _t := 0.0


func _init() -> void:
	name = "StopMarker"
	texture = preload("res://assets/ui/stop_marker.svg")
	billboard = BaseMaterial3D.BILLBOARD_ENABLED
	fixed_size = true
	pixel_size = 0.0007
	offset = Vector2(0.0, 32.0)  # its tip is at the position
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	visible = false


func _process(delta: float) -> void:
	_t -= delta
	if _t > 0.0:
		return
	_t = REFRESH
	if _fly == null:
		_fly = get_tree().get_first_node_in_group("fly_mode")
	var area := service.waiting_area(service.next_stop)
	visible = shown(service) and not area.is_empty() and not (_fly and _fly.active)
	if visible:
		position = area.position + Vector3.UP * ABOVE


## On the way to a stop that is near; not while the bus stands at it.
static func shown(s: PassengerService) -> bool:
	if Game.settings.route_guidance == "off" or s.finished or s.at_stop >= 0 or s.flow == null:
		return false
	var d := s.stops.distance_to_next()
	return d < NEAR and not (s.stops.in_zone(s.next_stop) and s.standing())
