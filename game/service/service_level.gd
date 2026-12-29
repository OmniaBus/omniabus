class_name ServiceLevel
## The realism levels of the passenger service (ADR 0020 §4, setting `service_realism`): one row of
## rules per level. Pure data; everything in game/service/ reads the rules from here.

const EASY := "easy"  # Einfach
const NORMAL := "normal"
const REALISTIC := "realistic"  # Realistisch
const NAMES: Array[String] = [EASY, NORMAL, REALISTIC]
const DEFAULT := NORMAL
const LABELS := {EASY: "Einfach", NORMAL: "Normal", REALISTIC: "Realistisch"}

## auto_doors: the game asks the package to open/close the doors. zone: the front door may stand
## this far (m) before (x, negative) or past (y) the stop point, or pole_margin around the stop
## pole. boarding_speed: passengers per time, relative. outside_factor / missed_factor / early_factor: multiply the penalties.
## comfort_long / comfort_lat: m/s² above which a comfort event counts (0 = off). Peaks of the default bus
## (ComfortMeter, flat road): throttle 100/50 % = 3.1/1.6, brake 50/40/20 % = 3.4/2.9/1.7. scored: whether
## the run gets points at all (it also needs a timetable).
const RULES := {
	EASY: {"auto_doors": true, "zone": Vector2(-15.0, 6.0), "pole_margin": 6.0, "boarding_speed": 2.0, "outside_factor": 0.0,
		"missed_factor": 0.0, "early_factor": 0.0, "comfort_long": 0.0, "comfort_lat": 0.0, "scored": false},
	NORMAL: {"auto_doors": false, "zone": Vector2(-8.0, 3.0), "pole_margin": 3.0, "boarding_speed": 1.0, "outside_factor": 1.0,
		"missed_factor": 1.0, "early_factor": 1.0, "comfort_long": 3.2, "comfort_lat": 2.0, "scored": true},
	REALISTIC: {"auto_doors": false, "zone": Vector2(-8.0, 3.0), "pole_margin": 3.0, "boarding_speed": 1.0, "outside_factor": 2.0,
		"missed_factor": 2.0, "early_factor": 2.0, "comfort_long": 2.0, "comfort_lat": 1.6, "scored": true},
}


## The rules of `level` (an unknown name gives the default level).
static func rules(level: String) -> Dictionary:
	return RULES.get(level, RULES[DEFAULT])
