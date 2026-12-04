extends VBoxContainer
## Line browser of the main menu (ADR 0017 §1): country → state → municipality on the left,
## the lines of the selection in the middle (free-text search over ref, name, from, to,
## operator, network, stops), details of the chosen line on the right (directions, stops,
## length, "route incomplete in OpenStreetMap" warning), then a start stop. Starting works where
## the map is available locally (LineStart against PlaceCatalog); elsewhere it says so —
## on-demand building comes later.

signal closed
signal start_requested(place: Dictionary)

## Start places of the local tiles (PlaceCatalog.places()); set before the browser is shown.
var places: Array = []
var catalogue: LineCatalogue

var tree: Tree
var search: LineEdit
var lines_list: ItemList
var title: Label
var info: Label
var direction: OptionButton
var warning: VBoxContainer
var warning_link: LinkButton
var stops_list: ItemList
var start_button: Button
var status: Label

var _cc := ""  # selected country ("" = none)
var _region := -1  # selected region of _cc (-1 = the whole country)
var _shown_lines: Array = []
var _line := {}
var _variant := {}
var _available: Array[bool] = []
var _local_relations := {}
const SEARCH_DELAY := 0.15  # s after the last keystroke

var _search_timer: Timer
var _loading := 0  # catalogue fetches in flight


func _ready() -> void:
	add_theme_constant_override("separation", 10)
	custom_minimum_size = Vector2(1100, 600)  # fits the default 1152×648 window

	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 12)
	add_child(head)
	var back := Button.new()
	back.text = "← Zurück"
	back.pressed.connect(func(): closed.emit())
	head.add_child(back)
	var heading := Label.new()
	heading.text = "Linien"
	heading.add_theme_font_size_override("font_size", 28)
	head.add_child(heading)
	search = LineEdit.new()
	search.placeholder_text = "Linie, Ziel, Haltestelle oder Betreiber suchen …"
	search.clear_button_enabled = true
	search.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	# Austria has ~2500 lines: refresh once typing pauses, not on every keystroke.
	_search_timer = Timer.new()
	_search_timer.one_shot = true
	_search_timer.wait_time = SEARCH_DELAY
	_search_timer.timeout.connect(_refresh_lines)
	add_child(_search_timer)
	search.text_changed.connect(func(_t): _search_timer.start())
	head.add_child(search)

	var body := HBoxContainer.new()
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 12)
	add_child(body)

	tree = Tree.new()
	tree.custom_minimum_size = Vector2(260, 0)
	tree.hide_root = true
	tree.item_selected.connect(_on_region_selected)
	tree.item_collapsed.connect(_on_item_collapsed)
	body.add_child(tree)

	lines_list = ItemList.new()
	lines_list.custom_minimum_size = Vector2(360, 0)
	lines_list.item_selected.connect(func(i): _show_line(_shown_lines[i]))
	body.add_child(lines_list)

	var detail := VBoxContainer.new()
	detail.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	detail.add_theme_constant_override("separation", 8)
	body.add_child(detail)
	title = Label.new()
	title.add_theme_font_size_override("font_size", 22)
	title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	detail.add_child(title)
	info = Label.new()
	info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	info.add_theme_color_override("font_color", Color(0.75, 0.8, 0.85))
	detail.add_child(info)
	direction = OptionButton.new()
	# Long direction labels must not widen the browser beyond the window.
	direction.fit_to_longest_item = false
	direction.clip_text = true
	direction.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	direction.item_selected.connect(func(i): _show_variant(i))
	detail.add_child(direction)
	warning = VBoxContainer.new()
	var warning_text := Label.new()
	warning_text.text = "⚠ Route in OpenStreetMap unvollständig — die Linie kann Lücken haben."
	warning_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	warning_text.add_theme_color_override("font_color", Color(1.0, 0.75, 0.3))
	warning.add_child(warning_text)
	warning_link = LinkButton.new()
	warning.add_child(warning_link)
	detail.add_child(warning)
	stops_list = ItemList.new()
	stops_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	stops_list.item_selected.connect(func(_i): _update_start())
	stops_list.item_activated.connect(func(_i): start())
	detail.add_child(stops_list)
	start_button = Button.new()
	start_button.text = "Hier starten"
	start_button.custom_minimum_size = Vector2(0, 44)
	start_button.pressed.connect(start)
	detail.add_child(start_button)

	status = Label.new()
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.add_theme_color_override("font_color", Color(0.75, 0.8, 0.85))
	add_child(status)

	_show_line({})
	if catalogue == null:
		catalogue = LineCatalogue.new(LineCatalogue.default_source())
	load_catalogue()


