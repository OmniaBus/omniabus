#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>

namespace godot {

// Tile water (format 0.8 part `water.bin`, src/water/water_mesher.h): parses the decompressed
// part and meshes its areas and stream strips into 256 m chunks.
class WaterBuilder : public RefCounted {
	GDCLASS(WaterBuilder, RefCounted)

protected:
	static void _bind_methods();

public:
	// `water`: the decompressed part; `areas` / `lines`: the counts tile.json announces (a
	// mismatch is an error). `terrain`: tile.json `terrain` (width, depth, spacing, min_x, min_z)
	// plus optional `clip` = the tile's corners (area edges on them get no extra vertices);
	// `heights`: the decoded heightfield, so strips stay above the finest terrain mesh (empty:
	// strips at their surface height). Returns one Dictionary per chunk: name
	// ("water_<row>_<col>" / "stream_<row>_<col>"), strip (bool), position (chunk centre),
	// mesh (ArrayMesh: vertex, normal up, colour = flow / freeze / edge, UV). Empty with an error
	// on a malformed part.
	Array build(const PackedByteArray &water, int64_t areas, int64_t lines, const PackedFloat32Array &heights,
			const Dictionary &terrain);

	// Of the last build: mesh_ms, upload_ms, areas, lines, chunks, vertices, triangles, areas_failed.
	Dictionary get_last_stats() const { return last_stats; }

private:
	Dictionary last_stats;
};

} // namespace godot
