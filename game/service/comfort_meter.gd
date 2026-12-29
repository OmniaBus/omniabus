class_name ComfortMeter
extends RefCounted
## Counts jolts the passengers feel (ADR 0020 §1): smoothed longitudinal and lateral acceleration
## above the level's limits. One brake or bend is one event, however long it lasts.

const SMOOTHING := 0.4  # s
const REARM := 0.8  # below this share of the limit …
const REARM_TIME := 1.0  # … for this long, a new event can start
const TELEPORT := 30.0  # m/s²: no bus does this, it was moved (tests, reset)

var limit_long := 0.0  # m/s², 0 = off
var limit_lat := 0.0
var events := 0
var _v := NAN
var _a := Vector2.ZERO  # (longitudinal, lateral), smoothed
var _calm := 0.0  # s below REARM
var _armed := true
var _settle := 0.0


## The bus was held or moved by the game: what comes next is not compared with what was before.
## `settle`: seconds that do not count yet (wheels and suspension come to rest).
func interrupt(settle := 0.0) -> void:
	_settle = settle
	_v = NAN
	_a = Vector2.ZERO


## `speed` (m/s, forward) and `yaw_rate` (rad/s) of this step; true when a new event starts.
func update(dt: float, speed: float, yaw_rate: float) -> bool:
	if dt <= 0.0 or limit_long <= 0.0 or limit_lat <= 0.0:
		return false
	if _settle > 0.0:
		_settle -= dt
		return false
	var along := 0.0 if is_nan(_v) else (speed - _v) / dt
	_v = speed
	if absf(along) > TELEPORT:
		return false
	_a = _a.lerp(Vector2(along, speed * yaw_rate), 1.0 - exp(-dt / SMOOTHING))
	var strain := maxf(absf(_a.x) / limit_long, absf(_a.y) / limit_lat)
	_calm = _calm + dt if strain < REARM else 0.0
	_armed = _armed or _calm >= REARM_TIME
	if not _armed or strain <= 1.0:
		return false
	_armed = false
	events += 1
	return true