## (Re)loads the catalogue index and lists its countries; opens the only country right away.
func load_catalogue() -> void:
	_loading += 1
	_local_relations.clear()
	for p: Dictionary in places:
		if int(p.get("osm_relation", 0)) != 0:
			_local_relations[int(p.osm_relation)] = true
	tree.clear()
	tree.create_item()
	status.text = "Linienkatalog wird geladen …"
	var err: String = await catalogue.load_index()
	_loading -= 1
	if not err.is_empty():
		status.text = "Linienkatalog nicht verfügbar: " + err
		return
	status.text = "Stand der Daten: %s · © OpenStreetMap-Mitwirkende (ODbL)" % catalogue.index.snapshot
	for c: Dictionary in catalogue.countries():
		var item := tree.create_item(tree.get_root())
		item.set_text(0, "%s  (%d)" % [c.name if c.cc != "ZZ" else "Ohne Land", c.lines])
		item.set_metadata(0, {"cc": c.cc, "region": -1})
		item.collapsed = true
		_add_placeholder(item)  # children are added when the country is opened
	# Open the only real country right away ("ZZ" = lines outside any country).
	var real := catalogue.countries().filter(func(c: Dictionary) -> bool: return c.cc != "ZZ")
	if real.size() == 1:
		await select_region(real[0].cc)


## Selects country `cc` (fetching it on first use) and region `region` inside it (-1 = all).
func select_region(cc: String, region := -1) -> void:
	var item := _find_item(tree.get_root(), cc, region)
	if item == null:
		var country_item := _find_item(tree.get_root(), cc, -1)
		if country_item == null:
			return
		await _open_country(country_item)
		item = _find_item(tree.get_root(), cc, region)
	if item != null:
		item.select(0)  # emits item_selected -> _on_region_selected
		tree.scroll_to_item(item)
	while _loading > 0:
		await get_tree().process_frame


func _find_item(item: TreeItem, cc: String, region: int) -> TreeItem:
	for child in item.get_children():
		var meta: Variant = child.get_metadata(0)
		if meta is Dictionary and meta.cc == cc and meta.region == region:
			return child
		var found := _find_item(child, cc, region)
		if found != null:
			return found
	return null


func _on_item_collapsed(item: TreeItem) -> void:
	var meta: Variant = item.get_metadata(0)
	if not item.collapsed and meta is Dictionary and meta.region == -1:
		_open_country(item)


func _on_region_selected() -> void:
	var item := tree.get_selected()
	var meta: Variant = item.get_metadata(0) if item != null else null
	if not meta is Dictionary:
		return  # the "loading" placeholder
	if meta.region == -1:
		await _open_country(item)
		if tree.get_selected() != item:
			return  # the player picked something else while the country loaded
	if _cc != meta.cc or _region != meta.region:
		_cc = meta.cc
		_region = meta.region
		_refresh_lines()


## Fetches the country of `item` (once) and adds its region tree below it. A second call while
## the first still loads waits for it.
func _open_country(item: TreeItem) -> void:
	var meta: Dictionary = item.get_metadata(0)
	while item.has_meta("loading"):
		await get_tree().process_frame
	if item.has_meta("opened"):
		return
	item.set_meta("loading", true)
	_loading += 1
	status.text = "Linien werden geladen …"
	var country: Dictionary = await catalogue.country(meta.cc)
	_loading -= 1
	item.remove_meta("loading")
	for child in item.get_children():
		item.remove_child(child)
		child.free()
	if country.is_empty():
		_add_placeholder(item, "nicht verfügbar – erneut öffnen")
		status.text = "Linien nicht verfügbar: " + catalogue.last_error
		return
	item.set_meta("opened", true)
	status.text = "Stand der Daten: %s · © OpenStreetMap-Mitwirkende (ODbL)" % country.snapshot
	_add_regions(item, country, -1)
	item.collapsed = false
	if _cc == meta.cc:
		_refresh_lines()  # selected while it was loading (e.g. after expanding it)


## The unselectable child of a country not loaded yet (makes the tree show it as expandable).
func _add_placeholder(country_item: TreeItem, text := "wird geladen …") -> void:
	var placeholder := tree.create_item(country_item)
	placeholder.set_text(0, text)
	placeholder.set_selectable(0, false)


func _add_regions(parent_item: TreeItem, country: Dictionary, parent: int) -> void:
	for r: Dictionary in LineQuery.children(country, parent):
		var item := tree.create_item(parent_item)
		item.set_text(0, "%s  (%d)" % [r.name, r.lines])
		item.set_metadata(0, {"cc": country.cc, "region": r.index})
		item.collapsed = parent >= 0
		_add_regions(item, country, r.index)


