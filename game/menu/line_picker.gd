extends MenuScreen
## "Fahren" → line picker (ADR 0019 §5.2): country → state → municipality on the left (catalogue
## regions), the lines on the right, filtered by free-text search (ref, name, from, to, operator,
## network, stops), mode and the toggles "nur fahrbare" (default on), "offline verfügbar" and
## "neu", sorted by ref (natural), name or length. Every row has the line colour, ref, ends and a
## status chip from LineAvailability: "offline ✓", "↓ 34 MB, davon 12 MB lokal", "Download nötig
## — offline", "nicht verfügbar", plus "OSM-Route unvollständig ⚠". "Weiter" (or a double click)
## opens the line page. The catalogue comes from the data layer (WorldData.catalogue_source()).
## Layout: search + mode + sort on top, toggles below, area tree | lines; footer: data state,
## primary "Weiter".

const LinePage := preload("res://menu/line_page.gd")
const SEARCH_DELAY := 0.15  # s after the last keystroke
const MODES := [["", "Alle Verkehrsmittel"], ["bus", "Bus"], ["trolleybus", "O-Bus"], ["tram", "Straßenbahn"]]
const SORTS := [["ref", "Nach Nummer"], ["name", "Nach Name"], ["length", "Nach Länge"]]

## Start of a drive (Game.start_at; tests replace it). Passed on to the line and bus pages.
var start := func(place: Dictionary) -> void: Game.start_at(place)
var data: WorldData
var catalogue: LineCatalogue

var tree: Tree
var search: LineEdit
var mode: OptionButton
var sort: OptionButton
var only_drivable: CheckButton
var only_offline: CheckButton
var only_new: CheckButton
var lines_list: ItemList
var next_button: Button  # = primary_button

var shown: Array = []  # lines in lines_list, same order
var _cc := ""
var _region := -1
var _avail := {}  # line id -> line_status()
var _new := {}  # line id -> true: drivable since the picker was last opened
var _judged := {}  # cc -> true once "neu" was decided for the country this visit
var _icons := {}  # colour -> ImageTexture
var _loading := 0
var _search_timer: Timer


func _build() -> void:
	title = "Fahren"
	if data == null:
		data = WorldData.current()
	var bar := HBoxContainer.new()
	content.add_child(bar)
	search = LineEdit.new()
	search.placeholder_text = "Linie, Ziel, Haltestelle oder Betreiber suchen …"
	search.clear_button_enabled = true
	search.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_search_timer = Timer.new()
	_search_timer.one_shot = true
	_search_timer.wait_time = SEARCH_DELAY
	_search_timer.timeout.connect(refresh_lines)
	add_child(_search_timer)
	search.text_changed.connect(func(_t): _search_timer.start())
	search.text_submitted.connect(func(_t): open_selected())
	bar.add_child(search)
	mode = _options(bar, MODES)
	sort = _options(bar, SORTS)

	var toggles := HBoxContainer.new()
	toggles.add_theme_constant_override("separation", 24)
	content.add_child(toggles)
	only_drivable = _toggle(toggles, "Nur fahrbare", true)
	only_offline = _toggle(toggles, "Offline verfügbar", false)
	only_new = _toggle(toggles, "Neu", false)

	var body := HBoxContainer.new()
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content.add_child(body)
	tree = Tree.new()
	tree.custom_minimum_size = Vector2(260, 0)
	tree.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tree.size_flags_stretch_ratio = 0.45
	tree.hide_root = true
	tree.item_selected.connect(_on_region_selected)
	tree.item_collapsed.connect(_on_item_collapsed)
	body.add_child(tree)
	lines_list = ItemList.new()
	lines_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lines_list.item_selected.connect(func(_i): _update_primary())
	lines_list.item_activated.connect(func(_i): open_selected())
	body.add_child(lines_list)

	next_button = set_primary("Weiter", open_selected)
	data.synced.connect(_on_data_changed)
	data.changed.connect(_on_data_changed)
	data.downloads_idle.connect(_on_data_changed)
	_update_primary()
	load_catalogue()


func default_focus() -> Control:
	return search


func on_shown() -> void:
	if not shown.is_empty():
		_on_data_changed()  # back from the line page: pins and downloads may have changed


func _options(parent: Control, items: Array) -> OptionButton:
	var ob := OptionButton.new()
	for it in items:
		ob.add_item(it[1])
		ob.set_item_metadata(ob.item_count - 1, it[0])
	ob.item_selected.connect(func(_i): refresh_lines())
	parent.add_child(ob)
	return ob


func _toggle(parent: Control, text: String, on: bool) -> CheckButton:
	var cb := CheckButton.new()
	cb.text = text
	cb.button_pressed = on
	cb.toggled.connect(func(_on): refresh_lines())
	parent.add_child(cb)
	return cb


