extends "res://tests/framework/test_case.gd"
## Collision in pieces (tile_world.gd): Jolt builds a trimesh shape on the main thread when its
## body enters the tree, so shapes are cut into pieces of at most COLLISION_PIECE_TRIS triangles,
## their triangles taken from the glTF data on the worker (TerrainBuilder.indexed_faces).

const TILE_WORLD := preload("res://world/tile_world.gd")


func _tris(n: int) -> PackedVector3Array:
	var f := PackedVector3Array()
	for i in n:
		f.append_array([Vector3(i, 0, 0), Vector3(i, 0, 1), Vector3(i + 1, 0, 0)])
	return f


func test_split_faces_keeps_every_triangle_in_order() -> void:
	assert_eq(TILE_WORLD.split_faces(PackedVector3Array(), 10).size(), 0, "nothing to build")
	var small := _tris(7)
	var one := TILE_WORLD.split_faces(small, 10)
	assert_eq(one.size(), 1)
	assert_eq(one[0], small, "a small shape stays whole")
	var faces := _tris(25)
	var parts := TILE_WORLD.split_faces(faces, 10)
	assert_eq(parts.size(), 3)
	var joined := PackedVector3Array()
	for p: PackedVector3Array in parts:
		assert_true(p.size() % 3 == 0 and p.size() / 3 <= 10, "whole triangles, at most 10")
		joined.append_array(p)
	assert_eq(joined, faces, "all triangles, in order")
	assert_true(absi(parts[0].size() - parts[2].size()) / 3 < parts.size(), "even pieces (9, 9, 7 here, not 10, 10, 5)")


func test_split_piece_names_the_parts() -> void:
	var piece := {"name": "groundcol_3_4", "col": 4, "row": 3, "position": Vector3(1, 2, 3), "faces": _tris(5)}
	assert_eq(TILE_WORLD.split_piece(piece, 10), [piece], "small: the piece itself")
	var parts := TILE_WORLD.split_piece(piece, 2)
	assert_eq(parts.size(), 3)
	assert_eq(parts.map(func(p: Dictionary) -> String: return p.name),
		["groundcol_3_4", "groundcol_3_4_1", "groundcol_3_4_2"])
	for p: Dictionary in parts:
		assert_eq(p.position, piece.position)
		assert_eq([p.col, p.row], [4, 3], "same chunk")
	assert_eq(piece.faces.size(), 15, "the original is not changed")


func test_indexed_faces() -> void:
	var v := PackedVector3Array([Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(0, 0, 1), Vector3(1, 0, 1)])
	var f := TerrainBuilder.indexed_faces(v, PackedInt32Array([0, 1, 2, 2, 1, 3]))
	assert_eq(f, PackedVector3Array([v[0], v[1], v[2], v[2], v[1], v[3]]))
	assert_eq(TerrainBuilder.indexed_faces(v, PackedInt32Array([0, 1, 9, 1, 2, 3, 0])).size(), 3,
		"an index out of range drops its triangle, a trailing incomplete one is dropped")
	assert_eq(TerrainBuilder.indexed_faces(v, PackedInt32Array()).size(), 3, "plain list: whole triangles only")


func test_importer_faces_match_the_mesh() -> void:
	var im := ImporterMesh.new()
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0, 0, 0), Vector3(2, 0, 0), Vector3(0, 0, 2), Vector3(2, 1, 2)])
	arrays[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2, 2, 1, 3])
	im.add_surface(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var lines := []
	lines.resize(Mesh.ARRAY_MAX)
	lines[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3.ZERO, Vector3.ONE])
	im.add_surface(Mesh.PRIMITIVE_LINES, lines)  # not a triangle surface: no collision
	var f := TILE_WORLD.importer_faces(im)
	assert_eq(f.size(), 6)
	assert_eq(f[5], Vector3(2, 1, 2))