func _country() -> Dictionary:
	return catalogue.loaded_country(_cc)


func _refresh_lines() -> void:
	lines_list.clear()
	var country := _country()
	if country.is_empty():
		_shown_lines = []
		_show_line({})  # e.g. the country failed to load: no line of another country stays
		return
	_shown_lines = LineQuery.search(country, search.text, _region)
	for line: Dictionary in _shown_lines:
		lines_list.add_item(line_label(country, line))
	if not _line.is_empty():
		var keep := _shown_lines.find(_line)
		if keep >= 0:
			lines_list.select(keep)
			return
	_show_line(_shown_lines[0] if _shown_lines.size() == 1 else {})
	if _shown_lines.size() == 1:
		lines_list.select(0)


## One row of the line list: "38  Rudolfstraße ↔ Jäger im Tal  ·  Linz", with marks for
## locally drivable lines and incomplete routes.
func line_label(country: Dictionary, line: Dictionary) -> String:
	var v: Dictionary = line.variants[0]
	var ends: String = "%s ↔ %s" % [v.from, v.to] if not (v.from.is_empty() and v.to.is_empty()) else line.name
	var text := "%s  %s" % [line.ref if not line.ref.is_empty() else "–", ends]
	if line.region >= 0:
		text += "  ·  " + country.regions[line.region].name
	if line.variants.any(func(x: Dictionary) -> bool: return _local_relations.has(x.relation)):
		text += "  ✓"
	if line.variants.any(func(x: Dictionary) -> bool: return x.incomplete):
		text += "  ⚠"
	return text


func _show_line(line: Dictionary) -> void:
	_line = line
	direction.clear()
	var empty := line.is_empty()
	direction.visible = not empty
	info.visible = not empty
	if empty:
		title.text = "Wähle links ein Gebiet und eine Linie." if not _cc.is_empty() or _loading > 0 else "Wähle links ein Land."
		warning.visible = false
		stops_list.clear()
		_variant = {}
		_update_start()
		return
	var country := _country()
	title.text = "Linie %s — %s" % [line.ref, line.name] if not line.ref.is_empty() else line.name
	var who := PackedStringArray()
	for s: String in [line.operator, line.network]:
		if not s.is_empty() and not who.has(s):
			who.append(s)
	var where: String = " › ".join(LineQuery.region_path(country, line.region)) if line.region >= 0 else country.name
	info.text = "%s\n%s · %d Haltestellen · %s" % [" · ".join(who) if not who.is_empty() else "Betreiber unbekannt",
		_km(line.length_m), line.stop_count, where]
	for v: Dictionary in line.variants:
		var label: String = "%s → %s" % [v.from, v.to] if not (v.from.is_empty() and v.to.is_empty()) else v.name
		direction.add_item(label + ("  ⚠" if v.incomplete else ""))
	direction.select(0)
	_show_variant(0)


func _show_variant(i: int) -> void:
	var country := _country()
	_variant = _line.variants[i]
	warning.visible = _variant.incomplete
	warning_link.text = "Relation %d auf openstreetmap.org ansehen" % _variant.relation
	warning_link.uri = LineCatalogue.relation_url(_variant.relation)
	_available = LineStart.available(country, _variant, places)
	stops_list.clear()
	for k in _variant.stops.size():
		var stop: Dictionary = country.stops[_variant.stops[k]]
		var stop_name: String = stop.name if not stop.name.is_empty() else "(ohne Namen)"
		stops_list.add_item("%d. %s%s" % [k + 1, stop_name, "   ✓ verfügbar" if _available[k] else ""])
	if _available.has(true):
		var first := _available.find(true)
		stops_list.select(first)
		stops_list.ensure_current_is_visible()
	status.text = ("%s · %s" % [_km(_variant.length_m), "Start an markierten Haltestellen möglich"]) \
		if _available.has(true) else "Dieses Gebiet ist noch nicht verfügbar (das Bauen auf Anfrage kommt später)."
	_update_start()


func _update_start() -> void:
	start_button.disabled = stops_list.get_selected_items().is_empty()


## Starts at the selected stop if the map there is available locally; else explains why not.
func start() -> void:
	var sel := stops_list.get_selected_items()
	if sel.is_empty() or _variant.is_empty() or _country().is_empty():
		return
	var place := LineStart.resolve(_country(), _variant, sel[0], places)
	if place.is_empty():
		status.text = "Dieses Gebiet ist noch nicht verfügbar (das Bauen auf Anfrage kommt später)."
		return
	start_requested.emit(place)


static func _km(metres: int) -> String:
	return ("%.1f km" % (metres / 1000.0)).replace(".", ",")
