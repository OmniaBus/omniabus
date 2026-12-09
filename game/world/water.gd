extends RefCounted
## Water of a tile (format 0.8 part `water.bin`, docs/formats/tile-v0.md): meshed by the C++
## WaterBuilder into 256 m chunks `water_<row>_<col>` (lakes, rivers, ponds) and
## `stream_<row>_<col>` (waterways as strips), drawn with shaders/water*.gdshader.
## Water has no collision: the importer carves the terrain below it, that is the ground.

const ENCODING := "omniabus-water-v1"
const GROUP := "water_mesh"  # every water MeshInstance3D (apply_quality, Game.apply_terrain_quality)
## Per water_quality setting: screen-space reflection steps of lakes and rivers and the distance
## (m, to the chunk centre) up to which they use them; 0 = the opaque variant with the sky
## reflection only (free on the UHD 630; the transparent SSR variant costs 13-20 ms there with
## MSAA 4x, 5-8 ms on the low preset: docs/graphics-settings.md). Farther chunks are drawn by a
## second, opaque instance: as soon as one SSR chunk is in the view frustum, even hidden behind
## buildings, the renderer copies the screen and the depth buffer (~7 ms on a Radeon Vega 8 iGPU
## at Linz Hbf, the Danube 1.5 km away).
const QUALITY := [
	{"ssr_steps": 0, "ssr_range": 0.0},
	{"ssr_steps": 16, "ssr_range": 450.0},
	{"ssr_steps": 28, "ssr_range": 900.0},
]
const FAR_SUFFIX := "_far"  # the opaque far instance of an area chunk (meta "water_far")
const AREA_RANGE := 6000.0  # m; lakes and rivers stay visible to the view distance (fog)
## Strips are lifted onto the finest terrain LOD only, so they end with it: Game.apply_terrain_quality
## sets their range to the LOD 0 end of the setting (this is the default's, terrain_quality 2).
const STRIP_RANGE := 220.0
const STRIP_VIEW_BIAS := 0.003  # strips move 0.3 % of their distance towards the camera

static var _textures := {}


## Builds the water meshes of tile `id` below `parent` (the tile node). `meta`: its tile.json,
## `bytes`: the decompressed part, `heights`: its decoded heightfield. Returns stats (empty on
## error, with the error pushed).
static func build(id: String, meta: Dictionary, bytes: PackedByteArray, heights: PackedFloat32Array,
		parent: Node3D, quality: int, ground := false) -> Dictionary:
	var w: Variant = meta.get("water")
	if not w is Dictionary or w.get("encoding") != ENCODING or not _count(w.get("areas")) or not _count(w.get("lines")):
		push_error("tile %s: tile.json \"water\" needs encoding %s and the counts areas, lines" % [id, ENCODING])
		return {}
	if bytes.is_empty():
		push_error("tile %s: water.bin missing or damaged" % id)
		return {}
	var builder := WaterBuilder.new()
	var grid: Dictionary = meta.get("terrain", {}).duplicate()
	if meta.has("corners"):
		grid.clip = meta.corners  # area edges on the tile edge keep the importer's vertices
	if ground:  # the constrained ground: strips stay above its LOD 0 sample grid (GroundBuilder.lod0_grid)
		var g := GroundBuilder.lod0_grid()
		grid.ground_step = g.step
		grid.ground_coarse = g.coarse_step
		grid.ground_tol = g.coarse_tol
	var chunks := builder.build(bytes, int(w.areas), int(w.lines), heights, grid)
	var stats := builder.get_last_stats()
	if stats.is_empty():
		return {}
	var root := Node3D.new()
	root.name = "Water"
	parent.add_child(root)
	for c: Dictionary in chunks:
		for far in ([false] if c.strip else [false, true]):
			var mi := MeshInstance3D.new()
			mi.name = c.name + (FAR_SUFFIX if far else "")
			mi.mesh = c.mesh
			mi.position = c.position
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mi.visibility_range_end = STRIP_RANGE if c.strip else AREA_RANGE
			mi.visibility_range_end_margin = 10.0  # = the terrain LOD margin (strips end with LOD 0)
			mi.set_meta("water_strip", c.strip)
			mi.set_meta("water_far", far)
			mi.add_to_group(GROUP)
			root.add_child(mi)
			_apply(mi, quality)
	return stats


