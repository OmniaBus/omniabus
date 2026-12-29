#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/aabb.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>

#include "terrain/terrain_mesher.h"

namespace godot {

// Tile terrain (format 0.4): decodes `terrain.bin` and meshes the heightfield into chunked LOD
// meshes with skirts, ground-cover colours and street-light glow (src/terrain/terrain_mesher.h).
class TerrainBuilder : public RefCounted {
	GDCLASS(TerrainBuilder, RefCounted)

protected:
	static void _bind_methods();

public:
	// Largest accepted heightfield (samples per side); bounds the zstd output buffer.
	static constexpr int64_t MAX_SIDE = 4097; // ADR 0012: 1025² per z14 tile
	// Vertex budget of one tile's terrain (all LODs; Linz line 38: 0.54 M); refuses absurd grids
	// such as 4097² samples at 4 m (~17 M) before allocating gigabytes.
	static constexpr int64_t MAX_VERTICES = 8 * 1000 * 1000;

	// Whether the terrain grid (tile.json `terrain`) is valid and within MAX_SIDE / MAX_VERTICES.
	// Call before decoding: refuses absurd grids before anything large is allocated.
	static bool check_grid(const Dictionary &terrain);

	// Format 0.7 `corners` ([[x, z] NW, NE, SE, SW]) into `quad`; false with an error if invalid.
	static bool parse_clip(const Variant &corners, omnia::terrain::ClipQuad &quad);

	// The decoded heights and tile.json `terrain` as a Heightfield (checked); false with an error.
	static bool make_heightfield(const PackedFloat32Array &heights, const Dictionary &terrain,
			omnia::terrain::Heightfield &hf);

	// The ground-cover raster (tile.json `groundcover` as `ground`, its classes and colours) over
	// the heightfield `hf`; false with an error if it does not fit.
	static bool make_ground_cover(const Dictionary &ground, const PackedByteArray &classes,
			const PackedColorArray &palette, const omnia::terrain::Heightfield &hf, omnia::terrain::GroundCover &gc);

	// `terrain.bin` (encoding int16-le-pred2d-zstd) -> heights in metres (offset + q * step),
	// row-major. Empty with an error on a malformed file.
	static PackedFloat32Array decode_heights(const PackedByteArray &file, int64_t width, int64_t depth,
			double offset, double step);

	// Flat (per-face) normals for a triangle mesh, one per vertex: the tile's building meshes carry
	// no normals and Godot's glTF import smooths the ones it generates across the corners of a
	// building. `indices` empty = a plain triangle list. A vertex shared by several triangles
	// keeps the normal of the last one; degenerate triangles give (0, 1, 0). Front faces are
	// clockwise (Godot), so the normals point out of them.
	static PackedVector3Array flat_normals(const PackedVector3Array &vertices, const PackedInt32Array &indices);

	// The triangles of a mesh as a plain list (3 vertices each, the order of `indices`; empty =
	// `vertices` already is one), e.g. for a ConcavePolygonShape3D. Triangles with an index out
	// of range are skipped; a trailing incomplete triangle is dropped.
	static PackedVector3Array indexed_faces(const PackedVector3Array &vertices, const PackedInt32Array &indices);

	// Bounding box of `points` (empty: a zero box at the origin), e.g. of a collision piece.
	static AABB faces_aabb(const PackedVector3Array &points);

	// Coverage texels of the hard ground surfaces (src/terrain/surface_cover.h): `cells` = the
	// surface raster (palette indices), `types` = surface type per palette index. RGBA8 bytes,
	// one texel per cell.
	static PackedByteArray surface_cover(const PackedByteArray &cells, const PackedByteArray &types);

	// Meshes the heightfield. `terrain`: width, depth, spacing, min_x, min_z (tile.json), optional
	// `clip`: the tile's corners [[x, z] NW, NE, SE, SW] (format 0.7) — the mesh ends on that quad.
	// `ground`: width, depth, spacing, min_x, min_z of the ground-cover raster `classes`
	// (empty dictionary: default colour); `palette` the colour per class.
	// `lamp_heads`: x, y, z per lamp. Returns one Dictionary per chunk and LOD:
	// name ("terrain_<row>_<col>_lod<lod>"), lod, position (chunk centre), mesh (ArrayMesh).
	Array build(const PackedFloat32Array &heights, const Dictionary &terrain, const PackedByteArray &classes,
			const Dictionary &ground, const PackedColorArray &palette, const PackedFloat32Array &lamp_heads);

	// Timing and size of the last build: mesh_ms (C++ meshing on worker threads), upload_ms
	// (ArrayMesh creation), chunks, vertices, triangles.
	Dictionary get_last_stats() const { return last_stats; }

private:
	Dictionary last_stats;
};

} // namespace godot
