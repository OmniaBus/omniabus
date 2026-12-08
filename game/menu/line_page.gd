extends MenuScreen
## Line page (ADR 0019 §5.2): a map of the chosen direction (overview background, its tiles in
## status colours, the stops as dots in route order), the direction selector ("→ Jäger im Tal";
## the drive starts at the FIRST stop of the chosen direction), line info (length, stops, est.
## time, climb, "schon gefahren …" or "neu"), the download size and the OSM warning. Actions:
## "Offline verfügbar machen" / "Offline entfernen", primary "Weiter" → bus page. No stop picker:
## a free start anywhere is Karte → tile → "Hier umsehen".

const BusPage := preload("res://menu/bus_page.gd")
## Scheduled speed for the time estimate (≈ 20 km/h).
const SCHEDULE_SPEED := 5.5

var start := func(place: Dictionary) -> void: Game.start_at(place)
var data: WorldData
## Parsed catalogue country and line (LineCatalogue); set before the page is pushed.
var country: Dictionary
var line: Dictionary
var variant_index := 0
## The picker found the line drivable for the first time on this visit.
var is_new := false

var map: TileMapView
var direction: OptionButton
var info: Label
var size_label: Label
var warning: VBoxContainer
var warning_link: LinkButton
var pin_button: Button
var next_button: Button  # = primary_button


func _build() -> void:
	if data == null:
		data = WorldData.current()
	title = "Linie %s — %s" % [line.ref, line.name] if not line.ref.is_empty() else str(line.name)
	var body := HBoxContainer.new()
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", UiStyle.GAP * 2)
	content.add_child(body)
	map = TileMapView.new()
	map.data = data
	map.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	map.size_flags_stretch_ratio = 1.3
	body.add_child(map)

	var side := VBoxContainer.new()
	side.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	side.add_theme_constant_override("separation", 10)
	body.add_child(side)
	var dir_caption := Label.new()
	dir_caption.text = "Richtung"
	dir_caption.theme_type_variation = "SectionLabel"
	side.add_child(dir_caption)
	direction = OptionButton.new()
	direction.fit_to_longest_item = false
	direction.clip_text = true
	direction.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	for v: Dictionary in line.variants:
		direction.add_item(direction_label(v))
	direction.item_selected.connect(show_variant)
	side.add_child(direction)
	info = Label.new()
	info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	side.add_child(info)
	size_label = Label.new()
	size_label.theme_type_variation = "MutedLabel"
	size_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	side.add_child(size_label)
	warning = VBoxContainer.new()
	var warning_text := Label.new()
	warning_text.text = "⚠ Route in OpenStreetMap unvollständig — die Linie kann Lücken haben."
	warning_text.theme_type_variation = "WarnLabel"
	warning_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	warning.add_child(warning_text)
	warning_link = LinkButton.new()
	warning.add_child(warning_link)
	side.add_child(warning)

	pin_button = add_action("Offline verfügbar machen", toggle_pin)
	next_button = set_primary("Weiter", go_on)
	data.synced.connect(_refresh)
	data.changed.connect(_refresh)
	data.downloads_idle.connect(_refresh)
	direction.select(clampi(variant_index, 0, line.variants.size() - 1))
	show_variant(direction.selected)


func default_focus() -> Control:
	return next_button if not next_button.disabled else direction


func on_shown() -> void:
	_refresh()


## "→ Jäger im Tal" (else the variant's name).
static func direction_label(v: Dictionary) -> String:
	if not str(v.to).is_empty():
		return "→ " + str(v.to)
	return str(v.name) if not str(v.name).is_empty() else "Relation %d" % v.relation


func variant() -> Dictionary:
	return line.variants[variant_index]


func show_variant(i: int) -> void:
	variant_index = i
	var v := variant()
	var tiles := LineCatalogue.tiles_of(v)
	map.highlight = tiles
	var pts := PackedVector2Array()
	for s in v.stops:
		var stop: Dictionary = country.stops[s]
		pts.append(WorldData.lonlat_to_tile(stop.lon, stop.lat))
	map.stops = pts
	map.fit.call_deferred(tiles)
	warning.visible = v.incomplete
	warning_link.text = "Relation %d auf openstreetmap.org ansehen" % v.relation
	warning_link.uri = LineCatalogue.relation_url(v.relation)
	_refresh()