func _on_data_changed() -> void:
	_avail.clear()
	refresh_lines()


## Loads the catalogue index and lists its countries (the chosen ones of the settings); opens
## the only one right away.
func load_catalogue() -> void:
	tree.clear()
	tree.create_item()
	if catalogue == null:
		var source := data.catalogue_source()
		if source == null:
			set_status("Linien noch nicht verfügbar. Der Linienkatalog kommt mit der nächsten Aktualisierung der Kartendaten.", "warn")
			return
		catalogue = LineCatalogue.new(source)
	_loading += 1
	set_status("Linienkatalog wird geladen …")
	var err: String = await catalogue.load_index() if catalogue.index.is_empty() else ""
	_loading -= 1
	if not is_instance_valid(self):
		return
	if not err.is_empty():
		set_status("Linienkatalog nicht verfügbar: " + err, "error")
		return
	set_status(_attribution(catalogue.index.snapshot))
	var countries := _countries()
	for c: Dictionary in countries:
		var item := tree.create_item(tree.get_root())
		item.set_text(0, "%s  (%d)" % [c.name if c.cc != "ZZ" else "Ohne Land", c.lines])
		item.set_metadata(0, {"cc": c.cc, "region": -1})
		item.collapsed = true
		_add_placeholder(item)
	var real := countries.filter(func(c: Dictionary) -> bool: return c.cc != "ZZ")
	if real.size() == 1:
		await select_region(real[0].cc)


## The catalogue's countries, narrowed to the setting world_countries ([] = all).
func _countries() -> Array:
	var chosen: Array = Game.settings.world_countries
	return catalogue.countries().filter(func(c: Dictionary) -> bool: return chosen.is_empty() or chosen.has(c.cc))


static func _attribution(snapshot: String) -> String:
	return "Stand der Daten: %s · © OpenStreetMap-Mitwirkende (ODbL)" % snapshot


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
		item.select(0)
		tree.scroll_to_item(item)
	while _loading > 0:
		await (Engine.get_main_loop() as SceneTree).process_frame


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
		return
	if meta.region == -1:
		await _open_country(item)
		if tree.get_selected() != item:
			return
	if _cc != meta.cc or _region != meta.region:
		_cc = meta.cc
		_region = meta.region
		refresh_lines()


func _open_country(item: TreeItem) -> void:
	var meta: Dictionary = item.get_metadata(0)
	while item.has_meta("loading"):
		await (Engine.get_main_loop() as SceneTree).process_frame
	if item.has_meta("opened"):
		return
	item.set_meta("loading", true)
	_loading += 1
	set_status("Linien werden geladen …")
	var country: Dictionary = await catalogue.country(meta.cc)
	_loading -= 1
	if not is_instance_valid(self):
		return
	item.remove_meta("loading")
	for child in item.get_children():
		item.remove_child(child)
		child.free()
	if country.is_empty():
		_add_placeholder(item, "nicht verfügbar – erneut öffnen")
		set_status("Linien nicht verfügbar: " + catalogue.last_error, "error")
		return
	item.set_meta("opened", true)
	set_status(_attribution(country.snapshot))
	_judge_new(country)
	_add_regions(item, country, -1)
	item.collapsed = false
	if _cc == meta.cc:
		refresh_lines()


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


## Decides once per visit and country which lines are "neu" (LineHistory).
func _judge_new(country: Dictionary) -> void:
	if _judged.has(country.cc):
		return
	_judged[country.cc] = true
	var drivable := []
	for line: Dictionary in country.lines:
		if line_status(line).state != WorldData.UNAVAILABLE:
			drivable.append(line.id)
	_new.merge(LineHistory.take_new(country.cc, drivable))


## Availability of a line = its best variant: {state, variant (index of the best), status}.
func line_status(line: Dictionary) -> Dictionary:
	if _avail.has(line.id):
		return _avail[line.id]
	var rank := {WorldData.LOCAL: 0, WorldData.DOWNLOADABLE: 1, WorldData.UNAVAILABLE: 2}
	var best := {}
	var best_k := 0
	for k in line.variants.size():
		var vs := data.variant_status(line.variants[k])
		if best.is_empty() or rank[vs.state] < rank[best.state] \
				or (vs.state == best.state and vs.bytes_total - vs.bytes_local < best.bytes_total - best.bytes_local):
			best = vs
			best_k = k
	var out := {"state": best.state, "variant": best_k, "status": best}
	_avail[line.id] = out
	return out


