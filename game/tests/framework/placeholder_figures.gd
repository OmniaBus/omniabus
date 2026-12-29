extends RefCounted
## Placeholder people for the passenger measurement gate (ADR 0020): limbs of tapered tubes, baked
## into vertex animation textures like the real bodies (shaders/passenger.gdshader).

# Parts: bone, from, to (standing pose, feet at 0, facing -z), radius from/to, dyed 0..1.
const PARTS := [
	["torso", Vector3(0, 0.92, 0), Vector3(0, 1.45, 0), 0.17, 0.20, 1.0],
	["torso", Vector3(0, 1.45, 0), Vector3(0, 1.53, 0), 0.06, 0.06, 0.0],
	["torso", Vector3(0, 1.52, 0), Vector3(0, 1.76, 0), 0.09, 0.09, 0.0],
	["arm_l", Vector3(-0.23, 1.42, 0), Vector3(-0.27, 1.12, 0), 0.055, 0.045, 1.0],
	["fore_l", Vector3(-0.27, 1.12, 0), Vector3(-0.28, 0.84, 0), 0.045, 0.035, 0.0],
	["arm_r", Vector3(0.23, 1.42, 0), Vector3(0.27, 1.12, 0), 0.055, 0.045, 1.0],
	["fore_r", Vector3(0.27, 1.12, 0), Vector3(0.28, 0.84, 0), 0.045, 0.035, 0.0],
	["thigh_l", Vector3(-0.10, 0.94, 0), Vector3(-0.10, 0.50, 0), 0.09, 0.065, 0.3],
	["shin_l", Vector3(-0.10, 0.50, 0), Vector3(-0.10, 0.04, 0), 0.06, 0.05, 0.3],
	["thigh_r", Vector3(0.10, 0.94, 0), Vector3(0.10, 0.50, 0), 0.09, 0.065, 0.3],
	["shin_r", Vector3(0.10, 0.50, 0), Vector3(0.10, 0.04, 0), 0.06, 0.05, 0.3],
]
const PARENTS := { "torso": "", "arm_l": "torso", "fore_l": "arm_l", "arm_r": "torso", "fore_r": "arm_r",
	"thigh_l": "", "shin_l": "thigh_l", "thigh_r": "", "shin_r": "thigh_r" }
const PIVOTS := { "torso": Vector3(0, 0.95, 0), "arm_l": Vector3(-0.23, 1.42, 0), "fore_l": Vector3(-0.27, 1.12, 0),
	"arm_r": Vector3(0.23, 1.42, 0), "fore_r": Vector3(0.27, 1.12, 0), "thigh_l": Vector3(-0.10, 0.94, 0),
	"shin_l": Vector3(-0.10, 0.50, 0), "thigh_r": Vector3(0.10, 0.94, 0), "shin_r": Vector3(0.10, 0.50, 0) }
const CLIPS := { "idle": 60, "walk": 30, "sit": 60 }


