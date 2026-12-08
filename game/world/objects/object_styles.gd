class_name ObjectStyles
extends RefCounted
## Class registry and regional styles of placed objects (ADR 0014 §2, §4) — the built-in
## fallback pack until asset packs and the `world` repo exist.
##
## A class resolves to a model by dropping name segments from the end
## (`sign.prohibition.speed_limit.variable` → `sign.prohibition.speed_limit` → …) and, for each
## candidate, trying the tile's region keys most specific first, then `builtin`.

## Region key -> {class: model id}. `builtin` must cover every class the importer emits.
const STYLES := {
	"builtin": {
		"traffic_light": "signal_vehicle",
		"traffic_light.vehicle": "signal_vehicle",
		"traffic_light.pedestrian": "signal_pedestrian",
		"sign": "sign",
		"bus_stop": "stop_pole",
		"bus_stop.pole": "stop_pole",
		"bus_stop.shelter": "shelter",
		"bench": "bench",
		"waste_basket": "waste_basket",
		"bollard": "bollard",
		"post_box": "post_box",
		"bicycle_parking": "bicycle_parking",
	},
	"at.ooe.linz": {
		"bus_stop.pole.linz_ag": "stop_pole_linz_ag",
	},
}

## Model id -> how it behaves: collision ("pole": a cylinder of the pole height, "box": the
## model's box, "" none) and the distance (m) beyond which it is not drawn.
const MODELS := {
	"signal_vehicle": {"collide": "", "range": 600.0},  # see ObjectLayer.SOLID_POLES
	"signal_pedestrian": {"collide": "", "range": 350.0},
	"sign": {"collide": "", "range": 300.0},  # thin poles, often mis-mapped onto the road
	"stop_pole": {"collide": "pole", "range": 400.0},
	"stop_pole_linz_ag": {"collide": "pole", "range": 400.0},
	"shelter": {"collide": "box", "range": 500.0},
	"bench": {"collide": "", "range": 150.0},
	"waste_basket": {"collide": "", "range": 120.0},
	"bollard": {"collide": "pole", "range": 150.0},
	"post_box": {"collide": "", "range": 150.0},
	"bicycle_parking": {"collide": "", "range": 150.0},
}

## Sign name (last class segment) -> atlas cell, for signs without a number.
const SIGN_CELLS := {
	"stop": "stop", "give_way": "give_way", "road": "priority_road", "road_end": "priority_road_end",
	"no_entry": "no_entry", "closed": "closed", "no_stopping": "no_stopping", "no_parking": "no_parking",
	"no_left_turn": "no_left_turn", "no_right_turn": "no_right_turn", "no_u_turn": "no_u_turn",
	"no_overtaking": "no_overtaking", "weight_limit": "weight_limit",
	"straight": "straight", "left": "left", "right": "right", "keep_right": "keep_right",
	"keep_left": "keep_left", "roundabout": "roundabout", "bus_lane": "bus_lane",
	"pedestrian_crossing": "pedestrian_crossing", "one_way": "one_way", "dead_end": "dead_end",
	"residential": "residential", "bus_stop": "bus_stop", "city_limit": "city_limit",
	"city_limit_end": "city_limit_end",
	"street_name": "street_name",
	"generic": "warning", "pedestrians": "pedestrians", "children": "children",
	"traffic_signals": "traffic_signals", "crossing": "crossing", "roadworks": "roadworks",
}
## Sign category -> cell for an unknown sign of that category.
const CATEGORY_CELLS := {"warning": "warning", "prohibition": "closed", "mandatory": "straight",
	"priority": "give_way", "info": "generic"}
## Numbered signs: name -> [cell prefix, values the atlas has].
const NUMBERED := {
	"speed_limit": ["speed_", [10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120, 130]],
	"speed_limit_end": ["speed_end_", [30, 40, 50, 60, 70, 80, 100]],
	"zone_30": ["zone_", [20, 30, 40]],
}
## Plate size (m) by cell; the visible height as a fraction of the plate (for stacking signs on
## one pole). Default: 0.67 m, fully used.
const PLATE := {
	"warning": [0.95, 0.85], "pedestrians": [0.95, 0.85], "children": [0.95, 0.85],
	"traffic_signals": [0.95, 0.85], "crossing": [0.95, 0.85], "roadworks": [0.95, 0.85],
	"give_way": [0.95, 0.85], "priority_road": [0.75, 1.0], "priority_road_end": [0.75, 1.0],
	"panel": [0.67, 0.42], "city_limit": [1.4, 0.58], "city_limit_end": [1.4, 0.58],
	"street_name": [1.0, 0.34], "bus_stop": [0.45, 1.0],
	"zone_20": [0.9, 1.0], "zone_30": [0.9, 1.0], "zone_40": [0.9, 1.0],
}

const CELLS_FILE := "res://assets/textures/signs/cells.json"
static var _cells := {}


## Model id for `cls` in a tile with `region_keys` (most general first, as in tile.json), or ""
## if no style knows the class.
static func resolve(cls: String, region_keys: Array) -> String:
	var keys: Array = region_keys.duplicate()
	keys.reverse()
	keys.append("builtin")
	var candidate := cls
	while not candidate.is_empty():
		for key: Variant in keys:
			var style: Dictionary = STYLES.get(str(key), {})
			if style.has(candidate):
				return style[candidate]
		var dot := candidate.rfind(".")
		candidate = candidate.left(dot) if dot > 0 else ""
	return ""


## Atlas cell index of sign class `cls` (showing `value` if it carries a number), -1 if none.
static func sign_cell(cls: String, value: int) -> int:
	return cell_index(sign_cell_name(cls, value))


static func sign_cell_name(cls: String, value: int) -> String:
	var seg := cls.split(".")
	if seg.size() < 2 or seg[0] != "sign":
		return "generic"
	# Most specific known segment wins: sign.<category>.<name>[.<variant>…]
	for i in range(seg.size() - 1, 1, -1):
		var name := seg[i]
		if NUMBERED.has(name):
			var spec: Array = NUMBERED[name]
			return spec[0] + str(_nearest(spec[1], value if value > 0 else (30 if name == "zone_30" else 50)))
		if SIGN_CELLS.has(name):
			return SIGN_CELLS[name]
	return CATEGORY_CELLS.get(seg[1], "generic")


static func _nearest(values: Array, v: int) -> int:
	var best: int = values[0]
	for x: int in values:
		if absi(x - v) < absi(best - v):
			best = x
	return best


## [plate size m, visible height fraction] of a cell.
static func plate(cell_name: String) -> Array:
	return PLATE.get(cell_name, [0.67, 1.0])


static func cell_index(cell_name: String) -> int:
	if _cells.is_empty():
		# load() (an imported JSON resource) also works in exported builds, unlike FileAccess.
		var res := load(CELLS_FILE) as JSON
		var parsed: Variant = res.data if res else null
		if parsed is Dictionary and parsed.get("cells") is Dictionary:
			_cells = parsed.cells
		else:
			push_error("sign atlas cells missing: %s" % CELLS_FILE)
			_cells = {"_": 0}
	return int(_cells.get(cell_name, _cells.get("generic", -1)))
