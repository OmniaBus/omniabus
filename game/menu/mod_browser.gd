extends MenuScreen
## Mod browser (ADR 0015, section 8; ADR 0019 §5.4): lists the packages of the mod index and the
## installed ones; Herunterladen / Aktualisieren (a newer non-withdrawn release) / Löschen (after a
## confirmation; deleting the chosen bus selects the default bus) through ModInstaller. Only in the main menu — never during a
## drive. Texts from the index are plain text (Labels, no BBCode). The index is fetched only
## when the browser opens or on "Index aktualisieren", and only if the player allows network
## access (Settings → Mods, with the pre-release and index URL options).
## Layout: search + filter ("Updates (n)") on top, package list | details; footer: index state,
## "Löschen …", "Index aktualisieren", primary "Herunterladen" / "Aktualisieren auf …".

const ConfirmScreen := preload("res://menu/confirm_screen.gd")

var installer: ModInstaller
var _index = null  # ModIndex index or null
var _loading := false  # an index refresh is running (no installs meanwhile)
var _leave_after_load := false  # back was pressed during the refresh: leave once it returned
var _index_url := ""
var _rows: Array[Dictionary] = []  # shown rows: {id, entry, installed, best}
var _installed := {}
var _list: ItemList
var _search: LineEdit
var _filter: OptionButton
var _status: Label  # = status_label
var _details: VBoxContainer
var _detail_labels := {}
var _install: Button  # = primary_button
var _remove: Button
var _refresh: Button
var _back: Button  # = back_button
var _progress: ProgressBar
var _message: Label


func _build() -> void:
	title = "Mods"
	installer = ModInstaller.new()
	add_child(installer)
	installer.progress.connect(_on_progress)
	_status = status_label
	_back = back_button

	var bar := HBoxContainer.new()
	content.add_child(bar)
	_search = LineEdit.new()
	_search.placeholder_text = "Name, Autor oder Lizenz suchen …"
	_search.clear_button_enabled = true
	_search.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_search.text_changed.connect(func(_t): _fill_list())
	bar.add_child(_search)
	_filter = OptionButton.new()
	_filter.custom_minimum_size = Vector2(180, 0)
	for f in ["Alle", "Installiert", "Updates"]:
		_filter.add_item(f)
	_filter.item_selected.connect(func(_i): _fill_list())
	bar.add_child(_filter)

	var split := HBoxContainer.new()
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content.add_child(split)
	_list = ItemList.new()
	_list.custom_minimum_size = Vector2(360, 0)
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.item_selected.connect(func(_i): _show_details())
	split.add_child(_list)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_stretch_ratio = 1.3
	split.add_child(scroll)
	_details = VBoxContainer.new()
	_details.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_details.add_theme_constant_override("separation", 6)
	scroll.add_child(_details)
	for key in ["name", "id", "authors", "license", "version", "installed", "size", "compat", "deps", "description"]:
		var l := Label.new()
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l.custom_minimum_size = Vector2(200, 0)
		if key == "name":
			l.theme_type_variation = "HeadingLabel"
		elif key in ["id", "size", "compat"]:
			l.theme_type_variation = "MutedLabel"
		_details.add_child(l)
		_detail_labels[key] = l
	_progress = ProgressBar.new()
	_progress.max_value = 1.0
	_progress.visible = false
	_details.add_child(_progress)
	_message = Label.new()
	_message.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_message.custom_minimum_size = Vector2(200, 0)
	_details.add_child(_message)

	_remove = add_action("Löschen …", ask_remove)
	_refresh = add_action("Index aktualisieren", refresh)
	_install = set_primary("Herunterladen", _on_install)
	refresh.call_deferred()


func default_focus() -> Control:
	return _search


## No leaving mid-install: it would cut the worker off. During an index refresh back cancels the
## fetch and leaves as soon as it returned (one frame): freeing the screen right away would leave
## the fetch coroutine running on a freed node.
func can_go_back() -> bool:
	if installer == null:
		return true
	if installer.busy:
		return false
	if _loading:
		_leave_after_load = true
		installer.http.cancel()
		_status.text = "Wird abgebrochen …"
		return false
	return true


