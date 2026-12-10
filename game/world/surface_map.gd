extends RefCounted
## Hard ground surfaces (tile part `surface.bin`, contract/ground, docs/formats/tile-v0.md): a
## raster of 2 m cells over the tile, one palette index per cell naming the surface of the free
## ground. The tile states the semantics, the game decides the look. The raster becomes a
## mipmapped RGBA coverage texture of the hard types (`cover_image`), read filtered by
## `lit_surface.gdshader` (one fetch gives the type near by and the averaged look far away). Unknown
## names, indices beyond the palette and a missing part all mean grass, the look the ground had
## before the part existed.

enum Type { GRASS, PAVED, PAVING, GRAVEL, SAND }

const TYPE_COUNT := 5
const MAX_PALETTE := 32
const MIN_SPACING := 1.0
const MAX_SPACING := 8.0
const MAX_SIDE := 8192  # cells per axis (the texture limit)
const ENCODING := "uint8"
## Palette names (lower case) -> surface type; everything else is grass.
const NAMES := {
	"grass": Type.GRASS,
	"paved": Type.PAVED, "asphalt": Type.PAVED, "concrete": Type.PAVED,
	"paving": Type.PAVING, "paving_stones": Type.PAVING, "sett": Type.PAVING, "cobblestone": Type.PAVING,
	"gravel": Type.GRAVEL, "compacted": Type.GRAVEL, "fine_gravel": Type.GRAVEL,
	"sand": Type.SAND, "dirt": Type.SAND, "soil": Type.SAND, "ground": Type.SAND, "earth": Type.SAND,
}


static func type_of(palette_name: Variant) -> int:
	return NAMES.get(str(palette_name).to_lower(), Type.GRASS)


## "" if the `surface` meta of a tile and its raster `bytes` are usable, else why not.
## `terrain`: the tile's terrain meta (the raster starts at the same corner).
static func problem(meta: Variant, bytes: PackedByteArray, terrain: Dictionary) -> String:
	if not meta is Dictionary:
		return "surface meta missing"
	if meta.get("encoding") != ENCODING:
		return "encoding %s, expected %s" % [meta.get("encoding"), ENCODING]
	var spacing: Variant = meta.get("spacing")
	if not (spacing is float or spacing is int) or float(spacing) < MIN_SPACING or float(spacing) > MAX_SPACING:
		return "spacing %s outside %s..%s m" % [spacing, MIN_SPACING, MAX_SPACING]
	for key: String in ["width", "depth"]:
		var v: Variant = meta.get(key)
		if not (v is float or v is int) or float(v) != floorf(float(v)) or int(v) < 1 or int(v) > MAX_SIDE:
			return "%s %s is not a cell count in 1..%d" % [key, v, MAX_SIDE]
	for key: String in ["min_x", "min_z"]:
		if meta.get(key) != terrain.get(key):
			return "%s %s differs from the terrain's %s" % [key, meta.get(key), terrain.get(key)]
	if not meta.get("palette") is Array or meta.palette.size() > MAX_PALETTE:
		return "palette must be a list of at most %d names" % MAX_PALETTE
	if bytes.size() != int(meta.width) * int(meta.depth):
		return "raster holds %d bytes, expected %d x %d" % [bytes.size(), int(meta.width), int(meta.depth)]
	return ""


## Surface type per palette index for all `MAX_PALETTE` indices (the shader's lookup table):
## unknown names and indices beyond the palette are grass.
static func type_lut(palette: Array) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(MAX_PALETTE)
	for i in mini(palette.size(), MAX_PALETTE):
		out[i] = type_of(palette[i])
	return out


## R8 image of palette indices (row 0 = min_z) from a checked raster; null if `problem` is not "".
static func make_image(meta: Dictionary, bytes: PackedByteArray, terrain: Dictionary) -> Image:
	if problem(meta, bytes, terrain) != "":
		return null
	return Image.create_from_data(int(meta.width), int(meta.depth), false, Image.FORMAT_R8, bytes)


