extends RefCounted
## Rules of the D / N / R push-button selector of the automatic transmission (pure logic).
## Neutral can always be selected. Reverse (and Drive coming out of Reverse) only at standstill
## with the brake held; Drive out of Neutral only if the bus is not rolling backwards. The
## gearbox itself also ignores direction changes above ~1 m/s (src/sim/powertrain.cpp).

const DRIVE := 1
const NEUTRAL := 0
const REVERSE := -1

## Below this speed (m/s, either direction) the bus counts as standing.
const STANDSTILL_SPEED := 0.5
## Service brake pedal travel (0..1) that counts as "brake held"; the parking brake counts too.
const MIN_BRAKE := 0.3

enum Refusal { NONE, MOVING, NO_BRAKE }


## Whether `target` may be selected now: Refusal.NONE, or why not. `current` is the selected
## position, `speed` the signed road speed (m/s, negative backwards), `brake` the pedal 0..1.
static func check(target: int, current: int, speed: float, brake: float, parking_brake: bool) -> Refusal:
	if target == current or target == NEUTRAL:
		return Refusal.NONE
	if target == DRIVE and current != REVERSE:
		return Refusal.NONE if speed > -STANDSTILL_SPEED else Refusal.MOVING
	# Reverse, or Drive coming out of Reverse: a change of direction.
	if absf(speed) > STANDSTILL_SPEED:
		return Refusal.MOVING
	if brake < MIN_BRAKE and not parking_brake:
		return Refusal.NO_BRAKE
	return Refusal.NONE


## Short HUD text for a refused selection.
static func refusal_text(target: int, reason: Refusal) -> String:
	var name := "R" if target == REVERSE else ("D" if target == DRIVE else "N")
	match reason:
		Refusal.MOVING:
			return "%s nur im Stand" % name
		Refusal.NO_BRAKE:
			return "%s nur mit gehaltener Bremse" % name
	return ""
