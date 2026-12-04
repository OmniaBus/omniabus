class_name LineQuery
## Searching and browsing a parsed catalogue country (LineCatalogue.parse_country): the region
## tree (country → state → municipality) and free-text search over ref, name, from, to,
## operator, network, region and stop names. Case and accents are ignored ("grundberg" finds
## "Gründberg", "strasse" finds "Straße").

## Accented letters folded to ASCII (lower case input); everything else stays as it is.
const FOLD := {
	"à": "a", "á": "a", "â": "a", "ã": "a", "ä": "a", "å": "a", "ā": "a", "ă": "a", "ą": "a",
	"æ": "ae", "ç": "c", "ć": "c", "č": "c", "ď": "d", "đ": "d",
	"è": "e", "é": "e", "ê": "e", "ë": "e", "ē": "e", "ė": "e", "ę": "e", "ě": "e",
	"ì": "i", "í": "i", "î": "i", "ï": "i", "ī": "i", "į": "i", "ı": "i",
	"ł": "l", "ľ": "l", "ĺ": "l", "ñ": "n", "ń": "n", "ň": "n",
	"ò": "o", "ó": "o", "ô": "o", "õ": "o", "ö": "o", "ø": "o", "ō": "o", "ő": "o", "œ": "oe",
	"ŕ": "r", "ř": "r", "ś": "s", "š": "s", "ş": "s", "ș": "s", "ß": "ss",
	"ť": "t", "ţ": "t", "ț": "t", "ù": "u", "ú": "u", "û": "u", "ü": "u", "ū": "u", "ů": "u", "ű": "u",
	"ý": "y", "ÿ": "y", "ź": "z", "ż": "z", "ž": "z",
}


## `s` in lower case without accents, for comparisons. Works on whole texts at once (native
## replace per accented letter present), so fold one long string rather than many short ones.
static func fold(s: String) -> String:
	var out := s.to_lower()
	for ch: String in FOLD:
		if out.contains(ch):
			out = out.replace(ch, FOLD[ch])
	return out


## The unfolded text a line is found by (the parser folds all lines' texts in one go into
## line.search): ref, name, network, operator, termini, region and stop names.
static func search_text(line: Dictionary, regions: Array, stops: Array) -> String:
	var parts := PackedStringArray([line.ref, line.name, line.network, line.operator])
	for v: Dictionary in line.variants:
		parts.append(v.from)
		parts.append(v.to)
	for r: int in line.regions:
		parts.append(regions[r].name)
	var seen := {}
	for v: Dictionary in line.variants:
		for s in v.stops:
			if not seen.has(s):
				seen[s] = true
				parts.append(stops[s].name)
	return " ".join(parts).replace("\n", " ")


## Sets line.search (folded search_text) for every line, folding all texts in one pass.
static func index_lines(lines: Array, regions: Array, stops: Array) -> void:
	var texts := PackedStringArray()
	for line: Dictionary in lines:
		texts.append(search_text(line, regions, stops))
	var folded := fold("\n".join(texts)).split("\n")
	for i in lines.size():
		lines[i].search = folded[i]


## Lines of `country` under `region` (-1 = the whole country) matching `query`, best first:
## exact ref, ref prefix, then matches in name/from/to/operator, then in stop or region names;
## inside each group by ref in natural order ("2" < "10" < "N1").
static func search(country: Dictionary, query: String, region := -1) -> Array:
	var words := fold(query).split(" ", false)
	var q := " ".join(words)
	var scored := []
	for line: Dictionary in country.lines:
		if region >= 0 and not line.regions.has(region):
			continue
		if not words.is_empty() and not Array(words).all(func(w: String) -> bool: return line.search.contains(w)):
			continue
		scored.append([_score(line, q), line])
	scored.sort_custom(func(a: Array, b: Array) -> bool:
		if a[0] != b[0]:
			return a[0] < b[0]
		var c: int = a[1].ref.naturalnocasecmp_to(b[1].ref)
		return c < 0 if c != 0 else a[1].id < b[1].id)
	return scored.map(func(s: Array) -> Dictionary: return s[1])


static func _score(line: Dictionary, q: String) -> int:
	if q.is_empty():
		return 0
	var ref := fold(line.ref)
	if ref == q:
		return 0
	if ref.begins_with(q):
		return 1
	var head := PackedStringArray([line.name, line.operator, line.network])
	for v: Dictionary in line.variants:
		head.append(v.from)
		head.append(v.to)
	return 2 if fold(" ".join(head)).contains(q) else 3


## Child regions of `parent` (-1 = the country's top level) that list at least one line,
## sorted by name: [{index, name, lines}].
static func children(country: Dictionary, parent: int) -> Array:
	var counts := line_counts(country)
	var out := []
	for i in country.regions.size():
		if country.regions[i].parent == parent and counts.get(i, 0) > 0:
			out.append({"index": i, "name": country.regions[i].name, "lines": counts[i]})
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var c: int = fold(a.name).naturalnocasecmp_to(fold(b.name))
		return c < 0 if c != 0 else a.index < b.index)
	return out


## Region index -> number of lines listed under it (directly or in a sub-region).
static func line_counts(country: Dictionary) -> Dictionary:
	if country.has("_line_counts"):
		return country._line_counts
	var counts := {}
	for line: Dictionary in country.lines:
		for r: int in line.regions:
			counts[r] = counts.get(r, 0) + 1
	country._line_counts = counts
	return counts


## Path from the country down to `region`: region names, top level first.
static func region_path(country: Dictionary, region: int) -> PackedStringArray:
	var path := PackedStringArray()
	var r := region
	while r >= 0:
		path.insert(0, country.regions[r].name)
		r = country.regions[r].parent
	return path
