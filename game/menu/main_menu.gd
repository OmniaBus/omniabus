extends Control
## Main menu scene: a MenuStack with the home screen at its root (docs/ui/menu-guidelines.md).
## Home → start place, lines, look at the world (fly mode), mods, settings, quit. Every screen is a MenuScreen; Esc / gamepad B
## go back one screen everywhere.

const HomeScreen := preload("res://menu/home_screen.gd")
const StartPlaceScreen := preload("res://menu/start_place_screen.gd")
const LineBrowser := preload("res://menu/line_browser.gd")
const ModBrowser := preload("res://menu/mod_browser.gd")
const SettingsScreen := preload("res://menu/settings_screen.gd")
const RegionDownloadScreen := preload("res://menu/region_download_screen.gd")

var stack: MenuStack
var home: MenuScreen
## Start places of all local tiles (PlaceCatalog.places()), read once per menu visit.
var places := []
var _lines: MenuScreen  # kept between visits: the catalogue is slow to load


func _ready() -> void:
	if Game.check_mode:
		return  # headless --check-package run: no menu
	ModInstaller.recover()  # an install interrupted by a crash
	RegionDownload.recover()  # a region swap interrupted by a crash
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	places = PlaceCatalog.places()
	stack = MenuStack.new()
	add_child(stack)
	home = HomeScreen.new()
	home.add_entry("Fahren", open_start_place, "Startort und Bus wählen")
	home.add_entry("Linien", open_lines, "Eine Linie suchen und an einer Haltestelle starten")
	home.add_entry("Welt ansehen", open_fly, "Im Flugmodus frei über die Karte fliegen")
	home.add_entry("Mods", open_mods, "Busse und Erweiterungen installieren")
	for offer: Dictionary in RegionDownload.offers():  # curated regions not on this computer yet
		home.add_entry("%s herunterladen" % offer.name, open_region_download.bind(offer),
				"Die Region %s aus dem Internet laden (sonst beim ersten Start)" % offer.name)
	home.add_entry("Einstellungen", open_settings, "Anzeige, Grafik, Zeit und Wetter")
	home.add_entry("Beenden", func(): get_tree().quit())
	stack.push(home)


func _exit_tree() -> void:
	if _lines != null and is_instance_valid(_lines) and _lines.get_parent() == null:
		_lines.free()


func open_start_place() -> MenuScreen:
	var s := StartPlaceScreen.new()
	# Curated regions not on this computer: starting one downloads it first (Game.start_at).
	s.places = places + RegionDownload.offers()
	return stack.push(s)


## The start place screen for fly mode ("Welt ansehen").
func open_fly() -> MenuScreen:
	var s := StartPlaceScreen.new()
	s.places = places
	s.fly = true
	return stack.push(s)


func open_lines() -> MenuScreen:
	if _lines == null:
		_lines = LineBrowser.new()
		_lines.places = places
		_lines.free_on_pop = false
		_lines.start_requested.connect(func(place: Dictionary): Game.start_at(place))
	return stack.push(_lines)


func open_region_download(offer: Dictionary) -> MenuScreen:
	var s: MenuScreen = RegionDownloadScreen.new()
	s.region_id = offer.download_region
	s.region_name = offer.name
	s.installed.connect(func(_dir: String):
		places = PlaceCatalog.places()
		if _lines != null:
			_lines.places = places
		var b: Button = home.entry("%s herunterladen" % offer.name)
		if b != null:
			b.visible = false)
	return stack.push(s)


func open_mods() -> MenuScreen:
	return stack.push(ModBrowser.new())


func open_settings() -> MenuScreen:
	return stack.push(SettingsScreen.new())
