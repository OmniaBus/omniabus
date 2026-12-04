extends VBoxContainer
## Date and time picker: month calendar (click a day) plus hour/minute spinners and quick
## presets. Value is a local ISO string "YYYY-MM-DDTHH:MM:00".

signal changed(iso: String)

const MONTHS := ["Jänner", "Februar", "März", "April", "Mai", "Juni", "Juli", "August",
	"September", "Oktober", "November", "Dezember"]
const WEEKDAYS := ["Mo", "Di", "Mi", "Do", "Fr", "Sa", "So"]

var year := 2026
var month := 6
var day := 21
var hour := 8
var minute := 0

var _title: Label
var _grid: GridContainer
var _hour: OptionButton
var _minute: OptionButton


func _ready() -> void:
	add_theme_constant_override("separation", 6)
	var nav := HBoxContainer.new()
	add_child(nav)
	for spec in [["«", -12], ["‹", -1]]:
		nav.add_child(_nav_button(spec[0], spec[1]))
	_title = Label.new()
	_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	nav.add_child(_title)
	for spec in [["›", 1], ["»", 12]]:
		nav.add_child(_nav_button(spec[0], spec[1]))

	_grid = GridContainer.new()
	_grid.columns = 7
	add_child(_grid)

	var clock := HBoxContainer.new()
	clock.alignment = BoxContainer.ALIGNMENT_CENTER
	add_child(clock)
	var l := Label.new()
	l.text = "Uhrzeit "
	clock.add_child(l)
	_hour = _choice(24, 1)
	clock.add_child(_hour)
	var colon := Label.new()
	colon.text = ":"
	clock.add_child(colon)
	_minute = _choice(12, 5)
	clock.add_child(_minute)

	var presets := HBoxContainer.new()
	presets.alignment = BoxContainer.ALIGNMENT_CENTER
	add_child(presets)
	for spec in [["Jetzt", -1], ["6:00", 6], ["12:00", 12], ["18:00", 18], ["23:00", 23]]:
		var b := Button.new()
		b.text = spec[0]
		var h: int = spec[1]
		b.pressed.connect(func(): _preset(h))
		presets.add_child(b)
	_rebuild()


func set_iso(iso: String) -> void:
	var d := Time.get_datetime_dict_from_datetime_string(iso, false)
	if d.is_empty() or not d.has("year"):
		return
	year = d.year
	month = d.month
	day = d.day
	hour = d.get("hour", 8)
	minute = d.get("minute", 0)
	if is_inside_tree():
		_rebuild()


func get_iso() -> String:
	return "%04d-%02d-%02dT%02d:%02d:00" % [year, month, day, hour, minute]


func _preset(h: int) -> void:
	if h < 0:
		var now := Time.get_datetime_dict_from_system()
		year = now.year
		month = now.month
		day = now.day
		hour = now.hour
		minute = now.minute
	else:
		hour = h
		minute = 0
	_rebuild()
	changed.emit(get_iso())


func _days_in_month(y: int, m: int) -> int:
	var first := Time.get_unix_time_from_datetime_dict({"year": y, "month": m, "day": 1})
	var next := Time.get_unix_time_from_datetime_dict({"year": y + (1 if m == 12 else 0), "month": 1 if m == 12 else m + 1, "day": 1})
	return int((next - first) / 86400)


func _rebuild() -> void:
	_title.text = "%s %d" % [MONTHS[month - 1], year]
	for c in _grid.get_children():
		_grid.remove_child(c)  # now, so size calculations no longer count the old days
		c.queue_free()
	for w in WEEKDAYS:
		var l := Label.new()
		l.text = w
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		l.custom_minimum_size = Vector2(44, 0)
		l.theme_type_variation = "MutedLabel"
		_grid.add_child(l)
	var first := Time.get_unix_time_from_datetime_dict({"year": year, "month": month, "day": 1})
	var weekday: int = Time.get_datetime_dict_from_unix_time(int(first)).weekday  # 0 = Sunday
	var lead := (weekday + 6) % 7  # Monday first
	for i in lead:
		_grid.add_child(Control.new())
	day = mini(day, _days_in_month(year, month))
	for d in range(1, _days_in_month(year, month) + 1):
		var b := Button.new()
		b.text = str(d)
		b.toggle_mode = true
		b.button_pressed = d == day
		b.custom_minimum_size = Vector2(44, 30)
		b.pressed.connect(func():
			day = d
			_mark_day()  # no rebuild: the pressed button keeps the (gamepad) focus
			changed.emit(get_iso()))
		_grid.add_child(b)
	_hour.select(hour)
	_minute.select(mini(minute / 5, 11))


func _mark_day() -> void:
	for c in _grid.get_children():
		if c is Button:
			c.set_pressed_no_signal(c.text == str(day))


## The button of the selected day (initial focus of the date and time screen).
func day_button() -> Button:
	for c in _grid.get_children():
		if c is Button and c.text == str(day):
			return c
	return null


## "Fr, 04.12.2026 · 21:40" for a local ISO time.
static func format_when(iso: String) -> String:
	var unix := Time.get_unix_time_from_datetime_string(iso)
	var d := Time.get_datetime_dict_from_unix_time(int(unix))
	var days := ["So", "Mo", "Di", "Mi", "Do", "Fr", "Sa"]
	return "%s, %02d.%02d.%d · %02d:%02d" % [days[d.weekday], d.day, d.month, d.year, d.hour, d.minute]


func _nav_button(text: String, months: int) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(36, 0)
	b.pressed.connect(func():
		var total := year * 12 + (month - 1) + months
		year = total / 12
		month = total % 12 + 1
		_rebuild()
		changed.emit(get_iso()))
	return b


func _choice(count: int, step: int) -> OptionButton:
	var ob := OptionButton.new()
	for i in count:
		ob.add_item("%02d" % (i * step))
	ob.custom_minimum_size = Vector2(70, 0)
	ob.item_selected.connect(func(_i):
		hour = _hour.selected
		minute = _minute.selected * 5
		changed.emit(get_iso()))
	return ob
