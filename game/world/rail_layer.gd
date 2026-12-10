class_name RailLayer
extends RefCounted
## Railway and tram tracks, level crossings and overhead wires of the tiles (optional part
## `rail.bin`, docs/formats/tile-v0.md): meshed by the C++ RailBuilder (src/rail/rail_mesher.h),
## looks and visibility ranges decided here. Visual only — nothing gets collision: the bus drives
## on the road and terrain, and rails embedded in a road are a flush inset on its surface.
## One instance per world; materials and instance meshes are shared by all tiles.

## Visibility range end per layer (m from the camera); beyond it the ballast alone shows the line.
## Shorter ranges for rails and sleepers saved ~1.5 ms in a yard view (UHD 630) but lost the dark
## track lines of the distant yard: far away the ballast shows mostly its slopes.
const RANGES := {"rail_ballast": 2500.0, "rail_bed_grass": 1500.0, "rail_bed_paved": 1500.0,
	"rail_rails": 400.0, "rail_inset": 300.0, "rail_crossing": 500.0, "rail_wires": 700.0,
	"rail_sleepers_concrete": 250.0, "rail_sleepers_wood": 250.0, "rail_poles": 1500.0,
	"rail_arms": 600.0, "rail_boxes": 250.0, "rail_signs": 500.0}
## Layers that cast shadows (the rest is flat, thin or flush with the ground).
const SHADOW_LAYERS := ["rail_poles", "rail_arms", "rail_signs", "rail_boxes"]

## Summed over the loaded tiles: tracks, crossings, supports, wires, vertices, instances, ms.
var stats := {}
var _materials := {}
var _instance_meshes := {}


func _init() -> void:
	_materials = _make_materials()
	_instance_meshes = _make_instance_meshes()


## Builds the tile's rail.bin (if it has one) below `parent` as node "Rail". A damaged or
## unreadable part is reported and skipped: the tile still loads without its tracks.
func load_tile(region: WorldRegion, id: String, parent: Node3D) -> void:
	if not region.has_part(id, "rail.bin"):  # none, or a newer part_version (skipped with a warning)
		return
	var raw := region.part(id, "rail.bin")
	if raw.is_empty():
		return
	var built := RailBuilder.build(raw)
	if built.is_empty():
		push_error("region %s: tile %s: rail.bin skipped" % [region.id, id])
		return
	var node := Node3D.new()
	node.name = "Rail"
	parent.add_child(node)
	for m: Dictionary in built.meshes:
		var mi := MeshInstance3D.new()
		mi.name = m.name
		mi.mesh = m.mesh
		mi.position = m.position
		_dress(mi, m.layer)
		node.add_child(mi)
	for d: Dictionary in built.instances:
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = _instance_meshes[d.layer]
		mm.instance_count = d.count
		mm.buffer = d.buffer
		var mmi := MultiMeshInstance3D.new()
		mmi.name = d.name
		mmi.multimesh = mm
		mmi.position = d.position
		_dress(mmi, d.layer)
		node.add_child(mmi)
	for key: String in built.stats:
		stats[key] = stats.get(key, 0) + built.stats[key]


func _dress(gi: GeometryInstance3D, layer: String) -> void:
	if _materials.has(layer):
		gi.material_override = _materials[layer]
	gi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if layer in SHADOW_LAYERS \
		else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	gi.visibility_range_end = RANGES.get(layer, 0.0)
	gi.visibility_range_end_margin = 20.0


static func _ground(texture: String, colour: Color, tile_size: float, mean: Vector3, roughness: float) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = preload("res://shaders/lit_surface.gdshader")
	m.render_priority = 1  # drawn after what stands on it, like the tile's ground (TileWorld.GROUND_PRIORITY)
	m.set_shader_parameter("albedo_color", colour)
	m.set_shader_parameter("roughness_value", 0.9)
	m.set_shader_parameter("lamp_strength", 0.0)  # no baked lamp glow in the rail meshes
	m.set_shader_parameter("use_texture", not OS.has_environment("OMNIABUS_DEBUG_NO_GROUND_TEXTURES"))
	m.set_shader_parameter("albedo_tex", load("res://assets/textures/%s/color.jpg" % texture))
	m.set_shader_parameter("normal_tex", load("res://assets/textures/%s/normal.jpg" % texture))
	m.set_shader_parameter("tile_size", tile_size)
	m.set_shader_parameter("texture_mean", mean)
	m.set_shader_parameter("texture_roughness", roughness)
	m.set_shader_parameter("normal_strength", 0.9)
	m.set_shader_parameter("ground_noise", preload("res://world/ground_noise.tres"))
	return m


