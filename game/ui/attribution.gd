extends CanvasLayer
## Shows the data attribution of the loaded tile (required by ODbL / CC BY).

@export var world_path: NodePath


func _ready() -> void:
	var world := get_node(world_path)
	var label := Label.new()
	label.text = world.attribution_text()
	label.add_theme_font_size_override("font_size", 11)
	label.add_theme_color_override("font_color", Color(1, 1, 1, 0.8))
	label.add_theme_color_override("font_outline_color", Color.BLACK)
	label.add_theme_constant_override("outline_size", 4)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	label.anchor_left = 1.0
	label.anchor_right = 1.0
	label.anchor_top = 1.0
	label.anchor_bottom = 1.0
	# As large as its text, growing up and to the left: the HUD keeps clear of it (hud.gd).
	label.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	label.grow_vertical = Control.GROW_DIRECTION_BEGIN
	label.offset_left = -12
	label.offset_right = -12
	label.offset_top = -8
	label.offset_bottom = -8
	label.add_to_group("attribution")
	add_child(label)
	# A background load (store start) has no tiles yet at _ready: show the texts once it is done.
	if world.has_signal("load_finished") and world.get("loading"):
		world.load_finished.connect(func(_err: Error) -> void: label.text = world.attribution_text(), CONNECT_ONE_SHOT)