static func _count(v: Variant) -> bool:
	return (v is float or v is int) and float(v) >= 0.0 and float(v) == floorf(float(v)) and float(v) < 1e7


## Shared materials for one water_quality level: {area, strip}.
static func materials(quality: int) -> Dictionary:
	var q: Dictionary = QUALITY[clampi(quality, 0, QUALITY.size() - 1)]
	var key := "mats_%d" % q.ssr_steps
	if _textures.has(key):
		return _textures[key]
	var ssr: bool = q.ssr_steps > 0
	var out := {}
	for kind in ["area", "strip"]:
		var m := ShaderMaterial.new()
		# Strips (a few metres wide) always use the light transparent variant.
		if kind == "strip":
			m.shader = load("res://shaders/water_simple.gdshader")
		else:
			m.shader = load("res://shaders/water.gdshader" if ssr else "res://shaders/water_opaque.gdshader")
		m.set_shader_parameter("wave_normal", _wave_normal())
		m.set_shader_parameter("ice_noise", _ice_noise())
		if ssr and kind == "area":
			m.set_shader_parameter("ssr_steps", q.ssr_steps)
		if kind == "strip":
			m.set_shader_parameter("strip", true)
			m.set_shader_parameter("view_bias", STRIP_VIEW_BIAS)
			m.set_shader_parameter("turbidity", 0.3)
			m.render_priority = 1  # over the rivers they flow into
		out[kind] = m
	_textures[key] = out
	return out


## Seamless wave normal map (generated once, mipmapped).
static func _wave_normal() -> NoiseTexture2D:
	if not _textures.has("wave"):
		var noise := FastNoiseLite.new()
		noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
		noise.frequency = 0.012
		noise.fractal_octaves = 4
		noise.fractal_gain = 0.45
		noise.seed = 7
		var tex := NoiseTexture2D.new()
		tex.width = 512
		tex.height = 512
		tex.seamless = true
		tex.as_normal_map = true
		tex.bump_strength = 6.0
		tex.generate_mipmaps = true
		tex.noise = noise
		_textures["wave"] = tex
	return _textures["wave"]


## Blotches for where ice closes first.
static func _ice_noise() -> NoiseTexture2D:
	if not _textures.has("ice"):
		var noise := FastNoiseLite.new()
		noise.frequency = 0.02
		noise.seed = 11
		var tex := NoiseTexture2D.new()
		tex.width = 128
		tex.height = 128
		tex.seamless = true
		tex.generate_mipmaps = true
		tex.noise = noise
		_textures["ice"] = tex
	return _textures["ice"]


## Switches every water mesh below `scene` to the materials of `quality`.
static func apply_quality(scene: Node, quality: int) -> void:
	for n in scene.get_tree().get_nodes_in_group(GROUP) if scene.is_inside_tree() else []:
		if scene.is_ancestor_of(n):
			_apply(n, quality)


## Material and distances of one water mesh: strips keep their range (Game.apply_terrain_quality);
## an area chunk uses SSR up to `ssr_range`, its far instance the opaque variant beyond it.
## Without SSR the near instance is opaque all the way and the far one is hidden.
static func _apply(mi: MeshInstance3D, quality: int) -> void:
	var mats := materials(quality)
	if mi.get_meta("water_strip", false):
		mi.material_override = mats.strip
		return
	var near_end: float = QUALITY[clampi(quality, 0, QUALITY.size() - 1)].ssr_range
	if mi.get_meta("water_far", false):
		mi.material_override = materials(0).area
		mi.visible = near_end > 0.0
		mi.visibility_range_begin = near_end
		mi.visibility_range_begin_margin = 10.0
	else:
		mi.material_override = mats.area
		mi.visibility_range_end = near_end if near_end > 0.0 else AREA_RANGE
