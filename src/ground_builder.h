#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>

namespace godot {

// Constrained ground of a tile (optional part `ground.bin`, ADR 0018, src/ground/ground_mesher.h):
// one consistent mesh for terrain, roads, sidewalks and kerbs, and its collision.
class GroundBuilder : public RefCounted {
	GDCLASS(GroundBuilder, RefCounted)

protected:
	static void _bind_methods();

public:
	static constexpr int64_t MAX_CLASSES = 255;

	// `ground`: the decompressed part; `meta`: tile.json `ground` (encoding "ground-v1", classes,
	// chunk, faces, vertices — the counts must match the part). `heights` / `terrain`: the decoded
	// heightfield and tile.json `terrain`; `classes` / `cover` / `palette`: the ground-cover raster
	// as for TerrainBuilder.build (empty `cover`: default grass); `lamp_heads`: x, y, z per lamp in
	// the tile frame. Returns {meshes: [{name, kind, lod, position, mesh}], collision: [{name,
	// position, faces}]} — mesh names terrain_<row>_<col>_lod<k>, roads_ground_…, sidewalks_ground_…,
	// kerbs_ground_…; collision faces (three vertices per triangle, LOD 0) relative to `position`.
	// Empty with an error on a malformed part, and empty (stats faces_failed / outlines_failed set)
	// if any face or chunk outline failed to triangulate.
	Dictionary build(const PackedByteArray &ground, const Dictionary &meta, const PackedFloat32Array &heights,
			const Dictionary &terrain, const PackedByteArray &classes, const Dictionary &cover,
			const PackedColorArray &palette, const PackedFloat32Array &lamp_heads);

	// Of the last build: mesh_ms, upload_ms, faces, faces_failed, outlines_failed, steiner, walls,
	// boundary_edges, nonmanifold_edges, step_mismatches, triangles_lod0/1/2, collision_triangles,
	// chunks.
	Dictionary get_last_stats() const { return last_stats; }

private:
	Dictionary last_stats;
};

} // namespace godot
