#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>

#include <vector>

#include "ground/ground_mesher.h"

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
	// the tile frame. `options`: {corners: tile.json corners (NW, NE, SE, SW), seamless: bit k = the
	// quad side from corner k to k + 1 meets a neighbour with its own ground part (no skirt there at LOD 0)}.
	// Decodes and checks the part and keeps everything the chunk jobs need (see mesh()); false with
	// an error on a malformed part.
	bool prepare(const PackedByteArray &ground, const Dictionary &meta, const PackedFloat32Array &heights,
			const Dictionary &terrain, const PackedByteArray &classes, const Dictionary &cover,
			const PackedColorArray &palette, const PackedFloat32Array &lamp_heads, const Dictionary &options);
	bool is_prepared() const { return mesher.ready(); }
	// Chunks with ground, as Vector2i(col, row) (x, z of the tile frame in chunks).
	Array chunks() const;
	// Meshes chunk jobs: `jobs` holds col, row, lod per job, on `threads` threads (0: all cores;
	// streaming inside a WorkerThreadPool task passes fewer). Pure C++ (no Godot resources): may run
	// on a worker thread while nothing else uses this builder. The results wait for take(). False if
	// meshing aborted (out of memory). A chunk with a face or outline that failed to triangulate
	// (stats faces_failed / outlines_failed) would have a hole: take() lists it under `failed`
	// instead of returning its meshes.
	bool mesh(const PackedInt32Array &jobs, int threads = 0);
	// The results of mesh() so far as Godot resources (create them on the main thread where the
	// renderer requires it): {meshes: [{name, kind, lod, col, row, position, mesh}], collision:
	// [{name, col, row, position, faces}], failed: [Vector3i(col, row, lod)]} — mesh names terrain_<row>_<col>_lod<k>, roads_ground_…,
	// sidewalks_ground_…, kerbs_ground_…; collision faces (three vertices per triangle, LOD 0)
	// relative to `position`.
	Dictionary take();
	// Frees the prepared state (prepare() again to mesh more).
	void release();
	// Heap bytes the prepared state holds.
	int64_t get_memory() const { return int64_t(mesher.memory()); }

	// The LOD 0 sample grid the mesher uses: {step, coarse_step, coarse_tol} (things drawn just
	// above the ground, e.g. water strips, bound themselves by it).
	static Dictionary lod0_grid();

	// prepare() + mesh() of every chunk and LOD + take(); empty on any failure (as before stage 3).
	Dictionary build(const PackedByteArray &ground, const Dictionary &meta, const PackedFloat32Array &heights,
			const Dictionary &terrain, const PackedByteArray &classes, const Dictionary &cover,
			const PackedColorArray &palette, const PackedFloat32Array &lamp_heads);

	// Of prepare/mesh/take since the last prepare: mesh_ms, mesh_ms_lod0/1/2, upload_ms, faces,
	// faces_failed, outlines_failed, steiner, walls, boundary_edges, nonmanifold_edges,
	// step_mismatches, simplified_removed, simplified_reverted, triangles_lod0/1/2,
	// collision_triangles, vertices, chunks, memory.
	Dictionary get_last_stats() const { return last_stats; }

private:
	void put_stats();

	Dictionary last_stats;
	omnia::ground::TileMesher mesher;
	omnia::ground::Stats stats;
	std::vector<omnia::ground::Chunk> pending;
	double mesh_ms = 0.0, upload_ms = 0.0;
	int64_t collision_triangles = 0, vertices = 0;
};

} // namespace godot
