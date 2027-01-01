extends MenuScreen
## Root screen of the main menu: the destination-display sign and the menu entries. Other
## features add their entry with add_entry() before the screen is pushed (main_menu.gd).
## Below the entries a banner tells the state of the map data (ADR 0019 §4.2): updating,
## offline with old data, no data at all, or "update the game". Entries marked with
## require_data() (Fahren, Karte) are disabled while there is no map data.

## LED matrix look over the sign: dark gaps between the "dots".
const SIGN_SHADER := """
shader_type canvas_item;
uniform float pitch = 4.0;
void fragment() {
	vec2 cell = fract(FRAGCOORD.xy / pitch);
	float gap = step(0.7, max(cell.x, cell.y));
	COLOR = vec4(0.0, 0.0, 0.0, 0.8 * gap);
}
"""

signal update_requested

var entries: VBoxContainer
## The hint about a newer version, below everything else so that nothing moves under the cursor
## when the answer arrives.
var update_button: Button
## Where the hint comes from (Game.updates; null = no hint).
var updates: UpdateCheck
## Map data state line under the entries ("" = hidden).
var banner: Label
## The map data the banner reports (WorldData.current() if unset).
var data: WorldData
var _needs_data: Array[Button] = []
var _pending: Array = []  # [text, action, hint] added before _build()
var _hint := ""
var _notice := {}  # a message from the game (failed start) that the entry hints must not hide


func _init() -> void:
	show_back = false
	show_header = false


## Adds a menu entry (large button). hint = status line text while the entry has the focus.
func add_entry(text: String, action: Callable, hint := "") -> Button:
	var b := Button.new()
	b.text = text
	b.theme_type_variation = "MenuEntry"
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.custom_minimum_size = Vector2(0, 52)
	b.pressed.connect(action)
	b.focus_entered.connect(_show_hint.bind(hint))
	b.mouse_entered.connect(_show_hint.bind(hint))
	if entries == null:
		_pending.append(b)
	else:
		entries.add_child(b)
	return b


## Marks an entry as useless without map data: disabled until the first sync succeeded.
func require_data(b: Button) -> void:
	_needs_data.append(b)


func entry(text: String) -> Button:
	for b in entries.get_children():
		if b is Button and b.text == text:
			return b
	return null


func _build() -> void:
	title = "OmniaBus"
	var row := HBoxContainer.new()
	row.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content.add_child(row)
	var column := VBoxContainer.new()
	column.custom_minimum_size = Vector2(420, 0)
	column.add_theme_constant_override("separation", 6)
	row.add_child(column)

	var top := Control.new()
	top.custom_minimum_size = Vector2(0, 12)
	column.add_child(top)
	column.add_child(_sign())
	var tagline := Label.new()
	tagline.text = "Open-Source-Bussimulator"
	tagline.theme_type_variation = "MutedLabel"
	column.add_child(tagline)
	var gap := Control.new()
	gap.custom_minimum_size = Vector2(0, 20)
	column.add_child(gap)
	entries = VBoxContainer.new()
	entries.add_theme_constant_override("separation", 4)
	column.add_child(entries)
	for b in _pending:
		entries.add_child(b)
	_pending.clear()
	banner = Label.new()
	banner.name = "DataBanner"
	banner.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	banner.custom_minimum_size = Vector2(420, 0)
	banner.visible = false
	column.add_child(banner)
	update_button = Button.new()
	update_button.name = "UpdateHint"
	update_button.theme_type_variation = "PrimaryButton"
	update_button.custom_minimum_size = Vector2(0, UiStyle.ROW_HEIGHT)
	update_button.pressed.connect(func(): update_requested.emit())
	# Off the last entry: "Beenden" must not be hit by mistake.
	var apart := MarginContainer.new()
	apart.add_theme_constant_override("margin_top", 16)
	apart.add_child(update_button)
	column.add_child(apart)
	if updates != null:
		updates.changed.connect(update_hint)
	update_hint()
	if data == null:
		data = WorldData.current()
	data.synced.connect(update_data_state)
	data.changed.connect(update_data_state)
	data.sync_started.connect(update_data_state)  # "werden heruntergeladen", not "fehlen"
	data.failed.connect(_on_data_failed)

	_hint = "Version %s · Kartendaten © OpenStreetMap-Mitwirkende (ODbL)" % InstallInfo.version_text()
	set_status(_hint)