## {mesh, material, clips: {name: [first row, frames]}, triangles} with `sides` x `rings` per limb.
static func build(sides: int, rings: int, scale: float) -> Dictionary:
	var pos := PackedVector3Array()
	var nrm := PackedVector3Array()
	var bone := PackedStringArray()
	var uv := PackedVector2Array()
	var dye := PackedFloat32Array()
	var idx := PackedInt32Array()
	for p: Array in PARTS:
		var axis: Vector3 = (p[2] - p[1]).normalized()
		var u := axis.cross(Vector3.FORWARD).normalized()
		var v := axis.cross(u)
		var base := pos.size()
		for r in rings + 1:
			var t := float(r) / rings
			# Rounded ends: the first and last ring shrink to a point.
			var radius: float = lerpf(p[3], p[4], t) * (0.02 if r == 0 or r == rings else 1.0)
			for s in sides + 1:
				var a := TAU * s / sides
				var n := u * cos(a) + v * sin(a)
				pos.append((p[1] as Vector3).lerp(p[2], t) + n * radius)
				nrm.append(n)
				bone.append(p[0])
				uv.append(Vector2(float(s) / sides, t))
				dye.append(p[5])
		for r in rings:
			for s in sides:
				var i := base + r * (sides + 1) + s
				idx.append_array([i, i + 1, i + sides + 1, i + 1, i + sides + 2, i + sides + 1])
	var count := pos.size()
	var clips := {}
	var rows := 0
	for c in CLIPS:
		clips[c] = [rows, CLIPS[c]]
		rows += CLIPS[c] + 1
	var img_p := Image.create_empty(count, rows, false, Image.FORMAT_RGBAH)
	var img_n := Image.create_empty(count, rows, false, Image.FORMAT_RGBA8)
	for c: String in CLIPS:
		for f in CLIPS[c] + 1:
			var pose := _pose(c, float(f % int(CLIPS[c])) / CLIPS[c])
			for i in count:
				var x: Transform3D = pose[bone[i]]
				var q := x * pos[i] * scale
				var n := (x.basis * nrm[i]) * 0.5 + Vector3.ONE * 0.5
				img_p.set_pixel(i, clips[c][0] + f, Color(q.x, q.y, q.z))
				img_n.set_pixel(i, clips[c][0] + f, Color(n.x, n.y, n.z))
	var uv2 := PackedVector2Array()
	for i in count:
		uv2.append(Vector2((i + 0.5) / count, dye[i]))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = pos
	arrays[Mesh.ARRAY_NORMAL] = nrm
	arrays[Mesh.ARRAY_TEX_UV] = uv
	arrays[Mesh.ARRAY_TEX_UV2] = uv2
	arrays[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.custom_aabb = AABB(Vector3(-0.6, 0, -0.9), Vector3(1.2, 2.0, 1.8))
	var mat := ShaderMaterial.new()
	mat.shader = preload("res://shaders/passenger.gdshader")
	mat.set_shader_parameter("vat_position", ImageTexture.create_from_image(img_p))
	mat.set_shader_parameter("vat_normal", ImageTexture.create_from_image(img_n))
	mat.set_shader_parameter("albedo_map", _cloth())
	return { "mesh": mesh, "material": mat, "clips": clips, "triangles": idx.size() / 3 }


static func _pose(clip: String, t: float) -> Dictionary:
	var a := {}
	var s := sin(TAU * t)
	match clip:
		"walk":
			a = { "thigh_l": 0.5 * s, "thigh_r": -0.5 * s, "shin_l": -0.4 * (1.0 - cos(TAU * t)), "shin_r": -0.4 * (1.0 + cos(TAU * t)),
					"arm_l": -0.4 * s, "arm_r": 0.4 * s, "fore_l": 0.3, "fore_r": 0.3 }
		"sit":
			a = { "thigh_l": PI / 2, "thigh_r": PI / 2, "shin_l": -PI / 2, "shin_r": -PI / 2, "arm_l": 0.4, "arm_r": 0.4,
					"fore_l": 0.7, "fore_r": 0.7, "torso": 0.03 * s }
		_:
			a = { "torso": 0.03 * s, "arm_l": 0.05 * s, "arm_r": -0.05 * s }
	var out := {}
	var root := Transform3D(Basis(), Vector3(0, -0.45, 0)) if clip == "sit" else Transform3D()
	for b: String in PARENTS:
		var parent: Transform3D = out[PARENTS[b]] if PARENTS[b] else root
		out[b] = parent * Transform3D(Basis(), PIVOTS[b]) * Transform3D(Basis(Vector3.RIGHT, a.get(b, 0.0)), Vector3.ZERO) \
				* Transform3D(Basis(), -PIVOTS[b])
	return out


static func _cloth() -> ImageTexture:
	var img := Image.create_empty(256, 256, false, Image.FORMAT_RGB8)
	for y in 256:
		for x in 256:
			var v := 0.75 + 0.15 * sin(x * 0.7) * sin(y * 0.9)
			img.set_pixel(x, y, Color(v, v * 0.95, v * 0.9))
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)
