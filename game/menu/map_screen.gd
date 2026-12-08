extends MenuScreen
## "Karte" (ADR 0019 §5.1): the world tiles on a top-down map in their status colours over the
## overview layer, with a search for places (stops) and lines. A click on a tile shows its status,
## size, countries and lines on the right; "Hier umsehen" downloads its 3×3 if needed and starts
## fly mode there, "Herunterladen" / "Entfernen" act on the 3×3. Legend and cache use in the footer.
## Layout: search on top, map | tile panel; footer: cache use, Herunterladen, Entfernen, primary
## "Hier umsehen".

## Started with the place of "Hier umsehen" (Game.start_at; tests replace it).
var start := func(place: Dictionary) -> void: Game.start_at(place)

var data: WorldData
var map: TileMapView
var search: LineEdit
var results: ItemList
var panel: VBoxContainer
var tile_title: Label
var tile_text: Label
var legend: GridContainer
var download_button: Button
var remove_button: Button
var look_button: Button  # = primary_button

var catalogue: LineCatalogue
var _hits: Array = []  # search results: {text, at: Vector2 (z14), tiles?: Array}
var _lines_by_tile := {}  # Vector2i -> Array of line labels (built once the catalogue is loaded)
var _shown_before := false
var _stops: Array = []  # [folded name, name, z14 position] per distinct stop name (built once)


func _build() -> void:
	title = "Karte"
	if data == null:
		data = WorldData.current()
	search = LineEdit.new()
	search.placeholder_text = "Ort, Haltestelle oder Linie suchen …"
	search.clear_button_enabled = true
	search.text_changed.connect(func(_t): _search())
	search.text_submitted.connect(func(_t): _pick_result(0))
	content.add_child(search)
	results = ItemList.new()
	results.visible = false
	results.custom_minimum_size = Vector2(0, 120)
	results.item_activated.connect(_pick_result)
	results.item_clicked.connect(func(i, _p, _b): _pick_result(i))
	content.add_child(results)

	var body := HBoxContainer.new()
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", UiStyle.GAP)
	content.add_child(body)
	map = TileMapView.new()
	map.data = data
	map.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	map.tile_pressed.connect(show_tile)
	body.add_child(map)

	panel = VBoxContainer.new()
	panel.custom_minimum_size = Vector2(300, 0)
	panel.add_theme_constant_override("separation", 8)
	body.add_child(panel)
	tile_title = Label.new()
	tile_title.theme_type_variation = "HeadingLabel"
	tile_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	panel.add_child(tile_title)
	tile_text = Label.new()
	tile_text.theme_type_variation = "MutedLabel"
	tile_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	tile_text.size_flags_vertical = Control.SIZE_EXPAND_FILL
	panel.add_child(tile_text)
	panel.add_child(_legend())

	download_button = add_action("Herunterladen", download_selected)
	remove_button = add_action("Entfernen", remove_selected)
	look_button = set_primary("Hier umsehen", look_here)
	data.synced.connect(_on_synced)
	data.changed.connect(_on_synced)  # local data read: same refresh, no sync claimed
	data.failed.connect(_on_failed)
	data.tile_ready.connect(_on_tile_ready)  # single tiles: no full snapshot
	data.downloads_idle.connect(_on_downloads_idle)
	data.overview_updated.connect(_on_overview_updated)
	_center_on_data()
	show_tile(Vector2i(-1, -1))
	_load_catalogue()


func default_focus() -> Control:
	return map


## Back on the map (e.g. after "Cache leeren" in the settings): re-read the data. The first show
## follows _build, which read it already.
func on_shown() -> void:
	if _shown_before:
		_on_data_changed()
	_shown_before = true


func _on_synced() -> void:
	if map != null:
		map.reload_overview()
	_on_data_changed()


func _on_overview_updated() -> void:
	map.reload_overview()


func _on_downloads_idle() -> void:
	show_tile(map.selected)


func _on_failed(_reason: String) -> void:
	_update_status()


func _on_tile_ready(id: Vector2i) -> void:
	map.update_tiles([id])


func _on_data_changed() -> void:
	if map == null:
		return
	map.refresh()
	show_tile(map.selected)


## Starts on the installed tiles, else on everything in the index (Linz first in practice).
func _center_on_data() -> void:
	var all := data.tiles_in(Rect2i(0, 0, 1 << WorldData.ZOOM, 1 << WorldData.ZOOM))
	var installed := all.filter(func(t: Vector2i) -> bool: return data.tile_status(t) in ["current", "outdated", "pending", "retired"])
	map.fit.call_deferred(installed if not installed.is_empty() else all)


