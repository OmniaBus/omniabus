# Generates the shared menu Theme res://menu/ui/menu_theme.tres from the values in
# res://menu/ui/ui_style.gd. Edit this script (or UiStyle), never the .tres, then re-run:
#   godot --headless --path game --script res://menu/ui/make_menu_theme.gd
extends SceneTree

const S := preload("res://menu/ui/ui_style.gd")


func _initialize() -> void:
	var err := ResourceSaver.save(build(), S.THEME_PATH)
	print("menu theme written: ", S.THEME_PATH, " (", error_string(err), ")")
	quit(0 if err == OK else 1)


static func box(bg: Color, border := Color(0, 0, 0, 0), width := 0, margin := Vector2(12, 8)) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(width)
	sb.set_corner_radius_all(S.RADIUS)
	sb.content_margin_left = margin.x
	sb.content_margin_right = margin.x
	sb.content_margin_top = margin.y
	sb.content_margin_bottom = margin.y
	return sb


## Focus ring: drawn on top of the normal style, so only the border.
static func focus_ring() -> StyleBoxFlat:
	var sb := box(Color(0, 0, 0, 0), S.AMBER, 2)
	sb.draw_center = false
	sb.expand_margin_left = 2
	sb.expand_margin_right = 2
	sb.expand_margin_top = 2
	sb.expand_margin_bottom = 2
	return sb


