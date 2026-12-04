class_name ModText
## Text from the mod index and from packages is plain text from strangers (ADR 0015, section 8):
## never BBCode or rich text, and no control or invisible format characters (bidi overrides can
## make a name read differently from what it is).


## True if `text` contains control characters or Unicode format characters (category Cf).
static func has_control(text: String, allow_newlines := false) -> bool:
	for i in text.length():
		if _is_control(text.unicode_at(i), allow_newlines):
			return true
	return false


## `text` safe to show: control and format characters become U+FFFD, length capped.
static func plain(text: String, max_length := 200, allow_newlines := false) -> String:
	var out := ""
	for i in mini(text.length(), max_length):
		var c := text.unicode_at(i)
		out += "�" if _is_control(c, allow_newlines) else char(c)
	if text.length() > max_length:
		out += "…"
	return out


static func _is_control(c: int, allow_newlines: bool) -> bool:
	if c == 0x0a or c == 0x09:
		return not allow_newlines
	if c < 0x20 or (c >= 0x7f and c <= 0x9f):
		return true
	return c == 0xad or (c >= 0x600 and c <= 0x605) or c == 0x61c or c == 0x6dd or c == 0x70f \
			or c == 0x180e or (c >= 0x200b and c <= 0x200f) or (c >= 0x202a and c <= 0x202e) \
			or (c >= 0x2060 and c <= 0x2064) or (c >= 0x2066 and c <= 0x206f) or c == 0xfeff \
			or (c >= 0xfff9 and c <= 0xfffb) or (c >= 0xe0000 and c <= 0xe007f)