## The tile panel for `id` (Vector2i(-1, -1) = nothing selected).
func show_tile(id: Vector2i) -> void:
	map.selected = id
	if id.x < 0:
		tile_title.text = "Kachel auswählen"
		tile_text.text = "Klicke auf eine Kachel der Karte (oder Pfeiltasten und Enter), um sie herunterzuladen oder dort im Flugmodus umzusehen."
	else:
		var info := data.tile_info(id)
		tile_title.text = "Kachel %s" % WorldData.key(id)
		var lines := PackedStringArray()
		lines.append(status_text(info.status))
		if info.size > 0:
			lines.append("Größe: %s" % WorldData.size_text(info.size))
		if not info.cc.is_empty():
			lines.append("Länder: %s" % ", ".join(info.cc))
		if info.get("pinned", false):
			lines.append("Gehört zu einer Offline-Linie")
		var through: Array = _lines_by_tile.get(id, [])
		if not through.is_empty():
			lines.append("Linien: %s" % ", ".join(through.slice(0, 12)) + (" …" if through.size() > 12 else ""))
		tile_text.text = "\n".join(lines)
	_update_actions()
	_update_status()


static func status_text(status: String) -> String:
	match status:
		"current": return "Heruntergeladen, aktuell"
		"pending": return "Heruntergeladen, Update liegt bereit"
		"outdated": return "Heruntergeladen, neuere Version verfügbar"
		"missing": return "Verfügbar, nicht heruntergeladen"
		"too_new": return "Braucht eine neuere Spielversion"
		"retired": return "Heruntergeladen, nicht mehr im Index"
	return "Noch nicht gebaut"


## The 3×3 around the selected tile that "Herunterladen" would fetch / "Entfernen" would delete.
func _around() -> Array[Vector2i]:
	if map.selected.x < 0:
		return []
	return WorldData.ring(map.selected)


func _update_actions() -> void:
	var around := _around()
	var st := data.state()
	var can_get: bool = st.online and around.any(func(t: Vector2i) -> bool: return data.tile_status(t) in ["missing", "outdated"])
	var can_remove: bool = around.any(func(t: Vector2i) -> bool:
		return data.tile_status(t) in ["current", "outdated", "pending", "retired"] and not data.tile_info(t).get("pinned", false))
	download_button.disabled = not can_get
	remove_button.disabled = not can_remove
	var status := data.tile_status(map.selected) if map.selected.x >= 0 else "unavailable"
	# Fly mode needs the tile itself: installed, or downloadable now.
	look_button.disabled = map.selected.x < 0 or not (status in ["current", "outdated", "pending", "retired"]
			or (status == "missing" and st.online))


## Footer: sync state, else the cache use against the limit.
func _update_status() -> void:
	var st := data.state()
	if st.syncing:
		set_status("Kartendaten werden aktualisiert …")
		return
	if not st.has_data and not str(st.error).is_empty():
		set_status("Kartendaten nicht verfügbar: %s" % st.error, "error")
		return
	set_status(cache_text(data, Game.settings.world_cache_gb))


## "Speicher: 2,1 von 5 GB" (+ the offline-pins warning of ADR 0019 §4.7).
static func cache_text(d: WorldData, limit_gb: float) -> String:
	var u := d.disk_usage()
	var used := int(u.get("tiles", 0)) + int(u.get("pending", 0))
	var text := "Speicher: %s von %s" % [WorldData.size_text(used), "unbegrenzt" if limit_gb <= 0.0
			else WorldData.size_text(WorldData.cache_limit_bytes(limit_gb))]
	var pinned := d.pinned_bytes()
	if limit_gb > 0.0 and pinned > WorldData.cache_limit_bytes(limit_gb):
		text += " · Offline-Linien belegen %s, mehr als das Limit" % WorldData.size_text(pinned)
	return text


func download_selected() -> void:
	var ids := _around().filter(func(t: Vector2i) -> bool: return data.tile_status(t) in ["missing", "outdated"])
	if ids.is_empty():
		return
	data.download(ids, WorldData.PRIORITY_NOW)
	map.update_tiles(ids)
	set_status("Herunterladen: %d Kacheln …" % ids.size())
	_update_actions()


func remove_selected() -> void:
	var ids := _around().filter(func(t: Vector2i) -> bool:
		return data.tile_status(t) in ["current", "outdated", "pending", "retired"] and not data.tile_info(t).get("pinned", false))
	if ids.is_empty():
		return
	data.remove(ids)
	map.update_tiles(ids)
	var gone := ids.filter(func(t: Vector2i) -> bool: return data.tile_status(t) in ["missing", "too_new", "unavailable"]).size()
	show_tile(map.selected)
	if gone == ids.size():
		set_status("Entfernt: %d Kacheln." % gone, "ok")
	else:
		set_status("Entfernt: %d von %d Kacheln (geladene Kacheln bleiben bis zum Neuladen)." % [gone, ids.size()], "ok")


