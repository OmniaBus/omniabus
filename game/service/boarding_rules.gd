class_name BoardingRules
## Which doors passengers board through: a regional rule (ADR 0020 §1, decision 5), looked up by
## the tile's `region_keys` like the object styles (most specific first, then "builtin"). Built in
## until the `world` repo exists. Everyone may always alight at every door.

const ALL := "all"
const FRONT := "front"
const RULES := {"builtin": ALL, "at.ooe.linz": ALL}

const SECONDS_PER_PASSENGER := 1.5
const TICKET_CHECK_SECONDS := 2.5  # per passenger at the front door, front-boarding regions, Realistisch
const KNEELING_FACTOR := 0.9


## ALL or FRONT for a tile with `region_keys` (most general first, as in tile.json).
## `table`: tests pass their own rules.
static func rule(region_keys: Array, table := RULES) -> String:
	for i in range(region_keys.size() - 1, -1, -1):
		if table.has(str(region_keys[i])):
			return table[str(region_keys[i])]
	return table.builtin


## Whether passengers board through door `index` (0 = the front-most door).
static func boards_at(boarding: String, index: int) -> bool:
	return boarding == ALL or index == 0


static func alight_seconds(level: String, kneeling: bool) -> float:
	return _seconds(SECONDS_PER_PASSENGER, level, kneeling)


static func board_seconds(boarding: String, level: String, kneeling: bool) -> float:
	var check := boarding == FRONT and level == ServiceLevel.REALISTIC
	return _seconds(TICKET_CHECK_SECONDS if check else SECONDS_PER_PASSENGER, level, kneeling)


static func _seconds(base: float, level: String, kneeling: bool) -> float:
	return base * (KNEELING_FACTOR if kneeling else 1.0) / float(ServiceLevel.rules(level).boarding_speed)
