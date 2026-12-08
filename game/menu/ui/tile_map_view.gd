class_name TileMapView
extends Control
## A 2D top-down Web-Mercator map of the z14 world tiles (ADR 0019 §5.1): the overview layer
## (§5.5) as the background, or one plain rectangle per country while there is none, and the
## tiles of the index in their status colours on top. Pan by dragging (or arrows / left stick),
## zoom with the wheel (or +/- / triggers); a click or gamepad A on a tile emits tile_pressed.
## Used by the map menu (whole world) and the line page (one line: `highlight` + `stops`).
##
## Coordinates: fractional z14 tile units (x east, y south), see WorldData.lonlat_to_tile.

signal tile_pressed(id: Vector2i)

## Fill and outline colour per tile status (no entry = no overlay: not built).
const STATUS_FILL := {
	"current": Color(0.247, 0.682, 0.416, 0.55), "pending": Color(0.247, 0.682, 0.416, 0.55),
	"retired": Color(0.247, 0.682, 0.416, 0.30), "outdated": Color(1.0, 0.62, 0.15, 0.6),
	"missing": Color(0.55, 0.58, 0.62, 0.38), "too_new": Color(0.55, 0.58, 0.62, 0.18),
}
const LAND := Color("26302a")
const SEA := Color("101820")
const MIN_ZOOM := 0.25  # pixels per z14 tile
## Fully zoomed out the countries fill the view (min_zoom()), but the view still shows at least
## this zoomed out (~530 z14 tiles ≈ 870 km across in a 1600 px panel at Austria's latitude), also
## when only a city has data.
const FIT_ZOOM_MAX := 3.0
const MAX_ZOOM := 96.0
const PAN_SPEED := 900.0  # px/s with a stick or the arrow keys
const ZOOM_STEP := 1.25
const DRAG_THRESHOLD := 6.0  # px: more is a pan, less a click
const OVERVIEW_LEVELS := [6, 10]
const ZOOM_TILE := 14
const CELL := 16  # tiles per snapshot bucket side (one z10 cell)
const AGGREGATE_BELOW := 2.0  # px per tile: below, one rectangle per cell instead of per tile
const TEXTURE_CACHE := 192  # overview textures kept (more than MAX_RASTERS: no eviction within one view)
const MAX_RASTERS := 160  # rasters drawn at most; more = zoomed out beyond the layer (plain background)
const Z10_FROM := 6.0  # px per tile from which the z10 level is drawn (96 px per raster) if it fits
const LOADS_PER_FRAME := 6  # overview rasters decoded per frame
## Status order for a cell drawn as one rectangle (first wins).
const CELL_PRIORITY := ["outdated", "current", "pending", "retired", "missing", "too_new"]

## The data the map shows (WorldData.current() if unset when the map enters the tree).
var data: WorldData
## Map centre in z14 tile units.
var center := Vector2(8842.5, 5674.5)
## Pixels per z14 tile.
var zoom := 6.0:
	set(value):
		zoom = clampf(value, min_zoom(), MAX_ZOOM)
		queue_redraw()
## Tile drawn with the amber selection outline (Vector2i(-1, -1) = none).
var selected := Vector2i(-1, -1):
	set(value):
		selected = value
		queue_redraw()
## Line page: only these tiles get status colours; the others of the index are drawn faintly.
var highlight: Array[Vector2i] = []:
	set(value):
		highlight = value
		_highlight_set.clear()
		for t in value:
			_highlight_set[t] = true
		if is_inside_tree():
			_snapshot()
		queue_redraw()
## Line page: stops as dots in route order (z14 tile units), joined by a thin line.
var stops := PackedVector2Array():
	set(value):
		stops = value
		queue_redraw()
## Country labels / rectangles of the fallback background: {cc: Rect2i}. Filled from `data`
## (index extent per country) merged with `catalogue_extents`.
var countries := {}
## Extent of the catalogue's lines per country {cc: Rect2i} (set by the map screen).
var catalogue_extents := {}