static func _plain(colour: Color, roughness: float, metallic := 0.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = colour
	m.roughness = roughness
	m.metallic = metallic
	return m


static func _make_materials() -> Dictionary:
	# Ballast: the asphalt texture at a small scale reads as crushed stone; tinted grey-brown.
	var ballast := _ground("asphalt", Color(0.42, 0.39, 0.35), 0.9, Vector3(0.195, 0.195, 0.195), 0.524)
	ballast.set_shader_parameter("macro_amount", 0.2)
	ballast.set_shader_parameter("wet_response", 0.7)
	ballast.set_shader_parameter("snow_from", 0.2)
	var grass := _ground("grass", Color(0.36, 0.45, 0.2), 3.0, Vector3(0.127, 0.161, 0.034), 0.263)
	grass.set_shader_parameter("macro_amount", 0.4)
	grass.set_shader_parameter("wet_response", 0.3)
	grass.set_shader_parameter("snow_from", 0.1)
	var paved := _ground("paving", Color(0.5, 0.49, 0.47), 2.5, Vector3(0.275, 0.268, 0.243), 0.517)
	paved.set_shader_parameter("wet_response", 0.9)
	paved.set_shader_parameter("snow_from", 0.3)
	var rails := ShaderMaterial.new()
	rails.shader = preload("res://shaders/rail_steel.gdshader")
	var inset := ShaderMaterial.new()
	inset.shader = preload("res://shaders/rail_inset.gdshader")
	var panels := ShaderMaterial.new()
	panels.shader = inset.shader
	panels.set_shader_parameter("mode", 1)
	var wires := ShaderMaterial.new()
	wires.shader = preload("res://shaders/rail_wire.gdshader")
	var steel := _plain(Color(0.46, 0.48, 0.46), 0.6, 0.2)  # galvanised, dull
	var signs := StandardMaterial3D.new()
	signs.vertex_color_use_as_albedo = true
	signs.roughness = 0.6
	return {"rail_ballast": ballast, "rail_bed_grass": grass, "rail_bed_paved": paved, "rail_rails": rails,
		"rail_inset": inset, "rail_crossing": panels, "rail_wires": wires,
		"rail_sleepers_concrete": _plain(Color(0.46, 0.45, 0.42), 0.9),
		"rail_sleepers_wood": _plain(Color(0.22, 0.16, 0.11), 0.95), "rail_poles": steel, "rail_arms": steel,
		"rail_boxes": _plain(Color(0.42, 0.44, 0.43), 0.7, 0.2), "rail_signs": signs}


## Meshes of the instance layers (rail_mesher.h): unit cube (sleepers without the bottom face,
## which lies in the ballast), unit cylinder along +y (radius 1), crossing sign with its post
## (origin at the foot, faces +z).
static func _make_instance_meshes() -> Dictionary:
	var cube := BoxMesh.new()
	cube.size = Vector3.ONE
	var sleeper := sleeper_mesh()
	var pole := CylinderMesh.new()
	pole.top_radius = 1.0
	pole.bottom_radius = 1.0
	pole.height = 1.0
	pole.radial_segments = 8
	pole.rings = 0
	pole.cap_bottom = false
	var arm := pole.duplicate() as CylinderMesh
	arm.radial_segments = 5
	return {"rail_sleepers_concrete": sleeper, "rail_sleepers_wood": sleeper, "rail_boxes": cube, "rail_poles": pole,
		"rail_arms": arm, "rail_signs": crossing_sign_mesh()}


## Unit cube centred on the origin without its bottom face (10 triangles instead of 12), flat shaded.
static func sleeper_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(0xFFFFFFFF)  # flat: generate_normals would average the corners
	_box(st, Vector3.ZERO, Vector3.ONE, Basis(), Color.WHITE, false)
	st.generate_normals()
	return st.commit()


## Placeholder level-crossing sign (Austrian "Andreaskreuz": white with red border) on a grey
## post, origin at the foot, front +z.
static func crossing_sign_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	_box(st, Vector3(0.0, 1.3, -0.06), Vector3(0.08, 2.6, 0.08), Basis(), Color(0.55, 0.56, 0.55))
	for angle in [deg_to_rad(40.0), deg_to_rad(-40.0)]:
		var b := Basis(Vector3.BACK, angle)
		var centre := Vector3(0.0, 2.3, 0.0)
		_box(st, centre, Vector3(1.0, 0.17, 0.02), b, Color(0.75, 0.08, 0.07))
		_box(st, centre + Vector3(0, 0, 0.006), Vector3(0.9, 0.11, 0.02), b, Color(0.92, 0.92, 0.9))
	st.generate_normals()
	return st.commit()


static func _box(st: SurfaceTool, centre: Vector3, size: Vector3, basis: Basis, colour: Color, bottom := true) -> void:
	var h := size * 0.5
	# faces: normal n, in-plane axes u, v with n = u x v; triangles clockwise seen from the front
	for f in [[Vector3.RIGHT, Vector3.UP, Vector3.BACK], [Vector3.LEFT, Vector3.UP, Vector3.FORWARD],
			[Vector3.UP, Vector3.BACK, Vector3.RIGHT], [Vector3.DOWN, Vector3.FORWARD, Vector3.RIGHT],
			[Vector3.BACK, Vector3.UP, Vector3.LEFT], [Vector3.FORWARD, Vector3.UP, Vector3.RIGHT]]:
		var n: Vector3 = f[0]
		if n == Vector3.DOWN and not bottom:
			continue
		var u: Vector3 = f[1]
		var v: Vector3 = f[2]
		var c := n * h
		var du := u * h
		var dv := v * h
		var quad := [c - du - dv, c + du - dv, c + du + dv, c - du + dv]
		st.set_color(colour)
		for i in [0, 2, 1, 0, 3, 2]:
			st.add_vertex(centre + basis * (quad[i] as Vector3))
