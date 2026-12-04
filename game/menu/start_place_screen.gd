extends MenuScreen
## Start place: search over the places of all local tiles (PlaceCatalog), pick the bus, go.
## With `fly` ("Welt ansehen") the place starts in fly mode (world/fly_mode.gd).

## PlaceCatalog.places(); set before the screen is pushed (else read on _build).
var places := []
## Start in fly mode: the ghost camera instead of the driver's seat.
var fly := false
var search: LineEdit
var list: ItemList
var bus: OptionButton
## Places shown in `list`, same order.
var shown := []
var _vehicles: Array[Dictionary] = []


func _build() -> void:
	title = "Welt ansehen" if fly else "Fahren"
	if places.is_empty():
		places = PlaceCatalog.places()
	search = LineEdit.new()
	search.placeholder_text = "Ort, Haltestelle oder Region suchen …"
	search.clear_button_enabled = true
	search.text_changed.connect(func(_t): _filter())
	search.text_submitted.connect(func(_t): go())
	content.add_child(search)

	list = ItemList.new()
	list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	list.item_selected.connect(func(_i): _update_primary())
	list.item_activated.connect(func(_i): go())
	content.add_child(list)

	var bus_row := HBoxContainer.new()
	content.add_child(bus_row)
	var bus_label := Label.new()
	bus_label.text = "Bus"
	bus_label.custom_minimum_size = Vector2(120, 0)
	bus_row.add_child(bus_label)
	bus = OptionButton.new()
	bus.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bus.item_selected.connect(func(i): Game.set_setting("vehicle", _vehicles[i].id))
	bus_row.add_child(bus)

	set_primary("Losfliegen" if fly else "Losfahren", go)
	_filter()


func default_focus() -> Control:
	return search


## Back from the mod browser a bus may have been installed or removed.
func on_shown() -> void:
	_fill_vehicles()


## Lists the available buses and selects the one that would be used (setting, else automatic).
func _fill_vehicles() -> void:
	_vehicles = VehicleCatalog.packages()
	bus.clear()
	var chosen := VehicleCatalog.resolve(Game.settings.vehicle, _vehicles)
	for i in _vehicles.size():
		var v: Dictionary = _vehicles[i]
		bus.add_item("%s  (%s%s)" % [v.name, v.version, ", installiert" if v.installed else ""])
		if v.dir == chosen:
			bus.select(i)
	bus.disabled = _vehicles.size() < 2 or OS.has_environment("OMNIABUS_BUS")


func _filter() -> void:
	list.clear()
	shown = PlaceCatalog.search(places, search.text)
	for p in shown:
		list.add_item("%s  ·  %s  —  %s" % [p.name, p.region, p.detail])
	if shown.size() > 0 and not search.text.is_empty():
		list.select(0)
		list.ensure_current_is_visible()
	_update_primary()
	if places.is_empty():
		set_status("Keine Karten gefunden. Kacheln liegen in ~/OmniaBus/data/tiles oder OMNIABUS_TILE.", "warn")
	elif shown.is_empty():
		set_status("Kein Startort passt zu „%s“." % search.text)
	else:
		set_status("%d Startorte" % shown.size() if search.text.is_empty() else "%d von %d Startorten" % [shown.size(), places.size()])


func _update_primary() -> void:
	primary_button.disabled = list.get_selected_items().is_empty()


## Starts at the selected place.
func go() -> void:
	var place := chosen_place()
	if not place.is_empty():
		Game.start_at(place)


## The selected place as Game.start_at gets it (with `fly`: a copy marked fly), {} if none.
func chosen_place() -> Dictionary:
	var sel := list.get_selected_items()
	if sel.is_empty():
		return {}
	var place: Dictionary = shown[sel[0]]
	if fly:
		place = place.duplicate()
		place.fly = true
	return place
