class_name PassengerBody
extends Resource
## One baked person (ADR 0020 §2): meshes, vertex animation textures and clips. Made by
## tools/models/make_passengers.py + game/tests/tools/import_passengers.gd; drawn by PassengerRenderer.

const DIR := "res://assets/passengers"
const NAMES: Array[String] = ["jacket_man", "jeans_woman", "suit_man", "old_woman", "sweater_man", "bob_woman"]
## Clothes people wear (the dye of the upper garment, suit or costume): mostly muted.
const DYES: Array[Color] = [Color("3a4658"), Color("55606b"), Color("7a2f33"), Color("42553f"), Color("8b7a5e"),
	Color("2b2d33"), Color("c9c4b8"), Color("4f6f8f"), Color("a4694a"), Color("6a5470"), Color("b9a14e"), Color("88959c")]

@export var near: ArrayMesh
@export var far: ArrayMesh
@export var positions: ImageTexture
@export var normals: ImageTexture
@export var albedo: Texture2D
## Clip name -> [first row, frames, seconds, walking speed in m/s at which the feet do not slide].
@export var clips: Dictionary
@export var height: float
## For the unit test: vertices of the hands and around elbows and wrists, triangles (numbers in `near`) of
## trunk and legs, and `<joint>_size` = mean distance of the joint's vertices from their middle as modelled (m).
@export var marks: Dictionary


## All bodies in the form PassengerRenderer.setup() takes.
static func load_all() -> Array:
	var out := []
	for n in NAMES:
		var body: PassengerBody = load("%s/%s.res" % [DIR, n])
		var material := ShaderMaterial.new()
		material.shader = preload("res://shaders/passenger.gdshader")
		material.set_shader_parameter("vat_position", body.positions)
		material.set_shader_parameter("vat_normal", body.normals)
		material.set_shader_parameter("albedo_map", body.albedo)
		out.append({ "near": body.near, "near_material": material, "far": body.far, "far_material": material,
				"clips": body.clips })
	return out