## Line info for the chosen direction (§5.2).
func info_text() -> String:
	var v := variant()
	var parts := PackedStringArray()
	var first: Dictionary = country.stops[v.stops[0]] if v.stops.size() > 0 else {}
	if not first.is_empty():
		parts.append("Start: %s" % (first.name if not str(first.name).is_empty() else "(Haltestelle ohne Namen)"))
	parts.append("Länge: %s" % km(v.length_m if v.length_m > 0 else line.length_m))
	parts.append("Haltestellen: %d" % v.stops.size())
	parts.append("Fahrzeit: etwa %d min" % est_minutes(v.length_m if v.length_m > 0 else line.length_m))
	parts.append("Höhenmeter: %s" % ("%d m" % v.climb_m if int(v.get("climb_m", -1)) >= 0 else "—"))
	var driven := LineHistory.driven_text(line.id)
	parts.append(driven if not driven.is_empty() else ("neu" if is_new else "noch nie gefahren"))
	var who := PackedStringArray()
	for s: String in [line.operator, line.network]:
		if not s.is_empty() and not who.has(s):
			who.append(s)
	if not who.is_empty():
		parts.append(" · ".join(who))
	return "\n".join(parts)


## Minutes at the scheduled speed, rounded to 5 (at least 5).
static func est_minutes(length_m: int) -> int:
	return maxi(5, roundi(length_m / SCHEDULE_SPEED / 60.0 / 5.0) * 5)


static func km(metres: int) -> String:
	return ("%.1f km" % (metres / 1000.0)).replace(".", ",")


func _refresh() -> void:
	if info == null:
		return
	info.text = info_text()
	var vs := data.variant_status(variant())
	var online: bool = data.state().online
	match vs.state:
		WorldData.LOCAL:
			size_label.text = "Offline verfügbar ✓ (%s)" % WorldData.size_text(int(vs.bytes_total))
		WorldData.DOWNLOADABLE:
			size_label.text = ("Download: " + preload("res://menu/line_picker.gd").size_chip(vs).trim_prefix("↓ ")) if online \
					else "Download nötig — keine Verbindung."
		_:
			size_label.text = "Nicht verfügbar: Das Gebiet dieser Linie ist noch nicht gebaut."
	var pinned := data.is_pinned(line.id)
	pin_button.text = "Offline entfernen" if pinned else "Offline verfügbar machen"
	pin_button.disabled = not pinned and (vs.state == WorldData.UNAVAILABLE or (vs.state == WorldData.DOWNLOADABLE and not online))
	var can_go: bool = vs.state == WorldData.LOCAL or (vs.state == WorldData.DOWNLOADABLE and online)
	next_button.disabled = not can_go
	if can_go:
		set_status("Start an der ersten Haltestelle der Richtung %s." % direction_label(variant()).trim_prefix("→ "))
	else:
		set_status(size_label.text, "warn")


## The union of all variants' tiles (pins cover the whole line, §4.7).
func line_tiles() -> Array[Vector2i]:
	var seen := {}
	var out: Array[Vector2i] = []
	for v: Dictionary in line.variants:
		for t in LineCatalogue.tiles_of(v):
			if not seen.has(t):
				seen[t] = true
				out.append(t)
	return out


func toggle_pin() -> void:
	if data.is_pinned(line.id):
		data.unpin_line(line.id)
		set_status("Nicht mehr offline verfügbar: Linie %s." % line.ref, "ok")
	else:
		data.pin_line(line.id, line_tiles())
		set_status("Linie %s wird für offline heruntergeladen …" % line.ref, "ok")
	pin_button.text = "Offline entfernen" if data.is_pinned(line.id) else "Offline verfügbar machen"


## The start place for Game.start_at: the first stop of the chosen direction (ADR 0019 §6).
func start_place() -> Dictionary:
	var v := variant()
	var first: Dictionary = country.stops[v.stops[0]] if v.stops.size() > 0 else {}
	var region := ""
	if line.region >= 0:
		region = country.regions[line.region].name
	return {"kind": "line", "line": line.id, "cc": country.cc, "variant": v.relation, "ref": line.ref,
		"towards": str(v.to), "name": str(first.get("name", "")), "region": region}


func go_on() -> MenuScreen:
	if next_button.disabled:
		return null
	var page: MenuScreen = BusPage.new()
	page.place = start_place()
	page.start = start
	return stack.push(page)