var _highlight_set := {}
var _textures := {}  # "z/x/y" -> ImageTexture or null (missing); at most TEXTURE_CACHE entries
var _texture_order: Array[String] = []  # least recently used first
var _cells := {}  # Vector2i (CELL × CELL tiles) -> Array of {id, status, pinned}: snapshot of the data
var _cell_status := {}  # Vector2i -> the most important status in the cell (low zoom)
var _press_pos := Vector2.ZERO
var _pressing := false
var _dragged := false
var _font: Font
var _loads_left := 0


func _init() -> void:
	focus_mode = Control.FOCUS_ALL
	clip_contents = true
	mouse_filter = Control.MOUSE_FILTER_STOP
	custom_minimum_size = Vector2(240, 180)


func _ready() -> void:
	if data == null:
		data = WorldData.current()
	refresh()
	focus_entered.connect(queue_redraw)
	focus_exited.connect(queue_redraw)


## Re-reads the tiles and the country rectangles after new data (sync, cache cleared) and redraws.
## Drawing uses this snapshot only: the data layer is not asked per frame. Single tiles that
## change (downloads, removals) go through update_tiles(); a new overview layer through
## reload_overview().
func refresh() -> void:
	_snapshot()
	countries.clear()
	if data != null:
		for c in data.countries():
			var r := data.country_extent(c)
			if r.size != Vector2i.ZERO:
				countries[c] = r
	for c: String in catalogue_extents:
		countries[c] = countries[c].merge(catalogue_extents[c]) if countries.has(c) else catalogue_extents[c]
	zoom = zoom  # the countries set how far the map zooms out
	queue_redraw()


## Drops the cached overview rasters (a sync may have brought a new overview layer).
func reload_overview() -> void:
	_textures.clear()
	_texture_order.clear()
	queue_redraw()


## Re-reads one tile (a download finished, a tile was removed) without a full snapshot.
func update_tiles(ids: Array) -> void:
	if data == null:
		return
	for t: Vector2i in ids:
		var cell := Vector2i(floori(t.x / float(CELL)), floori(t.y / float(CELL)))
		var info := data.tile_info(t)
		var list: Array = _cells.get(cell, [])
		var i := list.find_custom(func(e: Dictionary) -> bool: return e.id == t)
		var e := {"id": t, "status": info.status, "pinned": info.get("pinned", false)}
		if i >= 0:
			list[i] = e
		elif info.status != "unavailable":
			list.append(e)
		_cells[cell] = list
		_cell_status.erase(cell)
		for other: Dictionary in list:
			var rank := CELL_PRIORITY.find(other.status)
			var best: String = _cell_status.get(cell, "")
			if rank >= 0 and (best.is_empty() or rank < CELL_PRIORITY.find(best)):
				_cell_status[cell] = other.status
	queue_redraw()


## Buckets every tile of the data (index + installed) with its status per CELL × CELL cell.
func _snapshot() -> void:
	_cells.clear()
	_cell_status.clear()
	if data == null:
		return
	var ids := data.tiles_in(Rect2i(0, 0, 1 << ZOOM_TILE, 1 << ZOOM_TILE))
	for t in highlight:
		if not ids.has(t):
			ids.append(t)
	for t: Vector2i in ids:
		var info := data.tile_info(t)
		var cell := Vector2i(floori(t.x / float(CELL)), floori(t.y / float(CELL)))
		if not _cells.has(cell):
			_cells[cell] = []
		_cells[cell].append({"id": t, "status": info.status, "pinned": info.get("pinned", false)})
		var best: String = _cell_status.get(cell, "")
		var rank := CELL_PRIORITY.find(info.status)
		if rank >= 0 and (best.is_empty() or rank < CELL_PRIORITY.find(best)):
			_cell_status[cell] = info.status


## Centres and zooms the map so that every tile of `tiles` is visible (with a margin).
func fit(tiles: Array) -> void:
	if tiles.is_empty():
		return
	var r := Rect2(Vector2(tiles[0]), Vector2.ONE)
	for t: Vector2i in tiles:
		r = r.expand(Vector2(t)).expand(Vector2(t) + Vector2.ONE)
	center = r.get_center()
	var avail := size if size.x > 0 and size.y > 0 else custom_minimum_size
	zoom = minf(avail.x / (r.size.x + 1.0), avail.y / (r.size.y + 1.0)) * 0.9
	queue_redraw()