## Each visit: a notice left by the game (why the last start failed, from the loading screen) shows
## in the status line until the player leaves the home screen. take_menu_notice() comes with the
## loading screen's menu-theme change (#42); until that is merged the game has none.
func on_shown() -> void:
	update_data_state()
	_notice = Game.take_menu_notice() if Game.has_method("take_menu_notice") else {}
	if not _notice.is_empty():
		set_status(String(_notice.text), String(_notice.get("tone", "error")))


func on_hidden() -> void:
	_notice = {}


func _on_data_failed(_reason: String) -> void:
	update_data_state()


## Banner text and tone for a WorldData state ({text, tone}; text "" = no banner).
static func data_banner(st: Dictionary) -> Dictionary:
	if st.get("update_game", false):
		return {"text": "Für neue Kartendaten bitte das Spiel aktualisieren. Alles Heruntergeladene lässt sich weiter fahren.", "tone": "warn"}
	if not st.has_data:
		if st.syncing:
			return {"text": "Kartendaten werden heruntergeladen …", "tone": "normal"}
		return {"text": "Kartendaten fehlen: Einmal ist eine Internetverbindung nötig.", "tone": "error"}
	if not st.online and not str(st.error).is_empty():
		var when := "unbekannt"
		if int(st.last_sync) > 0:
			var local := int(st.last_sync) + int(Time.get_time_zone_from_system().get("bias", 0)) * 60
			when = Time.get_date_string_from_unix_time(local)
		return {"text": "Offline — Kartendaten können veraltet sein (letzte Aktualisierung %s)." % when, "tone": "warn"}
	if st.syncing:
		return {"text": "Kartendaten werden aktualisiert …", "tone": "normal"}
	return {"text": "", "tone": "normal"}


## Shows the map data state and enables the entries that need data.
func update_data_state() -> void:
	if banner == null:
		return
	var st := data.state()
	var b := data_banner(st)
	banner.text = b.text
	banner.visible = not b.text.is_empty()
	banner.theme_type_variation = "WarnLabel" if b.tone in ["warn", "error"] else "MutedLabel"
	for e in _needs_data:
		e.disabled = not st.has_data


## A newer version, or one that cannot be checked; everything else stays silent (ADR 0021 §7).
func update_hint() -> void:
	var status := updates.shown() if updates != null else UpdateCheck.OFF
	update_button.visible = status in [UpdateCheck.AVAILABLE, UpdateCheck.UNVERIFIABLE]
	update_button.text = "Version %s ist da" % updates.latest.version if status == UpdateCheck.AVAILABLE \
			else "Update kann nicht geprüft werden"


func _show_hint(hint: String) -> void:
	if _notice.is_empty():
		set_status(hint if not hint.is_empty() else _hint)


## "OmniaBus" on a bus destination display: amber text on black behind an LED dot mask.
func _sign() -> Control:
	var sign := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.03, 0.03, 0.03)
	sb.border_color = UiStyle.RULE
	sb.set_border_width_all(3)
	sb.set_corner_radius_all(6)
	sb.content_margin_left = 22
	sb.content_margin_right = 22
	sb.content_margin_top = 6
	sb.content_margin_bottom = 6
	sign.add_theme_stylebox_override("panel", sb)
	var label := Label.new()
	label.text = "OmniaBus"
	label.theme_type_variation = "WordmarkLabel"
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sign.add_child(label)
	var dots := ColorRect.new()
	dots.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var mat := ShaderMaterial.new()
	mat.shader = Shader.new()
	mat.shader.code = SIGN_SHADER
	dots.material = mat
	sign.add_child(dots)
	return sign
