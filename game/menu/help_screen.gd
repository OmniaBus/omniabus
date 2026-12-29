extends MenuScreen
## All keys (F1 while driving or flying, "Hilfe" in the pause menu): one card per subject with the
## keyboard, the gamepad and what they do. The switches of the bus's package are read from the bus.

const NONE := "–"
const SCROLL_STEP := 60  # px per press of up/down
## Cards by column: [title, rows [keyboard, gamepad, action]]; the switches' rows come from the bus.
const SWITCHES := "Türen und Haltestelle"
const COLUMNS := [
	[["Fahren", [["W  ↑", NONE, "Gas"], ["S  ↓", NONE, "Bremse"], ["A D  ← →", NONE, "Lenken"],
			["Leertaste", NONE, "Feststellbremse"], ["1  F", "Kreuz oben", "Vorwärts (D)"], ["2", "Kreuz links", "Neutral (N)"],
			["3  R", "Kreuz unten", "Rückwärts (R)"], ["L", NONE, "Licht"]]],
		[SWITCHES, []]],
	[["Kamera", [["C", NONE, "Außen / Fahrerplatz"], ["Maus rechts", NONE, "Umsehen (Klick: bleibt an)"],
			["Maus Mitte", NONE, "Ansicht zentrieren"], ["Mausrad", NONE, "Abstand"]]],
		["Anzeige", [["F1", NONE, "Hilfe"], ["F2", NONE, "Leistungsanzeige"], ["F3", NONE, "Raddaten"],
			["F4", NONE, "Kantenglättung"], ["Esc", "Start", "Pause und Einstellungen"]]]],
	[["Flugmodus", [["G", "Back", "Ein / aus"], ["W A S D", "Stick links", "Fliegen"], ["Maus rechts", "Stick rechts", "Umsehen"],
			["E  Leertaste", "RT", "Höher"], ["Q  Strg", "LT", "Tiefer"], ["Umschalt", "RB", "Schnell"], ["Alt", "LB", "Langsam"],
			["Mausrad", NONE, "Tempo"], ["H", "Y", "Zum Bus"], ["T", "X", "Nächste Haltestelle"]]],
		["Zeit", [["F6  F7", NONE, "Stunde zurück / vor"], ["F8", NONE, "Zeitraffer"]]]],
]
const SWITCH_LABELS := {"doors": "Türen", "door_front": "Vordertür", "door_rear": "Hintere Türen", "stop_request": "Haltewunsch",
	"kneel": "Absenken", "destination": "Zielanzeige"}

var scroll: ScrollContainer
var bus: Node
## Opened with F1: back drives on instead of showing the pause menu.
var drive_on: Callable


func _init() -> void:
	background_alpha = 0.88


func _build() -> void:
	title = "Hilfe"
	if drive_on.is_valid():
		back_text = "Weiterfahren"
	set_status("F1 oder Esc: schließen")
	scroll = ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	content.add_child(scroll)
	var columns := HBoxContainer.new()
	columns.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	columns.add_theme_constant_override("separation", UiStyle.GAP)
	scroll.add_child(columns)
	for column: Array in COLUMNS:
		var box := VBoxContainer.new()
		box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		box.add_theme_constant_override("separation", UiStyle.GAP)
		columns.add_child(box)
		for card: Array in column:
			box.add_child(_card(card[0], switch_rows(bus) if card[0] == SWITCHES else card[1]))


## In a small window the cards don't fit: up and down (arrows, d-pad, stick) scroll them, whatever has the focus.
func _input(event: InputEvent) -> void:
	if not is_visible_in_tree():
		return
	var step := int(event.is_action_pressed("ui_down", true)) - int(event.is_action_pressed("ui_up", true))
	if step != 0:
		scroll.scroll_vertical += step * SCROLL_STEP
		get_viewport().set_input_as_handled()


func default_focus() -> Control:
	return back_button


func go_back() -> void:
	if drive_on.is_valid():
		drive_on.call()
	else:
		super()


## The rows of the bus package's switches (only keys the bus accepted).
static func switch_rows(b: Node) -> Array:
	var rows := []
	if b and b.has_method("switch_key_help"):
		for entry: Array in b.switch_key_help():
			rows.append([entry[0], NONE, SWITCH_LABELS.get(entry[1], str(entry[1]).capitalize())])
	return rows if not rows.is_empty() else [["", "", "Dieser Bus hat keine Tasten dafür."]]


func _card(caption: String, rows: Array) -> PanelContainer:
	var card := PanelContainer.new()
	var box := VBoxContainer.new()
	card.add_child(box)
	_label(box, caption, "SectionLabel")
	var grid := GridContainer.new()
	grid.columns = 3
	grid.add_theme_constant_override("h_separation", 14)
	grid.add_theme_constant_override("v_separation", 2)
	box.add_child(grid)
	for head: String in ["Tastatur", "Gamepad", ""]:
		_label(grid, head, "SmallLabel")
	for row: Array in rows:
		_label(grid, row[0], "").custom_minimum_size = Vector2(108, 0)  # the same columns on every card
		_label(grid, row[1], "MutedLabel").custom_minimum_size = Vector2(96, 0)
		var what := _label(grid, row[2], "")
		what.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		what.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	return card


func _label(parent: Control, text: String, variation: String) -> Label:
	var l := Label.new()
	l.text = text
	l.theme_type_variation = variation
	parent.add_child(l)
	return l
