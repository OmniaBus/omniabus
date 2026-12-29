extends "res://tests/framework/test_case.gd"
## The driving screen at the usual window sizes: nothing covers anything else, least of all the map
## data attribution (ODbL, CC BY). And what the driver panel shows.

const HUD := preload("res://ui/hud.gd")
const ATTRIBUTION := preload("res://ui/attribution.gd")
const TEXTS := ["Map data © OpenStreetMap contributors, ODbL 1.0 (https://www.openstreetmap.org/copyright)",
	"Datenquelle: BEV – Bundesamt für Eich- und Vermessungswesen, ALS DTM Höhenraster 1m, CC BY 4.0"]


class FakeWorld:
	extends Node
	var texts := TEXTS

	func attribution_text() -> String:
		return "\n".join(texts)


class FakeFly:
	extends Node
	var active := true

	func height_above_ground() -> float:
		return 1234.0

	func current_speed() -> float:
		return 400.0


func _screen(size: Vector2i, texts := TEXTS) -> SubViewport:
	var view := SubViewport.new()
	view.size = size
	var world := FakeWorld.new()
	world.name = "World"
	world.texts = texts
	view.add_child(world)
	var bus: Node = load("res://bus/bus.tscn").instantiate()
	bus.name = "Bus"
	view.add_child(bus)
	var hud := HUD.new()
	hud.name = "HUD"
	hud.bus_path = NodePath("../Bus")
	view.add_child(hud)
	var attribution := ATTRIBUTION.new()
	attribution.name = "Attribution"
	attribution.world_path = NodePath("../World")
	view.add_child(attribution)
	return add_to_tree(view)


## The global rects of everything the driving screen shows now.
func _shown(view: SubViewport) -> Dictionary:
	var hud := view.get_node("HUD")
	var out := {"attribution": view.get_node("Attribution").get_child(0)}
	for name in ["_panel", "_service_panel", "_fly_panel", "_hint", "_notice", "_map_status", "_map_warning", "_debug"]:
		out[name] = hud.get(name)
	for name in out.keys():
		if out[name].visible:
			out[name] = out[name].get_global_rect()
		else:
			out.erase(name)
	return out


func test_nothing_overlaps_and_the_attribution_stays_free() -> void:
	for size: Vector2i in [Vector2i(1152, 648), Vector2i(1280, 720), Vector2i(1600, 900), Vector2i(1920, 1080)]:
		for texts in [TEXTS, TEXTS + ["A third source, CC BY 4.0"]]:
			var view := _screen(size, texts)
			var hud := view.get_node("HUD")
			hud._service_panel.set_process(false)  # no service here: its largest state by hand
			hud._service_panel.visible = true
			hud._service_panel._stop.text = "Leonfeldner Straße / Autobahnauffahrt"
			hud._service_panel._line.text = "275  Sankt Valentin, Kabinenbahn - San Valentino, Cabinovia"
			hud._service_panel._where.text = "schon vorbei"
			hud._service_panel._deviation.text = "ohne Fahrplan"
			hud._service_panel._hint.text = "Falsche Richtung: bitte wenden"
			hud._debug.visible = true
			hud.show_notice("Haltestelle Knabenseminarstraße ausgelassen")
			for flying in [false, true]:
				hud._on_fly_toggled(flying)
				hud._service_panel.visible = not flying
				hud._fly_panel.set_process(false)
				hud._fly = null if not flying else FakeFly.new()
				for i in 3:
					await tree.process_frame
				hud._map_t = 100.0  # the map texts as during a download at the edge of the map
				hud._map_status.text = "Karte ↓ 12 Kacheln · 45,2 MB"
				hud._map_status.visible = true
				hud._map_warning.text = "Hier gibt es keine Kartendaten – bitte umkehren"
				hud._map_warning.visible = true
				for i in 2:
					await tree.process_frame
				var rects := _shown(view)
				assert_eq(rects.size(), 7 if flying else 8, str(rects.keys()))
				for a: String in rects:
					assert_true(Rect2(Vector2.ZERO, size).encloses(rects[a]), "%s %s: %s on the screen" % [size, a, rects[a]])
					for b: String in rects:
						if a < b:
							assert_false(rects[a].intersects(rects[b]), "%s: %s %s over %s %s" % [size, a, rects[a], b, rects[b]])
				if hud._fly:
					hud._fly.free()
					hud._fly = null
			view.free()


func test_the_help_hint_goes_away() -> void:
	var view := _screen(Vector2i(1280, 720))
	var hud := view.get_node("HUD")
	assert_true(hud._hint.visible)
	assert_true(hud._hint.text.contains("F1"))
	hud._process(9.0)
	assert_true(hud._hint.visible)
	hud._process(1.1)
	assert_false(hud._hint.visible)


func test_debug_table_is_off_until_f3() -> void:
	var view := _screen(Vector2i(1280, 720))
	var hud := view.get_node("HUD")
	assert_false(hud._debug.visible)
	var e := InputEventKey.new()
	e.physical_keycode = KEY_F3
	e.pressed = true
	hud._unhandled_input(e)
	hud._process(0.01)
	assert_true(hud._debug.visible)
	assert_true(hud._debug.text.contains("rpm"), "engine speed is in the table")


func test_driver_panel() -> void:
	var view := _screen(Vector2i(1280, 720))
	var panel: DriverPanel = view.get_node("HUD")._panel
	var bus := view.get_node("Bus")
	bus.parking_brake = true
	panel._process(1.0)
	assert_eq(panel._speed.text, "0")
	assert_eq(panel.lamp_color("parking"), UiStyle.AMBER)
	assert_eq(panel.lamp_color("stop_request"), DriverPanel.UNLIT, "dim until lit")
	bus.parking_brake = false
	panel._process(1.0)
	assert_eq(panel.lamp_color("parking"), DriverPanel.UNLIT)
	assert_eq([-1, 0, 3].map(DriverPanel.gear_text), ["R", "N", "D3"])