## Reloads the index (network if allowed, else the cache) and the installed packages.
func refresh() -> void:
	if installer.busy or _loading:
		return
	_loading = true
	_refresh.disabled = true
	_show_details()
	_status.text = "Index wird geladen …"
	_index_url = ModIndex.url_from_settings(Game.settings)
	var r: Dictionary = await ModIndex.refresh(installer.http, _index_url, Game.settings.mods_allow_network)
	_index = r.index
	_loading = false
	_refresh.disabled = false
	if _leave_after_load:
		_leave_after_load = false
		go_back()
		return
	if _index != null:
		var withdrawn := ModInstaller.apply_withdrawals(_index)
		if not withdrawn.is_empty():
			_say("Vom Index zurückgezogen und deaktiviert: " + ", ".join(withdrawn))
	var when := ""
	if r.has("fetched") and r.fetched > 0:
		when = Time.get_datetime_string_from_unix_time(r.fetched + _utc_offset(), true)
	var unofficial := "" if _index_url == ModIndex.DEFAULT_URL else " Inoffizieller Index: " + ModText.plain(_index_url, 120)
	match r.source:
		"network": _status.text = "Index aktuell (%s)." % when
		"cache": _status.text = "Offline: gespeicherter Index vom %s. %s" % [when, r.warning]
		_: _status.text = "Kein Index verfügbar. %s" % r.warning
	if r.source != "network" and not Game.settings.mods_allow_network:
		_status.text += " Netzwerkzugriff ist aus (Einstellungen → Mods)."
	_status.text += unofficial
	_reload_installed()


func _utc_offset() -> int:
	return int(Time.get_time_zone_from_system().get("bias", 0)) * 60


func _reload_installed() -> void:
	_installed = ModInstaller.installed_packages()
	_fill_list()


func _fill_list() -> void:
	var selected := _selected_id()
	_rows.clear()
	_list.clear()
	var pre: bool = Game.settings.mods_prerelease
	var ids := {}
	if _index != null:
		for id in _index.packages:
			ids[id] = true
	for id in _installed:
		ids[id] = true
	var query := _search.text.strip_edges().to_lower()
	var updates := 0
	for id in ids:
		var best := ModInstaller.best_version(_index, id, pre) if _index != null else ""
		var entry: Dictionary = _index.packages[id].versions.get(best, {}) if not best.is_empty() else {}
		var have: Dictionary = _installed.get(id, {})
		if entry.is_empty() and have.is_empty():
			continue  # nothing installable and not installed (withdrawn, incompatible, …)
		var row := { "id": id, "entry": entry, "installed": have, "best": best }
		var update: bool = not have.is_empty() and not have.bundled and not best.is_empty() \
				and BusPackage.compare_versions(best, have.version) > 0
		row.update = update
		if update:
			updates += 1
		if _filter.selected == 1 and have.is_empty() or _filter.selected == 2 and not update:
			continue
		var text := _row_text(row)
		if not query.is_empty() and query not in (text + " " + id + " " + " ".join(_authors(row)) + " " + _license(row)).to_lower():
			continue
		_rows.append(row)
	_filter.set_item_text(2, "Updates (%d)" % updates)
	_rows.sort_custom(func(a, b): return _name(a).naturalnocasecmp_to(_name(b)) < 0)
	for row in _rows:
		_list.add_item(_row_text(row))
		if selected == row.id:
			_list.select(_list.item_count - 1)
	_show_details()


func _row_text(row: Dictionary) -> String:
	var tag := ""
	var have: Dictionary = row.installed
	if not have.is_empty():
		tag = "  [im Spiel]" if have.bundled else ("  [Update]" if row.update else "  [installiert]")
		if not have.disabled.is_empty():
			tag = "  [zurückgezogen]"
		elif have.get("broken", false):
			tag = "  [defekt]"
	return ModText.plain(_name(row), 80) + tag


func _name(row: Dictionary) -> String:
	return row.entry.get("name", row.installed.get("name", row.id))


func _authors(row: Dictionary) -> Array:
	return row.entry.get("authors", row.installed.get("authors", []))


func _license(row: Dictionary) -> String:
	return row.entry.get("license", row.installed.get("license", ""))


func _selected_id() -> String:
	var sel := _list.get_selected_items() if _list != null else PackedInt32Array()
	return _rows[sel[0]].id if not sel.is_empty() and sel[0] < _rows.size() else ""


func _selected_row() -> Dictionary:
	var sel := _list.get_selected_items()
	return _rows[sel[0]] if not sel.is_empty() and sel[0] < _rows.size() else {}


