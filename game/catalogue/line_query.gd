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


## The texts a line is found by, unfolded: [ref, head (name, operator, network, termini),
## rest (region and stop names)].
static func search_parts(line: Dictionary, regions: Array, stops: Array) -> PackedStringArray:
	var head := PackedStringArray([line.name, line.operator, line.network])
	for v: Dictionary in line.variants:
		head.append(v.from)
		head.append(v.to)
	var rest := PackedStringArray()
	for r: int in line.regions:
		rest.append(regions[r].name)
	var seen := {}
	for v: Dictionary in line.variants:
		for s in v.stops:
			if not seen.has(s):
				seen[s] = true
				rest.append(stops[s].name)
	return PackedStringArray([line.ref, " ".join(head), " ".join(rest)])


## Sets the folded search fields of every line — search_ref, search_head and search (all text)
## — folding all lines in one pass (the parser calls it on its worker thread).
static func index_lines(lines: Array, regions: Array, stops: Array) -> void:
	var texts := PackedStringArray()
	for line: Dictionary in lines:
		var parts := search_parts(line, regions, stops)
		for k in parts.size():
			parts[k] = parts[k].replace("\n", " ").replace("\t", " ")
		texts.append("\t".join(parts))
	var folded := fold("\n".join(texts)).split("\n")
	for i in lines.size():
		var parts := folded[i].split("\t")
		lines[i].search_ref = parts[0]
		lines[i].search_head = parts[1]
		lines[i].search = " ".join(parts)


## Lines of `country` under `region` (-1 = the whole country) matching `query`, best first:
## exact ref, ref prefix, then matches in name/from/to/operator, then in stop or region names;
## inside each group by ref in natural order ("2" < "10" < "N1").
static func search(country: Dictionary, query: String, region := -1) -> Array:
	var words := fold(query).split(" ", false)
	var q := " ".join(words)
	var buckets := [[], [], [], []]  # by _score, each already in ref order
	for line: Dictionary in by_ref(country):
		if region >= 0 and not line.regions.has(region):
			continue
		var text: String = line.search
		var hit := true
		for w in words:
			if not text.contains(w):
				hit = false
				break
		if hit:
			buckets[_score(line, q)].append(line)
	return buckets[0] + buckets[1] + buckets[2] + buckets[3]


## The country's lines by ref in natural order, then id (sorted once per country).
static func by_ref(country: Dictionary) -> Array:
	if not country.has("_by_ref"):
		var lines: Array = country.lines.duplicate()
		lines.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			var c: int = a.ref.naturalnocasecmp_to(b.ref)
			return c < 0 if c != 0 else a.id < b.id)
		country._by_ref = lines
	return country._by_ref


static func _score(line: Dictionary, q: String) -> int:
	if q.is_empty():
		return 0
	if line.search_ref == q:
		return 0
	if line.search_ref.begins_with(q):
		return 1
	return 2 if line.search_head.contains(q) else 3


## Child regions of `parent` (-1 = the country's top level) that list at least one line,
## sorted by name: [{index, name, lines}]. Grouped once per country (Austria: ~2000 regions).
static func children(country: Dictionary, parent: int) -> Array:
	if not country.has("_children"):
		var counts := line_counts(country)
		var groups := {}  # parent -> [{index, name, lines, key}]
		for i in country.regions.size():
			if counts.get(i, 0) > 0:
				var r: Dictionary = country.regions[i]
				if not groups.has(r.parent):
					groups[r.parent] = []
				groups[r.parent].append({"index": i, "name": r.name, "lines": counts[i], "key": fold(r.name)})
		for g: Array in groups.values():
			g.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
				var c: int = a.key.naturalnocasecmp_to(b.key)
				return c < 0 if c != 0 else a.index < b.index)
			for e: Dictionary in g:
				e.erase("key")
		country._children = groups
	return country._children.get(parent, [])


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
