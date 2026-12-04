class_name MenuScreen
extends Control
## One screen of the menus (docs/ui/menu-guidelines.md). Every screen has the same scaffold:
##
##   header   [‹ Zurück] Title ........................ [header_tools]
##   content  (the screen's own controls; fills the rest)
##   footer   status text ........... [footer_actions] [primary action]
##
## The back button is always top left, the primary action always bottom right. A MenuStack
## shows the screens; Esc / gamepad B does the same as the back button.
##
## Subclasses fill `content` (and optionally `header_tools`, `footer_actions`) in `_build()`,
## set the primary action with `set_primary()` and may override the hooks below.

## Emitted when the back button is pressed or Esc arrives; the MenuStack pops the screen.
signal back_requested

## Header title.
@export var title := "":
	set(value):
		title = value
		if title_label != null:
			title_label.text = value
## Text of the back button ("Zurück"; the pause screen says "Weiterfahren").
var back_text := "Zurück":
	set(value):
		back_text = value
		_apply_flags()
## False hides the back button (the home screen; Esc then does nothing there).
var show_back := true:
	set(value):
		show_back = value
		_apply_flags()
## False hides the whole header band (only the home screen: its sign is the title).
var show_header := true:
	set(value):
		show_header = value
		_apply_flags()
## Background alpha: 1 = opaque asphalt; the pause screen lets the paused world show through.
var background_alpha := 1.0
## False keeps the screen alive when it is popped (e.g. a browser whose data is slow to load);
## the owner frees it.
var free_on_pop := true

## Set by the MenuStack when the screen is pushed.
var stack: MenuStack

var header: PanelContainer
var back_button: Button
var title_label: Label
var header_tools: HBoxContainer
## Where the screen's controls go (VBoxContainer, fills the space between header and footer).
var content: VBoxContainer
var footer: PanelContainer
var status_label: Label
var footer_actions: HBoxContainer
var primary_button: Button

var _built := false


func _ready() -> void:
	if not _built:
		_build_scaffold()
		_built = true
		_build()
		_apply_flags()


## Fill `content` here. Called once, after the scaffold exists.
func _build() -> void:
	pass


## The control that gets the focus when the screen is shown (first time and after a pop back to
## it unless the previously focused control still exists). Default: the first focusable control
## of the content, else the primary action, else the back button.
func default_focus() -> Control:
	var first := _first_focusable(content)
	if first != null:
		return first
	if primary_button.visible and not primary_button.disabled:
		return primary_button
	return back_button if back_button.visible else null


## False blocks leaving the screen (back button, Esc), e.g. while a download runs.
func can_go_back() -> bool:
	return true


## Called by the stack each time the screen becomes the top screen (also after a pop back to it).
func on_shown() -> void:
	pass


## Called by the stack when another screen covers this one or it is popped.
func on_hidden() -> void:
	pass


## Sets the primary action (bottom right). An empty text hides it.
func set_primary(text: String, action: Callable = Callable()) -> Button:
	primary_button.text = text
	primary_button.visible = not text.is_empty()
	for c in primary_button.pressed.get_connections():
		primary_button.pressed.disconnect(c.callable)
	if action.is_valid():
		primary_button.pressed.connect(action)
	_apply_flags()
	return primary_button


## Adds a secondary action to the footer, left of the primary action.
func add_action(text: String, action: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(0, UiStyle.ROW_HEIGHT)
	b.pressed.connect(action)
	footer_actions.add_child(b)
	_apply_flags()
	return b


## Status line at the bottom left. tone: normal | ok | warn | error (UiStyle.TONES).
func set_status(text: String, tone := "normal") -> void:
	status_label.text = text
	status_label.add_theme_color_override("font_color", UiStyle.TONES.get(tone, UiStyle.MUTED))


## What the back button and Esc do: ask the stack to pop this screen.
func go_back() -> void:
	if stack != null and stack.top_screen() != self:
		return  # covered: only the top screen may go back
	if back_button.visible and not back_button.disabled and can_go_back():
		back_requested.emit()


## Enables or disables leaving (greys out the back button). Use with can_go_back().
func set_back_enabled(on: bool) -> void:
	back_button.disabled = not on


func _build_scaffold() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var bg := Panel.new()
	bg.name = "Background"
	bg.theme_type_variation = "ScreenBackground"
	bg.self_modulate = Color(1, 1, 1, background_alpha)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bg)
	var column := VBoxContainer.new()
	column.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	column.add_theme_constant_override("separation", 0)
	add_child(column)

	header = PanelContainer.new()
	header.theme_type_variation = "HeaderBar"
	column.add_child(header)
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", UiStyle.GAP)
	header.add_child(head)
	back_button = Button.new()
	back_button.name = "Back"
	back_button.theme_type_variation = "BackButton"
	back_button.text = "‹  " + back_text
	back_button.custom_minimum_size = Vector2(0, UiStyle.ROW_HEIGHT)
	back_button.visible = show_back
	back_button.pressed.connect(go_back)
	head.add_child(back_button)
	title_label = Label.new()
	title_label.theme_type_variation = "TitleLabel"
	title_label.text = title
	title_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	head.add_child(title_label)
	header_tools = HBoxContainer.new()
	head.add_child(header_tools)

	var body := MarginContainer.new()
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	for side in ["left", "right"]:
		body.add_theme_constant_override("margin_" + side, UiStyle.MARGIN)
	for side in ["top", "bottom"]:
		body.add_theme_constant_override("margin_" + side, UiStyle.CONTENT_VMARGIN)
	column.add_child(body)
	content = VBoxContainer.new()
	content.add_theme_constant_override("separation", UiStyle.GAP)
	body.add_child(content)

	footer = PanelContainer.new()
	footer.theme_type_variation = "FooterBar"
	column.add_child(footer)
	var foot := HBoxContainer.new()
	foot.add_theme_constant_override("separation", UiStyle.GAP)
	footer.add_child(foot)
	status_label = Label.new()
	status_label.theme_type_variation = "MutedLabel"
	status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	status_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status_label.custom_minimum_size = Vector2(0, UiStyle.ROW_HEIGHT)
	foot.add_child(status_label)
	footer_actions = HBoxContainer.new()
	foot.add_child(footer_actions)
	primary_button = Button.new()
	primary_button.name = "Primary"
	primary_button.theme_type_variation = "PrimaryButton"
	primary_button.custom_minimum_size = Vector2(180, UiStyle.ROW_HEIGHT + 4)
	primary_button.visible = false
	foot.add_child(primary_button)


## Applies back_text / show_back / show_header (also when they change after the build). The footer
## band always shows (even when empty), so the content ends at the same height on every screen.
func _apply_flags() -> void:
	if back_button == null:
		return
	back_button.text = "‹  " + back_text
	back_button.visible = show_back
	header.visible = show_header


static func _first_focusable(node: Node) -> Control:
	for child in node.get_children():
		if child is Control and not (child as Control).is_visible_in_tree():
			continue
		if child is Control and (child as Control).focus_mode == Control.FOCUS_ALL \
				and not (child is BaseButton and (child as BaseButton).disabled):
			return child
		var found := _first_focusable(child)
		if found != null:
			return found
	return null