## The furthest the map zooms out (px per z14 tile): all countries fill the view (with a margin),
## not a small island in an empty sea. Between MIN_ZOOM and FIT_ZOOM_MAX; MIN_ZOOM before layout.
func min_zoom() -> float:
	if countries.is_empty() or size.x <= 0.0 or size.y <= 0.0:
		return MIN_ZOOM
	var r: Rect2i = countries.values()[0]
	for c: Rect2i in countries.values():
		r = r.merge(c)
	return clampf(minf(size.x / (r.size.x + 1.0), size.y / (r.size.y + 1.0)) * 0.9, MIN_ZOOM, FIT_ZOOM_MAX)


func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED:
		zoom = zoom  # a bigger view may zoom out less far


## Screen position (local px) of a point in z14 tile units, and back.
func to_screen(p: Vector2) -> Vector2:
	return (p - center) * zoom + size * 0.5


func to_map(screen: Vector2) -> Vector2:
	return (screen - size * 0.5) / zoom + center


## z14 tile under a local screen position.
func tile_at(screen: Vector2) -> Vector2i:
	var p := to_map(screen)
	return Vector2i(floori(p.x), floori(p.y))


## Zooms by `factor` keeping the map point under `pivot` (local px) in place.
func zoom_at(factor: float, pivot: Vector2) -> void:
	var before := to_map(pivot)
	zoom *= factor
	center += before - to_map(pivot)
	queue_redraw()


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		match mb.button_index:
			MOUSE_BUTTON_WHEEL_UP:
				if mb.pressed:
					zoom_at(ZOOM_STEP, mb.position)
				accept_event()
			MOUSE_BUTTON_WHEEL_DOWN:
				if mb.pressed:
					zoom_at(1.0 / ZOOM_STEP, mb.position)
				accept_event()
			MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT:
				if mb.pressed:
					grab_focus()
					_pressing = true
					_dragged = false
					_press_pos = mb.position
				elif _pressing:
					_pressing = false
					if not _dragged and mb.button_index == MOUSE_BUTTON_LEFT:
						_press(tile_at(mb.position))
				accept_event()
	elif event is InputEventMouseMotion and _pressing:
		var mm := event as InputEventMouseMotion
		if _dragged or mm.position.distance_to(_press_pos) > DRAG_THRESHOLD:
			_dragged = true
			center -= mm.relative / zoom
			queue_redraw()
		accept_event()
	elif event is InputEventPanGesture:
		center += (event as InputEventPanGesture).delta * 8.0 / zoom
		queue_redraw()
		accept_event()
	elif event is InputEventMagnifyGesture:
		zoom_at((event as InputEventMagnifyGesture).factor, (event as InputEventMagnifyGesture).position)
		accept_event()
	elif event is InputEventJoypadMotion and (event as InputEventJoypadMotion).axis in [JOY_AXIS_LEFT_X, JOY_AXIS_LEFT_Y]:
		accept_event()  # the stick pans (in _process); the d-pad still moves the focus
	elif event.is_action_pressed("ui_accept"):
		_press(tile_at(size * 0.5))
		accept_event()
	elif event is InputEventKey and event.pressed:
		var k := (event as InputEventKey).keycode
		if k in [KEY_PLUS, KEY_KP_ADD, KEY_EQUAL]:
			zoom_at(ZOOM_STEP, size * 0.5)
			accept_event()
		elif k in [KEY_MINUS, KEY_KP_SUBTRACT]:
			zoom_at(1.0 / ZOOM_STEP, size * 0.5)
			accept_event()
		elif _held_direction() != Vector2.ZERO:
			accept_event()  # the arrows pan the map (in _process) instead of moving the focus


## Keyboard arrows and the left stick pan while the map has the focus; the triggers zoom.
## Tab (and the d-pad via ui_focus_next / prev) still leaves the map.
func _process(delta: float) -> void:
	if not has_focus():
		return
	var dir := _held_direction()
	var stick := Vector2(Input.get_joy_axis(0, JOY_AXIS_LEFT_X), Input.get_joy_axis(0, JOY_AXIS_LEFT_Y))
	if stick.length() > 0.2:
		dir += stick
	if dir != Vector2.ZERO:
		center += dir * PAN_SPEED * delta / zoom
		queue_redraw()
	var trig := Input.get_joy_axis(0, JOY_AXIS_TRIGGER_RIGHT) - Input.get_joy_axis(0, JOY_AXIS_TRIGGER_LEFT)
	if absf(trig) > 0.2:
		zoom_at(pow(2.0, trig * delta * 2.0), size * 0.5)


