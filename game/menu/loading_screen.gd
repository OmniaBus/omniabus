class_name LoadingScreen
extends CanvasLayer
## Loading screen between the menu and the world (Game.start_at): a large image area on top (a
## picture of the region once there is one; until then a calm gradient with the line and the
## start place), below it what is being loaded and a progress bar. Stays on top of everything
## and keeps processing while the tree is paused. Looks come from the shared menu theme
## (menu/ui: UiStyle, type variations LineBadge, LineBadgeLabel, LoadingTitle; docs/ui/menu-guidelines.md).

signal back_requested  # "Zurück zum Hauptmenü" after a failed load

const SCENE_SHARE := 0.05  # progress share of loading the scene (the rest: the region)
const WORLD_TO := 0.98  # progress when the region is complete (1.0: the world is drawn)
const SHOW_FRAMES := 3  # frames the world is drawn behind the screen before it goes
const IMAGE_DIR := "res://assets/loading/"  # <region id>.jpg / .png, else the placeholder
const MARGIN := UiStyle.MARGIN * 2  # left and right edge of the title and the progress

var fraction := 0.0  # shown progress 0..1, never decreasing
var text := ""
var failed := false  # show_error ran: the back button leaves a failed load (not a cancelled download)
var _bar: ProgressBar
var _step: Label
var _percent: Label
var _back: Button
var _root: Control
var _place := {}


func _init() -> void:
	layer = 100
	process_mode = Node.PROCESS_MODE_ALWAYS
	_root = Control.new()
	_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_STOP  # nothing below takes clicks while loading
	_root.theme = UiStyle.theme()
	add_child(_root)
	var bg := Panel.new()
	bg.theme_type_variation = "ScreenBackground"
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(bg)


## Builds the screen for start place `place` (Game.start_place: name, region, ref/line, towards, …).
func setup(place: Dictionary) -> void:
	_place = place
	var image := Control.new()
	image.name = "Image"
	image.anchor_right = 1.0
	image.anchor_bottom = 0.78
	image.clip_contents = true
	_root.add_child(image)
	var tex := image_for(place)
	if tex:
		var pic := TextureRect.new()
		pic.texture = tex
		pic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		pic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
		pic.set_anchors_preset(Control.PRESET_FULL_RECT)
		image.add_child(pic)
	else:
		image.add_child(_placeholder())
	image.add_child(_fade())
	image.add_child(_title(place))

	var bottom := MarginContainer.new()
	bottom.anchor_top = 0.78
	bottom.anchor_right = 1.0
	bottom.anchor_bottom = 1.0
	for side in ["left", "right"]:
		bottom.add_theme_constant_override("margin_" + side, MARGIN)
	bottom.add_theme_constant_override("margin_top", UiStyle.MARGIN)
	bottom.add_theme_constant_override("margin_bottom", UiStyle.MARGIN)
	_root.add_child(bottom)
	var box := VBoxContainer.new()
	bottom.add_child(box)
	var row := HBoxContainer.new()
	box.add_child(row)
	_step = Label.new()
	_step.name = "Step"
	_step.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_step.clip_text = true
	row.add_child(_step)
	_percent = Label.new()
	_percent.theme_type_variation = "SectionLabel"
	row.add_child(_percent)
	_bar = ProgressBar.new()
	_bar.show_percentage = false
	_bar.min_value = 0.0
	_bar.max_value = 1.0
	_bar.step = 0.0
	_bar.custom_minimum_size = Vector2(0, 10)
	box.add_child(_bar)
	_back = Button.new()
	_back.text = "Zurück zum Hauptmenü"
	_back.theme_type_variation = "PrimaryButton"  # the screen's one action, bottom right
	_back.visible = false
	_back.size_flags_horizontal = Control.SIZE_SHRINK_END
	_back.custom_minimum_size = Vector2(0, UiStyle.ROW_HEIGHT)
	_back.pressed.connect(func() -> void: back_requested.emit())
	box.add_child(_back)
	_show()


## A picture for the place's region (IMAGE_DIR/<region id>.jpg or .png), or null: placeholder.
static func image_for(place: Dictionary) -> Texture2D:
	var region := str(place.get("tile_dir", "")).get_file()
	if region.is_empty():
		return null
	for ext: String in ["jpg", "png", "webp"]:
		var path := IMAGE_DIR + region + "." + ext
		if ResourceLoader.exists(path):
			return load(path) as Texture2D
	return null


## Title lines for `place`: [badge (line, may be ""), title, subtitle].
static func titles(place: Dictionary) -> Array:
	if place.get("test_track", false):
		return ["", str(place.get("name", "Teststrecke")), str(place.get("detail", ""))]
	# Store starts carry the catalogue line id in `line` ("r1148642") and the number in `ref`.
	var line := str(place.get("ref", place.get("line", "")))
	var towards := str(place.get("towards", ""))
	var name := str(place.get("name", ""))
	var region := str(place.get("region", ""))
	var sub := " · ".join(PackedStringArray([name, region].filter(func(s: String) -> bool: return not s.is_empty())))
	if not towards.is_empty():
		return [line, "Richtung " + towards, "Start: " + sub]
	if not name.is_empty():
		return [line, name, region]
	return [line, "OmniaBus", region]