## Coverage texture of the hard types from a checked raster (null if `problem` is not ""): RGBA8,
## channel k = 1 where the cell is of type k + 1 (paved, paving, gravel, sand), mipmapped. The ground
## shader reads it filtered: the largest channel is the type near by, the channels weight the
## looks far away. Built in C++ (TerrainBuilder.surface_cover). Worker-thread safe.
static func cover_image(meta: Dictionary, bytes: PackedByteArray, terrain: Dictionary) -> Image:
	if problem(meta, bytes, terrain) != "":
		return null
	var types := PackedByteArray()
	for t: float in type_lut(meta.palette):
		types.append(int(t))
	var img := Image.create_from_data(int(meta.width), int(meta.depth), false, Image.FORMAT_RGBA8,
		TerrainBuilder.surface_cover(bytes, types))
	img.generate_mipmaps()
	return img


## Type of the cell holding tile-local (x, z) (outside the raster: grass); for tests and tools.
static func type_at(img: Image, meta: Dictionary, x: float, z: float) -> int:
	var cx := floori((x - float(meta.min_x)) / float(meta.spacing))
	var cz := floori((z - float(meta.min_z)) / float(meta.spacing))
	if cx < 0 or cz < 0 or cx >= img.get_width() or cz >= img.get_height():
		return Type.GRASS
	var idx := int(img.get_pixel(cx, cz).r * 255.0 + 0.5)
	return int(type_lut(meta.palette)[idx]) if idx < MAX_PALETTE else Type.GRASS


## Look of every type (index = Type; grass keeps the terrain material's own look): sRGB tint,
## brightness variation, texture set and its measured mean colour/roughness, metres per repeat,
## normal strength, texture contrast, rotated second scale, rain response, puddles, snow level,
## lamp light. Same numbers as the road/sidewalk materials for paved and paving.
const LOOKS := [
	{},
	{"dir": "asphalt", "tint": Color(0.27, 0.27, 0.28), "macro": 0.15, "mean": Vector3(0.195, 0.195, 0.195),
		"rough": 0.524, "tile": 5.0, "normal": 0.7, "detail": 1.0, "rotate": true,
		"wet": 1.0, "puddle": 1.0, "snow": 0.55, "lamp": 0.9},
	{"dir": "paving", "tint": Color(0.55, 0.54, 0.52), "macro": 0.12, "mean": Vector3(0.275, 0.268, 0.243),
		"rough": 0.517, "tile": 2.5, "normal": 0.6, "detail": 0.5, "rotate": false,
		"wet": 0.9, "puddle": 0.6, "snow": 0.3, "lamp": 0.9},
	{"dir": "gravel", "tint": Color(0.55, 0.52, 0.47), "macro": 0.25, "mean": Vector3(0.707, 0.681, 0.627),
		"rough": 0.468, "tile": 1.5, "normal": 0.9, "detail": 1.0, "rotate": true,
		"wet": 0.5, "puddle": 0.3, "snow": 0.4, "lamp": 0.8},
	{"dir": "soil", "tint": Color(0.52, 0.45, 0.34), "macro": 0.3, "mean": Vector3(0.333, 0.259, 0.156),
		"rough": 0.665, "tile": 3.0, "normal": 0.6, "detail": 0.8, "rotate": true,
		"wet": 0.6, "puddle": 0.2, "snow": 0.3, "lamp": 0.6},
]
const SAMPLERS := ["", "paved", "paving", "gravel", "sand"]


## Shader parameters of `lit_surface.gdshader` for the hard looks (the same for every tile).
static func look_parameters() -> Dictionary:
	var colour := PackedVector4Array()
	var mean := PackedVector4Array()
	var tex := PackedVector4Array()
	var wet := PackedVector4Array()
	var out := {}
	for t in TYPE_COUNT:
		var l: Dictionary = LOOKS[t]
		if l.is_empty():
			for arr: PackedVector4Array in [colour, mean, tex, wet]:
				arr.append(Vector4())
			continue
		var c: Color = (l.tint as Color).srgb_to_linear()
		colour.append(Vector4(c.r, c.g, c.b, l.macro))
		mean.append(Vector4(l.mean.x, l.mean.y, l.mean.z, l.rough))
		tex.append(Vector4(l.tile, l.normal, l.detail, 1.0 if l.rotate else 0.0))
		wet.append(Vector4(l.wet, l.puddle, l.snow, l.lamp))
		out[SAMPLERS[t] + "_albedo"] = load("res://assets/textures/%s/color.jpg" % l.dir)
		out[SAMPLERS[t] + "_normal"] = load("res://assets/textures/%s/normal.jpg" % l.dir)
	out.merge({"hard_colour": colour, "hard_mean": mean, "hard_tex": tex, "hard_wet": wet})
	return out
