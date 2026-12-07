extends Control
## Main menu scene: a MenuStack with the home screen at its root (docs/ui/menu-guidelines.md).
## Home → start place, lines, map (tiles, fly mode), mods, settings, quit. Every screen is a
## MenuScreen; Esc / gamepad B go back one screen everywhere.
## Map data (ADR 0019 §4.2/4.3): the menu shows at once while the data layer syncs in the
## background; on entering the menu an older check than RECHECK_S is repeated. Without any map
## data a failed sync opens the "Kartendaten fehlen" screen.

const HomeScreen := preload("res://menu/home_screen.gd")
const StartPlaceScreen := preload("res://menu/start_place_screen.gd")
const LineBrowser := preload("res://menu/line_browser.gd")
const ModBrowser := preload("res://menu/mod_browser.gd")
const SettingsScreen := preload("res://menu/settings_screen.gd")
const MapScreen := preload("res://menu/map_screen.gd")
const WorldErrorScreen := preload("res://menu/world_error_screen.gd")
const RECHECK_S := 15 * 60

var stack: MenuStack
var home: MenuScreen
## Start places of all local tiles (PlaceCatalog.places()), read once per menu visit.
var places := []
var _lines: MenuScreen  # kept between visits: the catalogue is slow to load
var data: WorldData


func _ready() -> void:
	if Game.check_mode:
		return  # headless --check-package run: no menu
	ModInstaller.recover()  # an install interrupted by a crash
	RegionDownload.recover()  # a region swap interrupted by a crash
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	places = PlaceCatalog.places()
	stack = MenuStack.new()
	add_child(stack)
	if data == null:
		data = WorldData.current()
	home = HomeScreen.new()
	home.data = data
	home.add_entry("Fahren", open_start_place, "Startort und Bus wählen")
	home.add_entry("Linien", open_lines, "Eine Linie suchen und an einer Haltestelle starten")
	home.require_data(home.add_entry("Karte", open_map, "Kacheln ansehen, herunterladen und im Flugmodus umsehen"))
	home.add_entry("Mods", open_mods, "Busse und Erweiterungen installieren")
	home.add_entry("Einstellungen", open_settings, "Anzeige, Grafik, Zeit, Wetter und Kartendaten")
	home.add_entry("Beenden", func(): get_tree().quit())
	stack.push(home)
	data.failed.connect(_on_data_failed)
	data.apply_settings(Game.settings)
	Game.settings_changed.connect(_on_settings_changed)
	check_data()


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


func open_start_place() -> MenuScreen:
	var s := StartPlaceScreen.new()
	# Curated regions not on this computer: starting one downloads it first (Game.start_at).
	s.places = places + RegionDownload.offers()
	return stack.push(s)


func open_lines() -> MenuScreen:
	if _lines == null:
		_lines = LineBrowser.new()
		_lines.places = places
		_lines.free_on_pop = false
		_lines.start_requested.connect(func(place: Dictionary): Game.start_at(place))
	return stack.push(_lines)


func open_mods() -> MenuScreen:
	return stack.push(ModBrowser.new())


func open_settings() -> MenuScreen:
	var s: MenuScreen = SettingsScreen.new()
	s.data = data
	return stack.push(s)