## Fly mode at the selected tile's centre (the loading screen downloads its 3×3 first).
func look_here() -> void:
	if map.selected.x < 0 or look_button.disabled:
		return
	start.call({"kind": "tile", "tile": WorldData.key(map.selected), "fly": true,
		"name": "Kachel %s" % WorldData.key(map.selected)})


func _legend() -> Control:
	legend = GridContainer.new()
	legend.columns = 2
	legend.add_theme_constant_override("h_separation", 8)
	for spec in [["current", "aktuell"], ["outdated", "veraltet"], ["missing", "nicht heruntergeladen"],
			["retired", "nicht mehr im Index"], ["too_new", "neuere Spielversion nötig"]]:
		var swatch := ColorRect.new()
		swatch.custom_minimum_size = Vector2(18, 14)
		swatch.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		var c: Color = TileMapView.STATUS_FILL[spec[0]]
		swatch.color = UiStyle.ASPHALT.lerp(Color(c, 1.0), c.a)  # as drawn on the map
		legend.add_child(swatch)
		var l := Label.new()
		l.text = spec[1]
		l.theme_type_variation = "SmallLabel"
		legend.add_child(l)
	return legend


# --- Search -----------------------------------------------------------------------------------

func _load_catalogue() -> void:
	if catalogue == null:
		var source := data.catalogue_source()
		if source == null:
			return
		catalogue = LineCatalogue.new(source)
	if catalogue.index.is_empty():
		var err: String = await catalogue.load_index()
		if not is_instance_valid(self) or not err.is_empty():
			return
	for c: Dictionary in catalogue.countries():
		var country: Dictionary = await catalogue.country(c.cc)
		if not is_instance_valid(self):
			return
		var folded := {}
		for st: Dictionary in country.get("stops", []):
			var key := LineQuery.fold(st.name)
			if not key.is_empty() and not folded.has(key):
				folded[key] = true
				_stops.append([key, st.name, WorldData.lonlat_to_tile(st.lon, st.lat)])
		for line: Dictionary in country.get("lines", []):
			var label: String = line.ref if not line.ref.is_empty() else line.name
			var seen := {}
			for v: Dictionary in line.variants:
				for t in LineCatalogue.tiles_of(v):
					if not seen.has(t):
						seen[t] = true
						if not _lines_by_tile.has(t):
							_lines_by_tile[t] = []
						_lines_by_tile[t].append(label)
	# The fallback background (no overview yet) also covers the catalogue's lines (ADR 0019 §5.5).
	for c: Dictionary in catalogue.countries():
		var r := Rect2i()
		for line: Dictionary in catalogue.loaded_country(c.cc).get("lines", []):
			for v: Dictionary in line.variants:
				for t in LineCatalogue.tiles_of(v):
					r = Rect2i(t, Vector2i.ONE) if r.size == Vector2i.ZERO else r.expand(t).expand(t + Vector2i.ONE)
		if r.size != Vector2i.ZERO:
			map.catalogue_extents[c.cc] = r
	map.refresh()
	for t in _lines_by_tile:
		var arr: Array = _lines_by_tile[t]
		arr.sort_custom(func(a: String, b: String) -> bool: return a.naturalnocasecmp_to(b) < 0)
	if map.selected.x >= 0:
		show_tile(map.selected)
	if not search.text.is_empty():
		_search()


func _search() -> void:
	_hits.clear()
	results.clear()
	var q := LineQuery.fold(search.text.strip_edges())
	if q.length() < 2 or catalogue == null:
		results.visible = false
		return
	for c: Dictionary in catalogue.countries():
		var country := catalogue.loaded_country(c.cc)
		if country.is_empty():
			continue
		for line: Dictionary in LineQuery.search(country, search.text).slice(0, 8):
			var v: Dictionary = line.variants[0]
			var tiles := LineCatalogue.tiles_of(v)
			if tiles.is_empty():
				continue
			_hits.append({"text": "Linie %s  %s" % [line.ref, line.name], "tiles": tiles})
	for st: Array in _stops:  # names folded once when the catalogue loaded
		if _hits.size() >= 20:
			break
		if st[0].contains(q):
			_hits.append({"text": "Haltestelle %s" % st[1], "at": st[2]})
	for h: Dictionary in _hits:
		results.add_item(h.text)
	results.visible = not _hits.is_empty()


func _pick_result(i: int) -> void:
	if i < 0 or i >= _hits.size():
		return
	var h: Dictionary = _hits[i]
	if h.has("tiles"):
		map.fit(h.tiles)
		show_tile(h.tiles[0])
	else:
		map.center = h.at
		map.zoom = maxf(map.zoom, 24.0)
		show_tile(Vector2i(floori(h.at.x), floori(h.at.y)))
	results.visible = false
	map.grab_focus()