func _held_direction() -> Vector2:
	var d := Vector2.ZERO
	if Input.is_key_pressed(KEY_LEFT): d.x -= 1
	if Input.is_key_pressed(KEY_RIGHT): d.x += 1
	if Input.is_key_pressed(KEY_UP): d.y -= 1
	if Input.is_key_pressed(KEY_DOWN): d.y += 1
	return d


func _press(id: Vector2i) -> void:
	selected = id
	tile_pressed.emit(id)


func _draw() -> void:
	if _font == null:
		_font = get_theme_default_font()
	var view := Rect2(to_map(Vector2.ZERO), size / zoom)
	draw_rect(Rect2(Vector2.ZERO, size), SEA if data != null and data.has_overview() else UiStyle.ASPHALT)
	if not _draw_overview(view):
		_draw_country_fallback()
	_draw_tiles(view)
	_draw_stops()
	if selected.x >= 0:
		draw_rect(Rect2(to_screen(Vector2(selected)), Vector2.ONE * zoom), UiStyle.AMBER, false, 2.0)
	if has_focus():
		var c := size * 0.5
		draw_line(c - Vector2(8, 0), c + Vector2(8, 0), UiStyle.AMBER, 1.5)
		draw_line(c - Vector2(0, 8), c + Vector2(0, 8), UiStyle.AMBER, 1.5)
		draw_rect(Rect2(Vector2.ONE, size - Vector2(2, 2)), UiStyle.AMBER, false, 2.0)


## Overview rasters of the level that fits the zoom. False if the head names no overview.
func _draw_overview(view: Rect2) -> bool:
	if data == null or not data.has_overview():
		return false
	_loads_left = LOADS_PER_FRAME
	var r := overview_rasters(view, zoom)
	if r.is_empty():
		return true  # zoomed far out beyond the layer: plain sea background
	var span := float(1 << (ZOOM_TILE - int(r.level)))
	for y in range(r.from.y, r.to.y + 1):
		for x in range(r.from.x, r.to.x + 1):
			var tex := _overview_texture(r.level, x, y)
			if tex != null:
				draw_texture_rect(tex, Rect2(to_screen(Vector2(x, y) * span), Vector2.ONE * span * zoom), false)
	return true


## Which overview rasters cover `view`: {level, from, to (inclusive)}; {} if even the coarse level
## needs more than MAX_RASTERS. A z10 raster covers 16 z14 tiles in 256 px (native at 16 px per
## tile) and is used from Z10_FROM px per tile if its rasters fit; else the z6 level (256 tiles
## per raster). At most MAX_RASTERS < TEXTURE_CACHE: one view never evicts its own rasters.
static func overview_rasters(view: Rect2, px_per_tile: float) -> Dictionary:
	for level: int in ([OVERVIEW_LEVELS[1], OVERVIEW_LEVELS[0]] if px_per_tile >= Z10_FROM else [OVERVIEW_LEVELS[0]]):
		var span := float(1 << (ZOOM_TILE - level))
		var from := Vector2i(floori(view.position.x / span), floori(view.position.y / span))
		var to := Vector2i(floori(view.end.x / span), floori(view.end.y / span))
		if (to.x - from.x + 1) * (to.y - from.y + 1) <= MAX_RASTERS:
			return {"level": level, "from": from, "to": to}
	return {}


func _overview_texture(z: int, x: int, y: int) -> Texture2D:
	var n := 1 << z
	if x < 0 or y < 0 or x >= n or y >= n:
		return null
	var k := "%d/%d/%d" % [z, x, y]
	if _textures.has(k):
		_texture_order.erase(k)
		_texture_order.append(k)
		return _textures[k]
	if _loads_left <= 0:
		queue_redraw.call_deferred()  # the rest next frame: no long stall when the view jumps
		return null
	_loads_left -= 1
	var img := data.overview_image(z, x, y)
	_textures[k] = ImageTexture.create_from_image(img) if img != null else null
	_texture_order.append(k)
	while _texture_order.size() > TEXTURE_CACHE:
		_textures.erase(_texture_order.pop_front())
	return _textures[k]