func _show_details() -> void:
	var row := _selected_row()
	for l in _detail_labels.values():
		l.text = ""
		l.visible = true
	_install.visible = false
	_remove.visible = false
	if row.is_empty():
		_detail_labels.name.text = "Paket auswählen" if not _rows.is_empty() else "Keine Pakete gefunden"
		return
	var e: Dictionary = row.entry
	var have: Dictionary = row.installed
	_detail_labels.name.text = ModText.plain(_name(row), 120)
	_detail_labels.id.text = row.id
	_detail_labels.authors.text = "Autoren: " + ", ".join(_authors(row).map(func(a): return ModText.plain(str(a), 80)))
	_detail_labels.license.text = "Lizenz: " + ModText.plain(_license(row), 200)
	if not row.best.is_empty():
		_detail_labels.version.text = "Version im Index: %s%s" % [row.best, "  (Vorabversion)" if "-" in row.best else ""]
		_detail_labels.size.text = "Größe: %s" % WorldData.size_text(int(e.size))
		var gv: String = e.get("game_version", "")
		_detail_labels.compat.text = "Passt zu dieser Spielversion (%s)%s" % [BusPackage.get_game_version(),
				", verlangt " + ModText.plain(gv, 64) if not gv.is_empty() else ""]
		var deps: Dictionary = e.dependencies
		_detail_labels.deps.text = "Benötigt: " + (", ".join(deps.keys().map(func(d): return "%s %s" % [d, deps[d]])) if not deps.is_empty() else "nichts")
	if not have.is_empty():
		var where := "im Spiel enthalten" if have.bundled else ("aus dem Index" if not have.sha256.is_empty() else "manuell installiert, ungeprüft")
		if have.get("broken", false):
			where = "lässt sich nicht laden — entfernen oder neu installieren"
		_detail_labels.installed.text = "Installiert: %s (%s)" % [have.version, where]
		if not have.disabled.is_empty():
			_detail_labels.installed.text += "\nZurückgezogen und deaktiviert: " + ModText.plain(have.disabled, 500)
	_detail_labels.description.text = ModText.plain(e.get("description", have.get("description", "")), 4096, true)
	var bundled: bool = have.get("bundled", false)
	_install.visible = not bundled and not row.best.is_empty() and (have.is_empty() or row.update
			or not have.disabled.is_empty() or have.get("broken", false))
	_install.text = "Aktualisieren auf %s" % row.best if not have.is_empty() else "Herunterladen"
	_install.disabled = installer.busy or _loading
	_remove.visible = not have.is_empty() and not bundled
	_remove.disabled = installer.busy or _loading
	for l in _detail_labels.values():
		l.visible = not l.text.is_empty()


func _on_install() -> void:
	var row := _selected_row()
	if row.is_empty() or _index == null:
		return
	_set_busy(true)
	_say("")
	var r: Dictionary = await installer.install(_index, _index_url, row.id, row.best, Game.settings.mods_prerelease)
	_set_busy(false)
	if r.ok:
		_say("Heruntergeladen: %s %s" % [ModText.plain(_name(row), 80), row.best])
	else:
		_say("Fehler: " + r.error, true)
	_reload_installed()
	_keep_focus()


## "Löschen …": asks first (a pushed confirmation, docs/ui/menu-guidelines.md).
func ask_remove() -> MenuScreen:
	var row := _selected_row()
	if row.is_empty() or stack == null:
		return null
	var c: MenuScreen = ConfirmScreen.new()
	c.question = "Mod löschen?"
	c.text = "%s wird von diesem Computer gelöscht. Unter Mods lässt es sich wieder herunterladen." % ModText.plain(_name(row), 80)
	if _is_chosen_bus(row.id):
		c.text += " Es ist der gewählte Bus: danach fährst du mit dem Standardbus."
	c.action_text = "Löschen"
	c.confirmed.connect(_on_remove.bind(row.id))
	return stack.push(c)


## True if `id` is the bus a drive would use now (the setting, or the automatic choice).
func _is_chosen_bus(id: String) -> bool:
	var have: Dictionary = _installed.get(id, {})
	return Game.settings.vehicle == id or (not have.is_empty()
			and VehicleCatalog.resolve(Game.settings.vehicle) == VehicleCatalog.USER_ROOT.path_join(id))


## Deletes package `id` (default: the selected one). Deleting the chosen bus selects the default bus.
func _on_remove(id := "") -> void:
	var row := _selected_row()
	if not id.is_empty():
		var found := _rows.filter(func(r: Dictionary) -> bool: return r.id == id)
		row = found[0] if not found.is_empty() else {"id": id, "entry": {}, "installed": _installed.get(id, {})}
	if row.is_empty():
		return
	var chosen := _is_chosen_bus(row.id)
	var problem := ModInstaller.uninstall(row.id)
	if problem.is_empty():
		if chosen:
			Game.set_setting("vehicle", VehicleCatalog.DEFAULT_ID)
		_say("Gelöscht: " + ModText.plain(_name(row), 80) + (" — der Standardbus ist jetzt gewählt." if chosen else ""))
	else:
		_say("Fehler: " + problem, true)
	_reload_installed()
	_keep_focus()


func _set_busy(on: bool) -> void:
	_progress.visible = on
	_progress.value = 0.0
	_refresh.disabled = on
	set_back_enabled(not on)  # leaving the menu mid-install would cut the worker off
	_show_details()


func _on_progress(text: String, fraction: float) -> void:
	_message.text = text
	_progress.value = fraction


## Result line below the details; errors in the warning colour.
func _say(text: String, error := false) -> void:
	_message.text = text
	_message.theme_type_variation = "WarnLabel" if error else ""


## After an install or removal the pressed button may be hidden (nothing left to install / remove),
## which drops the focus: give it to the list, else keyboard and gamepad have nothing to move.
func _keep_focus() -> void:
	if not is_inside_tree():
		return
	var f := get_viewport().gui_get_focus_owner()
	if f == null or not f.is_visible_in_tree():
		_list.grab_focus()
