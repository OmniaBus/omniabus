class_name UiStyle
extends RefCounted
## Palette, type scale and spacing of the menus (docs/ui/menu-guidelines.md). The shared Theme
## `menu/ui/menu_theme.tres` is generated from these values by `menu/ui/make_menu_theme.gd`;
## code uses the constants only for what a Theme cannot express (status tones, list marks).
##
## Look: a night-time bus stop. Asphalt background, shelter-grey panels, the amber of an LED
## destination display for the screen title, focus and the primary action, the green of the
## Austrian stop sign for "available".

const THEME_PATH := "res://menu/ui/menu_theme.tres"

const ASPHALT := Color("161b22")  # screen background
const SHELTER := Color("1f2630")  # panels, header and footer bands
const SHELTER_HI := Color("2a3340")  # hovered rows and buttons
const RULE := Color("34404e")  # borders, separators
const TEXT := Color("e6eaee")
const MUTED := Color("9aa6b2")  # secondary text, status line
const AMBER := Color("ffb627")  # destination display: title, focus, primary action
const AMBER_DIM := Color("8a6418")  # pressed primary, selected row border
const STOP_GREEN := Color("3fae6a")  # "available" (Austrian stop sign green)
const WARN := Color("ff8a4c")  # incomplete data, errors

## Type scale (px at the default 1152×648 window).
const FONT_WORDMARK := 64
const FONT_TITLE := 28
const FONT_DISPLAY := 44  # loading screen: destination of the line; HUD: speed
const FONT_ENTRY := 24  # home and pause entries
const FONT_HEADING := 22  # detail headings (line, package)
const FONT_SECTION := 20
const FONT_BODY := 17
const FONT_SMALL := 14

## Spacing (px).
const GAP := 12  # between controls
const MARGIN := 32  # screen edge to content
const CONTENT_VMARGIN := 20  # header / footer to content
const ROW_HEIGHT := 40  # buttons, option rows
const RADIUS := 4

## Status tones for MenuScreen.set_status().
const TONES := {"normal": MUTED, "ok": STOP_GREEN, "warn": WARN, "error": WARN}


## Background of a HUD panel over the world (docs/ui/menu-guidelines.md, HUD).
static func hud_panel() -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(ASPHALT, 0.82)
	style.set_corner_radius_all(RADIUS)
	style.border_color = AMBER
	style.border_width_left = 3
	style.set_content_margin_all(GAP)
	return style


static func theme() -> Theme:
	return load(THEME_PATH) as Theme