## No overview layer yet: one plain land rectangle per country (index tile extent; ADR 0019 §5.5).
func _draw_country_fallback() -> void:
	for c: String in countries:
		var r: Rect2i = countries[c]
		var rect := Rect2(to_screen(Vector2(r.position) - Vector2.ONE * 2.0), Vector2(r.size + Vector2i.ONE * 4) * zoom)
		draw_rect(rect, LAND)
		draw_rect(rect, UiStyle.RULE, false, 1.0)
		if rect.size.x > 40:
			draw_string(_font, rect.position + Vector2(8, 20), c, HORIZONTAL_ALIGNMENT_LEFT, -1, UiStyle.FONT_SMALL, UiStyle.MUTED)


func _draw_tiles(view: Rect2) -> void:
	var c0 := Vector2i(floori(view.position.x / CELL), floori(view.position.y / CELL))
	var c1 := Vector2i(floori(view.end.x / CELL), floori(view.end.y / CELL))
	if zoom < AGGREGATE_BELOW and highlight.is_empty():
		for cell: Vector2i in _cell_status:
			if cell.x >= c0.x and cell.x <= c1.x and cell.y >= c0.y and cell.y <= c1.y:
				var fill: Color = STATUS_FILL[_cell_status[cell]]
				draw_rect(Rect2(to_screen(Vector2(cell * CELL)), Vector2.ONE * CELL * zoom), fill)
		return
	var gap := 1.0 if zoom >= 6.0 else 0.0
	for cy in range(c0.y, c1.y + 1):
		for cx in range(c0.x, c1.x + 1):
			for e: Dictionary in _cells.get(Vector2i(cx, cy), []):
				_draw_tile(e, gap)


func _draw_tile(e: Dictionary, gap: float) -> void:
	var t: Vector2i = e.id
	var s: String = e.status
	var r := Rect2(to_screen(Vector2(t)) + Vector2.ONE * gap * 0.5, Vector2.ONE * (zoom - gap))
	var faint := not highlight.is_empty() and not _highlight_set.has(t)
	if not STATUS_FILL.has(s):
		if not faint and not highlight.is_empty():  # a line tile that was never built
			draw_rect(r, UiStyle.WARN, false, 1.5)
		return
	var fill: Color = STATUS_FILL[s]
	if faint:
		fill.a *= 0.35
	draw_rect(r, fill)
	if zoom < 4.0:
		return
	match s:
		"retired":
			_dashed_rect(r, UiStyle.STOP_GREEN)
		"too_new":
			_hatch(r, Color(UiStyle.MUTED, 0.7))
		"outdated":
			draw_rect(r, Color(UiStyle.WARN, 0.9), false, 1.0)
	if e.pinned and zoom >= 10.0:
		draw_circle(r.position + Vector2(r.size.x - 5, 5), 3.0, UiStyle.AMBER)


func _draw_stops() -> void:
	if stops.is_empty():
		return
	var pts := PackedVector2Array()
	for p in stops:
		pts.append(to_screen(p))
	if pts.size() >= 2:
		draw_polyline(pts, Color(UiStyle.AMBER, 0.8), 2.0, true)
	for i in pts.size():
		var r := 4.0 if i == 0 or i == pts.size() - 1 else 2.5
		draw_circle(pts[i], r + 1.0, UiStyle.ASPHALT)
		draw_circle(pts[i], r, UiStyle.TEXT if i > 0 else UiStyle.AMBER)


func _dashed_rect(r: Rect2, color: Color) -> void:
	var corners := [r.position, Vector2(r.end.x, r.position.y), r.end, Vector2(r.position.x, r.end.y)]
	for i in 4:
		draw_dashed_line(corners[i], corners[(i + 1) % 4], color, 1.5, 4.0)


func _hatch(r: Rect2, color: Color) -> void:
	var step := 6.0
	var d := 0.0
	while d < r.size.x + r.size.y:
		var a := r.position + Vector2(minf(d, r.size.x), maxf(0.0, d - r.size.x))
		var b := r.position + Vector2(maxf(0.0, d - r.size.y), minf(d, r.size.y))
		draw_line(a, b, color, 1.0)
		d += step