## Status chip of a line row (ADR 0019 §5.2).
func chip(line: Dictionary) -> String:
	var ls := line_status(line)
	var text := ""
	match ls.state:
		WorldData.LOCAL:
			text = "offline ✓"
		WorldData.DOWNLOADABLE:
			text = size_chip(ls.status) if data.state().online else "Download nötig — offline"
		_:
			text = "nicht verfügbar"
	if line.variants.any(func(v: Dictionary) -> bool: return v.incomplete):
		text += " · OSM-Route unvollständig ⚠"
	return text


## "↓ 34 MB, davon 12 MB lokal" / "↓ 34 MB".
static func size_chip(vs: Dictionary) -> String:
	var text := "↓ " + WorldData.size_text(int(vs.bytes_total))
	if int(vs.bytes_local) > 0:
		text += ", davon %s lokal" % WorldData.size_text(int(vs.bytes_local))
	return text


## True if the line can be started now: local, or downloadable while online.
func drivable(line: Dictionary) -> bool:
	var st: String = line_status(line).state
	return st == WorldData.LOCAL or (st == WorldData.DOWNLOADABLE and data.state().online)


func _country() -> Dictionary:
	return catalogue.loaded_country(_cc) if catalogue != null else {}


func refresh_lines() -> void:
	var keep := _selected_line()
	lines_list.clear()
	shown = []
	var country := _country()
	if not country.is_empty():
		var m: String = mode.get_item_metadata(mode.selected)
		for line: Dictionary in LineQuery.search(country, search.text, _region):
			if not m.is_empty() and line.mode != m:
				continue
			if only_drivable.button_pressed and not drivable(line):
				continue
			if only_offline.button_pressed and line_status(line).state != WorldData.LOCAL:
				continue
			if only_new.button_pressed and not _new.has(line.id):
				continue
			shown.append(line)
		_sort(shown)
		for line: Dictionary in shown:
			lines_list.add_item(row_text(country, line), _icon(line.colour))
			if not keep.is_empty() and keep.id == line.id:
				lines_list.select(lines_list.item_count - 1)
	if shown.size() == 1 and lines_list.get_selected_items().is_empty():
		lines_list.select(0)
	_update_primary()
	if _loading == 0 and not country.is_empty():
		if shown.is_empty():
			set_status("Keine Linie passt. „Nur fahrbare“ ausschalten zeigt auch Linien, deren Gebiet noch nicht gebaut ist."
					if only_drivable.button_pressed else "Keine Linie passt.")
		else:
			set_status("%d Linien · %s" % [shown.size(), _attribution(country.snapshot)])


## Sort by ref only without a search (the search sorts by relevance).
func _sort(lines: Array) -> void:
	if not search.text.strip_edges().is_empty():
		return
	match sort.get_item_metadata(sort.selected):
		"name":
			lines.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
				var c: int = LineQuery.fold(a.name).naturalnocasecmp_to(LineQuery.fold(b.name))
				return c < 0 if c != 0 else a.ref.naturalnocasecmp_to(b.ref) < 0)
		"length":
			lines.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
				return a.length_m > b.length_m if a.length_m != b.length_m else a.ref.naturalnocasecmp_to(b.ref) < 0)


## "38  Rudolfstraße ↔ Jäger im Tal  ·  Linz  —  offline ✓" (+ "  · neu").
func row_text(country: Dictionary, line: Dictionary) -> String:
	var v: Dictionary = line.variants[0]
	var ends: String = "%s ↔ %s" % [v.from, v.to] if not (v.from.is_empty() and v.to.is_empty()) else line.name
	var text := "%s  %s" % [line.ref if not line.ref.is_empty() else "–", ends]
	if line.region >= 0:
		text += "  ·  " + country.regions[line.region].name
	text += "   —   " + chip(line)
	if _new.has(line.id):
		text += "  · neu"
	return text


func _icon(colour: String) -> Texture2D:
	if not _icons.has(colour):
		var img := Image.create(14, 14, false, Image.FORMAT_RGBA8)
		img.fill(Color.from_string(colour, UiStyle.MUTED) if not colour.is_empty() else UiStyle.MUTED)
		_icons[colour] = ImageTexture.create_from_image(img)
	return _icons[colour]


func _selected_line() -> Dictionary:
	var sel := lines_list.get_selected_items()
	return shown[sel[0]] if not sel.is_empty() and sel[0] < shown.size() else {}


func _update_primary() -> void:
	next_button.disabled = _selected_line().is_empty()


## Opens the line page of the selected line.
func open_selected() -> MenuScreen:
	var line := _selected_line()
	if line.is_empty():
		return null
	var page: MenuScreen = LinePage.new()
	page.data = data
	page.country = _country()
	page.line = line
	page.variant_index = line_status(line).variant
	page.is_new = _new.has(line.id)
	page.start = start
	return stack.push(page)
