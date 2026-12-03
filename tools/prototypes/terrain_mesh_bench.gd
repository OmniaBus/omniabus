## PROTOTYPE (ADR 0012 measurements) — not used by the game.
##
## Times what "mesh the terrain in the client" would cost: reads a tile-v0 terrain.bin and
## builds the same render meshes the importer bakes today (256 m chunks, LOD spacing
## 4 / 16 / 64 m, skirts), with per-vertex normals from the height grid. Also times loading
## glb files through GLTFDocument for comparison.
##
## godot --headless --path <any project dir> --script terrain_mesh_bench.gd -- <tile_dir> [extra.glb …]
extends SceneTree

const CHUNK_M := 256.0
const LOD_SPACING := [4.0, 16.0, 64.0]
const SKIRT := [2.0, 6.0, 15.0]

var _t_upload := 0  # µs spent in ArrayMesh.add_surface_from_arrays


func _init() -> void:
	var args := OS.get_cmdline_user_args()
	var dir: String = args[0]
	var meta: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(dir.path_join("tile.json")))
	var t: Dictionary = meta.terrain
	var w := int(t.width)
	var d := int(t.depth)
	var s := float(t.spacing)

	var t0 := Time.get_ticks_usec()
	var h := FileAccess.get_file_as_bytes(dir.path_join(t.file)).to_float32_array()
	var t_read := Time.get_ticks_usec() - t0

	t0 = Time.get_ticks_usec()
	var chunk := int(round(CHUNK_M / s))
	var meshes := 0
	var verts := 0
	var tris := 0
	for r0 in range(0, d - 1, chunk):
		for c0 in range(0, w - 1, chunk):
			var r1: int = min(r0 + chunk, d - 1)
			var c1: int = min(c0 + chunk, w - 1)
			for lod in LOD_SPACING.size():
				var step: int = max(1, int(round(LOD_SPACING[lod] / s)))
				var m := _chunk_mesh(h, w, d, s, float(t.min_x), float(t.min_z), r0, r1, c0, c1, step, SKIRT[lod])
				meshes += 1
				verts += m[1]
				tris += m[2]
	var t_mesh := Time.get_ticks_usec() - t0
	print("terrain %dx%d @ %.1f m: read %.1f ms, meshed %d chunk-LODs (%d verts, %d tris) in %.1f ms (GDScript; of which ArrayMesh creation %.1f ms)"
			% [d, w, s, t_read / 1000.0, meshes, verts, tris, t_mesh / 1000.0, _t_upload / 1000.0])

	var glbs: Array = [dir.path_join(meta.meshes.file)]
	glbs.append_array(args.slice(1))
	for path in glbs:
		t0 = Time.get_ticks_usec()
		var doc := GLTFDocument.new()
		var state := GLTFState.new()
		var err := doc.append_from_file(path, state)
		var t_parse := Time.get_ticks_usec() - t0
		var node: Node = doc.generate_scene(state) if err == OK else null
		var t_total := Time.get_ticks_usec() - t0
		print("glb %s: %s, parse %.1f ms, parse+generate_scene %.1f ms"
				% [path.get_file(), error_string(err), t_parse / 1000.0, t_total / 1000.0])
		if node:
			node.free()
	quit()


## Returns [ArrayMesh, vertex count, triangle count] — mirrors importer `_terrain_chunk`.
func _chunk_mesh(h: PackedFloat32Array, w: int, d: int, s: float, min_x: float, min_z: float,
		r0: int, r1: int, c0: int, c1: int, step: int, skirt: float) -> Array:
	var rr := PackedInt32Array(range(r0, r1 + 1, step))
	var cc := PackedInt32Array(range(c0, c1 + 1, step))
	if rr[-1] != r1:
		rr.append(r1)
	if cc[-1] != c1:
		cc.append(c1)
	var nr := rr.size()
	var nc := cc.size()
	var cx := min_x + (cc[0] + cc[-1]) * 0.5 * s
	var cz := min_z + (rr[0] + rr[-1]) * 0.5 * s
	var ring_len := 2 * (nr + nc) - 4
	var n := nr * nc
	var pos := PackedVector3Array()
	pos.resize(n + ring_len)
	var nrm := PackedVector3Array()
	nrm.resize(n + ring_len)
	var col := PackedColorArray()
	col.resize(n + ring_len)
	var i := 0
	for a in nr:
		var r := rr[a]
		var rn: int = max(r - 1, 0)
		var rs: int = min(r + 1, d - 1)
		for b in nc:
			var c := cc[b]
			pos[i] = Vector3(min_x + c * s - cx, h[r * w + c], min_z + r * s - cz)
			# Central differences on the full-resolution grid.
			var cw: int = max(c - 1, 0)
			var ce: int = min(c + 1, w - 1)
			var dx := (h[r * w + ce] - h[r * w + cw]) / ((ce - cw) * s)
			var dz := (h[rs * w + c] - h[rn * w + c]) / ((rs - rn) * s)
			nrm[i] = Vector3(-dx, 1.0, -dz).normalized()
			col[i] = Color(0.4, 0.55, 0.3, 0.0)  # real client: ground-cover raster + baked light
			i += 1
	var ring := PackedInt32Array()
	for b in nc:
		ring.append(b)
	for a in range(1, nr):
		ring.append(a * nc + nc - 1)
	for b in range(nc - 2, -1, -1):
		ring.append((nr - 1) * nc + b)
	for a in range(nr - 2, 0, -1):
		ring.append(a * nc)
	for k in ring.size():
		pos[n + k] = pos[ring[k]] - Vector3(0, skirt, 0)
		nrm[n + k] = nrm[ring[k]]
		col[n + k] = col[ring[k]]
	var idx := PackedInt32Array()
	idx.resize((nr - 1) * (nc - 1) * 6 + ring.size() * 6)
	var j := 0
	for a in nr - 1:
		for b in nc - 1:
			var p := a * nc + b
			# Godot front faces are clockwise: same winding as the glb after import.
			idx[j] = p
			idx[j + 1] = p + 1
			idx[j + 2] = p + nc
			idx[j + 3] = p + 1
			idx[j + 4] = p + nc + 1
			idx[j + 5] = p + nc
			j += 6
	for k in ring.size():
		var k2 := (k + 1) % ring.size()
		idx[j] = ring[k]
		idx[j + 1] = n + k
		idx[j + 2] = ring[k2]
		idx[j + 3] = ring[k2]
		idx[j + 4] = n + k
		idx[j + 5] = n + k2
		j += 6
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = pos
	arrays[Mesh.ARRAY_NORMAL] = nrm
	arrays[Mesh.ARRAY_COLOR] = col
	arrays[Mesh.ARRAY_INDEX] = idx
	var t0 := Time.get_ticks_usec()
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	_t_upload += Time.get_ticks_usec() - t0
	return [mesh, pos.size(), idx.size() / 3]