static func build() -> Theme:
	var t := Theme.new()
	t.default_font_size = S.FONT_BODY

	# Buttons (also the base of OptionButton, CheckButton, CheckBox, MenuButton).
	for type in ["Button", "OptionButton", "MenuButton"]:
		t.set_stylebox("normal", type, box(S.SHELTER_HI, S.RULE, 1))
		t.set_stylebox("hover", type, box(Color(S.SHELTER_HI.lightened(0.08)), S.MUTED, 1))
		t.set_stylebox("pressed", type, box(S.SHELTER, S.AMBER_DIM, 1))
		t.set_stylebox("hover_pressed", type, box(S.SHELTER, S.AMBER, 1))
		t.set_stylebox("disabled", type, box(S.SHELTER, S.SHELTER_HI, 1))
		t.set_stylebox("focus", type, focus_ring())
		t.set_color("font_color", type, S.TEXT)
		t.set_color("font_hover_color", type, S.TEXT)
		t.set_color("font_pressed_color", type, S.AMBER)
		t.set_color("font_hover_pressed_color", type, S.AMBER)
		t.set_color("font_focus_color", type, S.TEXT)
		t.set_color("font_disabled_color", type, Color(S.MUTED, 0.5))
	for type in ["CheckButton", "CheckBox"]:
		var flat := box(Color(0, 0, 0, 0), Color(0, 0, 0, 0), 0, Vector2(6, 6))
		for state in ["normal", "pressed", "disabled"]:
			t.set_stylebox(state, type, flat)
		t.set_stylebox("hover", type, box(S.SHELTER_HI, Color(0, 0, 0, 0), 0, Vector2(6, 6)))
		t.set_stylebox("hover_pressed", type, box(S.SHELTER_HI, Color(0, 0, 0, 0), 0, Vector2(6, 6)))
		t.set_stylebox("focus", type, focus_ring())
		t.set_color("font_color", type, S.TEXT)
		t.set_color("font_pressed_color", type, S.TEXT)
		t.set_color("font_hover_color", type, S.TEXT)
		t.set_color("font_hover_pressed_color", type, S.TEXT)
		t.set_color("font_focus_color", type, S.TEXT)
		t.set_color("font_disabled_color", type, Color(S.MUTED, 0.5))

	# Primary action: amber, like the destination display. One per screen, bottom right.
	t.set_type_variation("PrimaryButton", "Button")
	t.set_stylebox("normal", "PrimaryButton", box(S.AMBER, S.AMBER, 1, Vector2(20, 8)))
	t.set_stylebox("hover", "PrimaryButton", box(S.AMBER.lightened(0.15), S.AMBER, 1, Vector2(20, 8)))
	t.set_stylebox("pressed", "PrimaryButton", box(S.AMBER_DIM, S.AMBER, 1, Vector2(20, 8)))
	t.set_stylebox("hover_pressed", "PrimaryButton", box(S.AMBER_DIM, S.AMBER, 1, Vector2(20, 8)))
	t.set_stylebox("disabled", "PrimaryButton", box(S.SHELTER, S.RULE, 1, Vector2(20, 8)))
	var primary_focus := focus_ring()
	primary_focus.border_color = S.TEXT
	t.set_stylebox("focus", "PrimaryButton", primary_focus)
	for c in ["font_color", "font_hover_color", "font_focus_color"]:
		t.set_color(c, "PrimaryButton", S.ASPHALT)
	t.set_color("font_pressed_color", "PrimaryButton", S.TEXT)
	t.set_color("font_hover_pressed_color", "PrimaryButton", S.TEXT)
	t.set_color("font_disabled_color", "PrimaryButton", Color(S.MUTED, 0.6))

	# Back button in the header: quiet, text only until hovered or focused.
	t.set_type_variation("BackButton", "Button")
	t.set_stylebox("normal", "BackButton", box(Color(0, 0, 0, 0), Color(0, 0, 0, 0), 0, Vector2(10, 6)))
	t.set_stylebox("hover", "BackButton", box(S.SHELTER_HI, Color(0, 0, 0, 0), 0, Vector2(10, 6)))
	t.set_stylebox("pressed", "BackButton", box(S.SHELTER, Color(0, 0, 0, 0), 0, Vector2(10, 6)))
	t.set_stylebox("disabled", "BackButton", box(Color(0, 0, 0, 0), Color(0, 0, 0, 0), 0, Vector2(10, 6)))
	t.set_color("font_color", "BackButton", S.MUTED)
	t.set_color("font_hover_color", "BackButton", S.TEXT)
	t.set_color("font_focus_color", "BackButton", S.TEXT)

	# Entries of the home and pause screens: large, left-aligned, amber bar when focused.
	t.set_type_variation("MenuEntry", "Button")
	var entry := box(Color(0, 0, 0, 0), Color(0, 0, 0, 0), 0, Vector2(18, 10))
	var entry_hover := box(S.SHELTER_HI, Color(0, 0, 0, 0), 0, Vector2(18, 10))
	var entry_focus := box(Color(0, 0, 0, 0), S.AMBER, 0, Vector2(18, 10))
	entry_focus.draw_center = false
	entry_focus.border_width_left = 4
	t.set_stylebox("normal", "MenuEntry", entry)
	t.set_stylebox("hover", "MenuEntry", entry_hover)
	t.set_stylebox("pressed", "MenuEntry", entry_hover)
	t.set_stylebox("disabled", "MenuEntry", entry)
	t.set_stylebox("focus", "MenuEntry", entry_focus)
	t.set_font_size("font_size", "MenuEntry", S.FONT_ENTRY)
	t.set_color("font_color", "MenuEntry", S.TEXT)
	t.set_color("font_hover_color", "MenuEntry", S.TEXT)
	t.set_color("font_focus_color", "MenuEntry", S.AMBER)
	t.set_color("font_hover_pressed_color", "MenuEntry", S.AMBER)
	t.set_color("font_pressed_color", "MenuEntry", S.AMBER)
	t.set_constant("h_separation", "MenuEntry", 12)

	# Category tabs (left column of the settings): toggle buttons, amber bar when active.
	t.set_type_variation("CategoryButton", "Button")
	var cat := box(Color(0, 0, 0, 0), Color(0, 0, 0, 0), 0, Vector2(14, 8))
	var cat_on := box(S.SHELTER_HI, S.AMBER, 0, Vector2(14, 8))
	cat_on.border_width_left = 4
	t.set_stylebox("normal", "CategoryButton", cat)
	t.set_stylebox("hover", "CategoryButton", box(S.SHELTER, Color(0, 0, 0, 0), 0, Vector2(14, 8)))
	t.set_stylebox("pressed", "CategoryButton", cat_on)
	t.set_stylebox("hover_pressed", "CategoryButton", cat_on)
	t.set_stylebox("focus", "CategoryButton", focus_ring())
	t.set_color("font_color", "CategoryButton", S.MUTED)
	t.set_color("font_hover_color", "CategoryButton", S.TEXT)
	t.set_color("font_pressed_color", "CategoryButton", S.TEXT)
	t.set_color("font_hover_pressed_color", "CategoryButton", S.TEXT)
	t.set_color("font_focus_color", "CategoryButton", S.TEXT)

	# Labels.
	t.set_color("font_color", "Label", S.TEXT)
	t.set_type_variation("TitleLabel", "Label")
	t.set_font_size("font_size", "TitleLabel", S.FONT_TITLE)
	t.set_color("font_color", "TitleLabel", S.AMBER)
	t.set_type_variation("WordmarkLabel", "Label")
	t.set_font_size("font_size", "WordmarkLabel", S.FONT_WORDMARK)
	t.set_color("font_color", "WordmarkLabel", S.AMBER)
	t.set_type_variation("SectionLabel", "Label")
	t.set_font_size("font_size", "SectionLabel", S.FONT_SECTION)
	t.set_color("font_color", "SectionLabel", S.AMBER)
	t.set_type_variation("HeadingLabel", "Label")
	t.set_font_size("font_size", "HeadingLabel", S.FONT_HEADING)
	t.set_type_variation("MutedLabel", "Label")
	t.set_color("font_color", "MutedLabel", S.MUTED)
	t.set_type_variation("HudSpeedLabel", "Label")
	t.set_font_size("font_size", "HudSpeedLabel", S.FONT_DISPLAY)
	t.set_type_variation("SmallLabel", "Label")
	t.set_font_size("font_size", "SmallLabel", S.FONT_SMALL)
	t.set_color("font_color", "SmallLabel", S.MUTED)
	t.set_type_variation("WarnLabel", "Label")
	t.set_color("font_color", "WarnLabel", S.WARN)

	# Bands and panels.
	t.set_type_variation("HeaderBar", "PanelContainer")
	var header := box(S.SHELTER, S.AMBER, 0, Vector2(S.MARGIN - 8, 10))
	header.set_corner_radius_all(0)
	header.border_width_bottom = 2
	t.set_stylebox("panel", "HeaderBar", header)
	t.set_type_variation("FooterBar", "PanelContainer")
	var footer := box(S.SHELTER, S.RULE, 0, Vector2(S.MARGIN, 10))
	footer.set_corner_radius_all(0)
	footer.border_width_top = 1
	t.set_stylebox("panel", "FooterBar", footer)
	t.set_stylebox("panel", "PanelContainer", box(S.SHELTER, S.RULE, 1, Vector2(16, 14)))
	t.set_stylebox("panel", "Panel", box(S.SHELTER, S.RULE, 1))
	t.set_type_variation("ScreenBackground", "Panel")
	var bg := StyleBoxFlat.new()
	bg.bg_color = S.ASPHALT
	t.set_stylebox("panel", "ScreenBackground", bg)

	# Text input.
	t.set_stylebox("normal", "LineEdit", box(S.ASPHALT, S.RULE, 1, Vector2(12, 8)))
	t.set_stylebox("focus", "LineEdit", focus_ring())
	t.set_stylebox("read_only", "LineEdit", box(S.SHELTER, S.RULE, 1, Vector2(12, 8)))
	t.set_color("font_color", "LineEdit", S.TEXT)
	t.set_color("font_placeholder_color", "LineEdit", Color(S.MUTED, 0.75))
	t.set_color("caret_color", "LineEdit", S.AMBER)
	t.set_color("selection_color", "LineEdit", Color(S.AMBER, 0.35))

	# Lists and trees: one look for every list (rows, selection = amber edge).
	# The amber edge sits left of the row (expand margin), not under the first letter.
	var sel := box(S.SHELTER_HI, S.AMBER, 0, Vector2(8, 4))
	sel.border_width_left = 3
	sel.expand_margin_left = 5
	var sel_focus := sel.duplicate()
	for type in ["ItemList", "Tree"]:
		t.set_stylebox("panel", type, box(S.ASPHALT, S.RULE, 1, Vector2(6, 6)))
		t.set_stylebox("focus", type, focus_ring())
		t.set_stylebox("selected", type, sel)
		t.set_stylebox("selected_focus", type, sel_focus)
		t.set_stylebox("hovered_selected", type, sel)
		t.set_stylebox("hovered_selected_focus", type, sel_focus)
		t.set_stylebox("hovered", type, box(S.SHELTER, Color(0, 0, 0, 0), 0, Vector2(8, 4)))
		t.set_stylebox("cursor", type, box(Color(0, 0, 0, 0), S.MUTED, 1))
		t.set_stylebox("cursor_unfocused", type, StyleBoxEmpty.new())
		t.set_color("font_color", type, S.TEXT)
		t.set_color("font_selected_color", type, S.AMBER)
		t.set_color("font_hovered_color", type, S.TEXT)
		t.set_color("guide_color", type, Color(S.RULE, 0.5))
		t.set_constant("v_separation", type, 6)
	t.set_constant("line_separation", "ItemList", 6)
	t.set_stylebox("custom_button", "Tree", StyleBoxEmpty.new())
	t.set_stylebox("hovered_dimmed", "Tree", box(S.SHELTER, Color(0, 0, 0, 0), 0, Vector2(8, 4)))
	t.set_constant("item_margin", "Tree", 18)

	# Dropdowns and popups.
	t.set_stylebox("panel", "PopupMenu", box(S.SHELTER, S.AMBER_DIM, 1, Vector2(4, 4)))
	t.set_stylebox("hover", "PopupMenu", box(S.SHELTER_HI, S.AMBER, 0, Vector2(8, 4)))
	t.set_color("font_color", "PopupMenu", S.TEXT)
	t.set_color("font_hover_color", "PopupMenu", S.AMBER)
	t.set_color("font_disabled_color", "PopupMenu", Color(S.MUTED, 0.5))
	t.set_constant("v_separation", "PopupMenu", 8)
	t.set_stylebox("panel", "PopupPanel", box(S.SHELTER, S.AMBER, 2, Vector2(14, 14)))
	t.set_stylebox("panel", "TooltipPanel", box(S.ASPHALT, S.RULE, 1, Vector2(8, 6)))
	t.set_color("font_color", "TooltipLabel", S.TEXT)

	# Sliders, progress, scroll bars.
	var track := box(S.ASPHALT, S.RULE, 1, Vector2(0, 3))
	t.set_stylebox("slider", "HSlider", track)
	t.set_stylebox("grabber_area", "HSlider", box(S.AMBER_DIM, Color(0, 0, 0, 0), 0, Vector2(0, 3)))
	t.set_stylebox("grabber_area_highlight", "HSlider", box(S.AMBER, Color(0, 0, 0, 0), 0, Vector2(0, 3)))
	t.set_stylebox("background", "ProgressBar", box(S.ASPHALT, S.RULE, 1, Vector2(0, 4)))
	t.set_stylebox("fill", "ProgressBar", box(S.AMBER, Color(0, 0, 0, 0), 0, Vector2(0, 4)))
	t.set_color("font_color", "ProgressBar", S.TEXT)
	for type in ["VScrollBar", "HScrollBar"]:
		t.set_stylebox("scroll", type, box(Color(0, 0, 0, 0), Color(0, 0, 0, 0), 0, Vector2(4, 4)))
		t.set_stylebox("grabber", type, box(S.RULE, Color(0, 0, 0, 0), 0, Vector2(4, 4)))
		t.set_stylebox("grabber_highlight", type, box(S.MUTED, Color(0, 0, 0, 0), 0, Vector2(4, 4)))
		t.set_stylebox("grabber_pressed", type, box(S.AMBER, Color(0, 0, 0, 0), 0, Vector2(4, 4)))
	t.set_color("font_color", "LinkButton", S.AMBER)
	t.set_color("font_hover_color", "LinkButton", S.AMBER.lightened(0.3))
	t.set_color("font_focus_color", "LinkButton", S.AMBER.lightened(0.3))
	t.set_stylebox("focus", "LinkButton", focus_ring())

	t.set_constant("separation", "VBoxContainer", S.GAP)
	t.set_constant("separation", "HBoxContainer", S.GAP)
	t.set_constant("h_separation", "GridContainer", S.GAP)
	t.set_constant("v_separation", "GridContainer", 8)

	# Loading screen: the line number on an amber badge (like the destination display) and the
	# destination in large type over the region picture.
	t.set_type_variation("LineBadge", "PanelContainer")
	t.set_stylebox("panel", "LineBadge", box(S.AMBER, Color(0, 0, 0, 0), 0, Vector2(22, 4)))
	t.set_type_variation("LineBadgeLabel", "Label")
	t.set_font_size("font_size", "LineBadgeLabel", S.FONT_WORDMARK)
	t.set_color("font_color", "LineBadgeLabel", S.ASPHALT)
	t.set_type_variation("LoadingTitle", "Label")
	t.set_font_size("font_size", "LoadingTitle", S.FONT_DISPLAY)
	t.set_color("font_color", "LoadingTitle", S.TEXT)
	t.set_color("font_shadow_color", "LoadingTitle", Color(0, 0, 0, 0.5))

	return t
