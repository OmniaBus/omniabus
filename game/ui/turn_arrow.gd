class_name TurnArrow
extends Control
## The arrow of the route guidance: straight on, a turn, a roundabout, or (off the route) the way back.

const SIZE := 48.0
const THICK := 6.0
const STEP := PI / 12.0  # the way back turns in steps of 15°, turns are drawn in 45° ones

var kind := RouteGuide.Kind.STRAIGHT
var angle := 0.0
var color := UiStyle.AMBER


func _init() -> void:
	custom_minimum_size = Vector2(SIZE, SIZE)
	mouse_filter = Control.MOUSE_FILTER_IGNORE


## Shows a PassengerService.guidance(); redraws only what changed.
func show_guidance(g: Dictionary) -> void:
	var a := shown_angle(g.kind, g.angle)
	var c := UiStyle.WARN if g.kind in [RouteGuide.Kind.OFF_ROUTE, RouteGuide.Kind.WRONG_WAY] else UiStyle.AMBER
	if g.kind == kind and a == angle and c == color:
		return
	kind = g.kind
	angle = a
	color = c
	queue_redraw()


static func shown_angle(of: RouteGuide.Kind, a: float) -> float:
	if of == RouteGuide.Kind.OFF_ROUTE:
		return snappedf(a, STEP)
	var eighth := snappedf(a, PI / 4.0)
	# A turn never looks like straight on; around a roundabout and back is always to the left (right-hand traffic).
	if of == RouteGuide.Kind.TURN and eighth == 0.0:
		return signf(a) * PI / 4.0
	if absf(eighth) > PI * 0.9:
		return PI if of == RouteGuide.Kind.TURN and a > 0.0 else -PI
	return eighth


func _draw() -> void:
	var mid := size * 0.5
	if kind == RouteGuide.Kind.OFF_ROUTE:
		var d := Vector2.UP.rotated(angle)
		_arrow(PackedVector2Array([mid - d * 18.0, mid + d * 8.0]), d)
		return
	if is_equal_approx(absf(angle), PI):
		var side := Vector2(-signf(angle), 1.0)  # drawn to the left, mirrored to the right
		var bow := PackedVector2Array()
		for p: Vector2 in [Vector2(10, 20), Vector2(10, -8), Vector2(6, -15), Vector2(-1, -17), Vector2(-8, -15), Vector2(-12, -8), Vector2(-12, 4)]:
			bow.append(mid + p * side)
		_arrow(bow, Vector2.DOWN)
		return
	var out := Vector2.UP.rotated(angle)
	var knee := mid + Vector2(-out.x * 10.0, 0.0)
	if kind == RouteGuide.Kind.ROUNDABOUT:
		draw_arc(knee, 8.0, 0.0, TAU, 24, color, THICK - 1.0, true)
		_line(PackedVector2Array([knee + Vector2(0, 8), knee + Vector2(0, 20)]))
		_arrow(PackedVector2Array([knee + out * 8.0, knee + out * 14.0]), out)
		return
	_arrow(PackedVector2Array([knee + Vector2(0, 20), knee + Vector2(0, 3), knee + out * 3.0, knee + out * 10.0]), out)


func _arrow(shaft: PackedVector2Array, out: Vector2) -> void:
	_line(shaft)
	var base := shaft[-1]
	var side := out.orthogonal() * 10.0
	draw_colored_polygon(PackedVector2Array([base + side, base + out * 13.0, base - side]), color)


func _line(points: PackedVector2Array) -> void:
	draw_polyline(points, color, THICK, true)
