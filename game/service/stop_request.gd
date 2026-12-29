class_name StopRequest
extends RefCounted
## When a passenger on board presses the stop button (ADR 0020 §1): at a random moment 5–40 s after
## the departure, but while the driver can still stop comfortably; at once if that is impossible.

const EARLIEST := 5.0  # s after the departure
const LATEST := 40.0
const DECELERATION := 1.0  # m/s²
const REACTION := 3.0  # s
const MARGIN := 20.0  # m

var _left := INF  # s until the button is pressed, INF = nobody will


## The bus departed; `wanted`: someone gets off at the next stop. `chance`: 0..1, random.
func arm(wanted: bool, chance: float) -> void:
	_left = lerpf(EARLIEST, LATEST, chance) if wanted else INF


## True once, when the button is pressed. `remaining`: m to the stop point, NAN = unknown.
func update(dt: float, remaining: float, speed: float) -> bool:
	if _left == INF:
		return false
	_left -= dt
	if _left > 0.0 and (is_nan(remaining) or remaining > notice_distance(speed)):
		return false
	_left = INF
	return true


## Distance the driver needs from `speed` to a comfortable stop.
static func notice_distance(speed: float) -> float:
	return speed * speed / (2.0 * DECELERATION) + absf(speed) * REACTION + MARGIN
