extends Control
## Main menu scene: a MenuStack with the home screen at its root (docs/ui/menu-guidelines.md).
## Home → Fahren (line picker → line page → bus page), Karte (tiles, fly mode), mods,
## settings, quit (ADR 0019 §5). Every screen is a MenuScreen; Esc / gamepad B go back one
## screen everywhere.
## Map data (ADR 0019 §4.2/4.3): the menu shows at once while the data layer syncs in the
## background; on entering the menu an older check than RECHECK_S is repeated. Without any map
## data a failed sync opens the "Kartendaten fehlen" screen.

const HomeScreen := preload("res://menu/home_screen.gd")
const LinePicker := preload("res://menu/line_picker.gd")
const ModBrowser := preload("res://menu/mod_browser.gd")
const SettingsScreen := preload("res://menu/settings_screen.gd")
const MapScreen := preload("res://menu/map_screen.gd")
const WorldErrorScreen := preload("res://menu/world_error_screen.gd")
const UpdateScreen := preload("res://menu/update_screen.gd")
const RECHECK_S := 15 * 60

var stack: MenuStack
var home: MenuScreen
var _lines: MenuScreen  # kept between visits: the catalogue is slow to load
var data: WorldData


func _ready() -> void:
	if Game.check_mode:
		return  # headless --check-package run: no menu
	ModInstaller.recover()  # an install interrupted by a crash
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	stack = MenuStack.new()
	add_child(stack)
	if data == null:
		data = WorldData.current()
	home = HomeScreen.new()
	home.data = data
	home.require_data(home.add_entry("Fahren", open_lines, "Linie, Richtung und Bus wählen"))
	home.require_data(home.add_entry("Karte", open_map, "Kacheln ansehen, herunterladen und im Flugmodus umsehen"))
	home.add_entry("Mods", open_mods, "Busse und Erweiterungen installieren")
	home.add_entry("Einstellungen", open_settings, "Anzeige, Grafik, Zeit, Wetter und Kartendaten")
	home.add_entry("Beenden", func(): get_tree().quit())
	home.updates = Game.updates
	home.update_requested.connect(open_update)
	stack.push(home)
	data.failed.connect(_on_data_failed)
	data.apply_settings(Game.settings)
	Game.settings_changed.connect(_on_settings_changed)
	check_data()
	if not Game.smoke_mode:  # no network there
		Game.updates.check_if_due()


func _on_settings_changed() -> void:
	data.apply_settings(Game.settings)


## Syncs the map data in the background unless a sync runs or the last one is recent.
func check_data() -> void:
	var st := data.state()
	if st.syncing:
		return
	if int(st.last_sync) > 0 and Time.get_unix_time_from_system() - float(st.last_sync) < RECHECK_S and st.has_data:
		return
	data.sync()


## Without any map data a failed sync gets its own screen (with "Erneut versuchen").
func _on_data_failed(reason: String) -> void:
	if not data.state().has_data and stack.top_screen() == home:
		open_data_error(reason)


func open_data_error(reason := "") -> MenuScreen:
	var s: MenuScreen = WorldErrorScreen.new()
	s.data = data
	s.reason = reason
	return stack.push(s)


func open_map() -> MenuScreen:
	var s: MenuScreen = MapScreen.new()
	s.data = data
	return stack.push(s)


func _exit_tree() -> void:
	if _lines != null and is_instance_valid(_lines) and _lines.get_parent() == null:
		_lines.free()


## Fahren: the line picker (kept between visits: the catalogue is slow to load). A new picker is
## made after a sync brought another catalogue.
func open_lines() -> MenuScreen:
	var source := data.catalogue_source()
	# A kept picker without a catalogue (none yet) or with an older one is made again.
	if _lines != null and source != null and (_lines.catalogue == null or _lines.catalogue.source.describe() != source.describe()):
		_lines.free()
		_lines = null
	if _lines == null:
		_lines = LinePicker.new()
		_lines.data = data
		_lines.free_on_pop = false
	return stack.push(_lines)


func open_mods() -> MenuScreen:
	return stack.push(ModBrowser.new())


func open_settings() -> MenuScreen:
	var s: MenuScreen = SettingsScreen.new()
	s.data = data
	return stack.push(s)


## "Neue Version": notes and the way to the download page.
func open_update() -> MenuScreen:
	var s: MenuScreen = UpdateScreen.new()
	s.updates = Game.updates
	return stack.push(s)