## Progress `f` (0..1 of the whole load) and what is loading; the bar never goes back.
func set_progress(f: float, what: String) -> void:
	fraction = clampf(maxf(f, fraction), 0.0, 1.0)
	text = what
	_show()


## Progress of the region load (TileWorld.load_progress, 0..1) mapped after the scene's share.
func set_world_progress(f: float, what: String) -> void:
	set_progress(SCENE_SHARE + (WORLD_TO - SCENE_SHARE) * clampf(f, 0.0, 1.0), what)


func show_error(message: String) -> void:
	failed = true
	text = message
	if _step:
		_step.theme_type_variation = "WarnLabel"
		_back.visible = true
		_back.grab_focus()
	_show()


## Offers the way back while the running step can still be abandoned (a region download):
## the button says `label` and emits back_requested; "" hides it again.
func set_back_text(label: String) -> void:
	if _back == null:
		return
	_back.text = label if not label.is_empty() else "Zurück zum Hauptmenü"
	_back.visible = not label.is_empty()
	if _back.visible:
		_back.grab_focus()


## Esc / gamepad B (ui_cancel) never reach the menu hidden below the screen; they press the
## back button while it is shown (download running, load failed).
func _input(event: InputEvent) -> void:
	if event.is_echo() or not event.is_pressed() or not event.is_action("ui_cancel", true):
		return
	get_viewport().set_input_as_handled()
	if _back != null and _back.visible:
		back_requested.emit()


## Fades out and frees itself.
func close() -> void:
	var tween := create_tween()
	tween.tween_property(_root, "modulate:a", 0.0, 0.25)
	tween.tween_callback(queue_free)


func _show() -> void:
	if _step == null:
		return
	_step.text = text
	_percent.text = "%d %%" % roundi(fraction * 100.0)
	_bar.value = fraction


## Night sky over the amber glow of a town: a quiet stand-in until there are pictures.
func _placeholder() -> Control:
	var g := Gradient.new()
	g.offsets = PackedFloat32Array([0.0, 0.55, 0.85, 1.0])
	g.colors = PackedColorArray([UiStyle.ASPHALT, UiStyle.SHELTER_HI, UiStyle.RULE.lerp(UiStyle.AMBER_DIM, 0.4),
		UiStyle.AMBER_DIM])
	var gt := GradientTexture2D.new()
	gt.gradient = g
	gt.fill_from = Vector2(0.5, 0.0)
	gt.fill_to = Vector2(0.5, 1.0)
	gt.width = 4
	gt.height = 256
	var rect := TextureRect.new()
	rect.name = "Placeholder"
	rect.texture = gt
	rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	rect.stretch_mode = TextureRect.STRETCH_SCALE
	rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	return rect


## Darkens the lower edge of the image into the background (the title sits there).
func _fade() -> Control:
	var g := Gradient.new()
	g.offsets = PackedFloat32Array([0.0, 0.55, 1.0])
	g.colors = PackedColorArray([Color(UiStyle.ASPHALT, 0.0), Color(UiStyle.ASPHALT, 0.25), Color(UiStyle.ASPHALT, 1.0)])
	var gt := GradientTexture2D.new()
	gt.gradient = g
	gt.fill_from = Vector2(0.5, 0.0)
	gt.fill_to = Vector2(0.5, 1.0)
	gt.width = 4
	gt.height = 128
	var rect := TextureRect.new()
	rect.texture = gt
	rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	rect.stretch_mode = TextureRect.STRETCH_SCALE
	rect.anchor_top = 0.45
	rect.anchor_right = 1.0
	rect.anchor_bottom = 1.0
	return rect


## Line badge, title and subtitle at the lower left of the image.
func _title(place: Dictionary) -> Control:
	var t := titles(place)
	var margin := MarginContainer.new()
	margin.anchor_top = 1.0
	margin.anchor_right = 1.0
	margin.anchor_bottom = 1.0
	margin.grow_vertical = Control.GROW_DIRECTION_BEGIN
	margin.add_theme_constant_override("margin_left", MARGIN)
	margin.add_theme_constant_override("margin_right", MARGIN)
	margin.add_theme_constant_override("margin_bottom", UiStyle.GAP)
	var row := HBoxContainer.new()
	margin.add_child(row)
	if not str(t[0]).is_empty():
		var badge := PanelContainer.new()
		badge.theme_type_variation = "LineBadge"
		badge.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		var number := Label.new()
		number.name = "Line"
		number.text = t[0]
		number.theme_type_variation = "LineBadgeLabel"
		badge.add_child(number)
		row.add_child(badge)
	var lines := VBoxContainer.new()
	lines.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(lines)
	var title := Label.new()
	title.name = "Title"
	title.text = t[1]
	title.theme_type_variation = "LoadingTitle"
	lines.add_child(title)
	if not str(t[2]).is_empty():
		var sub := Label.new()
		sub.name = "Subtitle"
		sub.text = t[2]
		sub.theme_type_variation = "MutedLabel"
		lines.add_child(sub)
	return margin
